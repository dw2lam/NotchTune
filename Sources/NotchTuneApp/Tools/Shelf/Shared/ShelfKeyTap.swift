import AppKit

/// What a key listener needs of `ToolEventTap`; tests put in one that never
/// touches the Mac's real keys.
protocol ShelfTap: AnyObject {
    func start() -> Bool
    func stop()
    var isRunning: Bool { get }
}

extension ToolEventTap: ShelfTap {}

/// Listens to keys once macOS allows it. Never asks: tries again, once each
/// time, when the permission changes or NotchTune comes forward. Lets go of
/// the keys while another user has the screen.
@MainActor
final class ShelfKeyTap {
    typealias Factory = @MainActor (_ events: [CGEventType], _ handler: @escaping ToolEventTap.Handler) -> any ShelfTap

    static let system: Factory = { ToolEventTap(events: $0, handler: $1) }

    private let make: () -> any ShelfTap
    private var tap: (any ShelfTap)?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private let workspace: NotificationCenter
    private var isWanted = false

    init(
        _ factory: @escaping Factory, events: [CGEventType], workspace: NotificationCenter = NSWorkspace.shared.notificationCenter,
        handler: @escaping ToolEventTap.Handler
    ) {
        make = { factory(events, handler) }
        self.workspace = workspace
    }

    var isRunning: Bool { tap?.isRunning == true }

    func start() {
        guard !isWanted else { return retry() }
        isWanted = true
        observe(.default, NSApplication.didBecomeActiveNotification)
        // Posted when the user allows or refuses an app this.
        observe(DistributedNotificationCenter.default(), .init("com.apple.accessibility.api"))
        observe(workspace, NSWorkspace.sessionDidBecomeActiveNotification)
        observers.append((workspace, workspace.addObserver(
            forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.letGo() } }))
        retry()
    }

    func stop() {
        isWanted = false
        letGo()
        for (center, token) in observers { center.removeObserver(token) }
        observers = []
    }

    private func letGo() {
        tap?.stop()
        tap = nil
    }

    func retry() {
        // One that macOS turned off for good is there, but doesn't run.
        guard isWanted, !isRunning else { return }
        letGo()
        let tap = make()
        if tap.start() { self.tap = tap }
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name) {
        observers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                // The new answer takes a moment to reach this process.
                try? await Task.sleep(for: .milliseconds(400))
                self?.retry()
            }
        }))
    }
}
