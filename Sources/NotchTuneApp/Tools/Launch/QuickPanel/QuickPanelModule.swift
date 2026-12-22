import AppKit
import SwiftUI

@MainActor
final class QuickPanelModule: ToolModule {
    let id = ToolFeatureID.quickPanel
    static let shortcutName = "quickPanel.open"

    @MainActor
    struct Environment {
        var shortcuts: ToolShortcutCenter
        var system: LaunchSystem
        /// Calls back with the path of each app brought forward; returns what
        /// stops it.
        var watchApps: (@escaping @MainActor (String) -> Void) -> () -> Void
        var exists: @Sendable (String) -> Bool

        static var live: Environment {
            Environment(
                shortcuts: .shared, system: .live,
                watchApps: { onApp in
                    let center = NSWorkspace.shared.notificationCenter
                    let observer = center.addObserver(
                        forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
                    ) { note in
                        let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                        guard let app, app.activationPolicy == .regular, let path = app.bundleURL?.path,
                              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
                        MainActor.assumeIsolated { onApp(path) }
                    }
                    return { center.removeObserver(observer) }
                },
                exists: { FileManager.default.fileExists(atPath: $0) }
            )
        }
    }

    private let context: ToolContext
    private let environment: Environment
    let store: QuickPanelStore
    private(set) var isRunning = false
    private(set) var panel: LaunchPanelHost?
    private var stopWatching: (() -> Void)?
    private var isObservingSize = false

    init(_ context: ToolContext, environment: Environment = .live) {
        self.context = context
        self.environment = environment
        store = QuickPanelStore(defaults: context.defaults)
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        store.load()
        store.onRecentsChange = { [weak self] in self?.watchRecents() }
        registerShortcut()
        watchRecents()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        environment.shortcuts.removeAll(for: id)
        store.saveRecents()
        store.onRecentsChange = nil
        stopWatching?()
        stopWatching = nil
        panel?.close()
        panel = nil
    }

    private func watchRecents() {
        guard isRunning, store.showsRecents else {
            stopWatching?()
            stopWatching = nil
            return
        }
        guard stopWatching == nil else { return }
        stopWatching = environment.watchApps { [weak self] in self?.store.noteApp($0) }
    }

    var tiles: [ToolTile] {
        [ToolTile(id: "quickPanel.open", feature: id, title: "Quick Panel", symbol: "square.grid.3x2") { [weak self] in
            self?.open()
        }]
    }

    func notchSection(isLive: Bool) -> AnyView? {
        AnyView(ToolCard { QuickPanelGrid(module: self, store: self.store, isLive: isLive) })
    }

    var settingsView: AnyView? { AnyView(QuickPanelSettingsView(module: self, store: store)) }

    // MARK: Shortcut

    /// None until the user picks one; the tile opens the panel anyway.
    var shortcut: ToolShortcut? { ToolShortcutCenter.saved(id, "open", default: nil, in: context.defaults) }

    func setShortcut(_ shortcut: ToolShortcut?) {
        ToolShortcutCenter.save(shortcut, id, "open", in: context.defaults)
        registerShortcut()
    }

    private func registerShortcut() {
        guard isRunning else { return }
        environment.shortcuts.set(Self.shortcutName, shortcut) { [weak self] in
            guard let self else { return }
            panel?.isVisible == true ? close() : open()
        }
    }

    // MARK: Panel

    func open() {
        guard isRunning else { return }
        let panel = panel ?? LaunchPanelHost(
            content: { [weak self] in
                guard let self else { return AnyView(EmptyView()) }
                return AnyView(QuickPanelFloatingView(module: self, store: self.store))
            },
            onDismiss: { [weak self] in self?.close() }
        )
        // Dragging something in starts with a click in another app.
        panel.staysOpen = { [store] in store.isEditing || store.pins.isEmpty }
        panel.configure = { $0.hasShadow = true; $0.setAccessibilityLabel("Quick panel") }
        self.panel = panel
        let pointer = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) } ?? NSScreen.main
        panel.show(frame: QuickPanelLayout.frame(size: size, pointer: pointer, screen: screen?.visibleFrame ?? .zero))
        panel.panel?.invalidateShadow()
        observeSize()
        Task { await checkFiles() }
    }

    func close() {
        panel?.hide()
        store.isEditing = false
    }

    var size: CGSize {
        QuickPanelLayout.size(
            pins: store.pins.count, recents: store.unpinnedRecents.count, columns: store.columns
        )
    }

    /// Pins added or removed while it's open: the top edge stays put.
    private func observeSize() {
        guard panel?.isVisible == true, !isObservingSize else { return }
        isObservingSize = true
        withObservationTracking { _ = size } onChange: { [weak self] in
            DispatchQueue.main.async {
                self?.isObservingSize = false
                guard let self, let panel = self.panel, panel.isVisible, let window = panel.panel else { return }
                let size = self.size
                panel.resize(to: NSRect(
                    x: window.frame.minX, y: window.frame.maxY - size.height, width: size.width, height: size.height
                ))
                window.invalidateShadow()
                self.observeSize()
            }
        }
    }

    // MARK: Pins

    struct Tile: Identifiable {
        let id: String
        let title: String
        let icon: CommandBarIcon
        let target: LaunchTarget
        /// The file is gone, or the tool's feature is off.
        let isMissing: Bool
        var pin: UUID?
    }

    private var toolTiles: [String: ToolTile] {
        Dictionary((context.model?.tools.tiles ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// The tools that can be pinned.
    var availableTiles: [ToolTile] { (context.model?.tools.tiles ?? []).filter { $0.feature != .quickPanel } }

    var pinned: [Tile] {
        let resolver = LaunchTargetResolver(tiles: toolTiles)
        return store.pins.map { pin in
            let title = resolver.title(pin.target)
            return Tile(
                id: pin.id.uuidString, title: pin.name.isEmpty ? title ?? "Turned off" : pin.name,
                icon: resolver.icon(pin.target), target: pin.target,
                isMissing: title == nil || pin.target.path.map(store.missing.contains) ?? false, pin: pin.id
            )
        }
    }

    var recent: [Tile] {
        let resolver = LaunchTargetResolver()
        return store.unpinnedRecents.map { path in
            let target = LaunchTarget(kind: .app, value: path)
            return Tile(
                id: path, title: resolver.title(target) ?? path, icon: resolver.icon(target), target: target,
                isMissing: store.missing.contains(path)
            )
        }
    }

    /// The files shown.
    var files: [String] { store.pins.compactMap(\.target.path) + store.unpinnedRecents }

    /// Looks for them, off the main thread: a share that's gone can take a
    /// minute to say so. Until it has, everything counts as there.
    func checkFiles() async {
        let files = files, exists = environment.exists
        let missing = await LaunchFiles.ask { Set(files.filter { !exists($0) }) }
        if store.missing != missing { store.missing = missing }
    }

    func run(_ tile: Tile) {
        close()
        // A tile decides for itself whether the notch closes.
        if tile.target.kind != .tile { context.closeNotch() }
        LaunchTargetRunner(
            system: environment.system, canControl: { false }, askControl: {},
            closeNotch: { [context] in context.closeNotch() }, notice: { [context] in context.notice($0) }
        ).run(tile.target, title: tile.title, tile: toolTiles[tile.target.value])
    }

    func reveal(_ tile: Tile) {
        guard let path = tile.target.path else { return }
        close()
        environment.system.reveal(path)
    }
}

enum QuickPanelLayout {
    static let cell = CGSize(width: 82, height: 82)
    static let padding: CGFloat = 14
    static let header: CGFloat = 40
    static let sectionTitle: CGFloat = 26
    static let emptyHeight: CGFloat = 104
    static let maxRows = 5

    static func rows(_ count: Int, _ columns: Int) -> Int { (count + columns - 1) / max(columns, 1) }

    static func size(pins: Int, recents: Int, columns: Int) -> CGSize {
        let pinned = pins == 0 ? emptyHeight : CGFloat(min(rows(pins, columns), maxRows)) * cell.height
        let recent = recents == 0 ? 0 : sectionTitle + CGFloat(rows(recents, columns)) * cell.height
        return CGSize(
            width: CGFloat(columns) * cell.width + padding * 2, height: header + pinned + recent + padding
        )
    }

    /// Under the pointer, whole on its screen.
    static func frame(size: CGSize, pointer: CGPoint, screen: CGRect) -> CGRect {
        let x = min(max(pointer.x - size.width / 2, screen.minX + 8), max(screen.minX + 8, screen.maxX - size.width - 8))
        let y = min(max(pointer.y - size.height + 24, screen.minY + 8), max(screen.minY + 8, screen.maxY - size.height - 8))
        return CGRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
    }
}
