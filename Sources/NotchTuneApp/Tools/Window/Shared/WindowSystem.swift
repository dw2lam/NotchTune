import AppKit
import ApplicationServices

/// An app, as the window features see it.
struct RunningApp: Equatable, Sendable, Identifiable {
    let pid: pid_t
    var bundleID: String?
    var name: String
    var isRegular = true
    var isHidden = false
    var bundlePath: String?

    var id: pid_t { pid }

    init(
        pid: pid_t, bundleID: String?, name: String, isRegular: Bool = true, isHidden: Bool = false,
        bundlePath: String? = nil
    ) {
        self.pid = pid
        self.bundleID = bundleID
        self.name = name
        self.isRegular = isRegular
        self.isHidden = isHidden
        self.bundlePath = bundlePath
    }

    init(_ app: NSRunningApplication) {
        self.init(
            pid: app.processIdentifier, bundleID: app.bundleIdentifier, name: app.localizedName ?? "App",
            isRegular: app.activationPolicy == .regular, isHidden: app.isHidden, bundlePath: app.bundleURL?.path
        )
    }
}

/// Every system call the window features make, replaceable in tests so no
/// real window, app, Dock or event is ever touched there.
struct WindowSystem: Sendable {
    var access: any WindowAccess
    var dock: any DockAccess
    var isTrusted: @Sendable () -> Bool
    var canCapture: @Sendable () -> Bool
    var makeTap: @MainActor (WindowTapChannel, [CGEventType], @escaping ToolEventTap.Handler) -> any WindowTap
    /// Front to back.
    var windows: @Sendable (_ onScreenOnly: Bool) -> [ServerWindow]
    var frame: @Sendable (CGWindowID) -> CGRect?
    var screens: @MainActor () -> [WindowScreen]
    var apps: @MainActor () -> [RunningApp]
    var app: @Sendable (pid_t) -> RunningApp?
    var frontApp: @MainActor () -> RunningApp?
    var activate: @MainActor (pid_t) -> Void
    var hide: @MainActor (pid_t) -> Void
    var unhide: @MainActor (pid_t) -> Void
    /// Asks an app to quit the ordinary way, so it can offer to save.
    var quit: @MainActor (pid_t) -> Bool
    /// The window a click at this point would reach.
    var windowUnder: @MainActor (CGPoint) -> CGWindowID?
    var bringForward: @Sendable (CGWindowID, pid_t) -> Bool
    var focusOnly: @Sendable (_ window: CGWindowID, _ pid: pid_t, _ previous: CGWindowID?) -> Bool
    var spaces: @Sendable (CGWindowID) -> [UInt64]?
    var visibleSpaces: @Sendable () -> Set<UInt64>?
    /// Sends an event on, marked as NotchTune's own so no tap takes it again.
    var post: @Sendable (CGEvent) -> Void
    var flags: @Sendable () -> CGEventFlags
    var isMouseDown: @Sendable () -> Bool
    var pointer: @Sendable () -> CGPoint
    var observe: @MainActor (pid_t, [String], @escaping LiveWindowObservation.Handler) async -> (any WindowObservation)?
    var capture: @Sendable (
        [WindowCaptureTarget], _ maxPixels: CGFloat, _ deliver: @escaping @MainActor (CGWindowID, CGImage) -> Void
    ) async -> Void
    var workspace: NotificationCenter
    var ownPID: pid_t

    static func serverWindows(_ option: CGWindowListOption) -> [ServerWindow] {
        let list = CGWindowListCopyWindowInfo([option, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        return (list ?? []).compactMap(ServerWindow.init)
    }

    static let live = WindowSystem(
        access: LiveWindowAccess(),
        dock: LiveDockAccess(),
        isTrusted: { AXIsProcessTrusted() },
        canCapture: { CGPreflightScreenCaptureAccess() },
        makeTap: { channel, events, handler in
            ToolEventTap(events: events, options: channel == .moves ? .listenOnly : .defaultTap, handler: handler)
        },
        windows: { serverWindows($0 ? .optionOnScreenOnly : .optionAll) },
        frame: { id in
            // The one-window list is far cheaper than the whole list, and a
            // drag asks many times a second.
            let list = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]]
            return list?.compactMap(ServerWindow.init).first { $0.id == id }?.frame
        },
        screens: { WindowScreen.current() },
        apps: { NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }.map(RunningApp.init) },
        app: { NSRunningApplication(processIdentifier: $0).map(RunningApp.init) },
        frontApp: { NSWorkspace.shared.frontmostApplication.map(RunningApp.init) },
        activate: { pid in
            guard let app = NSRunningApplication(processIdentifier: pid) else { return }
            // macOS lets an app hand over only the activation it holds.
            NSApp.yieldActivation(to: app)
            if !app.activate(from: .current, options: []) { app.activate() }
        },
        hide: { NSRunningApplication(processIdentifier: $0)?.hide() },
        unhide: { NSRunningApplication(processIdentifier: $0)?.unhide() },
        quit: { NSRunningApplication(processIdentifier: $0)?.terminate() ?? false },
        windowUnder: { point in
            guard let top = NSScreen.screens.first?.frame.maxY else { return nil }
            let number = NSWindow.windowNumber(at: point.flipped(top: top), belowWindowWithWindowNumber: 0)
            return number > 0 ? CGWindowID(number) : nil
        },
        bringForward: { window, pid in
            let app = NSRunningApplication(processIdentifier: pid)
            // A game under Wine that captures the pointer would take the
            // press that makes a window key for a button held down.
            let path = (app?.executableURL?.path ?? "").lowercased()
            let isWine = path.contains("wine") || path.hasSuffix(".exe")
                || app?.localizedName?.lowercased().hasPrefix("wine") == true
            return WindowPrivate.bringForward(window, pid: pid, press: !isWine)
        },
        focusOnly: { window, pid, previous in
            if let previous, previous != window {
                WindowPrivate.unfocus(previous, pid: pid)
                // Some apps miss the pair when it arrives at once.
                usleep(40_000)
            }
            return WindowPrivate.focus(window, pid: pid)
        },
        spaces: { WindowPrivate.spaces(of: $0) },
        visibleSpaces: { WindowPrivate.visibleSpaces() },
        post: { event in
            event.setIntegerValueField(.eventSourceUserData, value: ToolEventTap.ownEventMark)
            event.post(tap: .cgSessionEventTap)
        },
        flags: { CGEventSource.flagsState(.combinedSessionState) },
        isMouseDown: {
            [CGMouseButton.left, .right, .center].contains {
                CGEventSource.buttonState(.combinedSessionState, button: $0)
            }
        },
        pointer: { CGEvent(source: nil)?.location ?? .zero },
        observe: { await LiveWindowObservation.start($0, $1, $2) },
        capture: WindowCapture.live,
        workspace: NSWorkspace.shared.notificationCenter,
        ownPID: getpid()
    )
}

// MARK: - Event taps

/// The window features share three taps at most, each running only while a
/// feature needs its events.
enum WindowTapChannel: CaseIterable, Sendable {
    /// Pointer moves. Listen-only, so it can never slow the pointer.
    case moves
    /// Mouse buttons and drags.
    case clicks
    case keys
}

protocol WindowTap: AnyObject {
    @discardableResult func start() -> Bool
    func stop()
    var isRunning: Bool { get }
}

extension ToolEventTap: WindowTap {}

/// Hands each event to the features that asked for it, in order; the first
/// that swallows it wins. Waits quietly for Accessibility and starts when
/// it's granted.
@MainActor
final class WindowTapHub {
    /// Who sees an event first.
    enum Order: Int, Sendable {
        case switcher, quitProtection, dockPreview, dockClicks, maximize, gesture, edgeSnap, focus
    }

    private struct Client: Sendable {
        let order: Order
        let events: Set<UInt32>
        let handler: ToolEventTap.Handler
    }

    private final class Router: @unchecked Sendable {
        private let lock = NSLock()
        private var clients: [Client] = []

        func set(_ clients: [Client]) {
            lock.withLock { self.clients = clients.sorted { $0.order.rawValue < $1.order.rawValue } }
        }

        func route(_ type: CGEventType, _ event: CGEvent) -> CGEvent? {
            var event = event
            for client in lock.withLock({ clients }) where client.events.contains(type.rawValue) {
                guard let next = client.handler(type, event) else { return nil }
                event = next
            }
            return event
        }
    }

    private struct Channel {
        var clients: [Order: Client] = [:]
        var events: Set<UInt32> = []
        var tap: (any WindowTap)?
        let router = Router()
    }

    private let system: WindowSystem
    private var channels: [WindowTapChannel: Channel] = [:]
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    init(system: WindowSystem) {
        self.system = system
    }

    func add(
        _ order: Order, to channel: WindowTapChannel, events: [CGEventType], handler: @escaping ToolEventTap.Handler
    ) {
        channels[channel, default: Channel()].clients[order] = Client(
            order: order, events: Set(events.map(\.rawValue)), handler: handler
        )
        update(channel)
    }

    func remove(_ order: Order) {
        for channel in WindowTapChannel.allCases where channels[channel]?.clients[order] != nil {
            remove(order, from: channel)
        }
    }

    func remove(_ order: Order, from channel: WindowTapChannel) {
        guard channels[channel]?.clients.removeValue(forKey: order) != nil else { return }
        update(channel)
    }

    func isRunning(_ channel: WindowTapChannel) -> Bool { channels[channel]?.tap?.isRunning == true }

    private func update(_ name: WindowTapChannel) {
        guard var channel = channels[name] else { return }
        let events = channel.clients.values.reduce(into: Set<UInt32>()) { $0.formUnion($1.events) }
        channel.router.set(Array(channel.clients.values))
        if events != channel.events || channel.tap?.isRunning != true {
            channel.tap?.stop()
            channel.tap = nil
            channel.events = events
            if !events.isEmpty, system.isTrusted() {
                let router = channel.router
                let tap = system.makeTap(name, events.sorted().compactMap(CGEventType.init(rawValue:))) {
                    router.route($0, $1)
                }
                if tap.start() { channel.tap = tap }
            }
        }
        channels[name] = events.isEmpty ? nil : channel
        watchForPermission()
    }

    /// Tries again whatever is still waiting for Accessibility.
    func retry() {
        for (name, channel) in channels where channel.tap?.isRunning != true { update(name) }
    }

    /// Accessibility can be granted at any time in System Settings. macOS
    /// says so with a distributed notification; NotchTune or any other app
    /// coming forward is a second chance.
    private func watchForPermission() {
        let isWaiting = channels.values.contains { $0.tap?.isRunning != true }
        guard isWaiting != !observers.isEmpty else { return }
        for (center, observer) in observers { center.removeObserver(observer) }
        observers = []
        guard isWaiting else { return }
        let centers: [(NotificationCenter, Notification.Name)] = [
            (.default, NSApplication.didBecomeActiveNotification),
            (system.workspace, NSWorkspace.didActivateApplicationNotification),
            (DistributedNotificationCenter.default(), Notification.Name("com.apple.accessibility.api")),
        ]
        observers = centers.map { center, name in
            (center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                // The answer changes a moment after the notification.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { MainActor.assumeIsolated { self?.retry() } }
            })
        }
    }
}

/// What the nine window features share. Making one does nothing.
@MainActor
final class WindowHub {
    let system: WindowSystem
    let taps: WindowTapHub
    let shortcuts: ToolShortcutCenter
    let activator: WindowActivator
    let thumbnails: WindowThumbnails

    init(system: WindowSystem = .live, shortcuts: ToolShortcutCenter = .shared) {
        self.system = system
        self.shortcuts = shortcuts
        taps = WindowTapHub(system: system)
        activator = WindowActivator(system: system)
        thumbnails = WindowThumbnails(system: system)
    }
}

/// Holds a value the tap threads read and the main thread writes.
final class Locked<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) { stored = value }

    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }

    func withLock<T>(_ body: (inout Value) -> T) -> T { lock.withLock { body(&stored) } }
}
