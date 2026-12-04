import Foundation

/// The helper's logic, apart from XPC so it can be tested on its own.
///
/// Safety rules it enforces:
/// - The client that last took manual control owns it. When that client's
///   connection goes away (the app quit or crashed), every fan goes back to
///   automatic.
/// - If the owner goes quiet for `watchdogInterval` while a fan is manual,
///   every fan goes back to automatic.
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
    /// Called (under no lock) when fans go manual or all return, so the
    /// helper arms its watchdog timer only while it's needed.
    public var onManualChange: (@Sendable (Bool) -> Void)?
    /// Diagnostics (the helper prints them to its log).
    public var log: (@Sendable (String) -> Void)?

    public init(
        engine: FanControlEngine,
        watchdogInterval: TimeInterval = FanHelperConstants.watchdogInterval,
        now: @escaping () -> Date = Date.init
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
        let (response, change) = lock.withLock { () -> (FanHelperResponse, Bool?) in
            touch(client)
            let wasManual = !engine.manualFans.isEmpty
            let errors = engine.resetAll()
            owner = nil
            return (
                FanHelperResponse(
                    snapshot: engine.snapshot(),
                    error: errors.isEmpty ? nil : errors.map(\.description).joined(separator: "; "),
                    notPrivileged: errors.contains { $0.isNotPrivileged }
                ),
                wasManual ? false : nil
            )
        }
        if let change { onManualChange?(change) }
        return response
    }

    /// True while `client` holds manual control.
    public func heartbeat(from client: ClientID) -> Bool {
        lock.withLock {
            touch(client)
            return owner == client && !engine.manualFans.isEmpty
        }
    }

    // MARK: Lifecycle

    /// A client's connection was invalidated. If it owned manual control,
    /// hand every fan back.
    public func clientDisconnected(_ client: ClientID) {
        let shouldReset = lock.withLock { owner == client }
        guard shouldReset else { return }
        log?("Client went away: fans back to automatic")
        reset(reason: "disconnect")
    }

    /// Run periodically while manual. Returns true when it reset the fans.
    @discardableResult
    public func watchdogCheck() -> Bool {
        let expired = lock.withLock {
            !engine.manualFans.isEmpty && now().timeIntervalSince(lastContact) > watchdogInterval
        }
        guard expired else { return false }
        log?("Watchdog: no word from the app for \(Int(watchdogInterval)) s, fans back to automatic")
        reset(reason: "watchdog")
        return true
    }

    /// On launch: undo anything a crashed earlier run left behind.
    public func startUp() {
        reset(reason: "startup")
    }

    /// On SIGTERM (bootout, uninstall, shutdown).
    public func shutDown() {
        reset(reason: "shutdown")
    }

    private func reset(reason: String) {
        let (errors, wasManual) = lock.withLock { () -> ([FanControlError], Bool) in
            let wasManual = !engine.manualFans.isEmpty
            let errors = engine.resetAll()
            owner = nil
            return (errors, wasManual)
        }
        for error in errors { log?("Reset (\(reason)) failed: \(error)") }
        if wasManual { onManualChange?(false) }
    }

    // MARK: Plumbing

    private func perform(
        _ client: ClientID,
        takesControl: Bool,
        _ body: (FanControlEngine) throws(FanControlError) -> Void
    ) -> FanHelperResponse {
        let (response, change) = lock.withLock { () -> (FanHelperResponse, Bool?) in
            let wasManual = !engine.manualFans.isEmpty
            var failure: FanControlError?
            do throws(FanControlError) {
                try body(engine)
            } catch {
                failure = error
            }
            let isManual = !engine.manualFans.isEmpty
            // The last client to command the fans owns them (an app that
            // relaunched before the old connection died takes over).
            if takesControl, isManual { owner = client }
            if !isManual { owner = nil }
            touch(client)
            return (
                FanHelperResponse(
                    snapshot: engine.snapshot(),
                    error: failure?.description,
                    notPrivileged: failure?.isNotPrivileged ?? false
                ),
                isManual != wasManual ? isManual : nil
            )
        }
        if let change { onManualChange?(change) }
        return response
    }

    private func touch(_ client: ClientID) {
        if owner == nil || owner == client {
            lastContact = now()
        }
    }
}
