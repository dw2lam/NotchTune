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

    /// Kept inside another app for its own use. Apps that merely come in one,
    /// as Simulator does in Xcode, are in other folders of it.
    var isHelper: Bool {
        ["Helpers", "Frameworks", "MacOS", "Library", "Resources", "XPCServices", "PlugIns"].contains {
            bundlePath?.contains(".app/Contents/\($0)/") == true
        }
    }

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
    /// May NotchTune control other apps? The last known answer; asked again
    /// while it isn't a plain yes, or when `recheck` is true. Never prompts.
    /// Even a yes can leave out single apps, whose calls then just fail.
    var accessStatus: @MainActor (_ recheck: Bool) -> PermissionStatus
    var canCapture: @Sendable () -> Bool
    var makeTap: @MainActor (
        WindowTapChannel, [CGEventType], _ onLost: @escaping @Sendable () -> Void, @escaping ToolEventTap.Handler
    ) -> any WindowTap
    /// Front to back.
    var windows: @Sendable (_ onScreenOnly: Bool) -> [ServerWindow]
    var frame: @Sendable (CGWindowID) -> CGRect?
    var screens: @MainActor () -> [WindowScreen]
    var apps: @MainActor () -> [RunningApp]
    var app: @Sendable (pid_t) -> RunningApp?
    var frontApp: @MainActor () -> RunningApp?
    var activate: @MainActor (pid_t) -> Void
    /// Asks a running app for a window, as clicking it in the Dock does.
    var reopen: @MainActor (pid_t) -> Void
    var hide: @MainActor (pid_t) -> Void
    var unhide: @MainActor (pid_t) -> Void
    /// Asks an app to quit the ordinary way, so it can offer to save.
    var quit: @MainActor (pid_t) -> Bool
    /// The window a click at this point would reach.
    var windowUnder: @MainActor (CGPoint) -> CGWindowID?
    var bringForward: @Sendable (CGWindowID, pid_t) -> Bool
    var focusOnly: @Sendable (_ window: CGWindowID, _ pid: pid_t, _ previous: CGWindowID?) -> Bool
    var spaces: @Sendable (CGWindowID) -> [UInt64]?
    /// Stage Manager is on: windows put aside aren't shown, but are open.
    var parksWindows: @Sendable () -> Bool = { false }
    /// Closed, though its app holds on to it.
    var isClosed: @Sendable (CGWindowID) -> Bool
    var desktops: @Sendable () -> [DesktopRow]?
    /// Goes one desktop over on the pointer's display, with macOS's own
    /// shortcut for it. False when that's off.
    var stepDesktop: @Sendable (_ toTheRight: Bool) -> Bool
    var canStepDesktop: @Sendable () -> Bool
    var movePointer: @Sendable (CGPoint) -> Void
    var sinceClick: @Sendable () -> TimeInterval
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
    var ownWindow = OwnWindow()
    /// Another app's saved option, to copy its setup. Only ever read.
    var otherAppsOption: @MainActor (_ key: String, _ bundleID: String) -> Any? = {
        CFPreferencesCopyAppValue($0 as CFString, $1 as CFString)
    }

    /// A feature that's allowed but can't start until NotchTune restarts.
    var onStuck: @MainActor (ToolFeatureID, Bool) -> Void = { _, _ in }
    /// Nil listens to `workspace` and macOS.
    var accessSignals: AccessWatch.Signals?

    /// The desktop showing on each display.
    var visibleSpaces: Set<UInt64>? { desktops().map { Set($0.map(\.current)) } }

    static func serverWindows(_ option: CGWindowListOption) -> [ServerWindow] {
        let list = CGWindowListCopyWindowInfo([option, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        return (list ?? []).compactMap(ServerWindow.init)
    }

    /// Turned off altogether, rather than for some apps.
    @MainActor
    func isAccessOff() -> Bool {
        let status = accessStatus(false)
        return status == .denied || status == .notAsked
    }

    @MainActor
    static func live(_ permissions: PermissionCenter) -> WindowSystem { WindowSystem(
        access: LiveWindowAccess(),
        dock: LiveDockAccess(),
        accessStatus: { recheck in
            if recheck || permissions.status(.accessibility) != .allowed { permissions.refresh() }
            return permissions.status(.accessibility)
        },
        canCapture: { CGPreflightScreenCaptureAccess() },
        makeTap: { channel, events, onLost, handler in
            ToolEventTap(
                events: events, options: channel == .moves ? .listenOnly : .defaultTap, onLost: onLost, handler: handler
            )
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
        reopen: { pid in
            guard let app = NSRunningApplication(processIdentifier: pid)?.bundleURL else { return }
            let how = NSWorkspace.OpenConfiguration()
            how.activates = false
            how.addsToRecentItems = false
            how.promptsUserIfNeeded = false
            NSWorkspace.shared.openApplication(at: app, configuration: how)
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
        parksWindows: {
            CFPreferencesCopyAppValue("GloballyEnabled" as CFString, "com.apple.WindowManager" as CFString) as? Bool ?? false
        },
        isClosed: { WindowPrivate.isClosed($0) },
        desktops: { WindowPrivate.desktops() },
        stepDesktop: { toTheRight in
            guard let shortcut = WindowPrivate.desktopShortcut(toTheRight: toTheRight) else { return false }
            for isDown in [true, false] {
                let event = CGEvent(keyboardEventSource: nil, virtualKey: shortcut.key, keyDown: isDown)
                // macOS answers only to exactly the shortcut's own modifiers.
                event?.flags = shortcut.flags
                event?.setIntegerValueField(.eventSourceUserData, value: ToolEventTap.ownEventMark)
                event?.post(tap: .cghidEventTap)
            }
            return true
        },
        canStepDesktop: {
            WindowPrivate.desktopShortcut(toTheRight: true) != nil && WindowPrivate.desktopShortcut(toTheRight: false) != nil
        },
        movePointer: { CGWarpMouseCursorPosition($0) },
        sinceClick: {
            [CGEventType.leftMouseDown, .rightMouseDown].map {
                CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0)
            }.min() ?? .infinity
        },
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
        ownPID: getpid(),
        ownWindow: .live,
        onStuck: { permissions.setStuck($0, $1) }
    ) }
}

/// NotchTune's own Settings window. Placed directly: an app needs no
/// permission for its own windows.
struct OwnWindow: Sendable {
    /// Nil when none is open here.
    var info: @MainActor () -> WindowInfo? = { nil }
    /// Returns the frame it ended up with.
    var place: @MainActor (CGRect, WindowAnchor) -> CGRect? = { _, _ in nil }

    static let live = OwnWindow(
        info: { current.map(info) },
        place: { frame, anchor in current.map { place($0, frame, anchor) } }
    )

    @MainActor
    private static var current: NSWindow? {
        ([NSApp.keyWindow, NSApp.mainWindow].compactMap { $0 } + NSApp.windows).first {
            NotchTuneAppDelegate.keepsDockIcon($0) && $0.styleMask.contains(.resizable) && $0.isOnActiveSpace
        }
    }

    @MainActor
    private static var top: CGFloat { NSScreen.screens.first?.frame.maxY ?? 0 }

    @MainActor
    static func info(_ window: NSWindow) -> WindowInfo {
        WindowInfo(
            handle: WindowHandle(pid: getpid(), id: CGWindowID(max(window.windowNumber, 0))), title: window.title,
            frame: window.frame.flipped(top: top), isMinimized: window.isMiniaturized,
            isFullscreen: window.styleMask.contains(.fullScreen)
        )
    }

    @MainActor
    static func place(_ window: NSWindow, _ frame: CGRect, _ anchor: WindowAnchor) -> CGRect {
        // Setting a frame skips the limits a drag of the edge keeps to.
        let smallest = window.frameRect(forContentRect: CGRect(origin: .zero, size: window.contentMinSize)).size
        let largest = window.frameRect(forContentRect: CGRect(origin: .zero, size: window.contentMaxSize)).size
        let size = CGSize(
            width: max(min(frame.width, largest.width), smallest.width),
            height: max(min(frame.height, largest.height), smallest.height)
        )
        window.setFrame(anchor.frame(for: size, in: frame).integral.flipped(top: top), display: true)
        return window.frame.flipped(top: top)
    }
}

extension Notification.Name {
    /// macOS says this to every process when an app's permission to control
    /// others changes.
    static let accessPermissionChanged = Notification.Name("com.apple.accessibility.api")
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
    var isWorking: Bool { get }
}

extension ToolEventTap: WindowTap {}

/// Hands each event to the features that asked for it, in order; the first
/// that swallows it wins. A tap that isn't allowed, or that macOS took away,
/// waits quietly until `AccessWatch` tries it again. While another user has
/// the screen there are none.
@MainActor
final class WindowTapHub {
    /// Who sees an event first.
    enum Order: Int, Sendable {
        case switcher, quitProtection, dockPreview, dockClicks, maximize, gesture, edgeSnap, focus

        var feature: ToolFeatureID {
            switch self {
            case .switcher: .appSwitcher
            case .quitProtection: .quitProtection
            case .dockPreview: .dockPreview
            case .dockClicks: .dockClicks
            case .maximize: .maximizeWindows
            case .gesture, .edgeSnap: .windowLayout
            case .focus: .focusFollowsMouse
            }
        }
    }

    private struct Client: Sendable {
        let order: Order
        let events: Set<UInt32>
        let handler: ToolEventTap.Handler
        let onLost: @MainActor @Sendable () -> Void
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
    private var sessionObserver: NSObjectProtocol?
    private var stuck: Set<ToolFeatureID> = []
    private lazy var access = AccessWatch(
        system.accessSignals ?? AccessWatch.Signals(workspace: system.workspace),
        isAllowed: { [system] in system.accessStatus(true) == .allowed },
        attempt: { [weak self] in self?.revive() ?? true },
        onStuck: { [weak self] _ in self?.reportStuck() }
    )

    init(system: WindowSystem) {
        self.system = system
    }

    /// `onLost`: from here on events go past unseen, whatever was half done.
    func add(
        _ order: Order, to channel: WindowTapChannel, events: [CGEventType],
        onLost: @escaping @MainActor @Sendable () -> Void = {}, handler: @escaping ToolEventTap.Handler
    ) {
        channels[channel, default: Channel()].clients[order] = Client(
            order: order, events: Set(events.map(\.rawValue)), handler: handler, onLost: onLost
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
        make(name)
        guard !channels.isEmpty else {
            access.stop()
            return watchSession()
        }
        watchSession()
        // A tap that's made at once is looked at again too: allowed long
        // ago, it can still hear nothing.
        access.start()
        reportStuck()
    }

    private func make(_ name: WindowTapChannel) {
        guard var channel = channels[name] else { return }
        let events = channel.clients.values.reduce(into: Set<UInt32>()) { $0.formUnion($1.events) }
        channel.router.set(Array(channel.clients.values))
        if events != channel.events || channel.tap?.isRunning != true {
            channel.tap?.stop()
            channel.tap = nil
            channel.events = events
            if !events.isEmpty {
                let router = channel.router
                let tap = system.makeTap(
                    name, events.sorted().compactMap(CGEventType.init(rawValue:)),
                    { [weak self] in DispatchQueue.main.async { MainActor.assumeIsolated { self?.lost(name) } } },
                    { router.route($0, $1) }
                )
                if tap.start() { channel.tap = tap }
            }
        }
        channels[name] = events.isEmpty ? nil : channel
    }

    /// Starts whatever isn't running, and again what hears nothing.
    private func revive() -> Bool {
        var works = true
        for (name, channel) in channels {
            // One that just died, too: whoever was in the middle of a drag
            // has to hear of it before there's a new one.
            if let tap = channel.tap, !tap.isWorking {
                works = false
                letGo([name])
            }
            make(name)
            if channels[name]?.tap?.isRunning != true { works = false }
        }
        return works
    }

    private func reportStuck() {
        let now = access.isStuck
            ? Set(channels.values.filter { $0.tap?.isWorking != true }.flatMap { $0.clients.keys.map(\.feature) }) : []
        for feature in stuck.symmetricDifference(now) { system.onStuck(feature, now.contains(feature)) }
        stuck = now
    }

    /// Permission was withdrawn, or macOS kept turning the tap off.
    private func lost(_ name: WindowTapChannel) {
        // Another may have taken its place by now.
        guard let channel = channels[name], channel.tap?.isRunning == false else { return }
        letGo([name])
        access.stopped()
    }

    private func letGo(_ names: [WindowTapChannel]) {
        let clients = names.flatMap { channels[$0].map { Array($0.clients.values) } ?? [] }
        for name in names {
            channels[name]?.tap?.stop()
            channels[name]?.tap = nil
        }
        for client in clients { client.onLost() }
    }

    /// Tries again whatever isn't running.
    func retry() { access.look() }

    /// A tap left behind when another user takes the screen stalls their
    /// keys and clicks: nobody here answers for it.
    private func watchSession() {
        guard channels.isEmpty != (sessionObserver == nil) else { return }
        guard !channels.isEmpty else {
            sessionObserver.map(system.workspace.removeObserver)
            sessionObserver = nil
            return
        }
        sessionObserver = system.workspace.addObserver(
            forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { if let self { self.letGo(Array(self.channels.keys)) } } }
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

    init(system: WindowSystem, shortcuts: ToolShortcutCenter = .shared) {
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
