import AppKit

/// What a key listener needs of `ToolEventTap`; tests put in one that never
/// touches the Mac's real keys.
protocol ShelfTap: AnyObject {
    func start() -> Bool
    func stop()
    var isRunning: Bool { get }
    var isWorking: Bool { get }
}

extension ToolEventTap: ShelfTap {}

/// Listens to keys once macOS allows it. Never asks: `AccessWatch` tries
/// again when that may have changed. Lets go of the keys while another user
/// has the screen.
@MainActor
final class ShelfKeyTap {
    typealias Factory = @MainActor (_ events: [CGEventType], _ handler: @escaping ToolEventTap.Handler) -> any ShelfTap

    static let system: Factory = { ToolEventTap(events: $0, handler: $1) }

    /// Who listens, to say when only a restart helps.
    struct Owner {
        var feature: ToolFeatureID
        var permissions: PermissionCenter
    }

    private let make: () -> any ShelfTap
    private var tap: (any ShelfTap)?
    private var observer: NSObjectProtocol?
    private let workspace: NotificationCenter
    private let owner: Owner?
    private let signals: AccessWatch.Signals
    private lazy var access = AccessWatch(
        signals,
        isAllowed: { [owner] in
            owner?.permissions.refreshControl()
            return owner?.permissions.status(.accessibility) == .allowed
        },
        attempt: { [weak self] in self?.revive() ?? true },
        onStuck: { [owner] isStuck in owner.map { $0.permissions.setStuck($0.feature, isStuck) } }
    )

    init(
        _ factory: @escaping Factory, events: [CGEventType], owner: Owner? = nil,
        workspace: NotificationCenter = NSWorkspace.shared.notificationCenter, signals: AccessWatch.Signals? = nil,
        handler: @escaping ToolEventTap.Handler
    ) {
        make = { factory(events, handler) }
        self.owner = owner
        self.workspace = workspace
        self.signals = signals ?? AccessWatch.Signals(workspace: workspace)
    }

    var isRunning: Bool { tap?.isRunning == true }

    func start() {
        if observer == nil {
            observer = workspace.addObserver(
                forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.letGo() } }
        }
        access.start()
    }

    func stop() {
        access.stop()
        letGo()
        observer.map(workspace.removeObserver)
        observer = nil
    }

    func retry() { access.look() }

    private func letGo() {
        tap?.stop()
        tap = nil
    }

    private func revive() -> Bool {
        let wasSilent = isRunning && tap?.isWorking == false
        guard wasSilent || !isRunning else { return true }
        // One that macOS turned off for good is there, but doesn't run.
        letGo()
        let tap = make()
        if tap.start() { self.tap = tap }
        return isRunning && !wasSilent
    }
}
