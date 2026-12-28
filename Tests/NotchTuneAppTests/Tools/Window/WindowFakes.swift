import AppKit
import Testing
@testable import NotchTuneApp

/// A made-up desktop: apps, windows, a Dock and event taps that exist only in
/// memory. Nothing here reaches a real window, the Dock or the event system.
final class FakeDesktop: WindowAccess, DockAccess, @unchecked Sendable {
    struct Window {
        var info: WindowInfo
        var isOnScreen = true
        var spaces: [UInt64] = [1]
        /// Smallest size the "app" accepts.
        var minimum = CGSize.zero
        /// Largest size the "app" accepts.
        var maximum = CGSize(width: 100_000, height: 100_000)
        /// Left out of the app's own list, as on another Space.
        var isListed = true
        var zoomButton: CGRect?
        /// Closed, though the app holds on to it.
        var isClosed = false
    }

    /// When macOS goes to a window's desktop by itself.
    enum Following { case never, raising, activating }

    private let lock = NSRecursiveLock()
    private var _windows: [Window] = []
    private var _log: [String] = []
    private var _apps: [RunningApp] = []
    private var _front: pid_t?
    private var _silent: Set<pid_t> = []
    private var _icons: [DockIcon] = []
    private var _layout = DockLayout()
    private var _posted: [CGEvent] = []
    private var _flags: CGEventFlags = []
    private var _isMouseDown = false
    private var _isTrusted = true
    private var _canCapture = false
    private var _hasMenu = false
    private var _flagReads = 0
    private var _frameReads = 0
    private var _listReads = 0
    private var _pointer = CGPoint.zero
    private var _rows = [DesktopRow(desktops: [1], current: 1)]
    private var _following = Following.never
    private var _hasDesktopShortcuts = true
    private var _takesDesktopShortcut = true
    private var _sinceClick = TimeInterval.infinity
    private var _registered: [ToolShortcut: UInt32] = [:]
    private var _observers: [(pid: pid_t, handler: LiveWindowObservation.Handler)] = []

    /// Front to back.
    var windows: [Window] { get { lock.withLock { _windows } } set { lock.withLock { _windows = newValue } } }
    var log: [String] { get { lock.withLock { _log } } set { lock.withLock { _log = newValue } } }
    var apps: [RunningApp] { get { lock.withLock { _apps } } set { lock.withLock { _apps = newValue } } }
    var front: pid_t? { get { lock.withLock { _front } } set { lock.withLock { _front = newValue } } }
    /// Apps that never answer Accessibility.
    var silent: Set<pid_t> { get { lock.withLock { _silent } } set { lock.withLock { _silent = newValue } } }
    var icons: [DockIcon] { get { lock.withLock { _icons } } set { lock.withLock { _icons = newValue } } }
    var dockLayout: DockLayout { get { lock.withLock { _layout } } set { lock.withLock { _layout = newValue } } }
    var posted: [CGEvent] { get { lock.withLock { _posted } } set { lock.withLock { _posted = newValue } } }
    var flags: CGEventFlags { get { lock.withLock { _flags } } set { lock.withLock { _flags = newValue } } }
    var isMouseDown: Bool { get { lock.withLock { _isMouseDown } } set { lock.withLock { _isMouseDown = newValue } } }
    var isTrusted: Bool { get { lock.withLock { _isTrusted } } set { lock.withLock { _isTrusted = newValue } } }
    var canCapture: Bool { get { lock.withLock { _canCapture } } set { lock.withLock { _canCapture = newValue } } }
    var hasMenu: Bool { get { lock.withLock { _hasMenu } } set { lock.withLock { _hasMenu = newValue } } }

    var flagReads: Int { lock.withLock { _flagReads } }
    var frameReads: Int { lock.withLock { _frameReads } }
    /// Times all the windows were asked for.
    var listReads: Int { lock.withLock { _listReads } }
    var pointer: CGPoint { get { lock.withLock { _pointer } } set { lock.withLock { _pointer = newValue } } }

    /// The displays' desktops.
    var rows: [DesktopRow] { get { lock.withLock { _rows } } set { lock.withLock { _rows = newValue } } }
    var following: Following { get { lock.withLock { _following } } set { lock.withLock { _following = newValue } } }
    var hasDesktopShortcuts: Bool {
        get { lock.withLock { _hasDesktopShortcuts } } set { lock.withLock { _hasDesktopShortcuts = newValue } }
    }
    /// False: something else keeps the shortcut to itself.
    var takesDesktopShortcut: Bool {
        get { lock.withLock { _takesDesktopShortcut } } set { lock.withLock { _takesDesktopShortcut = newValue } }
    }
    var sinceClick: TimeInterval { get { lock.withLock { _sinceClick } } set { lock.withLock { _sinceClick = newValue } } }

    /// Shows another desktop. Apps list only the windows on the ones showing.
    func show(_ desktop: UInt64) {
        lock.withLock {
            guard let row = _rows.firstIndex(where: { $0.desktops.contains(desktop) }) else { return }
            _rows[row].current = desktop
            _log.append("desktop \(desktop)")
            let showing = Set(_rows.map(\.current))
            for index in _windows.indices where !_windows[index].isClosed && !_windows[index].info.isMinimized {
                let isHere = !showing.isDisjoint(with: _windows[index].spaces)
                _windows[index].isListed = isHere
                _windows[index].isOnScreen = isHere
            }
        }
    }

    private func step(_ toTheRight: Bool) -> Bool {
        lock.withLock {
            guard _hasDesktopShortcuts else { return false }
            _log.append(toTheRight ? "right" : "left")
            let row = _rows.firstIndex { $0.frame?.contains(_pointer) ?? true } ?? 0
            let index = _rows[row].desktops.firstIndex(of: _rows[row].current)! + (toTheRight ? 1 : -1)
            if _takesDesktopShortcut, _rows[row].desktops.indices.contains(index) { show(_rows[row].desktops[index]) }
            return true
        }
    }

    private func follow(_ window: Window?, _ reason: Following) {
        guard following == reason, let desktop = window?.spaces.first, !rows.map(\.current).contains(desktop) else { return }
        show(desktop)
    }

    /// Shortcuts something else has already.
    var takenShortcuts: Set<ToolShortcut> = []
    /// Another app's saved options.
    var otherOptions: [String: Any] = [:]
    @MainActor var taps: [FakeTap] = []
    /// NotchTune's Settings window, when open.
    @MainActor var ownWindow: CGRect?
    /// Accessibility for chosen apps only.
    @MainActor var isLimited = false
    let workspace = NotificationCenter()
    var screens = [WindowScreen(
        id: 1, frame: CGRect(x: 0, y: 0, width: 1600, height: 1000), visibleFrame: CGRect(x: 0, y: 30, width: 1600, height: 890)
    )]

    static let ownPID: pid_t = 9

    @discardableResult
    func addApp(_ pid: pid_t, _ name: String, isHidden: Bool = false) -> RunningApp {
        let app = RunningApp(pid: pid, bundleID: "test.\(name.lowercased())", name: name, isHidden: isHidden)
        apps.append(app)
        if front == nil { front = pid }
        return app
    }

    @discardableResult
    func addWindow(
        _ id: CGWindowID, of pid: pid_t, _ title: String = "", _ frame: CGRect = CGRect(x: 100, y: 100, width: 800, height: 600),
        isMinimized: Bool = false, change: (inout Window) -> Void = { _ in }
    ) -> WindowHandle {
        let handle = WindowHandle(pid: pid, id: id)
        var window = Window(
            info: WindowInfo(handle: handle, title: title, frame: frame, isMinimized: isMinimized),
            isOnScreen: !isMinimized
        )
        change(&window)
        windows.append(window)
        return handle
    }

    func frame(_ id: CGWindowID) -> CGRect? { windows.first { $0.info.handle.id == id }?.info.frame }

    @discardableResult
    private func change(_ handle: WindowHandle, _ entry: String, _ body: (inout Window) -> Void) -> Bool {
        lock.withLock {
            guard !silent.contains(handle.pid), let index = _windows.firstIndex(where: { $0.info.handle == handle }) else { return false }
            body(&_windows[index])
            _log.append(entry)
            return true
        }
    }

    // MARK: WindowAccess

    func windows(of pid: pid_t) -> [WindowInfo]? {
        guard !silent.contains(pid) else { return nil }
        return windows.filter { $0.info.handle.pid == pid && $0.isListed }.map(\.info)
    }

    func focusedWindow(of pid: pid_t) -> WindowInfo? { windows(of: pid)?.first { !$0.isMinimized } }
    func info(_ window: WindowHandle) -> WindowInfo? { windows(of: window.pid)?.first { $0.handle == window } }

    func find(_ id: CGWindowID, of pid: pid_t) -> WindowHandle? {
        silent.contains(pid) ? nil : windows.first { $0.info.handle.id == id && !$0.isClosed }?.info.handle
    }

    func setFrame(_ frame: CGRect, anchor: WindowAnchor, of window: WindowHandle) -> CGRect? {
        var ended: CGRect?
        change(window, "frame \(window.id)") {
            let size = CGSize(
                width: min(max(frame.width, $0.minimum.width), $0.maximum.width),
                height: min(max(frame.height, $0.minimum.height), $0.maximum.height)
            )
            $0.info.frame = anchor.frame(for: size, in: frame)
            ended = $0.info.frame
        }
        return ended
    }

    func nudge(_ window: WindowHandle, to frame: CGRect, resizing: Bool) {
        change(window, "nudge \(window.id)") { $0.info.frame = frame }
    }

    func setMinimized(_ minimized: Bool, _ window: WindowHandle) -> Bool {
        change(window, minimized ? "minimize \(window.id)" : "restore \(window.id)") {
            $0.info.isMinimized = minimized
            $0.isOnScreen = !minimized
        }
    }

    func setFullscreen(_ fullscreen: Bool, _ window: WindowHandle) -> Bool {
        change(window, "fullscreen \(window.id)") { $0.info.isFullscreen = fullscreen }
    }

    func close(_ window: WindowHandle) -> Bool {
        lock.withLock {
            _log.append("close \(window.id)")
            _windows.removeAll { $0.info.handle == window }
            return true
        }
    }

    func raise(_ window: WindowHandle) -> Bool {
        lock.withLock {
            guard let index = _windows.firstIndex(where: { $0.info.handle == window }) else { return false }
            _windows.insert(_windows.remove(at: index), at: 0)
            _log.append("raise \(window.id)")
            follow(_windows[0], .raising)
            return true
        }
    }

    func button(at point: CGPoint, pid: pid_t) -> (kind: WindowButton, frame: CGRect, window: WindowInfo)? {
        guard let window = windows.first(where: { $0.info.handle.pid == pid && $0.zoomButton?.contains(point) == true }),
              let button = window.zoomButton
        else { return nil }
        return (.zoom, button, window.info)
    }

    // MARK: DockAccess

    func layout() -> DockLayout { dockLayout }
    func icon(at point: CGPoint) -> DockIcon? { icons.first { $0.frame.contains(point) } }

    // MARK: The system

    private func serverWindows(_ onScreenOnly: Bool) -> [ServerWindow] {
        var list = windows.filter { $0.isOnScreen || !onScreenOnly }.map {
            ServerWindow(
                id: $0.info.handle.id, pid: $0.info.handle.pid, frame: $0.info.frame, title: $0.info.title,
                isOnScreen: $0.isOnScreen
            )
        }
        // As macOS has them: the menu bar, and the Dock over everything.
        for screen in screens {
            list.insert(ServerWindow(id: 800 + screen.id, pid: 2, layer: 20, frame: screen.frame), at: 0)
            list.insert(ServerWindow(
                id: 700 + screen.id, pid: 3, layer: 24,
                frame: CGRect(x: screen.frame.minX, y: screen.frame.minY, width: screen.frame.width, height: screen.visibleFrame.minY - screen.frame.minY)
            ), at: 0)
        }
        if hasMenu { list.insert(ServerWindow(id: 900, pid: 1, layer: 101, frame: CGRect(x: 0, y: 0, width: 200, height: 300)), at: 0) }
        return list
    }

    func fire(_ notification: String, _ pid: pid_t, _ id: CGWindowID?) async {
        let handlers = lock.withLock { _observers.filter { $0.pid == pid }.map(\.handler) }
        for handler in handlers { await handler(notification, id) }
    }

    var observedApps: [pid_t] { lock.withLock { _observers.map(\.pid) } }

    private final class Observation: WindowObservation, @unchecked Sendable {
        let onStop: () -> Void
        init(_ onStop: @escaping () -> Void) { self.onStop = onStop }
        func stop() { onStop() }
    }

    @MainActor
    func system() -> WindowSystem {
        var system = WindowSystem(
            access: self, dock: self,
            accessStatus: { _ in self.isTrusted ? (self.isLimited ? .limited : .allowed) : .denied }, canCapture: { self.canCapture },
            makeTap: { channel, events, onLost, handler in
                let tap = FakeTap(
                    channel: channel, events: events, handler: handler, onLost: onLost, isAllowed: { self.isTrusted }
                )
                self.taps.append(tap)
                return tap
            },
            windows: { onScreenOnly in
                defer { self.lock.withLock { self._listReads += 1 } }
                return self.serverWindows(onScreenOnly)
            },
            frame: { id in
                self.lock.withLock { self._frameReads += 1 }
                return self.windows.first { $0.info.handle.id == id }?.info.frame
            },
            screens: { self.screens }, apps: { self.apps },
            app: { pid in self.apps.first { $0.pid == pid } },
            frontApp: { self.apps.first { $0.pid == self.front } },
            activate: { pid in
                self.log.append("activate \(pid)")
                self.front = pid
                self.follow(self.windows.first { $0.info.handle.pid == pid }, .activating)
            },
            reopen: { self.log.append("reopen \($0)") },
            hide: { self.log.append("hide \($0)") },
            unhide: { self.log.append("unhide \($0)") },
            quit: { self.log.append("quit \($0)"); return true },
            windowUnder: { point in self.serverWindows(true).first { !$0.isBackdrop && $0.frame.contains(point) }?.id },
            bringForward: { self.log.append("forward \($0)"); self.front = $1; return true },
            focusOnly: { window, _, previous in
                self.log.append("focus \(window) from \(previous ?? 0)")
                return true
            },
            spaces: { id in self.windows.first { $0.info.handle.id == id }?.spaces },
            isClosed: { id in self.windows.first { $0.info.handle.id == id }?.isClosed == true },
            desktops: { self.rows },
            stepDesktop: { self.step($0) }, canStepDesktop: { self.hasDesktopShortcuts },
            movePointer: { self.log.append("pointer \(Int($0.x))"); self.pointer = $0 },
            sinceClick: { self.sinceClick },
            post: { self.posted.append($0) },
            flags: { self.lock.withLock { self._flagReads += 1 }; return self.flags }, isMouseDown: { self.isMouseDown }, pointer: { self.pointer },
            observe: { pid, _, handler in
                guard !self.silent.contains(pid) else { self.log.append("refused \(pid)"); return nil }
                self.lock.withLock { self._observers.append((pid, handler)) }
                return Observation { self.lock.withLock { self._observers.removeAll { $0.pid == pid } } }
            },
            capture: { targets, _, deliver in
                for target in targets { await deliver(target.id, FakeDesktop.picture(target.id)) }
            },
            workspace: workspace, ownPID: Self.ownPID,
            ownWindow: OwnWindow(
                info: { self.ownWindow.map { WindowInfo(handle: WindowHandle(pid: Self.ownPID, id: 900), title: "Settings", frame: $0) } },
                place: { frame, _ in
                    self.ownWindow = frame
                    return frame
                }
            )
        )
        // Never this Mac's own.
        system.otherAppsOption = { key, _ in self.otherOptions[key] }
        return system
    }

    @MainActor
    func hub() -> WindowHub {
        WindowHub(system: system(), shortcuts: ToolShortcutCenter(registrar: .init(
            register: { shortcut, number in
                guard !self.takenShortcuts.contains(shortcut) else { return nil }
                self.lock.withLock { self._registered[shortcut] = number }
                return OpaquePointer(bitPattern: Int(number))
            },
            unregister: { _ in }
        )))
    }

    /// Presses a feature's global shortcut.
    @MainActor
    func press(_ hub: WindowHub, _ name: String) {
        guard let shortcut = hub.shortcuts.shortcut(name), let number = lock.withLock({ _registered[shortcut] }) else {
            Issue.record("\(name) has no shortcut")
            return
        }
        hub.shortcuts.fire(number: number)
    }

    /// Sends an event through whichever running tap wants it. True when a
    /// feature kept it.
    @MainActor
    @discardableResult
    func send(_ type: CGEventType, at point: CGPoint = .zero, flags: CGEventFlags = [], key: CGKeyCode? = nil, isRepeat: Bool = false) -> Bool {
        let event: CGEvent
        if type == .keyDown || type == .keyUp || type == .flagsChanged {
            event = CGEvent(keyboardEventSource: nil, virtualKey: key ?? 0, keyDown: type != .keyUp)!
            event.type = type
            // The same on every keyboard layout.
            if let key, let text = [12: "q", 13: "w", 0: "a", 2: "d", 49: " "][Int(key)] {
                let units = Array(text.utf16)
                event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            }
            if isRepeat { event.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
        } else {
            event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)!
        }
        event.flags = flags
        for tap in taps where tap.isRunning && tap.events.contains(type) {
            if tap.handler(type, event) == nil { return true }
        }
        return false
    }

    @MainActor var runningTaps: [FakeTap] { taps.filter(\.isRunning) }

    /// A stand-in for a window's picture.
    static func picture(_ seed: CGWindowID, width: Int = 480, height: Int = 300) -> CGImage {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        let hue = CGFloat(seed % 7) / 7
        context.setFillColor(NSColor(hue: hue, saturation: 0.25, brightness: 0.95, alpha: 1).cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(NSColor(hue: hue, saturation: 0.35, brightness: 0.8, alpha: 1).cgColor)
        context.fill(CGRect(x: 0, y: height - 28, width: width, height: 28))
        context.setFillColor(NSColor(white: 0.35, alpha: 0.35).cgColor)
        for row in 0..<8 { context.fill(CGRect(x: 30, y: height - 70 - row * 26, width: 200 + (row * 53) % 190, height: 9)) }
        return context.makeImage()!
    }
}

@MainActor
final class FakeTap: WindowTap {
    let channel: WindowTapChannel
    let events: [CGEventType]
    let handler: ToolEventTap.Handler
    let onLost: @Sendable () -> Void
    let isAllowed: @Sendable () -> Bool
    nonisolated(unsafe) private(set) var isRunning = false
    /// False: macOS says it's on, and nothing arrives.
    nonisolated(unsafe) var hears = true
    nonisolated var isWorking: Bool { isRunning && hears }

    init(
        channel: WindowTapChannel, events: [CGEventType], handler: @escaping ToolEventTap.Handler,
        onLost: @escaping @Sendable () -> Void, isAllowed: @escaping @Sendable () -> Bool
    ) {
        self.isAllowed = isAllowed
        self.onLost = onLost
        self.channel = channel
        self.events = events
        self.handler = handler
    }

    nonisolated func start() -> Bool { isRunning = isAllowed(); return isRunning }
    nonisolated func stop() { isRunning = false }

    /// macOS turned it off for good.
    nonisolated func lose() {
        isRunning = false
        onLost()
    }
}

@MainActor
func makeContext(_ defaults: UserDefaults) -> ToolContext {
    ToolContext(
        store: ToolFeatureStore(defaults: defaults),
        permissions: PermissionCenter(probe: PermissionProbe(status: { _ in .allowed }, notifications: { .allowed }))
    )
}

/// A fake desktop and a scratch defaults domain, removed afterwards.
@MainActor
func withFakeDesktop(_ body: @MainActor (FakeDesktop, ToolContext) async throws -> Void) async rethrows {
    let name = "notchtune.tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: scratchSuite(name))!
    defer { defaults.removePersistentDomain(forName: scratchSuite(name)) }
    try await body(FakeDesktop(), makeContext(defaults))
}

/// Waits for work that finishes on another queue.
@MainActor
func eventually(_ what: Comment? = nil, _ condition: @MainActor () -> Bool) async {
    #expect(await becomesTrue(condition), what)
}
