// Ported from Vorssaint (Sources/Vorssaint/Services/Notch/NotchDownloadService.swift, NotchDownloadProgressObserver.swift),
// GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import Observation
import SwiftUI

/// Downloads in progress and the latest finished ones, from one folder the
/// user picks.
@MainActor
@Observable
final class DownloadsModule: ToolModule {
    static let counts = [3, 5, 10]

    let id = ToolFeatureID.downloads

    var count = 3 { didSet { if count != oldValue { options.set(count, "count") } } }
    var showsInNotch = true { didSet { if showsInNotch != oldValue { options.set(showsInNotch, "showsInNotch") } } }

    private(set) var folder: URL?
    private(set) var scan = DownloadScan()
    /// Just finished, for a few seconds in the closed notch.
    private(set) var justFinished: DownloadItem?
    /// Fractions apps publish themselves, by the file's path.
    private(set) var published: [String: Double] = [:]
    private(set) var rates: [String: DownloadRate] = [:]
    /// Paused or given up on, by path.
    private(set) var stalled: Set<String> = []

    /// The `Progress` subscription, replaceable in tests.
    struct ProgressFeed {
        var subscribe: @MainActor (URL, @escaping @MainActor (_ path: String, _ fraction: Double?) -> Void) -> Any?
        var unsubscribe: @MainActor (Any) -> Void
    }

    @ObservationIgnored private let context: ToolContext
    @ObservationIgnored private let options: ShelfOptions
    @ObservationIgnored private let feed: ProgressFeed
    @ObservationIgnored private let workspaceCenter: NotificationCenter
    @ObservationIgnored private var mountObserver: NSObjectProtocol?
    @ObservationIgnored private var watcher: DownloadsWatcher?
    @ObservationIgnored private var subscription: Any?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var hasScanned = false
    /// The file that already had a download's name when it began, by the
    /// download's id.
    @ObservationIgnored private var earlier: [String: DownloadItem] = [:]

    init(
        context: ToolContext, feed: ProgressFeed = .system, workspaceCenter: NotificationCenter = NSWorkspace.shared.notificationCenter
    ) {
        self.context = context
        self.workspaceCenter = workspaceCenter
        self.feed = feed
        options = ShelfOptions(context.defaults, .downloads)
    }

    var isRunning: Bool { isStarted }
    @ObservationIgnored private var isStarted = false

    func start() {
        guard !isStarted else { return }
        isStarted = true
        count = options.choice("count", of: Self.counts, 3)
        showsInNotch = options.bool("showsInNotch", true)
        // Only a folder the user picked is ever opened, so macOS never has
        // to ask about ~/Downloads.
        if let url = savedFolder { watch(url) }
        mountObserver = workspaceCenter.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] note in
            guard let volume = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
            MainActor.assumeIsolated { self?.mounted(volume) }
        }
    }

    private var savedFolder: URL? {
        guard let bookmark = context.defaults.data(forKey: options.key("folder")) else { return nil }
        var isStale = false
        return try? URL(
            resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], relativeTo: nil,
            bookmarkDataIsStale: &isStale
        )
    }

    /// The folder's disk is there now. If it was ejected, what watched the
    /// folder went with it.
    private func mounted(_ volume: URL) {
        guard let url = savedFolder else { return }
        let disk = volume.resolvingSymlinksInPath().path, path = url.resolvingSymlinksInPath().path
        guard path == disk || path.hasPrefix(disk + "/") else { return }
        unwatch()
        watch(url)
    }

    func stop() {
        guard isStarted else { return }
        isStarted = false
        if let mountObserver { workspaceCenter.removeObserver(mountObserver) }
        mountObserver = nil
        unwatch()
        folder = nil
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = "Follow"
        panel.message = "Choose the folder your browser saves to."
        panel.directoryURL = folder ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        follow(url)
    }

    func follow(_ url: URL) {
        options.set(try? url.bookmarkData(options: .minimalBookmark), "folder")
        unwatch()
        watch(url)
    }

    private func watch(_ url: URL) {
        folder = url
        generation += 1
        let current = generation
        let watcher = DownloadsWatcher(folder: url) { [weak self] scan in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.apply(scan, now: Date())
            }
        }
        self.watcher = watcher
        watcher.start()
        subscription = feed.subscribe(url) { [weak self] path, fraction in
            guard let self, self.generation == current else { return }
            if self.published[path] != fraction { self.published[path] = fraction }
        }
    }

    private func unwatch() {
        generation += 1
        watcher?.stop()
        watcher = nil
        if let subscription { feed.unsubscribe(subscription) }
        subscription = nil
        scan = DownloadScan()
        published = [:]
        rates = [:]
        stalled = []
        justFinished = nil
        hasScanned = false
        earlier = [:]
    }

    func apply(_ new: DownloadScan, now: Date) {
        let done = hasScanned ? DownloadFiles.completed(from: scan.active, in: new, earlier: earlier) : []
        let known = Set(scan.active.map(\.id)), before = hasScanned ? scan.finished : new.finished
        var earlier: [String: DownloadItem] = [:]
        for item in new.active {
            earlier[item.id] = known.contains(item.id) ? self.earlier[item.id] : before.first { $0.name == item.name }
        }
        self.earlier = earlier
        hasScanned = true
        if scan != new { scan = new }
        var rates: [String: DownloadRate] = [:]
        for item in new.active {
            var rate = self.rates[item.id] ?? DownloadRate()
            rate.note(item.bytes, at: now)
            rates[item.id] = rate
        }
        if self.rates != rates { self.rates = rates }
        let stalled = Set(new.active.filter { $0.isStalled(now: now) }.map(\.id))
        if self.stalled != stalled { self.stalled = stalled }
        guard let latest = done.first else { return }
        justFinished = latest
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            if self?.justFinished == latest { self?.justFinished = nil }
        }
    }

    // MARK: Reading it

    func fraction(_ item: DownloadItem) -> Double? {
        let finished = item.url.deletingLastPathComponent().appendingPathComponent(item.name).path
        return published[item.url.path] ?? published[finished] ?? item.fraction
    }

    func detail(_ item: DownloadItem) -> String {
        var text = ShelfText.size(item.bytes)
        if let total = item.totalBytes { text += " of \(ShelfText.size(total))" }
        if stalled.contains(item.id) { return text + "  ·  Paused" }
        if let rate = rates[item.id]?.bytesPerSecond, rate > 1024 { text += "  ·  \(ShelfText.size(Int64(rate)))/s" }
        return text
    }

    var closedActivity: ToolClosedActivity? {
        guard showsInNotch else { return nil }
        let active = scan.active.filter { !stalled.contains($0.id) }
        if !active.isEmpty {
            let fractions = active.compactMap(fraction)
            let average = fractions.count == active.count
                ? fractions.reduce(0, +) / Double(fractions.count) : nil
            let text: String? = if let average { "\(Int((average * 100).rounded(.down)))%" }
                else if active.count > 1 { "\(active.count)" } else { nil }
            return ToolClosedActivity(
                feature: id, symbol: "arrow.down.circle", text: text, progress: average, priority: .progress
            )
        }
        guard justFinished != nil else { return nil }
        return ToolClosedActivity(feature: id, symbol: "checkmark.circle.fill", text: "Done", priority: .progress)
    }

    // MARK: Using them

    func open(_ item: DownloadItem) {
        NSWorkspace.shared.open(item.url)
        context.closeNotch()
    }

    func reveal(_ item: DownloadItem) {
        NSWorkspace.shared.activateFileViewerSelecting([item.url])
        context.closeNotch()
    }

    func openFolder() {
        guard let folder else { return }
        NSWorkspace.shared.open(folder)
        context.closeNotch()
    }

    /// The File Shelf, when it's on.
    var shelf: ((DownloadItem) -> Void)? {
        guard context.store.isEnabled(.fileShelf), let shelf = addToShelf else { return nil }
        return { shelf($0.url) }
    }

    /// Set by `ShelfTools`.
    @ObservationIgnored var addToShelf: ((URL) -> Void)?

    func notchSection(isLive: Bool) -> AnyView? { AnyView(DownloadsSection(module: self)) }
    var settingsView: AnyView? { AnyView(DownloadsSettings(module: self)) }
}

extension DownloadsModule.ProgressFeed {
    /// What Safari, Chrome and others tell Finder about a file's progress.
    static let system = Self(
        subscribe: { folder, report in
            let relay = DownloadProgressRelay(report: report)
            return Progress.addSubscriber(forFileURL: folder) { progress in
                let box = DownloadProgressRelay.Box(progress)
                relay.added(box)
                return { relay.removed(box) }
            }
        },
        unsubscribe: { Progress.removeSubscriber($0) }
    )
}

/// Passes on published progress once a second at most.
private final class DownloadProgressRelay: @unchecked Sendable {
    /// `Progress` may be read from any thread.
    struct Box: @unchecked Sendable {
        let progress: Progress
        init(_ progress: Progress) { self.progress = progress }
        var key: ObjectIdentifier { ObjectIdentifier(progress) }
    }

    private let report: @MainActor (String, Double?) -> Void
    private let lock = NSLock()
    private var observations: [ObjectIdentifier: NSKeyValueObservation] = [:]
    private var pending: Set<ObjectIdentifier> = []

    init(report: @escaping @MainActor (String, Double?) -> Void) { self.report = report }

    func added(_ box: Box) {
        let observation = box.progress.observe(\.fractionCompleted) { [weak self] _, _ in self?.changed(box) }
        lock.withLock { observations[box.key] = observation }
        changed(box)
    }

    func removed(_ box: Box) {
        lock.withLock { observations.removeValue(forKey: box.key) }?.invalidate()
        guard let path = box.progress.fileURL?.path else { return }
        Task { @MainActor [report] in report(path, nil) }
    }

    private func changed(_ box: Box) {
        guard lock.withLock({ pending.insert(box.key).inserted }) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let isLive = self.lock.withLock {
                    self.pending.remove(box.key)
                    return self.observations[box.key] != nil
                }
                guard isLive, let path = box.progress.fileURL?.path else { return }
                self.report(path, box.progress.isIndeterminate ? nil : box.progress.fractionCompleted)
            }
        }
    }
}

private struct DownloadsSection: View {
    var module: DownloadsModule
    @State private var isExpanded = false

    var body: some View {
        ToolCard("Downloads", symbol: "arrow.down.circle") {
            if module.folder != nil {
                ShelfIconButton(symbol: "folder", label: "Open the downloads folder") { module.openFolder() }
            } else {
                // Keeps the title in line with the other cards'.
                Color.clear.frame(width: 1, height: 22)
            }
        } content: {
            let finished = module.scan.finished
            let shortCount = ShelfMoreButton.rows(module.count, of: finished.count)
            if module.folder == nil {
                ShelfNote(text: "Choose the folder your browser saves to.", button: "Choose…") { module.chooseFolder() }
            } else if module.scan.isUnreadable {
                ShelfNote(text: "NotchTune can’t read that folder.", button: "Choose…") { module.chooseFolder() }
            } else if module.scan.active.isEmpty, finished.isEmpty {
                ShelfNote(text: "New downloads show up here.")
            } else {
                VStack(spacing: 2) {
                    ForEach(module.scan.active) { DownloadRow(module: module, item: $0, isActive: true) }
                    ForEach(finished.prefix(isExpanded ? DownloadFiles.maxFinished : shortCount)) {
                        DownloadRow(module: module, item: $0, isActive: false)
                    }
                }
                ShelfMoreButton(hidden: finished.count - shortCount, isExpanded: $isExpanded)
            }
        }
    }
}

private struct DownloadRow: View {
    var module: DownloadsModule
    let item: DownloadItem
    let isActive: Bool

    var body: some View {
        let fraction = isActive ? module.fraction(item) : nil
        ShelfRow(
            title: item.name, subtitle: isActive ? module.detail(item) : ShelfText.size(item.bytes),
            hint: isActive ? "Shows it in Finder" : "Opens it",
            cover: isActive ? nil : ShelfDragSource(
                things: { [(item.url as NSURL, ShelfFileIcon.icon(forPath: item.url.path))] },
                operations: [.copy, .move, .link, .generic],
                menu: {
                    var items = [
                        ShelfMenuItem(title: "Open") { module.open(item) },
                        ShelfMenuItem(title: "Show in Finder") { module.reveal(item) },
                    ]
                    if let shelf = module.shelf { items.append(ShelfMenuItem(title: "Add to Shelf") { shelf(item) }) }
                    return items
                },
                onClick: { module.open(item) }
            ),
            progress: fraction
        ) {
            isActive ? module.reveal(item) : module.open(item)
        } leading: {
            ShelfTile { Image(nsImage: icon).resizable().padding(3) }
        } detail: {
            if isActive {
                if let fraction { ShelfDetailText("\(Int((fraction * 100).rounded(.down)))%") }
            } else {
                ShelfDetailText(ShelfText.age(of: item.date))
            }
        } actions: {
            if !isActive, let shelf = module.shelf {
                ShelfIconButton(symbol: "tray.and.arrow.down", label: "Add to Shelf") { shelf(item) }
            }
            ShelfIconButton(symbol: "magnifyingglass", label: "Show in Finder") { module.reveal(item) }
        }
    }

    private var icon: NSImage {
        isActive ? ShelfFileIcon.icon(forKind: (item.name as NSString).pathExtension)
            : ShelfFileIcon.icon(forPath: item.url.path)
    }
}

private struct DownloadsSettings: View {
    @Bindable var module: DownloadsModule

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsRow(
                "Folder", subtitle: module.folder.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? "None chosen yet"
            ) {
                Button(module.folder == nil ? "Choose…" : "Change…") { module.chooseFolder() }
            }
            SettingsRowDivider()
            SettingsPickerRow(
                "Finished downloads", subtitle: "How many to list before “Show more”.", selection: $module.count,
                segments: DownloadsModule.counts.map { .init($0, "\($0)") }
            )
            SettingsRowDivider()
            SettingsToggleRow(
                "Progress in the closed notch", isOn: $module.showsInNotch
            )
        }
    }
}
