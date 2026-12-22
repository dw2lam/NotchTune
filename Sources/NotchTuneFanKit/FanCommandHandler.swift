import Foundation

/// The helper's logic, apart from XPC so it can be tested on its own.
///
/// Safety rules it enforces:
/// - The client that last took manual control owns it. When that client's
///   connection goes away (the app quit or crashed), every fan goes back to
///   automatic.
/// - If the owner goes quiet for `watchdogInterval` while a fan is manual,
///   every fan goes back to automatic.
/// - A fan the SMC wouldn't take back is tried again until it does.
/// - `startUp()` and `shutDown()` put every fan back too.
///
/// Calls arrive on XPC's queues; one lock serialises them (a mode switch
/// may wait up to 10 s for an unlock, and everything else waits with it).
public final class FanCommandHandler: @unchecked Sendable {
    public typealias ClientID = UUID

    private let engine: FanControlEngine
    private let lock = NSLock()
    private let now: () -> Date
    public let watchdogInterval: TimeInterval

    private var owner: ClientID?
    private var lastContact: Date
    /// Called when fans go manual or all return, so the helper arms its
    /// watchdog timer only while it's needed. Called under the lock, or two
    /// changes at once could arrive in the wrong order and leave the watchdog
    /// off over a held fan: it mustn't call back into this handler.
    public var onManualChange: (@Sendable (Bool) -> Void)?
    /// Diagnostics (the helper prints them to its log).
    public var log: (@Sendable (String) -> Void)?

    public init(
        engine: FanControlEngine,
        watchdogInterval: TimeInterval = FanHelperConstants.watchdogInterval,
        now: @escaping () -> Date = FanHelperConstants.steadyNow
    ) {
        self.engine = engine
        self.watchdogInterval = watchdogInterval
        self.now = now
        self.lastContact = now()
    }

    public var isManual: Bool {
        lock.withLock { !engine.manualFans.isEmpty }
    }

    public var currentOwner: ClientID? {
        lock.withLock { owner }
    }

    // MARK: Commands

    public func version() -> Int { FanHelperConstants.version }

    public func readFans(from client: ClientID) -> FanHelperResponse {
        perform(client, takesControl: false) { _ in }
    }

    public func setMode(from client: ClientID, fan: Int, manual: Bool) -> FanHelperResponse {
        perform(client, takesControl: true) { engine throws(FanControlError) in
            if manual {
                try engine.setManual(fan: fan)
            } else {
                try engine.setAutomatic(fan: fan)
            }
        }
    }

    public func setTarget(from client: ClientID, fan: Int, rpm: Double) -> FanHelperResponse {
        perform(client, takesControl: true) { engine throws(FanControlError) in
            try engine.setTarget(fan: fan, rpm: rpm)
        }
    }

    public func resetAll(from client: ClientID) -> FanHelperResponse {
        lock.withLock {
            touch(client)
            let wasHolding = engine.holdsFans
            let errors = engine.resetAll()
            owner = nil
            reportChange(since: wasHolding)
            return FanHelperResponse(
                snapshot: engine.snapshot(),
                error: errors.isEmpty ? nil : errors.map(\.description).joined(separator: "; "),
                notPrivileged: errors.contains { $0.isNotPrivileged }
            )
        }
    }

    // MARK: Lifecycle

    /// A client's connection was invalidated. If it owned manual control,
    /// hand every fan back.
    public func clientDisconnected(_ client: ClientID) {
        reset(reason: "disconnect", ownedBy: client)
    }

    /// Run periodically while manual. Returns true when it reset the fans.
    @discardableResult
    public func watchdogCheck() -> Bool {
        let expired = lock.withLock {
            // Held without an owner: an earlier reset didn't take.
            engine.holdsFans && (owner == nil || now().timeIntervalSince(lastContact) > watchdogInterval)
        }
        guard expired else { return false }
        reset(reason: "watchdog")
        return true
    }

    /// On launch: undo anything a crashed earlier run left behind.
    public func startUp() {
        reset(reason: "startup")
    }

    /// On SIGTERM (bootout, uninstall, shutdown). launchd kills a helper that
    /// takes more than 5 s: less than an unlock may wait, so that ends first.
    /// After an uninstall nothing would ever hand the fans back.
    public func shutDown() {
        engine.stop()
        reset(reason: "shutdown", forGood: true)
    }

    /// With `client`, only while it owns the fans: another one may have just
    /// taken over.
    private func reset(reason: String, ownedBy client: ClientID? = nil, forGood: Bool = false) {
        let result = lock.withLock { () -> (errors: [FanControlError], wasHolding: Bool)? in
            guard client == nil || owner == client else { return nil }
            let wasHolding = engine.holdsFans
            let errors = forGood ? engine.resetForGood() : engine.resetAll()
            owner = nil
            reportChange(since: wasHolding)
            return (errors, wasHolding)
        }
        guard let result else { return }
        if result.wasHolding, result.errors.isEmpty { log?("Fans back to automatic (\(reason))") }
        for error in result.errors { log?("Reset (\(reason)) failed: \(error)") }
    }

    private func reportChange(since wasHolding: Bool) {
        if engine.holdsFans != wasHolding { onManualChange?(!wasHolding) }
    }

    // MARK: Plumbing

    private func perform(
        _ client: ClientID,
        takesControl: Bool,
        _ body: (FanControlEngine) throws(FanControlError) -> Void
    ) -> FanHelperResponse {
        lock.withLock {
            let wasManual = engine.holdsFans
            var failure: FanControlError?
            do throws(FanControlError) {
                try body(engine)
            } catch {
                failure = error
            }
            // An unlock that didn't drop when the last fan went back.
            engine.relockIfIdle()
            let isManual = engine.holdsFans
            // The last client to command the fans owns them (an app that
            // relaunched before the old connection died takes over).
            if takesControl, isManual { owner = client }
            if !isManual { owner = nil }
            touch(client)
            reportChange(since: wasManual)
            return FanHelperResponse(
                snapshot: engine.snapshot(),
                error: failure?.description,
                notPrivileged: failure?.isNotPrivileged ?? false
            )
        }
    }

    private func touch(_ client: ClientID) {
        if owner == nil || owner == client {
            lastContact = now()
        }
    }
}
