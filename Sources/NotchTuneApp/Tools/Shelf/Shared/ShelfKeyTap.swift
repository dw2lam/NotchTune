import AppKit

/// What a key listener needs of `ToolEventTap`; tests put in one that never
/// touches the Mac's real keys.
protocol ShelfTap: AnyObject {
    func start() -> Bool
    func stop()
}

extension ToolEventTap: ShelfTap {}

/// Listens to keys once macOS allows it. Never asks: tries again, once each
/// time, when the permission changes or NotchTune comes forward.
@MainActor
final class ShelfKeyTap {
    typealias Factory = @MainActor (_ events: [CGEventType], _ handler: @escaping ToolEventTap.Handler) -> any ShelfTap

    static let system: Factory = { ToolEventTap(events: $0, handler: $1) }

    private let make: () -> any ShelfTap
    private var tap: (any ShelfTap)?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var isWanted = false

    init(_ factory: @escaping Factory, events: [CGEventType], handler: @escaping ToolEventTap.Handler) {
        make = { factory(events, handler) }
    }

    var isRunning: Bool { tap != nil }

    func start() {
        guard !isWanted else { return retry() }
        isWanted = true
        observe(.default, NSApplication.didBecomeActiveNotification)
        // Posted when the user allows or refuses an app this.
        observe(DistributedNotificationCenter.default(), .init("com.apple.accessibility.api"))
        retry()
    }

    func stop() {
        isWanted = false
        tap?.stop()
        tap = nil
        for (center, token) in observers { center.removeObserver(token) }
        observers = []
    }

    func retry() {
        guard isWanted, tap == nil else { return }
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
