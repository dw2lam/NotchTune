import AppKit
import Carbon.HIToolbox

/// Keeps something that needs control of other apps running: starts it when
/// macOS allows that, and starts it again when it has gone silent, so nobody
/// has to restart NotchTune or switch the permission off and on.
///
/// macOS says when the permission changes, but the answer can take from
/// moments to many seconds to reach a process, and what is started too early
/// may never hear a thing. So after a change, and when it's turned on, it's
/// looked at a few times more, further and further apart. Then nothing runs
/// until the next change.
@MainActor
final class AccessWatch {
    /// Each counted from the one before: about half a minute in all.
    nonisolated static let delays: [TimeInterval] = [0.3, 0.7, 1, 2, 4, 8, 15]

    /// What makes it worth a look. Closures, so tests can say so themselves.
    struct Signals {
        /// An app's permission to control others changed.
        var changed: SystemSignal
        /// NotchTune came forward, or this user has the screen again.
        var returned: SystemSignal
        /// Another app came forward, perhaps after System Settings.
        var switched: SystemSignal
        /// False while another user has the screen: nothing starts then,
        /// whatever is allowed.
        var isHere: @MainActor () -> Bool = { true }
        var delays = AccessWatch.delays

        @MainActor static let live = Signals(workspace: NSWorkspace.shared.notificationCenter)

        @MainActor init(workspace: NotificationCenter) {
            changed = SystemSignals.notification(.accessPermissionChanged) { DistributedNotificationCenter.default() }
            returned = SystemSignals.any([
                SystemSignals.notification(NSApplication.didBecomeActiveNotification) { .default },
                SystemSignals.notification(NSWorkspace.sessionDidBecomeActiveNotification) { workspace },
            ])
            switched = SystemSignals.notification(NSWorkspace.didActivateApplicationNotification) { workspace }
            isHere = ToolEventTap.System.isSessionOnScreen
        }

        init(changed: @escaping SystemSignal, returned: @escaping SystemSignal, switched: @escaping SystemSignal, delays: [TimeInterval]) {
            self.changed = changed
            self.returned = returned
            self.switched = switched
            self.delays = delays
        }
    }

    private let signals: Signals
    private let isAllowed: @MainActor () -> Bool
    private let attempt: @MainActor () -> Bool
    private let onStuck: @MainActor (Bool) -> Void
    private var tokens: [SystemSignalToken] = []
    private var switches: SystemSignalToken?
    private var looks: Task<Void, Never>?
    private var isResting = false
    /// It went on working for a while, with the permission as it is now: no
    /// need to look so often when it's started once more.
    private var isProven = false
    private var lastLook = ContinuousClock.now
    /// Allowed, tried for a while, and still not running: the user has to
    /// help, see `PermissionCenter.Remedy`.
    private(set) var isStuck = false {
        didSet { if isStuck != oldValue { onStuck(isStuck) } }
    }

    /// `attempt` starts what isn't running, and again what hears nothing. True
    /// when all of it works; something silent has to prove itself first.
    /// `isAllowed` is whether macOS says it should work.
    init(
        _ signals: Signals, isAllowed: @escaping @MainActor () -> Bool, attempt: @escaping @MainActor () -> Bool,
        onStuck: @escaping @MainActor (Bool) -> Void = { _ in }
    ) {
        self.signals = signals
        self.isAllowed = isAllowed
        self.attempt = attempt
        self.onStuck = onStuck
    }

    func start() {
        guard tokens.isEmpty else { return look() }
        tokens = [
            signals.changed { [weak self] in
                // Perhaps the very thing it asked for: a new start.
                self?.isStuck = false
                self?.lookForAWhile()
            },
            signals.returned { [weak self] in self?.look() },
        ]
        if isProven { look() } else { lookForAWhile() }
    }

    func stop() {
        tokens.forEach { $0.cancel() }
        tokens = []
        switches?.cancel()
        switches = nil
        looks?.cancel()
        looks = nil
        isResting = false
        isStuck = false
    }

    /// Once, and for a while if it should work but doesn't.
    func look() {
        guard !tokens.isEmpty else { return }
        isResting = false
        if !check(), looks == nil, shouldWork { lookForAWhile() }
    }

    private var shouldWork: Bool { signals.isHere() && isAllowed() }

    func lookForAWhile() {
        guard !tokens.isEmpty else { return }
        isResting = false
        isProven = false
        looks?.cancel()
        check()
        let delays = signals.delays
        looks = Task { [weak self] in
            var failures = 0
            for delay in delays {
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled, let self else { return }
                failures = self.check() ? 0 : failures + 1
            }
            guard let self else { return }
            self.looks = nil
            self.isProven = failures == 0
            // Twice in a row: one time could be a password being typed.
            if failures > 1 { self.isStuck = self.shouldWork }
        }
    }

    /// It stopped by itself. When macOS still allows it, it was in the way of
    /// the user's input: that isn't tried again on every app switch.
    func stopped() {
        guard !tokens.isEmpty else { return }
        isResting = isAllowed()
        watchSwitches(!isResting)
    }

    @discardableResult
    private func check() -> Bool {
        lastLook = .now
        let works = attempt()
        if works { isStuck = false }
        watchSwitches(!works && !isResting)
        return works
    }

    /// Only while it waits: app switches are frequent and rarely the answer.
    private func watchSwitches(_ isNeeded: Bool) {
        guard isNeeded != (switches != nil) else { return }
        switches?.cancel()
        switches = isNeeded ? signals.switched { [weak self] in
            guard let self, self.lastLook.duration(to: .now) > .seconds(5) else { return }
            self.look()
        } : nil
    }
}

/// Something that listens to the user's input, once started.
@MainActor
struct InputWatch {
    var stop: @MainActor () -> Void
    /// Whether events still reach it.
    var isWorking: @MainActor () -> Bool = { true }
}

extension ToolEventTap {
    /// Started, or nil when macOS won't have it.
    @MainActor
    func started() -> InputWatch? { start() ? InputWatch(stop: stop, isWorking: { self.isWorking }) : nil }
}

/// Tells a tap that hears nothing from a Mac where nothing happens: macOS
/// counts the clicks and keys for everyone to read.
struct TapPulse: Sendable {
    /// Nil when it can't be told.
    typealias Count = @Sendable (CGEventType) -> UInt32?

    /// Enough of them that none could have been missed by chance.
    static let limit = 5

    private let before: [CGEventType: UInt32]
    /// An event has reached the tap.
    var hasHeard = false

    init(_ mask: CGEventMask, _ count: Count) {
        // The ones that reach every tap: not media keys, which macOS counts
        // together with others.
        let types: [CGEventType] = [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown, .mouseMoved, .scrollWheel]
        before = types.filter { mask & (1 << CGEventMask($0.rawValue)) != 0 }.reduce(into: [:]) { $0[$1] = count($1) }
    }

    func isSilent(_ count: Count) -> Bool {
        guard !hasHeard else { return false }
        return before.contains { type, before in
            guard let now = count(type) else { return false }
            // It starts over when the window server does.
            return now >= before && now - before >= Self.limit
        }
    }

    /// As macOS counts them. Keys typed into a password field are counted,
    /// but no tap gets them.
    static let live: Count = { type in
        if type == .keyDown, IsSecureEventInputEnabled() { return nil }
        return CGEventSource.counterForEventType(.combinedSessionState, eventType: type)
    }
}

/// Closes NotchTune and opens it again.
enum AppRestart {
    /// Waits for this process to end, half a minute at most.
    static let script = """
    n=0
    while kill -0 "$1" 2>/dev/null; do
      n=$((n + 1)); [ "$n" -gt 300 ] && exit 0
      sleep 0.1
    done
    exec /usr/bin/open "$2"
    """

    /// Installs an update that's ready, which opens NotchTune again by
    /// itself; false when there is none. Quitting would install it too, and
    /// close the copy this opens.
    @MainActor static var installsUpdate: () -> Bool = { false }

    @MainActor
    static func run() {
        if installsUpdate() { return }
        let app = Bundle.main.bundleURL
        if app.pathExtension == "app" {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", script, "notchtune-restart", String(getpid()), app.path]
            guard (try? process.run()) != nil else { return }
        }
        NSApp.terminate(nil)
    }
}
