import AppKit
import SwiftUI

/// Watches for the mouse buttons that open rings, and nothing else: one event
/// tap on extra-button down and up, never on movement. Those clicks are the
/// rings' own; the app under the pointer never sees either half.
final class RadialMouseTrigger: @unchecked Sendable {
    typealias Handler = @MainActor @Sendable (_ button: Int, _ isDown: Bool) -> Void

    private let lock = NSLock()
    private var buttons: Set<Int> = []
    private var tap: ToolEventTap?
    private let handler: Handler
    private let onLost: @MainActor @Sendable () -> Void

    /// `onLost`: macOS turned the tap off for good. `watch` can try again.
    init(onLost: @escaping @MainActor @Sendable () -> Void, handler: @escaping Handler) {
        self.onLost = onLost
        self.handler = handler
    }

    /// Starts with `buttons`, or changes them; empty stops. False without
    /// permission.
    @discardableResult
    func watch(_ buttons: Set<Int>) -> Bool {
        lock.withLock { self.buttons = buttons }
        guard !buttons.isEmpty else {
            stop()
            return true
        }
        let tap = tap ?? ToolEventTap(events: [.otherMouseDown, .otherMouseUp], onLost: { [onLost] in
            DispatchQueue.main.async { MainActor.assumeIsolated(onLost) }
        }) { [weak self] type, event in
            self?.handle(type, event) ?? event
        }
        if tap.isRunning, !tap.isWorking { tap.stop() }
        self.tap = tap
        return tap.start()
    }

    func stop() {
        tap?.stop()
        tap = nil
    }

    /// On the tap's own thread.
    private func handle(_ type: CGEventType, _ event: CGEvent) -> CGEvent? {
        let button = Int(event.getIntegerValueField(.mouseEventButtonNumber))
        guard lock.withLock({ buttons.contains(button) }) else { return event }
        let isDown = type == .otherMouseDown
        // In order: a quick click's down opens the ring before its up lands.
        DispatchQueue.main.async { [handler] in handler(button, isDown) }
        return nil
    }
}

@MainActor
final class RadialMenuModule: ToolModule {
    let id = ToolFeatureID.radialMenu

    @MainActor
    struct Environment {
        var shortcuts: ToolShortcutCenter
        var system: LaunchSystem
        var session: RadialSession.Environment
        var makePresenter: (RadialSession) -> any RadialPresenting
        /// Watches these mouse buttons (none: stops); false without permission.
        var makeMouseTrigger: (
            _ onLost: @escaping @MainActor @Sendable () -> Void, @escaping RadialMouseTrigger.Handler
        ) -> (Set<Int>) -> Bool
        /// When macOS may have changed its mind about the buttons.
        var access: AccessWatch.Signals = .live

        static var live: Environment {
            Environment(
                shortcuts: .shared, system: .live, session: .live, makePresenter: { RadialPresenter($0) },
                makeMouseTrigger: { onLost, handler in
                    let trigger = RadialMouseTrigger(onLost: onLost, handler: handler)
                    return { trigger.watch($0) }
                }
            )
        }
    }

    private let context: ToolContext
    private let environment: Environment
    let options: RadialOptions
    private(set) var session: RadialSession?
    private var presenter: (any RadialPresenting)?
    private var watchButtons: ((Set<Int>) -> Bool)?
    private(set) var isWatchingButtons = false
    private var observers: [NSObjectProtocol] = []
    private var sessionIsAway = false
    /// Only while a ring has a mouse button.
    private lazy var access = AccessWatch(
        environment.access,
        isAllowed: { [context] in
            context.permissions.refreshControl()
            return context.permissions.status(.accessibility) == .allowed
        },
        attempt: { [weak self] in self?.applyButtons() ?? true },
        onStuck: { [context] in context.permissions.setStuck(.radialMenu, $0) }
    )

    init(_ context: ToolContext, environment: Environment = .live) {
        self.context = context
        self.environment = environment
        options = RadialOptions(defaults: context.defaults)
    }

    func start() {
        guard session == nil else { return }
        options.load()
        let session = RadialSession(
            environment: environment.session, presenter: { [weak self] in self?.presenter },
            slices: { [weak self] in self?.slices(for: $0) ?? [] },
            ring: { [weak self] id in self?.options.rings.first { $0.id == id } },
            run: { [weak self] in self?.run($0) }
        )
        self.session = session
        let presenter = environment.makePresenter(session)
        self.presenter = presenter
        options.onRingsChange = { [weak self] in self?.applyTriggers() }
        applyTriggers()
        // After launch settles; the first ring would otherwise wait for it.
        Task { @MainActor [weak presenter] in
            try? await Task.sleep(for: .seconds(2))
            presenter?.prepare()
        }
    }

    func stop() {
        environment.shortcuts.removeAll(for: id)
        options.onRingsChange = nil
        session?.end()
        _ = watchButtons?([])
        watchButtons = nil
        isWatchingButtons = false
        access.stop()
        removeObservers()
        presenter?.close()
        presenter = nil
        session = nil
    }

    var tiles: [ToolTile] {
        [ToolTile(id: "radialMenu.open", feature: id, title: "Radial Menu", symbol: "circle.hexagongrid") { [weak self] in
            guard let self, let ring = self.options.rings.first else { return }
            self.open(ring, .click)
        }]
    }

    // MARK: Triggers

    static func shortcutName(_ ring: RadialRing) -> String { "radialMenu.\(ring.id.uuidString)" }

    private func applyTriggers() {
        guard session != nil else { return }
        environment.shortcuts.removeAll(for: id)
        for ring in options.rings {
            guard let shortcut = ring.shortcut else { continue }
            environment.shortcuts.set(Self.shortcutName(ring), shortcut) { [weak self] in
                self?.shortcutPressed(ring.id)
            }
        }
        watchButtonsIfNeeded()
    }

    private var buttons: Set<Int> { Set(options.rings.compactMap(\.mouseButton)) }

    private func watchButtonsIfNeeded() {
        guard buttons.isEmpty else {
            observe()
            return access.start()
        }
        if watchButtons != nil { _ = watchButtons?([]) }
        watchButtons = nil
        isWatchingButtons = false
        access.stop()
        removeObservers()
    }

    /// True when there's nothing to put right.
    private func applyButtons() -> Bool {
        let buttons = buttons
        guard session != nil, !buttons.isEmpty else { return true }
        let watch = watchButtons ?? environment.makeMouseTrigger(
            { [weak self] in self?.lostButtons() }, { [weak self] in self?.button($0, isDown: $1) }
        )
        watchButtons = watch
        // A tap left behind in a login session that's switched away stalls
        // extra buttons for whoever is using the Mac.
        isWatchingButtons = watch(sessionIsAway ? [] : buttons) && !sessionIsAway
        return isWatchingButtons || sessionIsAway
    }

    private func lostButtons() {
        isWatchingButtons = false
        access.stopped()
        // The button that holds it open would never be seen let go.
        session?.end()
    }

    private func observe() {
        guard observers.isEmpty else { return }
        for (name, isAway) in [
            (NSWorkspace.sessionDidResignActiveNotification, true), (NSWorkspace.sessionDidBecomeActiveNotification, false),
        ] {
            observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.sessionIsAway = isAway
                    if isAway { self.session?.end() }
                    self.access.look()
                }
            })
        }
    }

    private func removeObservers() {
        observers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        observers = []
        sessionIsAway = false
    }

    private func shortcutPressed(_ id: UUID) {
        guard let session, let ring = options.rings.first(where: { $0.id == id }), let shortcut = ring.shortcut else { return }
        // Pressed again: put it away.
        if session.isOpen, session.levels.first?.ring.id == id { return session.end() }
        open(ring, .shortcut(shortcut))
        // The permission may have come since the last try.
        if !isWatchingButtons, !buttons.isEmpty { access.look() }
    }

    func button(_ button: Int, isDown: Bool) {
        guard let session else { return }
        if !isDown { return session.buttonReleased(button) }
        if session.isOpen {
            if !session.isHeld { session.end() }
        } else if let ring = options.rings.first(where: { $0.mouseButton == button }) {
            open(ring, .button(button))
        }
    }

    func open(_ ring: RadialRing, _ trigger: RadialTrigger) {
        guard let session else { return }
        let opened = session.begin(ring, trigger: trigger, activation: options.activation, atPointer: options.isAtPointer)
        if !opened { context.notice("This ring is empty. Add to it in Settings › Tools.") }
    }

    // MARK: Slices

    private var resolver: LaunchTargetResolver {
        let tiles = context.model?.tools.tiles ?? []
        return LaunchTargetResolver(
            tiles: Dictionary(tiles.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }),
            ringName: { [options] id in options.rings.first { $0.id.uuidString == id }.map { $0.name.isEmpty ? "Ring" : $0.name } }
        )
    }

    /// What the ring can run today. A tool whose feature is off leaves no
    /// dead slice behind.
    func slices(for ring: RadialRing) -> [RadialSlice] {
        let resolver = resolver
        return ring.items.compactMap { item in
            guard item.target.isValid, let title = resolver.title(item.target) else { return nil }
            if item.target.kind == .ring, item.target.value == ring.id.uuidString { return nil }
            return RadialSlice(
                id: item.id, title: item.name.isEmpty ? title : item.name, icon: resolver.icon(item.target), target: item.target
            )
        }
    }

    private func run(_ slice: RadialSlice) {
        LaunchTargetRunner(
            system: environment.system,
            canControl: { [context] in context.canControlApps },
            askControl: { [context] in context.ask(for: .accessibility) },
            closeNotch: { [context] in context.closeNotch() },
            notice: { [context] in context.notice($0) }
        ).run(slice.target, title: slice.title, tile: resolver.tiles[slice.target.value])
    }

    /// The tools a slice can run, for Settings.
    var availableTiles: [ToolTile] {
        (context.model?.tools.tiles ?? []).filter { $0.feature != .radialMenu }
    }

    func askForPermission() {
        if !context.canControlApps { context.ask(for: .accessibility) }
    }

    var settingsView: AnyView? { AnyView(RadialSettingsView(module: self, options: options)) }
}

@MainActor
private final class RadialPresenter: RadialPresenting {
    private let panel: LaunchPanelHost
    private var closing = 0

    init(_ session: RadialSession) {
        panel = LaunchPanelHost(
            content: { AnyView(RadialMenuView(session: session)) },
            onDismiss: { [weak session] in session?.end() }
        )
        panel.configure = { [weak session] window in
            window.setAccessibilityLabel("Radial menu")
            window.onEscape = { session?.stepBack() }
            window.onKeyDown = { session?.key(Int($0.keyCode), characters: $0.charactersIgnoringModifiers) ?? false }
        }
    }

    func prepare() { panel.prepare(size: CGSize(width: RadialLayout.panelSize, height: RadialLayout.panelSize)) }

    func show(center: CGPoint) {
        closing += 1
        let half = RadialLayout.panelSize / 2
        panel.show(frame: NSRect(x: center.x - half, y: center.y - half, width: half * 2, height: half * 2))
        panel.panel?.ignoresMouseEvents = false
    }

    /// The keyboard goes back on the first frame, not the last: closing the
    /// ring is usually followed by typing into what's underneath.
    func hide() {
        guard let window = panel.panel, window.isVisible else { return }
        panel.hide()
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, !HarnessHeadless.isActive else { return }
        window.ignoresMouseEvents = true
        window.orderFrontRegardless()
        closing += 1
        let token = closing
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) { [weak self, weak window] in
            guard let self, self.closing == token else { return }
            window?.orderOut(nil)
        }
    }

    func close() {
        closing += 1
        panel.close()
    }
}
