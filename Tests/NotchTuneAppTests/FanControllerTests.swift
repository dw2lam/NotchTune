import Foundation
import Testing
import NotchTuneFanKit
@testable import NotchTuneApp

/// The pure rules (curve, hysteresis, safety, boost, planner, settings
/// store) and the controller end to end against the real command handler
/// over a fake SMC.
struct FanModelTests {
    @Test
    func curvesInterpolateLinearlyAndStayFlatBeyondTheirEnds() {
        let curve = FanCurve([FanCurvePoint(40, 0), FanCurvePoint(60, 0.5), FanCurvePoint(80, 1)])
        #expect(curve.level(at: 20) == 0)
        #expect(curve.level(at: 40) == 0)
        #expect(curve.level(at: 50) == 0.25)
        #expect(curve.level(at: 70) == 0.75)
        #expect(curve.level(at: 95) == 1)
        // Unsorted points work the same.
        #expect(FanCurve(curve.points.reversed()).level(at: 50) == 0.25)
    }

    @Test
    func normalisingSortsClampsAndSpacesPoints() {
        let messy = FanCurve([FanCurvePoint(120, 1.4), FanCurvePoint(50, -1), FanCurvePoint(50.2, 0.3)])
        let clean = messy.normalized()
        #expect(clean.points.map(\.celsius) == [50, 51, 100])
        #expect(clean.points.map(\.level) == [0, 0.3, 1])
        #expect(FanCurve([FanCurvePoint(50, 0)]).normalized() == .balanced)
    }

    @Test
    func theFollowerRisesAtOnceAndFallsOnlyPastTheHysteresis() {
        var follower = FanCurveFollower(hysteresis: 3)
        #expect(follower.temperature(for: 70) == 70)
        #expect(follower.temperature(for: 72) == 72)
        #expect(follower.temperature(for: 70) == 72)
        #expect(follower.temperature(for: 69.5) == 72)
        #expect(follower.temperature(for: 69) == 69)
        #expect(follower.temperature(for: 71) == 71)
        follower.reset()
        #expect(follower.temperature(for: 60) == 60)
    }

    @Test
    func safetyEngagesHotAndReleasesOnlyOnceCool() {
        let hot = FanThermalSafety.engageCelsius, cool = FanThermalSafety.releaseCelsius
        #expect(!FanThermalSafety.isEngaged(previously: false, celsius: hot - 1, state: .nominal))
        #expect(FanThermalSafety.isEngaged(previously: false, celsius: hot, state: .nominal))
        #expect(FanThermalSafety.isEngaged(previously: false, celsius: 60, state: .serious))
        #expect(FanThermalSafety.isEngaged(previously: false, celsius: nil, state: .critical))
        #expect(FanThermalSafety.isEngaged(previously: true, celsius: cool + 1, state: .fair))
        #expect(!FanThermalSafety.isEngaged(previously: true, celsius: cool, state: .fair))
        #expect(!FanThermalSafety.isEngaged(previously: true, celsius: nil, state: .nominal))
    }

    @Test
    func boostsCountDownAndExpire() {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        let boost = FanBoost(minutes: 15, from: start)
        #expect(boost.remaining(at: start) == 900)
        #expect(FanBoost.countdown(boost.remaining(at: start.addingTimeInterval(28))) == "14:32")
        #expect(!boost.isExpired(at: start.addingTimeInterval(899)))
        #expect(boost.isExpired(at: start.addingTimeInterval(900)))
    }

    @Test
    func thePlannerTurnsSelectionsIntoRpm() {
        let fans = [FanRange(index: 0, minRPM: 2000, maxRPM: 6000), FanRange(index: 1, minRPM: 1000, maxRPM: 5000)]
        let fixed = FanPreset(name: "Half", kind: .fixed(level: 0.5))
        let curve = FanPreset(name: "Curve", kind: .curve(FanCurve([FanCurvePoint(40, 0), FanCurvePoint(80, 1)])), fans: [1])
        let presets = [fixed, curve]
        func plan(_ selection: FanSelection, boost: Bool = false, safety: Bool = false, celsius: Double? = 60) -> [Int: FanCommand] {
            FanPlanner.plan(selection: selection, presets: presets, isBoosting: boost, isSafetyEngaged: safety, curveCelsius: celsius, fans: fans)
        }
        #expect(plan(.automatic) == [0: .automatic, 1: .automatic])
        #expect(plan(.fullSpeed) == [0: .target(6000), 1: .target(5000)])
        #expect(plan(.preset(fixed.id)) == [0: .target(4000), 1: .target(3000)])
        // Scoped to fan 2: fan 1 stays automatic.
        #expect(plan(.preset(curve.id)) == [0: .automatic, 1: .target(3000)])
        // No temperature: a curve runs flat out rather than guessing.
        #expect(plan(.preset(curve.id), celsius: nil) == [0: .automatic, 1: .target(5000)])
        // Boost and safety beat everything, Automatic included.
        #expect(plan(.automatic, boost: true) == [0: .target(6000), 1: .target(5000)])
        #expect(plan(.preset(fixed.id), safety: true) == [0: .target(6000), 1: .target(5000)])
        // A deleted preset is Automatic.
        #expect(plan(.preset(UUID())) == [0: .automatic, 1: .automatic])
        #expect(FanCommand.target(3000).isClose(to: .target(3020)))
        #expect(!FanCommand.target(3000).isClose(to: .target(3030)))
        #expect(!FanCommand.target(3000).isClose(to: nil))
    }

    @Test
    func belowACurvesFirstPointTheFansGoBackToMacOS() {
        let fans = [FanRange(index: 0, minRPM: 2000, maxRPM: 6000)]
        let curve = FanPreset(name: "Curve", kind: .curve(FanCurve([FanCurvePoint(50, 0), FanCurvePoint(90, 1)])))
        let held = FanPreset(name: "Held", kind: .curve(FanCurve([FanCurvePoint(50, 0.2), FanCurvePoint(90, 1)])))
        func plan(_ preset: FanPreset, _ celsius: Double) -> FanCommand? {
            FanPlanner.plan(selection: .preset(preset.id), presets: [curve, held], isBoosting: false,
                            isSafetyEngaged: false, curveCelsius: celsius, fans: fans)[0]
        }
        // Cool: macOS decides (and can stop the fans).
        #expect(plan(curve, 45) == .automatic)
        #expect(plan(curve, 50) == .target(2000))
        #expect(plan(curve, 70) == .target(4000))
        // A first point above the minimum is a floor the user asked for.
        #expect(plan(held, 45) == .target(2800))
    }

    @Test
    func untouchedBuiltInCurvesFollowTheRetunedDefaults() throws {
        let suite = "fan-settings-legacy-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: scratchSuite(suite)))
        defer { defaults.removePersistentDomain(forName: scratchSuite(suite)) }
        var settings = FanSettings.default
        settings.presets[0].kind = .curve(FanCurve.legacyQuiet)
        settings.presets[1].kind = .curve(FanCurve([FanCurvePoint(40, 0), FanCurvePoint(85, 1)]))
        FanSettingsStore(defaults: defaults).save(settings)
        let loaded = FanSettingsStore(defaults: defaults).load()
        #expect(loaded.presets[0].kind == .curve(.quiet))
        // An edited curve is the user's: left alone.
        #expect(loaded.presets[1].kind == .curve(FanCurve([FanCurvePoint(40, 0), FanCurvePoint(85, 1)])))
    }

    @Test
    func settingsPersistAndAreVersioned() throws {
        let suite = "fan-settings-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: scratchSuite(suite)))
        defer { defaults.removePersistentDomain(forName: scratchSuite(suite)) }

        let store = FanSettingsStore(defaults: defaults)
        #expect(store.load() == .default)
        var settings = FanSettings.default
        let mine = FanPreset(name: "Mine", kind: .curve(.quiet), fans: [0])
        settings.presets.append(mine)
        settings.selection = .preset(mine.id)
        store.save(settings)
        #expect(FanSettingsStore(defaults: defaults).load() == settings)

        // Saved by a newer NotchTune: read defaults, never overwrite.
        let future = Data(#"{"version":2,"presets":[],"selection":{"automatic":{}},"curves":"new"}"#.utf8)
        defaults.set(future, forKey: FanSettingsStore.key)
        let older = FanSettingsStore(defaults: defaults)
        #expect(older.load() == .default)
        #expect(older.isReadOnly)
        older.save(settings)
        #expect(defaults.data(forKey: FanSettingsStore.key) == future)

        // Garbage, or a selection whose preset is gone.
        defaults.set(Data("nope".utf8), forKey: FanSettingsStore.key)
        #expect(FanSettingsStore(defaults: defaults).load() == .default)
        var orphan = FanSettings.default
        orphan.selection = .preset(UUID())
        FanSettingsStore(defaults: defaults).save(orphan)
        #expect(FanSettingsStore(defaults: defaults).load().selection == .automatic)
    }
}

// MARK: - Controller

/// The helper, minus XPC: calls the real command handler directly.
final class HandlerBackedHelper: FanHelperConnecting, @unchecked Sendable {
    let handler: FanCommandHandler
    let client = UUID()
    private let lock = NSLock()
    private var _calls: [String] = []
    var isReachable = true
    var reportedVersion = FanHelperConstants.version

    var calls: [String] { lock.withLock { _calls } }
    var commands: [String] { calls.filter { $0 != "readFans" && $0 != "version" } }

    init(smc: FakeSMC) {
        handler = FanCommandHandler(engine: .testing(smc))
    }

    private func record(_ call: String) throws {
        lock.withLock { _calls.append(call) }
        guard isReachable else { throw FanHelperClientError.unreachable("test") }
    }

    func version() async throws -> Int {
        try record("version")
        return reportedVersion
    }

    func readFans() async throws -> FanHelperResponse {
        try record("readFans")
        return handler.readFans(from: client)
    }

    func setMode(fan: Int, manual: Bool) async throws -> FanHelperResponse {
        try record("mode \(fan) \(manual ? "manual" : "auto")")
        return handler.setMode(from: client, fan: fan, manual: manual)
    }

    func setTarget(fan: Int, rpm: Double) async throws -> FanHelperResponse {
        try record("target \(fan) \(Int(rpm))")
        return handler.setTarget(from: client, fan: fan, rpm: rpm)
    }

    func resetAll() async throws -> FanHelperResponse {
        try record("reset")
        return handler.resetAll(from: client)
    }

    func resetAllBlocking(timeout: TimeInterval) {
        lock.withLock { _calls.append("reset (quit)") }
        _ = handler.resetAll(from: client)
    }

    func disconnect() {
        handler.clientDisconnected(client)
    }
}

@MainActor
final class FakeInstaller: FanHelperInstalling {
    var isBundled = true
    var isInstalled = true
    var installs = 0

    func install() async throws {
        installs += 1
        isInstalled = true
    }

    func uninstall() async throws {
        isInstalled = false
    }
}

final class FakeThermal: FanThermalSource, @unchecked Sendable {
    private let lock = NSLock()
    private var _reading: ThermalReading

    init(celsius: Double? = 60, state: ThermalPressure = .nominal, fans: Int = 2) {
        _reading = ThermalReading(
            cpuCelsius: celsius,
            sensorNames: ["PMU tdie1"],
            fans: (0..<fans).map { FanReading(index: $0, rpm: 2400, minRPM: 2317, maxRPM: 7826) },
            thermalState: state
        )
    }

    var reading: ThermalReading {
        get { lock.withLock { _reading } }
        set { lock.withLock { _reading = newValue } }
    }

    func read() -> ThermalReading { reading }
}

/// Reads the fans off the fake SMC, as the app does.
final class SMCFanThermal: FanThermalSource {
    let smc: FakeSMC
    init(smc: FakeSMC) { self.smc = smc }

    func read() -> ThermalReading {
        let fans = (0..<Int(smc.value("FNum") ?? 0)).map {
            FanReading(index: $0, rpm: smc.value("F\($0)Ac") ?? 0, minRPM: smc.value("F\($0)Mn") ?? 0, maxRPM: smc.value("F\($0)Mx") ?? 0)
        }
        return ThermalReading(cpuCelsius: 60, sensorNames: [], fans: fans, thermalState: .nominal)
    }
}

@MainActor
struct FanControllerTests {
    final class Clock: @unchecked Sendable {
        var now = Date(timeIntervalSinceReferenceDate: 10_000)
    }

    private struct Rig {
        let controller: FanController
        let smc: FakeSMC
        let helper: HandlerBackedHelper
        let installer: FakeInstaller
        let thermal: FakeThermal
        let clock: Clock
        let defaults: UserDefaults
    }

    private func rig(celsius: Double? = 60, installed: Bool = true) -> Rig {
        let smc = FakeSMC.appleSilicon()
        let helper = HandlerBackedHelper(smc: smc)
        let installer = FakeInstaller()
        installer.isInstalled = installed
        let thermal = FakeThermal(celsius: celsius)
        let clock = Clock()
        let defaults = UserDefaults(suiteName: scratchSuite("fan-controller-\(UUID().uuidString)"))!
        let controller = FanController(
            store: FanSettingsStore(defaults: defaults),
            helper: helper,
            installer: installer,
            thermal: thermal,
            now: { clock.now },
            interval: .seconds(3600),
            startsLoop: false
        )
        return Rig(controller: controller, smc: smc, helper: helper, installer: installer, thermal: thermal, clock: clock, defaults: defaults)
    }

    @Test
    func automaticRunsNothingAndTalksToNoOne() async {
        let rig = rig()
        rig.controller.start()
        #expect(!rig.controller.wantsLoop)
        await rig.controller.tick()
        #expect(rig.helper.calls.isEmpty)
        #expect(rig.smc.writes.isEmpty)
        #expect(rig.controller.reading == nil)
    }

    /// A saved mode without the helper (settings moved to a new Mac): there
    /// is nothing to drive, so nothing runs until it's installed.
    @Test
    func aSavedModeWithoutTheHelperRunsNothingUntilItIsInstalled() async {
        let rig = rig(installed: false)
        rig.controller.loadSelectionForPreview(.fullSpeed)
        rig.controller.start()
        #expect(!rig.controller.wantsLoop)

        await rig.controller.installHelper()
        #expect(rig.controller.helperState == .ready)
        #expect(rig.controller.wantsLoop)
        await rig.controller.tick()
        #expect(rig.controller.targets == [0: 7826, 1: 7826])
    }

    /// A saved mode and a helper from an older NotchTune: the fans stay with
    /// macOS and nothing runs until the update, which takes the mode up again.
    @Test
    func aSavedModeWithAnOlderHelperRunsNothingUntilItIsUpdated() async {
        let rig = rig()
        rig.helper.reportedVersion = FanHelperConstants.version - 1
        rig.controller.loadSelectionForPreview(.fullSpeed)
        rig.controller.start()
        await rig.controller.tick()
        #expect(rig.controller.helperState == .outdated(installed: FanHelperConstants.version - 1))
        #expect(!rig.controller.wantsLoop)
        #expect(rig.smc.writes.isEmpty)

        rig.helper.reportedVersion = FanHelperConstants.version
        await rig.controller.installHelper()
        #expect(rig.controller.helperState == .ready)
        #expect(rig.controller.wantsLoop)
        await rig.controller.tick()
        #expect(rig.controller.targets == [0: 7826, 1: 7826])
    }

    @Test
    func fullSpeedSetsEveryFanToItsMaximumAndAutomaticHandsThemBack() async {
        let rig = rig()
        rig.controller.select(.fullSpeed)
        #expect(rig.controller.wantsLoop)
        await rig.controller.tick()
        #expect(rig.controller.helperState == .ready)
        #expect(rig.smc.value("F0Tg") == 7826)
        #expect(rig.smc.value("F1Tg") == 7826)
        #expect(rig.smc.value("F0md") == 1)
        #expect(rig.controller.targets == [0: 7826, 1: 7826])

        // Nothing new: the next round only reads (the heartbeat).
        let before = rig.helper.commands.count
        await rig.controller.tick()
        #expect(rig.helper.commands.count == before)
        #expect(rig.helper.calls.last == "readFans")

        rig.controller.select(.automatic)
        await rig.controller.tick()
        #expect(rig.smc.value("F0md") == 0)
        #expect(rig.smc.value("F1md") == 0)
        #expect(rig.helper.commands.last == "reset")
        #expect(rig.controller.targets.isEmpty)
    }

    @Test
    func aCurveFollowsTheTemperatureWithHysteresis() async throws {
        let rig = rig(celsius: 60)
        let curve = rig.controller.addPreset(
            name: "Test",
            kind: .curve(FanCurve([FanCurvePoint(50, 0), FanCurvePoint(70, 1)]))
        )
        rig.controller.select(.preset(curve.id))
        await rig.controller.tick()
        // 60°C is halfway: 2317 + (7826 − 2317) / 2.
        #expect(rig.smc.value("F0Tg") == 5072)

        rig.thermal.reading.cpuCelsius = 65
        await rig.controller.tick()
        #expect(rig.smc.value("F0Tg") == 6449)
        // Cooling 2°C isn't enough to slow down…
        rig.thermal.reading.cpuCelsius = 63
        await rig.controller.tick()
        #expect(rig.smc.value("F0Tg") == 6449)
        // …3°C is.
        rig.thermal.reading.cpuCelsius = 62
        await rig.controller.tick()
        #expect(rig.smc.value("F0Tg") == 5622)
    }

    @Test
    func boostRunsFlatOutThenReturnsToTheSelection() async {
        let rig = rig()
        let steady = rig.controller.addPreset(name: "Steady", kind: .fixed(level: 0))
        rig.controller.select(.preset(steady.id))
        await rig.controller.tick()
        #expect(rig.smc.value("F0Tg") == 2317)

        rig.controller.startBoost(minutes: 5)
        await rig.controller.tick()
        #expect(rig.smc.value("F0Tg") == 7826)

        rig.clock.now = rig.clock.now.addingTimeInterval(301)
        await rig.controller.tick()
        #expect(rig.controller.boost == nil)
        #expect(rig.smc.value("F0Tg") == 2317)
        #expect(rig.controller.selection == .preset(steady.id))
    }

    @Test
    func boostFromAutomaticHandsTheFansBackWhenItEnds() async {
        let rig = rig()
        rig.controller.startBoost(minutes: 15)
        await rig.controller.tick()
        #expect(rig.smc.value("F1Tg") == 7826)
        rig.clock.now = rig.clock.now.addingTimeInterval(15 * 60)
        await rig.controller.tick()
        #expect(rig.smc.value("F0md") == 0)
        #expect(rig.smc.value("F1md") == 0)
        #expect(!rig.controller.isControlling)
    }

    /// The notch asks the helper its version and nothing else, so its chips
    /// can't wait for a reading that only Settings asks for.
    @Test
    func theFansCanBeCommandedBeforeAnythingReadThem() async {
        let rig = rig()
        rig.controller.start()
        await rig.controller.refreshHelperStatus()
        #expect(rig.controller.helperState == .ready)
        #expect(rig.controller.reading == nil)
        #expect(rig.controller.canControl)

        // A Mac without fans still says so once it has been read.
        rig.controller.loadForPreview(helperState: .ready, reading: ThermalReading(cpuCelsius: 50, sensorNames: [], fans: [], thermalState: .nominal))
        #expect(!rig.controller.canControl)
    }

    /// An M5 Pro takes a new speed at once but reads back the old one for
    /// about 190 ms, longer than the helper waits before it answers.
    @Test
    func aSpeedTheMacTakesAMomentToShowIsNotAnError() async {
        let rig = rig()
        rig.smc.targetsLag = true
        rig.controller.select(.fullSpeed)
        await rig.controller.tick()
        #expect(rig.controller.lastError == nil)
        #expect(rig.controller.targets == [0: 7826, 1: 7826])

        rig.smc.settle()
        await rig.controller.tick()
        #expect(rig.controller.lastError == nil)
        #expect(rig.smc.value("F0Tg") == 7826)
        // It landed, so it isn't sent again.
        #expect(rig.smc.writes(to: "F0Tg") == [7826])
    }

    /// A curve asks for a new speed nearly every round, so each answer still
    /// shows the round before.
    @Test
    func aCurveThatKeepsMovingShowsNoError() async {
        let rig = rig(celsius: 72)
        rig.smc.targetsLag = true
        rig.controller.select(.preset(FanSettings.defaultPresets[1].id))
        for celsius in [72.0, 75, 78, 81, 84] {
            rig.thermal.reading.cpuCelsius = celsius
            await rig.controller.tick()
            #expect(rig.controller.lastError == nil)
            rig.smc.settle()
        }
        #expect(rig.smc.writes(to: "F0Tg").count == 5)
    }

    @Test
    func aSpeedThatNeverArrivesIsSaidAndTriedAgain() async {
        let rig = rig()
        rig.smc.dropsTargets = true
        rig.controller.select(.fullSpeed)
        await rig.controller.tick()
        await rig.controller.tick()
        #expect(rig.controller.lastError?.contains("didn't take 7826 rpm") == true)
        #expect(rig.smc.writes(to: "F0Tg").count == 2)
        await rig.controller.tick()
        #expect(rig.controller.lastError != nil)

        rig.smc.dropsTargets = false
        await rig.controller.tick()
        await rig.controller.tick()
        #expect(rig.controller.lastError == nil)
        #expect(rig.smc.value("F0Tg") == 7826)
    }

    /// Back to Automatic before the first speed was confirmed: the fans were
    /// left held until the helper's watchdog noticed, 15 s later.
    @Test(arguments: [true, false])
    func automaticHandsTheFansBackAtOnceWhateverBecameOfTheLastSpeed(lags: Bool) async {
        let rig = rig()
        rig.smc.targetsLag = lags
        rig.smc.dropsTargets = !lags
        rig.controller.select(.fullSpeed)
        await rig.controller.tick()
        #expect(rig.smc.value("F0md") == 1)
        rig.controller.select(.automatic)
        #expect(rig.controller.wantsLoop)
        await rig.controller.tick()
        #expect(rig.smc.value("F0md") == 0)
        #expect(rig.smc.value("F1md") == 0)
        #expect(!rig.controller.wantsLoop)
    }

    /// A long build keeps these Macs near 90 °C with macOS reporting no
    /// strain. One spike used to hold the fans at full speed until it ended.
    @Test
    func aBusyMacStillGetsTheSpeedItsOwnerChose() async {
        let rig = rig(celsius: 91)
        let slow = rig.controller.addPreset(name: "Slow", kind: .fixed(level: 0.45))
        let speed = FanLevel.rpm(0.45, minRPM: 2317, maxRPM: 7826).rounded()
        rig.controller.select(.preset(slow.id))
        for celsius in [91.0, 96, 91] {
            rig.thermal.reading.cpuCelsius = celsius
            await rig.controller.tick()
            #expect(!rig.controller.isSafetyEngaged)
            #expect(rig.smc.value("F0Tg") == speed)
        }
    }

    @Test
    func theSafetyOverrideForcesFullSpeedUntilItCools() async {
        let rig = rig(celsius: 70)
        let quiet = rig.controller.addPreset(name: "Quiet", kind: .fixed(level: 0))
        rig.controller.select(.preset(quiet.id))
        await rig.controller.tick()
        #expect(rig.smc.value("F0Tg") == 2317)

        rig.thermal.reading.cpuCelsius = FanThermalSafety.engageCelsius + 1
        await rig.controller.tick()
        #expect(rig.controller.isSafetyEngaged)
        #expect(rig.smc.value("F0Tg") == 7826)

        rig.thermal.reading.cpuCelsius = FanThermalSafety.releaseCelsius + 1
        await rig.controller.tick()
        #expect(rig.controller.isSafetyEngaged)
        #expect(rig.smc.value("F0Tg") == 7826)

        rig.thermal.reading.cpuCelsius = FanThermalSafety.releaseCelsius - 1
        await rig.controller.tick()
        #expect(!rig.controller.isSafetyEngaged)
        #expect(rig.smc.value("F0Tg") == 2317)
    }

    /// Held at a low speed when the SMC stops answering, for the app, the
    /// helper or both.
    @Test(arguments: [["F0Ac"], ["F0Mn", "F0Mx"], ["FNum"]])
    func aFanThatCantBeReadStillGetsTheSafetyOverride(unreadable: [String]) async {
        let rig = rig(celsius: 70)
        let quiet = rig.controller.addPreset(name: "Quiet", kind: .fixed(level: 0))
        rig.controller.select(.preset(quiet.id))
        await rig.controller.tick()
        #expect(rig.smc.value("F0Tg") == 2317)

        rig.smc.failRead = { unreadable.contains($0) ? .io(-1) : nil }
        if unreadable == ["FNum"] {
            rig.thermal.reading.fans = []
        } else {
            rig.thermal.reading.fans[0].maxRPM = 0
        }
        rig.thermal.reading.cpuCelsius = FanThermalSafety.engageCelsius + 1
        await rig.controller.tick()
        #expect(rig.smc.value("F0Tg") == 7826)
        #expect(rig.smc.value("F1Tg") == 7826)
        #expect(rig.controller.lastError == nil)
    }

    /// The oldest Intel Macs are driven by raising the fan's minimum, which
    /// the app then read back as where the preset's 0 % is.
    @Test
    func aPresetKeepsItsSpeedOnAMacDrivenByItsMinimum() async throws {
        let smc = FakeSMC.intelFloorOnly()
        let clock = Clock()
        let controller = FanController(
            store: FanSettingsStore(defaults: try #require(UserDefaults(suiteName: scratchSuite("fan-controller-\(UUID().uuidString)")))),
            helper: HandlerBackedHelper(smc: smc),
            installer: FakeInstaller(),
            thermal: SMCFanThermal(smc: smc),
            now: { clock.now },
            startsLoop: false
        )
        let half = controller.addPreset(name: "Half", kind: .fixed(level: 0.5))
        controller.select(.preset(half.id))
        for _ in 0..<4 {
            await controller.tick()
            #expect(smc.value("F0Mn") == 3500)
        }
        #expect(controller.fans.first?.minRPM == 1500)

        controller.startBoost(minutes: 5)
        await controller.tick()
        #expect(smc.value("F0Mn") == 5500)
        clock.now = clock.now.addingTimeInterval(301)
        await controller.tick()
        #expect(smc.value("F0Mn") == 3500)

        controller.select(.automatic)
        await controller.tick()
        #expect(smc.value("F0Mn") == 1500)
    }

    @Test
    func aFanTheSystemTookBackIsReappliedAfterWake() async {
        let rig = rig()
        rig.controller.select(.fullSpeed)
        await rig.controller.tick()
        // Sleep: the SMC hands the fans back to thermalmonitord.
        rig.smc.set("F0md", type: "ui8 ", size: 1, value: 3)
        rig.smc.set("F1md", type: "ui8 ", size: 1, value: 3)
        await rig.controller.tick() // reads back: not manual any more
        await rig.controller.tick()
        #expect(rig.smc.value("F0md") == 1)
        #expect(rig.smc.value("F1md") == 1)

        // didWake re-sends at once, without waiting to notice.
        let before = rig.helper.commands.count
        rig.controller.handleWake()
        await rig.controller.tick()
        #expect(rig.helper.commands.count == before + 2)
    }

    @Test
    func failuresAreSurfacedAndAnUnreachableHelperIsNoticed() async {
        let rig = rig()
        rig.smc.failWrite = { _ in .io(SMCError.notPrivilegedCode) }
        rig.controller.select(.fullSpeed)
        await rig.controller.tick()
        #expect(rig.controller.lastError?.contains("root") == true)
        #expect(rig.controller.targets.isEmpty)

        rig.smc.failWrite = nil
        rig.helper.isReachable = false
        await rig.controller.tick()
        #expect(rig.controller.helperState == .notResponding)
        #expect(rig.controller.lastError != nil)
    }

    @Test
    func withoutAHelperNothingIsSentAndTheStateSaysWhy() async {
        let rig = rig(installed: false)
        rig.controller.start()
        #expect(rig.controller.helperState == .notInstalled)
        rig.controller.select(.fullSpeed)
        await rig.controller.tick()
        #expect(rig.helper.calls.isEmpty)
        #expect(rig.smc.writes.isEmpty)

        rig.installer.isBundled = false
        rig.controller.refreshInstallState()
        #expect(rig.controller.helperState == .notBundled)
    }

    @Test
    func anOlderHelperAsksForAnUpdate() async {
        let rig = rig()
        rig.helper.reportedVersion = FanHelperConstants.version - 1
        await rig.controller.refreshHelperStatus()
        #expect(rig.controller.helperState == .outdated(installed: FanHelperConstants.version - 1))
        rig.helper.reportedVersion = FanHelperConstants.version
        await rig.controller.installHelper()
        #expect(rig.installer.installs == 1)
        #expect(rig.controller.helperState == .ready)
    }

    @Test
    func quittingHandsTheFansBack() async {
        let rig = rig()
        rig.controller.select(.fullSpeed)
        await rig.controller.tick()
        rig.controller.prepareForQuit()
        #expect(rig.helper.calls.contains("reset (quit)"))
        #expect(rig.smc.value("F0md") == 0)
    }

    @Test
    func deletingTheActivePresetFallsBackToAutomatic() {
        let rig = rig()
        let preset = rig.controller.addPreset(name: "Gone", kind: .fixed(level: 0.3))
        rig.controller.select(.preset(preset.id))
        rig.controller.deletePreset(preset.id)
        #expect(rig.controller.selection == .automatic)
        #expect(FanSettingsStore(defaults: rig.defaults).load().selection == .automatic)
    }

    @Test
    func editsAreNormalisedAndSaved() {
        let rig = rig()
        var preset = rig.controller.addPreset(name: "Edit", kind: .fixed(level: 0.3))
        preset.kind = .fixed(level: 7)
        rig.controller.updatePreset(preset)
        #expect(rig.controller.presets.last?.kind == .fixed(level: 1))
        preset.kind = .curve(FanCurve([FanCurvePoint(90, 1), FanCurvePoint(40, 0)]))
        rig.controller.updatePreset(preset)
        #expect(rig.controller.presets.last?.kind == .curve(FanCurve([FanCurvePoint(40, 0), FanCurvePoint(90, 1)])))
        #expect(FanSettingsStore(defaults: rig.defaults).load().presets.last?.kind == rig.controller.presets.last?.kind)
    }
}
