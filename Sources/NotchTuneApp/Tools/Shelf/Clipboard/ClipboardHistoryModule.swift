// Ported from Vorssaint (Sources/Vorssaint/Services/Clipboard/ClipboardHistoryService.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import ImageIO
import Observation
import SwiftUI

struct ClipboardOptions: Equatable {
    enum Click: String, CaseIterable { case copy, paste }

    static let counts = [25, 50, 100, 200, 500]
    static let dayChoices = [1, 7, 30, 90, 0]
    static let sizes = [1, 5, 10, 25]
    /// Never recorded unless the user takes them off the list.
    static let defaultExclusions = [
        "com.apple.Passwords", "com.1password.1password", "com.bitwarden.desktop",
        "org.keepassxc.keepassxc", "me.proton.pass.electron",
    ]

    var count = 100
    var days = 30
    var maxMegabytes = 10
    var savesImagesAndFiles = true
    var skipsSecrets = false
    var survivesQuit = true
    var isPaused = false
    var click = Click.copy
    var exclusions = Self.defaultExclusions

    init() {}

    init(_ saved: ShelfOptions) {
        count = saved.choice("count", of: Self.counts, 100)
        days = saved.choice("days", of: Self.dayChoices, 30)
        maxMegabytes = saved.choice("maxMegabytes", of: Self.sizes, 10)
        savesImagesAndFiles = saved.bool("savesImagesAndFiles", true)
        skipsSecrets = saved.bool("skipsSecrets", false)
        survivesQuit = saved.bool("survivesQuit", true)
        isPaused = saved.bool("isPaused", false)
        click = saved.value("click", .copy)
        exclusions = saved.strings("exclusions", Self.defaultExclusions)
    }

    func save(to saved: ShelfOptions) {
        saved.set(count, "count")
        saved.set(days, "days")
        saved.set(maxMegabytes, "maxMegabytes")
        saved.set(savesImagesAndFiles, "savesImagesAndFiles")
        saved.set(skipsSecrets, "skipsSecrets")
        saved.set(survivesQuit, "survivesQuit")
        saved.set(isPaused, "isPaused")
        saved.set(click.rawValue, "click")
        saved.set(exclusions, "exclusions")
    }

    var limits: ClipboardList.Limits { .init(count: count, days: days) }
    var readLimits: ClipboardReader.Limits {
        .init(maxBytes: maxMegabytes * 1024 * 1024, includesImagesAndFiles: savesImagesAndFiles, skipsSecrets: skipsSecrets)
    }
}

/// Everything copied, kept on this Mac: searchable, pinnable, one click from
/// being copied or pasted again.
@MainActor
@Observable
final class ClipboardHistoryModule: ToolModule {
    let id = ToolFeatureID.clipboardHistory

    var options = ClipboardOptions() {
        didSet { if options != oldValue { optionsChanged(from: oldValue) } }
    }
    private(set) var list = ClipboardList() {
        didSet { searchIndex = ClipboardSearch(list, appName: ShelfAppListRow.name) }
    }
    private(set) var searchIndex = ClipboardSearch(ClipboardList(), appName: ShelfAppListRow.name)
    private(set) var shortcut: ToolShortcut?
    /// macOS refuses this app the clipboard.
    private(set) var isBlocked = false
    /// The last item put back on the clipboard, for a tick in its row.
    private(set) var justCopied: UUID?

    @ObservationIgnored private let context: ToolContext
    @ObservationIgnored private let services: ShelfServices
    @ObservationIgnored private let saved: ShelfOptions
    @ObservationIgnored private let store: ShelfPrivateStore
    /// Pictures and formatting, when they aren't kept on disk.
    @ObservationIgnored private var memory: [String: Data] = [:]
    @ObservationIgnored private let thumbnails = NSCache<NSString, NSImage>()
    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var trimTimer: Timer?

    private static let indexFile = "history.json"

    init(context: ToolContext, services: ShelfServices) {
        self.context = context
        self.services = services
        saved = ShelfOptions(context.defaults, .clipboardHistory)
        store = ShelfPrivateStore(folder: services.storage.appendingPathComponent("Clipboard", isDirectory: true), isBackedUp: false)
        thumbnails.countLimit = 80
        thumbnails.totalCostLimit = 48 << 20
    }

    // MARK: Life

    func start() {
        guard !isRunning else { return }
        options = ClipboardOptions(saved)
        shortcut = ToolShortcutCenter.saved(id, "open", in: context.defaults)
        isRunning = true
        registerShortcut()
        isBlocked = services.board.isBlocked
        loading = Task { [weak self] in
            await self?.load()
            if !Task.isCancelled { self?.loading = nil }
        }
        listen()
        // Age limits apply while nothing is copied too.
        let timer = Timer(timeInterval: 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.trim() }
        }
        timer.tolerance = 600
        RunLoop.main.add(timer, forMode: .common)
        trimTimer = timer
    }

    /// Paused, it doesn't watch the clipboard at all.
    private func listen() {
        guard isRunning, !options.isPaused else { return services.watcher.stopListening(id) }
        services.watcher.listen(id, order: .record) { [weak self] change in
            await self?.record(change)
            return change
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        services.watcher.stopListening(id)
        services.shortcuts.removeAll(for: id)
        trimTimer?.invalidate()
        trimTimer = nil
        loading?.cancel()
        loading = nil
        store.flush()
        list = ClipboardList()
        memory = [:]
        thumbnails.removeAllObjects()
        justCopied = nil
    }

    func prepareForQuit() { if isRunning { store.flush() } }

    /// Waits for the saved history, in tests.
    func waitUntilLoaded() async { await loading?.value }

    private func load() async {
        guard options.survivesQuit else {
            store.removeAll()
            return
        }
        let loaded = await store.load([ClipboardEntry].self, from: Self.indexFile)
        guard isRunning, !Task.isCancelled else { return }
        loading = nil
        // Something may have been copied while this was reading.
        let recent = list.entries
        if case let .value(entries) = loaded {
            list = ClipboardList(entries)
            for entry in recent.reversed() { list.add(entry) }
        }
        trim()
        if !recent.isEmpty { save() }
    }

    /// Not before the saved history is in: that would write over it, and
    /// delete its pictures.
    private func save() {
        guard isRunning, options.survivesQuit, loading == nil else { return }
        store.save(list.entries, as: Self.indexFile)
        let keep = Set(list.entries.flatMap(\.files))
        store.prune(prefix: "image-", keep: keep)
        store.prune(prefix: "formats-", keep: keep)
    }

    private func optionsChanged(from old: ClipboardOptions) {
        guard isRunning else { return }
        options.save(to: saved)
        if options.survivesQuit != old.survivesQuit {
            if options.survivesQuit {
                for (name, data) in memory { store.save(data, as: name) }
                memory = [:]
                save()
            } else {
                Task { await keepInMemoryOnly() }
            }
        }
        if options.limits != old.limits { trim() }
        if options.isPaused != old.isPaused { listen() }
    }

    /// Off the disk at once; what's listed stays until NotchTune quits.
    private func keepInMemoryOnly() async {
        for name in list.entries.flatMap(\.files) where memory[name] == nil {
            memory[name] = await store.data(name)
        }
        guard !options.survivesQuit else { return }
        store.removeAll()
    }

    private func trim() {
        let before = list
        list.trim(to: options.limits, now: Date())
        if list != before {
            forgetUnusedData()
            save()
        }
    }

    private func forgetUnusedData() {
        let keep = Set(list.entries.flatMap(\.files))
        memory = memory.filter { keep.contains($0.key) }
    }

    // MARK: Recording

    private func record(_ change: PasteboardChange) async {
        isBlocked = services.board.isBlocked
        guard isRunning, !isBlocked, !options.isPaused, change.ownWrite == nil, !PasteboardMark.isPrivate(change.types),
              Set(change.sources).isDisjoint(with: options.exclusions)
        else { return }
        let limits = options.readLimits
        let source = change.source
        let exclusions = options.exclusions
        let copy: ClipboardCopy? = await services.board.read { board in
            guard board.changeCount == change.changeCount else { return nil }
            // An app may name itself as the source of what it copied.
            if let named = board.string(forType: .init(PasteboardMark.source)), exclusions.contains(named) { return nil }
            return ClipboardReader.read(board, limits: limits, source: source, now: Date())
        }
        guard let copy, isRunning, !options.isPaused else { return }
        add(copy)
    }

    func add(_ copy: ClipboardCopy) {
        let entry = list.add(copy.entry)
        if let png = copy.png, let name = entry.pictureFile { keep(png, as: name) }
        if !copy.formats.isEmpty,
           let data = try? PropertyListEncoder().encode(copy.formats) { keep(data, as: entry.formatsFile) }
        list.trim(to: options.limits, now: Date())
        forgetUnusedData()
        save()
    }

    private func keep(_ data: Data, as name: String) {
        if options.survivesQuit { store.save(data, as: name) } else { memory[name] = data }
    }

    private func data(_ name: String) async -> Data? {
        if let data = memory[name] { return data }
        return await store.data(name)
    }

    // MARK: Using an item

    func setPinned(_ entry: ClipboardEntry, _ isPinned: Bool) {
        list.setPinned(entry.id, isPinned ? Date() : nil)
        save()
    }

    func delete(_ entry: ClipboardEntry) {
        list.remove(entry.id)
        forgetUnusedData()
        save()
    }

    func clear() {
        list.clear()
        forgetUnusedData()
        save()
    }

    /// The row's main action, as chosen in the options.
    func use(_ entry: ClipboardEntry) async {
        switch options.click {
        case .copy: await copy(entry)
        case .paste: await paste(entry)
        }
    }

    /// Puts an item back on the clipboard. False when its file is gone.
    @discardableResult
    func copy(_ entry: ClipboardEntry, isPlain: Bool = false) async -> Bool {
        let picture: Data? = if let name = entry.pictureFile { await data(name) } else { nil }
        var formats: [String: Data] = [:]
        if entry.hasFormats, !isPlain, let data = await data(entry.formatsFile) {
            formats = (try? PropertyListDecoder().decode([String: Data].self, from: data)) ?? [:]
        }
        // A file on a network disk that went away can take a minute to answer.
        let urls = await Task.detached(priority: .userInitiated) { [paths = entry.paths] in
            paths.map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
        }.value
        switch entry.kind {
        case .image where picture == nil:
            context.notice("That image is no longer saved.")
            return false
        case .files where urls.isEmpty:
            context.notice("Those files have moved or been deleted.")
            return false
        default: break
        }
        await services.board.write(as: .copied) { [formats] board in
            if entry.kind == .files {
                board.writeObjects(urls as [NSURL])
                return
            }
            let item = NSPasteboardItem()
            if let picture {
                item.setData(picture, forType: .png)
                if let tiff = NSBitmapImageRep(data: picture)?.tiffRepresentation { item.setData(tiff, forType: .tiff) }
            } else if let text = entry.text {
                item.setString(text, forType: .string)
                if entry.kind == .link { item.setString(text, forType: .URL) }
                for (type, data) in formats { item.setData(data, forType: .init(type)) }
            }
            board.writeObjects([item])
        }
        list.touch(entry.id, at: Date())
        save()
        justCopied = entry.id
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.4))
            if self?.justCopied == entry.id { self?.justCopied = nil }
        }
        return true
    }

    /// Copies, then presses ⌘V in the app the user was in.
    func paste(_ entry: ClipboardEntry, isPlain: Bool = false) async {
        guard context.ensurePermissions(for: id) else { return }
        let start = await services.target()
        guard await copy(entry, isPlain: isPlain) else { return }
        guard await services.canPaste() else {
            context.notice(ShelfServices.pasteItYourself)
            return
        }
        guard let target = await services.returnKeyboardToFrontApp(context, from: start) else { return }
        await TransientPaster.waitForModifiers(services.keyboard)
        guard services.isStillIn(target) else { return }
        services.keyboard.press(ShelfKeyboard.keyCode(typing: "v", fallback: 9), .maskCommand)
    }

    func open(_ entry: ClipboardEntry) {
        switch entry.kind {
        case .link: if let url = entry.text.flatMap(ClipboardText.link) { NSWorkspace.shared.open(url) }
        case .files: NSWorkspace.shared.activateFileViewerSelecting(entry.paths.map { URL(fileURLWithPath: $0) })
        case .text, .color, .image: break
        }
    }

    // MARK: Pictures

    func cachedThumbnail(_ entry: ClipboardEntry) -> NSImage? {
        entry.pictureFile.flatMap { thumbnails.object(forKey: $0 as NSString) }
    }

    func thumbnail(_ entry: ClipboardEntry) async -> NSImage? {
        guard let name = entry.pictureFile else { return nil }
        if let known = thumbnails.object(forKey: name as NSString) { return known }
        guard let data = await data(name) else { return nil }
        let small = await Task.detached(priority: .utility) { () -> CGImage? in
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 960,
                kCGImageSourceCreateThumbnailWithTransform: true,
            ] as CFDictionary)
        }.value
        guard let small else { return nil }
        let image = NSImage(cgImage: small, size: .zero)
        thumbnails.setObject(image, forKey: name as NSString, cost: small.bytesPerRow * small.height)
        return image
    }

    // MARK: The notch

    func setShortcut(_ shortcut: ToolShortcut?) {
        self.shortcut = shortcut
        ToolShortcutCenter.save(shortcut, id, "open", in: context.defaults)
        registerShortcut()
    }

    private func registerShortcut() {
        services.shortcuts.set("\(id.rawValue).open", shortcut) { [weak self] in
            self?.services.watcher.check()
            self?.context.openNotch(.shelf)
        }
    }

    func lookNow() { services.watcher.check() }

    func notchSection(isLive: Bool) -> AnyView? { AnyView(ClipboardSection(module: self, isLive: isLive)) }
    var settingsView: AnyView? { AnyView(ClipboardSettings(module: self)) }
}
