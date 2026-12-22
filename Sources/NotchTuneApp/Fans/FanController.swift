import AppKit
import Foundation
import NotchTuneFanKit

/// Where the controller reads the temperature and the fans' ranges: the
/// System tab's own unprivileged readers (HID sensors, SMC reads), not its
/// sampler.
protocol FanThermalSource: Sendable {
    func read() -> ThermalReading
}

/// A `SystemMetricsReader` of its own, so the controller's reads never wait
/// on (or wake) the System tab's sampler.
final class SystemFanThermalSource: FanThermalSource, @unchecked Sendable {
    private let reader = SystemMetricsReader()

    func read() -> ThermalReading {
        reader.readThermal()
    }
}

/// Applies the user's fan setting. Owned by `AppModel`.
///
/// - Automatic (the default): nothing runs, nothing is held open.
/// - Any other mode, or a Boost: a 2 s loop reads the temperature, works
///   out each fan's speed and sends changes to the root helper. It keeps
///   running while the notch is closed. Reading the fans back through the
///   helper each round doubles as the watchdog's heartbeat.
/// - Settings' Fans pane may ask for readings while it's open (`observe`),
///   which runs the same loop without commanding anything.
@MainActor
@Observable
final class FanController {
    enum HelperState: Equatable {
        case unknown
        /// This build has no helper inside (e.g. `swift run`).
        case notBundled
        case notInstalled
        case outdated(installed: Int)
        case notResponding
        case installing
        case ready
    }

    private(set) var helperState: HelperState = .unknown
    private(set) var settings: FanSettings
    private(set) var boost: FanBoost?
    private(set) var isSafetyEngaged = false
    private(set) var lastError: String?
    /// The latest unprivileged reading (temperature, fan speeds and ranges).
    private(set) var reading: ThermalReading?
    /// What the helper last reported.
    private(set) var helperSnapshot: FanSnapshot?
    /// The speed each fan was last told, while NotchTune is in control.
    private(set) var targets: [Int: Double] = [:]

    /// Opens Settings on the Fans pane (set by `AppModel`).
    @ObservationIgnored var openSettings: (() -> Void)?

    @ObservationIgnored private let store: FanSettingsStore
    @ObservationIgnored private let helper: FanHelperConnecting
    @ObservationIgnored private let installer: FanHelperInstalling
    @ObservationIgnored private let thermal: FanThermalSource
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let interval: Duration
    /// Tests drive `tick()` themselves.
    @ObservationIgnored private let startsLoop: Bool

    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var sleeper: Task<Void, Never>?
    @ObservationIgnored private var observers: Set<UUID> = []
    @ObservationIgnored private var follower = FanCurveFollower()
    @ObservationIgnored private var lastSent: [Int: FanCommand] = [:]
    /// Speeds sent but not yet seen in the fans' own reading. An M5 Pro takes
    /// about 190 ms to show one, and the helper answers well before that.
    @ObservationIgnored private var unconfirmed: [Int: Double] = [:]
    /// Each fan's last good range. A fan the SMC won't read for a moment still
    /// gets its commands, the safety override above all. The helper's word
    /// counts over the app's own reading: on the oldest Intel Macs a fan is
    /// driven by raising its minimum, and only the helper knows the real one.
    @ObservationIgnored private var ranges: [Int: FanRange] = [:]
    /// Something was asked of the fans since they were last handed back,
    /// whether or not it worked.
    @ObservationIgnored private var mayHoldFans = false
    /// A choice was made while a round was running: don't wait for the next.
    @ObservationIgnored private var isPoked = false
    @ObservationIgnored private var lastStatusCheck: Date?
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?
    @ObservationIgnored private var hasStarted = false

    init(
        store: FanSettingsStore,
        helper: FanHelperConnecting,
        installer: FanHelperInstalling,
        thermal: FanThermalSource,
        now: @escaping () -> Date = Date.init,
        interval: Duration = .seconds(2),
        startsLoop: Bool = true
    ) {
        self.store = store
        self.helper = helper
        self.installer = installer
        self.thermal = thermal
        self.now = now
        self.interval = interval
        self.startsLoop = startsLoop
        self.settings = store.load()
    }

    /// The real thing, for the app with `bundleID`.
    static func live(bundleID: String, prompt: String) -> FanController {
        let location = FanHelperLocation(appBundleID: bundleID)
        return FanController(
            store: FanSettingsStore(),
            helper: XPCFanHelperClient(serviceName: location.label),
            installer: FanHelperInstaller(location: location, prompt: prompt),
            thermal: SystemFanThermalSource()
        )
    }

    // MARK: State

    var selection: FanSelection { settings.selection }
    var presets: [FanPreset] { settings.presets }

    /// NotchTune is (or should be) driving the fans.
    var isControlling: Bool { settings.selection != .automatic || boost != nil }
    var isLoopRunning: Bool { loop != nil }

    /// The fans as the app reads them (empty on fanless Macs, or before the
    /// first reading).
    var fans: [FanReading] { reading?.fans ?? [] }

    /// False only once something said so. In Automatic nothing reads the
    /// fans unless Settings shows them, and the notch's controls have to
    /// work without that.
    var canControl: Bool {
        if let helperSnapshot { return helperSnapshot.canControl }
        return reading == nil || !fans.isEmpty
    }

    var activePreset: FanPreset? {
        if case .preset(let id) = settings.selection { return settings.preset(id) }
        return nil
    }

    // MARK: Lifecycle

    /// Called once the app is up: re-applies a saved setting (the Mac may
    /// have restarted), and re-applies after every wake (sleep loses it).
    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleWake() }
        }
        refreshInstallState()
        reconcileLoop()
    }

    /// After sleep the SMC (or thermalmonitord) has taken the fans back:
    /// send everything again at once.
    func handleWake() {
        guard isControlling else { return }
        lastSent = [:]
        follower.reset()
        poke()
    }

    /// On quit: hand the fans back before the process goes (the helper
    /// would also do it when the connection drops).
    func prepareForQuit() {
        loop?.cancel()
        sleeper?.cancel()
        guard isControlling || needsRelease else { return }
        helper.resetAllBlocking(timeout: 1.5)
        helper.disconnect()
    }

    /// A view that shows live fan readings while NotchTune isn't in control
    /// (Settings' Fans pane) keeps the loop reading.
    func observe(_ owner: UUID) {
        observers.insert(owner)
        reconcileLoop()
        poke()
    }

    func stopObserving(_ owner: UUID) {
        observers.remove(owner)
        reconcileLoop()
    }

    // MARK: Choices

    func select(_ selection: FanSelection) {
        guard selection != settings.selection else { return }
        settings.selection = selection
        store.save(settings)
        selectionChanged()
    }

    func startBoost(minutes: Int) {
        boost = FanBoost(minutes: minutes, from: now())
        selectionChanged()
    }

    func cancelBoost() {
        guard boost != nil else { return }
        boost = nil
        selectionChanged()
    }

    @discardableResult
    func addPreset(name: String, kind: FanPresetKind) -> FanPreset {
        let preset = FanPreset(name: name, kind: kind)
        settings.presets.append(preset)
        store.save(settings)
        return preset
    }

    func updatePreset(_ preset: FanPreset) {
        guard let index = settings.presets.firstIndex(where: { $0.id == preset.id }) else { return }
        var preset = preset
        if case .curve(let curve) = preset.kind { preset.kind = .curve(curve.normalized()) }
        if case .fixed(let level) = preset.kind { preset.kind = .fixed(level: FanCurve.clampLevel(level)) }
        guard settings.presets[index] != preset else { return }
        settings.presets[index] = preset
        store.save(settings)
        if activePreset?.id == preset.id { selectionChanged() }
    }

    func deletePreset(_ id: UUID) {
        settings.presets.removeAll { $0.id == id }
        if settings.selection == .preset(id) { settings.selection = .automatic }
        store.save(settings)
        selectionChanged()
    }

    private func selectionChanged() {
        lastSent = [:]
        follower.reset()
        if !isControlling { isSafetyEngaged = false }
        reconcileLoop()
        poke()
    }

    // MARK: Helper

    /// Cheap: only looks for the helper's files.
    func refreshInstallState() {
        if !installer.isInstalled {
            helperState = installer.isBundled ? .notInstalled : .notBundled
        } else if !hasHelper {
            helperState = .unknown
            reconcileLoop()
        }
    }

    /// Asks the installed helper for its version. Leaves no connection open
    /// unless NotchTune is in control.
    func refreshHelperStatus() async {
        lastStatusCheck = now()
        refreshInstallState()
        guard installer.isInstalled else { return }
        do {
            let version = try await helper.version()
            helperState = version == FanHelperConstants.version ? .ready : .outdated(installed: version)
        } catch {
            helperState = .notResponding
        }
        if !isControlling || isHelperOutdated { helper.disconnect() }
        // The right version may be there now, put in by another copy of the app.
        reconcileLoop()
    }

    func installHelper() async {
        let previous = helperState
        helperState = .installing
        do {
            try await installer.install()
            lastError = nil
        } catch FanHelperInstallError.cancelled {
            helperState = previous
            return
        } catch {
            lastError = error.localizedDescription
        }
        helper.disconnect()
        // launchd starts it at once; give it a moment to check in.
        for _ in 0..<10 {
            try? await Task.sleep(for: .milliseconds(300))
            await refreshHelperStatus()
            if helperState == .ready { break }
        }
        lastSent = [:]
        reconcileLoop()
        poke()
    }

    func uninstallHelper() async {
        if isControlling {
            settings.selection = .automatic
            store.save(settings)
            boost = nil
        }
        // Removing the helper stops it, and it hands the fans back as it goes.
        lastSent = [:]
        targets = [:]
        helper.disconnect()
        do {
            try await installer.uninstall()
            lastError = nil
        } catch FanHelperInstallError.cancelled {
            return
        } catch {
            lastError = error.localizedDescription
        }
        helperSnapshot = nil
        targets = [:]
        refreshInstallState()
    }

    // MARK: Loop

    /// Something for the loop to do: drive the fans, feed a view, or hand
    /// the fans back after leaving a mode.
    var wantsLoop: Bool {
        // A saved mode with no helper to carry it out (settings moved to a new
        // Mac, or a helper waiting for its update) would only read sensors for
        // good. A boost still has to run out.
        (settings.selection != .automatic && hasHelper && !isHelperOutdated)
            || boost != nil || !observers.isEmpty || needsRelease
    }

    private var hasHelper: Bool { helperState != .notInstalled && helperState != .notBundled }

    /// Only installing the current one ends this, never waiting.
    private var isHelperOutdated: Bool {
        if case .outdated = helperState { return true }
        return false
    }

    /// NotchTune told a fan something it hasn't taken back yet.
    private var needsRelease: Bool {
        mayHoldFans || !lastSent.isEmpty || !targets.isEmpty
    }

    /// Starts the loop when there's something to do. The loop ends itself
    /// (after handing the fans back, if it held them), so every command
    /// goes out from one place, in order.
    private func reconcileLoop() {
        guard startsLoop, loop == nil, wantsLoop else { return }
        loop = Task { [weak self] in
            while let self, !Task.isCancelled {
                await self.tick()
                guard self.wantsLoop else { break }
                await self.sleepUntilNextTick()
            }
            self?.loopEnded()
        }
    }

    private func loopEnded() {
        loop = nil
        if wantsLoop {
            reconcileLoop()
        } else {
            isSafetyEngaged = false
            helper.disconnect()
        }
    }

    private func sleepUntilNextTick() async {
        guard !isPoked else { return }
        let interval = interval
        let sleeper = Task<Void, Never> { _ = try? await Task.sleep(for: interval, tolerance: interval / 4) }
        self.sleeper = sleeper
        await sleeper.value
    }

    /// Ends the current wait so the next round runs now.
    private func poke() {
        isPoked = true
        sleeper?.cancel()
    }

    /// Back to automatic: one reset through the helper.
    private func releaseFans() async {
        lastSent = [:]
        unconfirmed = [:]
        targets = [:]
        mayHoldFans = false
        lastError = nil
        follower.reset()
        isSafetyEngaged = false
        // Without a helper there's nothing to undo here; dropping the
        // connection makes a helper that did hear from us reset anyway.
        guard helperState == .ready else { return }
        do {
            apply(try await helper.resetAll())
        } catch {
            lastError = error.localizedDescription
            // The helper resets them itself once nobody is connected.
            helper.disconnect()
        }
    }

    /// One round. Internal so tests can drive it.
    func tick() async {
        isPoked = false
        if let boost, boost.isExpired(at: now()) {
            self.boost = nil
            lastSent = [:]
        }
        if !isControlling {
            if needsRelease { await releaseFans() }
            guard !observers.isEmpty else { return }
        }

        let thermal = thermal
        var reading = await Task.detached(priority: .utility) { thermal.read() }.value
        for (index, fan) in reading.fans.enumerated() {
            if let range = ranges[fan.index] {
                reading.fans[index].minRPM = range.minRPM
                reading.fans[index].maxRPM = range.maxRPM
            } else {
                remember(FanRange(index: fan.index, minRPM: fan.minRPM, maxRPM: fan.maxRPM))
            }
        }
        self.reading = reading
        guard isControlling else { return }

        isSafetyEngaged = FanThermalSafety.isEngaged(
            previously: isSafetyEngaged,
            celsius: reading.cpuCelsius,
            state: reading.thermalState
        )

        guard await ensureHelperReady() else { return }

        let curveCelsius = reading.cpuCelsius.map { follower.temperature(for: $0) }
        let plan = FanPlanner.plan(
            selection: settings.selection,
            presets: settings.presets,
            isBoosting: boost != nil,
            isSafetyEngaged: isSafetyEngaged,
            curveCelsius: curveCelsius,
            fans: Array(ranges.values)
        )

        var failure: String?
        if !unconfirmed.isEmpty {
            do {
                apply(try await helper.readFans())
            } catch {
                helperUnreachable(error)
                return
            }
            failure = confirmSpeeds()
            guard isControlling else { return }
        }

        // A fan the helper says isn't manual any more (wake, watchdog,
        // thermalmonitord) gets its speed again.
        if let snapshot = helperSnapshot {
            for fan in snapshot.fans where !fan.isManual {
                if case .target? = lastSent[fan.index] { lastSent[fan.index] = nil }
            }
        }

        var sent = false
        for (fan, command) in plan.sorted(by: { $0.key < $1.key }) where !command.isClose(to: lastSent[fan]) {
            do {
                mayHoldFans = true
                let response: FanHelperResponse
                switch command {
                case .automatic:
                    response = try await helper.setMode(fan: fan, manual: false)
                case .target(let rpm):
                    response = try await helper.setTarget(fan: fan, rpm: rpm)
                }
                sent = true
                apply(response)
                if let error = response.error, !isLanding(command, fan: fan, response) {
                    failure = error
                    lastSent[fan] = nil
                    unconfirmed[fan] = nil
                } else {
                    lastSent[fan] = command
                    if case .target(let rpm) = command {
                        targets[fan] = rpm
                        unconfirmed[fan] = response.error == nil ? nil : rpm
                    } else {
                        targets[fan] = nil
                        unconfirmed[fan] = nil
                    }
                }
            } catch {
                helperUnreachable(error)
                return
            }
            // A round that took long (an unlock) may have seen the mode change.
            guard isControlling else { return }
        }

        if !sent {
            // Nothing new to say: read the fans back, which also tells the
            // helper's watchdog the app is still here.
            do {
                apply(try await helper.readFans())
            } catch {
                helperUnreachable(error)
                return
            }
        }
        lastError = failure
    }

    /// The fan was taken over, and only its speed doesn't read back yet: too
    /// soon to call it a failure.
    private func isLanding(_ command: FanCommand, fan: Int, _ response: FanHelperResponse) -> Bool {
        guard case .target = command, !response.notPrivileged else { return false }
        return response.snapshot?.fans.first { $0.index == fan }?.isManual == true
    }

    /// Looks for the last round's speeds in the reading just taken. Returns
    /// what to say about one that never arrived; it's sent again.
    private func confirmSpeeds() -> String? {
        var failure: String?
        for (fan, rpm) in unconfirmed.sorted(by: { $0.key < $1.key }) {
            guard let status = helperSnapshot?.fans.first(where: { $0.index == fan }), status.isManual,
                  !FanControlMath.matches(status.targetRPM, rpm) else { continue }
            failure = FanControlError.targetNotApplied(fan: fan, wrote: rpm, readBack: status.targetRPM).description
            lastSent[fan] = nil
            targets[fan] = nil
        }
        unconfirmed = [:]
        return failure
    }

    private func remember(_ range: FanRange) {
        if range.maxRPM > range.minRPM, range.minRPM > 0 { ranges[range.index] = range }
    }

    private func apply(_ response: FanHelperResponse) {
        for fan in response.snapshot?.fans ?? [] {
            remember(FanRange(index: fan.index, minRPM: fan.minRPM, maxRPM: fan.maxRPM))
        }
        if let snapshot = response.snapshot, snapshot != helperSnapshot {
            helperSnapshot = snapshot
        }
        if response.notPrivileged {
            lastError = response.error
        }
    }

    private func helperUnreachable(_ error: Error) {
        helperState = installer.isInstalled ? .notResponding : (installer.isBundled ? .notInstalled : .notBundled)
        lastError = error.localizedDescription
        lastSent = [:]
        unconfirmed = [:]
        helper.disconnect()
    }

    /// True once the helper answered with the right version. Retries a
    /// silent helper at most every 10 s; doesn't knock at all when none is
    /// installed.
    private func ensureHelperReady() async -> Bool {
        if helperState == .ready { return true }
        refreshInstallState()
        guard installer.isInstalled else { return false }
        if let last = lastStatusCheck, helperState != .unknown, now().timeIntervalSince(last) < 10 {
            return false
        }
        await refreshHelperStatus()
        return helperState == .ready
    }

    // MARK: Previews and tests

    /// Sets what the views show, without reading or commanding anything.
    func loadForPreview(
        helperState: HelperState,
        reading: ThermalReading?,
        targets: [Int: Double] = [:],
        boost: FanBoost? = nil,
        isSafetyEngaged: Bool = false,
        lastError: String? = nil
    ) {
        self.helperState = helperState
        self.reading = reading
        self.targets = targets
        self.boost = boost
        self.isSafetyEngaged = isSafetyEngaged
        self.lastError = lastError
    }

    /// Sets the selection without starting anything (previews, tests).
    func loadSelectionForPreview(_ selection: FanSelection) {
        settings.selection = selection
    }
}
