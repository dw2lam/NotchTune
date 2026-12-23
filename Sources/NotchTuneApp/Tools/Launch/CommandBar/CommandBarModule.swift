import AppKit
import Carbon.HIToolbox
import SwiftUI

/// The bar's window, replaceable in tests so nothing shows on screen.
@MainActor
protocol CommandBarPresenting: AnyObject {
    func prepare()
    func show()
    /// The rows changed: fit the window to them.
    func fit()
    func hide()
    func close()
}

@MainActor
final class CommandBarModule: ToolModule {
    let id = ToolFeatureID.commandBar
    /// ⌥Space, where launchers live. Without a shortcut there's no bar.
    static let defaultShortcut = ToolShortcut(keyCode: UInt16(kVK_Space), modifiers: [.option])
    static let shortcutName = "commandBar.open"

    /// Replaceable so tests read made-up apps and take no real shortcut.
    @MainActor
    struct Environment {
        var shortcuts: ToolShortcutCenter
        var system: LaunchSystem
        var scanApps: @Sendable () -> [LaunchableApp]
        var scanPages: @Sendable () -> [SystemSettingsPages.Page]
        /// Calls back when an app is added or removed; returns what stops it.
        var watchApps: (@escaping @Sendable () -> Void) -> () -> Void
        var makePresenter: (CommandBarSession) -> any CommandBarPresenting
        var windows: () async -> [OpenWindow]
        var files: (String, [String], [String]) async -> [FoundFile]
        var cancelFiles: () -> Void

        static var live: Environment {
            let files = CommandBarFileSearch()
            return Environment(
                shortcuts: .shared, system: .live, scanApps: { AppCatalog.scan() }, scanPages: { SystemSettingsPages.scan() },
                watchApps: { onChange in
                    let watcher = AppFolderWatcher(onChange: onChange)
                    watcher.start()
                    return { watcher.stop() }
                },
                makePresenter: { CommandBarPresenter($0) },
                windows: { await CommandBarWindows.list(CommandBarWindows.runningApps) },
                files: { await files.search($0, folders: $1, ignored: $2) },
                cancelFiles: { files.cancel() }
            )
        }
    }

    private let context: ToolContext
    private let environment: Environment
    let options: CommandBarOptions
    private(set) var session: CommandBarSession?
    private var presenter: (any CommandBarPresenting)?
    private var stopWatching: (() -> Void)?
    private var indexTask: Task<Void, Never>?
    /// The folders changed and haven't been read to the end since.
    private var needsScan = false
    private var isObservingHeight = false
    private(set) var apps: [LaunchableApp] = []
    private var pages: [SystemSettingsPages.Page] = []

    init(_ context: ToolContext, environment: Environment = .live) {
        self.context = context
        self.environment = environment
        options = CommandBarOptions(defaults: context.defaults)
    }

    // MARK: Life

    func start() {
        guard session == nil else { return }
        options.load()
        let session = CommandBarSession(options: options, host: host, system: environment.system)
        self.session = session
        let presenter = environment.makePresenter(session)
        self.presenter = presenter
        session.onClose = { [weak self] in self?.close() }
        options.onIndexChange = { [weak self] in self?.rebuild(rescan: false) }
        registerShortcut()
        stopWatching = environment.watchApps { [weak self] in
            Task { @MainActor in self?.rebuild(rescan: true) }
        }
        rebuild(rescan: true, prepares: true)
    }

    func stop() {
        environment.shortcuts.removeAll(for: id)
        options.onIndexChange = nil
        stopWatching?()
        stopWatching = nil
        indexTask?.cancel()
        indexTask = nil
        session?.clear()
        presenter?.close()
        presenter = nil
        session = nil
        apps = []
        pages = []
        isObservingHeight = false
        LaunchIcons.clear()
    }

    var tiles: [ToolTile] {
        [ToolTile(id: "commandBar.open", feature: id, title: "Command Bar", symbol: "command") { [weak self] in self?.open() }]
    }

    private var host: CommandBarHost {
        CommandBarHost(
            tiles: { [weak self] in
                // Not the bar's own tile: it's already open.
                self?.context.model?.tools.tiles.filter { $0.feature != .commandBar } ?? []
            },
            runTile: { [weak self] tile in
                if tile.closesNotch { self?.context.closeNotch() }
                // One turn later, so the bar is gone before a capture starts.
                DispatchQueue.main.async { tile.action() }
            },
            openTab: { [weak self] in self?.context.openNotch($0) },
            openSettings: { [weak self] in self?.context.model?.performWhatsNewAction(.openSettings($0, anchor: nil)) },
            hasTab: { [weak self] in self?.context.model?.islandAbsentTabs.contains($0) != true },
            canControl: { [weak self] in self?.context.canControlApps ?? false },
            notice: { [weak self] in self?.context.notice($0) },
            windows: environment.windows, files: environment.files, cancelFiles: environment.cancelFiles
        )
    }

    // MARK: Index

    /// Reads the folders and folds every name off the main thread, so
    /// opening the bar never waits for the disk.
    private func rebuild(rescan: Bool, prepares: Bool = false) {
        // A change of alias mustn't drop a scan that's still running.
        if rescan { needsScan = true }
        let rescan = needsScan
        indexTask?.cancel()
        let environment = environment, options = options, apps = apps, pages = pages
        let saved = options.saved, aliases = options.aliases, disabled = options.disabled
        indexTask = Task { [weak self] in
            let built = await Self.build(
                apps: rescan ? nil : apps, pages: pages, saved: saved, aliases: aliases, disabled: disabled,
                scanApps: environment.scanApps, scanPages: environment.scanPages
            )
            guard let self, !Task.isCancelled else { return }
            self.needsScan = false
            self.apps = built.apps
            self.pages = built.pages
            options.indexes += 1
            self.session?.setInstalled(built.entries)
            self.indexTask = nil
            if prepares { self.presenter?.prepare() }
        }
    }

    private struct Built: Sendable {
        let apps: [LaunchableApp]
        let pages: [SystemSettingsPages.Page]
        let entries: [CommandBarEntry]
    }

    @concurrent
    private nonisolated static func build(
        apps: [LaunchableApp]?, pages: [SystemSettingsPages.Page], saved: [CommandBarSaved], aliases: [String: String],
        disabled: Set<CommandBarSource>, scanApps: @Sendable () -> [LaunchableApp],
        scanPages: @Sendable () -> [SystemSettingsPages.Page]
    ) async -> Built {
        let apps = apps ?? scanApps()
        // Pages change only with macOS itself: once per start is enough.
        let pages = pages.isEmpty && !disabled.contains(.macSettings) ? scanPages() : pages
        return Built(apps: apps, pages: pages, entries: CommandBarSession.installedEntries(
            apps: apps, pages: pages, saved: saved, aliases: aliases, disabled: disabled
        ))
    }

    /// For tests.
    func settle() async { while let task = indexTask { await task.value } }

    /// What a name can be given to: apps, tools, tabs and pages.
    var aliasTargets: [(title: String, items: [(id: String, title: String)])] {
        _ = options.indexes
        return [
            ("Apps", apps.map { ("app.\($0.path)", $0.name) }),
            ("Tools", host.tiles().map { ("tile.\($0.id)", $0.title) }),
            ("NotchTune", CommandBarSession.notchItems.map { ($0.id, $0.title) }),
            ("System Settings", pages.map { ("mac.\($0.bundleID)", $0.name) }),
        ].filter { !$0.1.isEmpty }.map { (title: $0.0, items: $0.1.map { (id: $0.0, title: $0.1) }) }
    }

    // MARK: Opening

    var shortcut: ToolShortcut? {
        ToolShortcutCenter.saved(id, "open", default: Self.defaultShortcut, in: context.defaults)
    }

    func setShortcut(_ shortcut: ToolShortcut?) {
        ToolShortcutCenter.save(shortcut, id, "open", in: context.defaults)
        registerShortcut()
    }

    private func registerShortcut() {
        guard session != nil else { return }
        environment.shortcuts.set(Self.shortcutName, shortcut) { [weak self] in self?.toggle() }
    }

    func toggle() { session?.isOpen == true ? close() : open() }

    func open() {
        guard let session, !session.isOpen else { return }
        session.begin()
        presenter?.show()
        observeHeight()
    }

    private func close() {
        // Gone from the screen before anything runs behind it.
        presenter?.hide()
        session?.end()
    }

    /// Refits the window when the rows change, only while it's open.
    private func observeHeight() {
        guard let session, session.isOpen, !isObservingHeight else { return }
        isObservingHeight = true
        withObservationTracking { _ = session.contentHeight } onChange: { [weak self] in
            DispatchQueue.main.async {
                self?.isObservingHeight = false
                guard let self, self.session?.isOpen == true else { return }
                self.presenter?.fit()
                self.observeHeight()
            }
        }
    }

    /// The row ⌘1 to ⌘9 asks for. French and some other keyboards type a sign
    /// on those keys, so where the key sits counts too.
    static func rowNumber(_ event: NSEvent) -> Int? {
        if let typed = event.charactersIgnoringModifiers.flatMap({ Int($0) }) { return (1...9).contains(typed) ? typed : nil }
        let keys = [
            kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9,
        ]
        return keys.firstIndex(of: Int(event.keyCode)).map { $0 + 1 }
    }

    var settingsView: AnyView? { AnyView(CommandBarSettingsView(module: self, options: options)) }
}

@MainActor
private final class CommandBarPresenter: CommandBarPresenting {
    private let session: CommandBarSession
    private let panel: LaunchPanelHost
    private var screen = CGRect.zero

    init(_ session: CommandBarSession) {
        self.session = session
        panel = LaunchPanelHost(
            content: { AnyView(CommandBarView(session: session)) },
            onDismiss: { [weak session] in session?.onClose?() }
        )
        panel.configure = { [weak session] window in
            window.hasShadow = true
            window.setAccessibilityLabel("Command bar")
            window.onEscape = { session?.cancel() }
            window.onKeyEquivalent = { [weak window] event in
                guard let session, let window else { return false }
                return Self.handle(event, session, window)
            }
        }
    }

    private static func handle(_ event: NSEvent, _ session: CommandBarSession, _ window: NSWindow) -> Bool {
        guard event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command else { return false }
        if [kVK_Return, kVK_ANSI_KeypadEnter].contains(Int(event.keyCode)) {
            session.revealSelected()
            return true
        }
        if let number = CommandBarModule.rowNumber(event) {
            session.run(at: number - 1)
            return true
        }
        // ⌘C copies the row unless some of the text is selected.
        if event.charactersIgnoringModifiers == "c", (window.firstResponder as? NSTextView)?.selectedRange().length == 0 {
            return session.copySelected()
        }
        return false
    }

    private var frame: CGRect { CommandBarLayout.frame(height: session.contentHeight, on: screen) }

    func prepare() {
        panel.prepare(size: CGSize(width: CommandBarLayout.width, height: CommandBarLayout.fieldHeight))
    }

    func show() {
        let pointer = NSEvent.mouseLocation
        let target = NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) } ?? NSScreen.main
        screen = target?.visibleFrame ?? .zero
        panel.show(frame: frame)
        panel.panel?.invalidateShadow()
    }

    func fit() {
        panel.resize(to: frame)
        panel.panel?.invalidateShadow()
    }

    func hide() { panel.hide() }
    func close() { panel.close() }
}
