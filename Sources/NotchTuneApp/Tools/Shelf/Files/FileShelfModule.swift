// Ported from Vorssaint (Sources/Vorssaint/Services/Shelf/ShelfService.swift, ShelfFilePromiseTransfer.swift),
// GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import Observation
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

/// Files, text and links parked in the notch until they're dragged out.
@MainActor
@Observable
final class FileShelfModule: ToolModule {
    static let dayChoices = [0, 1, 7, 30]

    let id = ToolFeatureID.fileShelf

    var removesAfterDrag = true { didSet { if removesAfterDrag != oldValue { options.set(removesAfterDrag, "removesAfterDrag") } } }
    var dragsCopies = false { didSet { if dragsCopies != oldValue { options.set(dragsCopies, "dragsCopies") } } }
    var stacksDrops = true { didSet { if stacksDrops != oldValue { options.set(stacksDrops, "stacksDrops") } } }
    var days = 0 {
        didSet {
            guard days != oldValue else { return }
            options.set(days, "days")
            removeExpired()
        }
    }
    private(set) var shortcut: ToolShortcut?
    private(set) var items: [ShelfItem] = []
    private(set) var missing: Set<UUID> = []
    /// A drag is over the Shelf tab.
    private(set) var isDropTarget = false
    /// Waiting for an app to hand over files it promised.
    private(set) var isReceiving = false

    @ObservationIgnored private let context: ToolContext
    @ObservationIgnored private let services: ShelfServices
    @ObservationIgnored private let options: ShelfOptions
    @ObservationIgnored private let store: ShelfPrivateStore
    @ObservationIgnored private let thumbnailer: @MainActor (URL) async -> NSImage?
    @ObservationIgnored private let discard: @Sendable (URL) -> Void
    @ObservationIgnored private var thumbnails: [String: NSImage] = [:]
    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private var loading: Task<Void, Never>?

    private nonisolated static let indexFile = "shelf.json"

    /// `discard` gets rid of a file only the shelf had; the Trash unless a
    /// test says otherwise.
    init(
        context: ToolContext, services: ShelfServices,
        thumbnailer: @escaping @MainActor (URL) async -> NSImage? = FileShelfModule.quickLookThumbnail,
        discard: @escaping @Sendable (URL) -> Void = { try? FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    ) {
        self.context = context
        self.services = services
        self.thumbnailer = thumbnailer
        self.discard = discard
        options = ShelfOptions(context.defaults, .fileShelf)
        store = ShelfPrivateStore(folder: services.storage.appendingPathComponent("Files", isDirectory: true), isBackedUp: true)
    }

    // MARK: Life

    func start() {
        guard !isRunning else { return }
        isRunning = true
        removesAfterDrag = options.bool("removesAfterDrag", true)
        dragsCopies = options.bool("dragsCopies", false)
        stacksDrops = options.bool("stacksDrops", true)
        days = options.choice("days", of: Self.dayChoices, 0)
        shortcut = ToolShortcutCenter.saved(id, "add", in: context.defaults)
        registerShortcut()
        loading = Task { [weak self] in
            await self?.load()
            self?.loading = nil
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        services.shortcuts.removeAll(for: id)
        loading?.cancel()
        loading = nil
        store.flush()
        items = []
        missing = []
        thumbnails = [:]
        isDropTarget = false
    }

    func prepareForQuit() { if isRunning { store.flush() } }

    func waitUntilLoaded() async { await loading?.value }

    private func load() async {
        // Only the list: the files themselves are looked up when the notch
        // opens on them.
        let loaded = await store.load([ShelfItem].self, from: Self.indexFile)
        let myspace = services.myspace
        let old = await store.perform { MyspaceFolder.files(in: myspace, to: $0.url("Received")) }
        guard isRunning, !Task.isCancelled else { return }
        var saved: [ShelfItem] = []
        if case let .value(value) = loaded { saved = value }
        let early = !items.isEmpty
        items = ShelfList.adding(items, to: saved + old.items.filter { item in !saved.contains { $0.isSame(as: item) } })
        removeExpired()
        if early || !old.items.isEmpty { save() }
        guard !old.moves.isEmpty else { return }
        // On the same queue, so after the list is saved. If it couldn't be,
        // the files stay where the next launch looks for them.
        let list = store.url(Self.indexFile)
        store.perform(async: {
            let saved = (try? JSONDecoder().decode([ShelfItem].self, from: Data(contentsOf: list))) ?? []
            let paths = Set(saved.compactMap(\.path))
            MyspaceFolder.carry(out: old.moves.filter { paths.contains($0.to.standardizedFileURL.path) }, from: myspace)
        })
    }

    private func save() { if isRunning { store.save(items, as: Self.indexFile) } }

    /// Follows files that moved and marks the ones that are gone.
    func refresh(now: Date = Date()) async {
        await loading?.value
        let snapshot = items
        // Files from Myspace may still be on their way here.
        await store.perform { _ in }
        // Off the store's queue: quitting waits for that, and a file on a
        // slow disk can take its time.
        let found = await Task.detached(priority: .userInitiated) {
            snapshot.map { (id: $0.id, old: $0.content, now: ShelfList.locate($0.content)) }
        }.value
        guard isRunning else { return }
        missing = Set(found.filter { !$0.now.exists }.map(\.id))
        var changed = false
        for result in found where result.now.content != result.old {
            guard let index = items.firstIndex(where: { $0.id == result.id }) else { continue }
            items[index].content = result.now.content
            changed = true
        }
        let before = items.count
        removeExpired(now: now)
        if changed, items.count == before { save() }
        let shelved = items.compactMap(\.path), discard = discard
        await store.perform {
            ShelfLeftovers.sweep($0, index: Self.indexFile, shelved: shelved, left: [], now: now, discard: discard)
        }
    }

    // MARK: Adding

    var stacks: [ShelfStack] { ShelfList.stacks(items) }

    func add(_ contents: [ShelfItem.Content], now: Date = Date()) {
        guard isRunning, !contents.isEmpty else { return }
        let stack = stacksDrops && contents.count > 1 ? UUID() : nil
        items = ShelfList.adding(
            contents.map { ShelfItem(content: $0, addedAt: now, stack: stack) }, to: items
        )
        missing.subtract(items.prefix(contents.count).map(\.id))
        save()
    }

    func add(urls: [URL]) { add(urls.filter(\.isFileURL).map(ShelfList.file)) }

    /// What's on the clipboard, because the user asked.
    func addClipboard() async {
        let contents = await services.board.read { ShelfList.contents(of: $0) }
        if contents.isEmpty { context.notice("There’s nothing on the clipboard to add.") } else { add(contents) }
    }

    func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.prompt = "Add"
        NSApp.activate()
        guard panel.runModal() == .OK else { return }
        add(urls: panel.urls)
    }

    // MARK: Drops

    /// For the notch's drop handling while it's open on the Shelf tab.
    static var droppedTypes: [NSPasteboard.PasteboardType] { ShelfList.droppedTypes }

    func dragUpdated(_ info: any NSDraggingInfo) -> NSDragOperation {
        // One of the shelf's own items, on its way out.
        guard isRunning, (info.draggingSource as? ShelfDragView)?.isShelfItem != true,
              info.draggingPasteboard.availableType(from: Self.droppedTypes) != nil
        else { return [] }
        if !isDropTarget { isDropTarget = true }
        return info.draggingSourceOperationMask.contains(.copy) ? .copy : .generic
    }

    func dragEnded() { if isDropTarget { isDropTarget = false } }

    func performDrop(_ info: any NSDraggingInfo) -> Bool {
        dragEnded()
        guard isRunning, (info.draggingSource as? ShelfDragView)?.isShelfItem != true else { return false }
        return accept(info.draggingPasteboard)
    }

    func accept(_ board: NSPasteboard) -> Bool {
        let hasFiles = board.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        if !hasFiles,
           let receivers = board.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver],
           !receivers.isEmpty, !receivers.allSatisfy(Self.isOnlyLink) {
            receive(receivers)
            return true
        }
        let contents = ShelfList.contents(of: board)
        add(contents)
        return !contents.isEmpty
    }

    /// A browser's link comes with a promise of a .webloc file; the link
    /// itself is what's wanted.
    private static func isOnlyLink(_ receiver: NSFilePromiseReceiver) -> Bool {
        !receiver.fileTypes.isEmpty && receiver.fileTypes.allSatisfy {
            (UTType($0) ?? UTType(filenameExtension: $0))?.conforms(to: .internetLocation) == true
        }
    }

    /// Photos, Mail and browsers hand over files that don't exist yet; they
    /// land in the shelf's own folder.
    private func receive(_ receivers: [NSFilePromiseReceiver]) {
        let folder = store.url("Received").appendingPathComponent(UUID().uuidString, isDirectory: true)
        guard (try? FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )) != nil else { return }
        isReceiving = true
        let queue = OperationQueue()
        let received = ReceivedFiles()
        let group = DispatchGroup()
        for receiver in receivers {
            // The reader runs once for each file the receiver has.
            let count = max(1, receiver.fileTypes.count)
            for _ in 0..<count { group.enter() }
            let left = Countdown(count)
            receiver.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: queue) { url, error in
                if error == nil { received.append(url) }
                if left.take() { group.leave() }
            }
        }
        group.notify(queue: .main) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isReceiving = false
                let urls = received.all
                if urls.isEmpty {
                    self.context.notice("Those files didn’t arrive.")
                    try? FileManager.default.removeItem(at: folder)
                } else {
                    self.add(urls: urls)
                }
            }
        }
    }

    private final class ReceivedFiles: @unchecked Sendable {
        private let lock = NSLock()
        private var urls: [URL] = []
        func append(_ url: URL) { lock.withLock { urls.append(url) } }
        var all: [URL] { lock.withLock { urls } }
    }

    private final class Countdown: @unchecked Sendable {
        private let lock = NSLock()
        private var left: Int
        init(_ count: Int) { left = count }
        func take() -> Bool {
            lock.withLock {
                guard left > 0 else { return false }
                left -= 1
                return true
            }
        }
    }

    // MARK: Removing

    /// Files that only existed on the shelf go to the Trash; everything else
    /// is just forgotten.
    func remove(_ ids: Set<UUID>) {
        let discard = discard
        for path in take(ids).compactMap(\.path) where isOwn(path) {
            store.perform(async: { discard(URL(fileURLWithPath: path)) })
        }
    }

    /// Everything but the pinned items.
    func clear() { remove(Set(items.filter { !$0.isPinned }.map(\.id))) }

    /// Clearing would put files in the Trash.
    var clearsOwnFiles: Bool { items.contains { !$0.isPinned && $0.path.map(isOwn) == true } }

    private func isOwn(_ path: String) -> Bool { path.hasPrefix(store.url("Received").path + "/") }

    /// Off the shelf without the user having thrown it away: a file that
    /// only existed here stays on disk for now (`ShelfLeftovers`).
    private func letGo(_ ids: Set<UUID>, now: Date) {
        let left = take(ids).compactMap(\.path).filter(isOwn)
        guard !left.isEmpty else { return }
        let shelved = items.compactMap(\.path), discard = discard
        store.perform(async: { [store] in
            ShelfLeftovers.sweep(store, index: Self.indexFile, shelved: shelved, left: left, now: now, discard: discard)
        })
    }

    private func take(_ ids: Set<UUID>) -> [ShelfItem] {
        let gone = items.filter { ids.contains($0.id) }
        guard !gone.isEmpty else { return [] }
        items.removeAll { ids.contains($0.id) }
        missing.subtract(ids)
        save()
        return gone
    }

    private func removeExpired(now: Date = Date()) {
        letGo(Set(ShelfList.expired(items, days: days, now: now).map(\.id)), now: now)
    }

    func setPinned(_ stack: ShelfStack, _ isPinned: Bool) {
        let ids = Set(stack.items.map(\.id))
        for index in items.indices where ids.contains(items[index].id) { items[index].isPinned = isPinned }
        save()
    }

    func unstack(_ stack: ShelfStack) {
        let ids = Set(stack.items.map(\.id))
        for index in items.indices where ids.contains(items[index].id) { items[index].stack = nil }
        save()
    }

    // MARK: Using items

    func url(_ item: ShelfItem) -> URL? {
        switch item.content {
        case let .file(_, path): missing.contains(item.id) ? nil : URL(fileURLWithPath: path)
        case let .link(link): URL(string: link)
        case .text: nil
        }
    }

    func open(_ item: ShelfItem) {
        if let url = url(item) {
            NSWorkspace.shared.open(url)
            context.closeNotch()
        }
    }

    func reveal(_ items: [ShelfItem]) {
        let urls = items.filter(\.isFile).compactMap(url)
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
        context.closeNotch()
    }

    /// What goes to another app: files and links as such, text as text.
    func writers(_ items: [ShelfItem]) -> [any NSPasteboardWriting] {
        items.compactMap { item in
            if case let .text(text) = item.content { return text as NSString }
            return url(item).map { $0 as NSURL }
        }
    }

    func copy(_ items: [ShelfItem]) async {
        let contents = items.filter { item in
            if case .text = item.content { true } else { url(item) != nil }
        }.map(\.content)
        // Writing nothing would still empty the clipboard.
        guard !contents.isEmpty else {
            context.notice("Those files have moved or been deleted.")
            return
        }
        await services.board.write(as: .copied) { board in
            board.writeObjects(contents.compactMap { content -> (any NSPasteboardWriting)? in
                switch content {
                case let .file(_, path): URL(fileURLWithPath: path) as NSURL
                case let .link(link): URL(string: link) as NSURL?
                case let .text(text): text as NSString
                }
            })
        }
    }

    func airDrop(_ items: [ShelfItem]) {
        let things: [Any] = writers(items)
        guard let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: things) else {
            context.notice("AirDrop can’t send that.")
            return
        }
        NSApp.activate()
        service.perform(withItems: things)
        context.closeNotch()
    }

    var dragOperations: NSDragOperation { dragsCopies ? .copy : [.copy, .move, .link, .generic] }

    /// A drag out finished somewhere that took it.
    func dragFinished(_ stack: ShelfStack, _ operation: NSDragOperation, now: Date = Date()) {
        guard operation != [], removesAfterDrag else { return }
        // What's on an ejected disk didn't go along.
        letGo(Set(stack.items.filter { !$0.isPinned && !missing.contains($0.id) }.map(\.id)), now: now)
    }

    // MARK: Pictures

    func cachedThumbnail(_ item: ShelfItem) -> NSImage? { item.path.flatMap { thumbnails[$0] } }

    func thumbnail(_ item: ShelfItem) async -> NSImage? {
        guard let path = item.path, !missing.contains(item.id) else { return nil }
        if let known = thumbnails[path] { return known }
        guard let image = await thumbnailer(URL(fileURLWithPath: path)), isRunning else { return nil }
        if thumbnails.count > ShelfList.maxItems { thumbnails = [:] }
        thumbnails[path] = image
        return image
    }

    static func quickLookThumbnail(_ url: URL) async -> NSImage? {
        let request = QLThumbnailGenerator.Request(
            fileAt: url, size: CGSize(width: 96, height: 96), scale: 2, representationTypes: .thumbnail
        )
        return try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage
    }

    // MARK: The notch

    func setShortcut(_ shortcut: ToolShortcut?) {
        self.shortcut = shortcut
        ToolShortcutCenter.save(shortcut, id, "add", in: context.defaults)
        registerShortcut()
    }

    private func registerShortcut() {
        services.shortcuts.set("\(id.rawValue).add", shortcut) { [weak self] in
            Task {
                await self?.addClipboard()
                self?.context.openNotch(.shelf)
            }
        }
    }

    func notchSection(isLive: Bool) -> AnyView? { AnyView(FileShelfSection(module: self, isLive: isLive)) }
    var settingsView: AnyView? { AnyView(FileShelfSettings(module: self)) }
}
