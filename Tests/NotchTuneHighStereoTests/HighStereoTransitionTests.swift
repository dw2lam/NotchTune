// Ported from Airband (https://tangled.org/kaeden.codes/airband), Tests/AirbandTests/HighStereoTransitionTests.swift.
// Copyright (c) 2026 Kaeden Murphy. MIT License; see THIRD_PARTY_NOTICES.md.
// Changes: drives HighStereoController (Instant Mic on, as Airband's default),
// plus NotchTune's own checks: no mic prompt on engage, nothing installed while off.

import AVFoundation
import CoreAudio
import XCTest
@testable import NotchTuneHighStereo

/// A fake AirPods pair that reproduces the BTAudioHALPlugin behaviors Airband has to work around:
/// - btfo=1 while output IO is running lands in 24 kHz Low Stereo instead of 48 kHz High Stereo.
/// - btfo=0 is ignored while the input shim still has IO running.
/// - btfo=1 is ignored while already in 'tsco'.
/// - 'avcp' changes asynchronously after btfo writes.
/// It also records any hardware call made on the main thread.
final class ScriptedHeadsetHardware: BluetoothAudioHardwareProviding, @unchecked Sendable {
    static let outputID: AudioDeviceID = 200
    static let inputID: AudioDeviceID = 201

    private let lock = NSLock()
    private let linkQueue = DispatchQueue(label: "test.scriptedHeadset.link")

    private var profile: BluetoothAudioProfile = .a2dp
    private var sampleRate: Double = 48_000
    private var outputRunning = false
    private var inputRunning = false
    private var events: [String] = []
    private var listeners: [@Sendable () -> Void] = []
    private var mainThreadCalls: [String] = []
    private var discoveryCount = 0

    var scoDelay: TimeInterval = 0.05
    var a2dpDelay: TimeInterval = 0.05
    var inputStopDelay: TimeInterval = 0.04
    var discoveryDelay: TimeInterval = 0
    /// Number of upcoming btfo=1 writes that land in 24 kHz regardless of output IO.
    var forcedLowStereoEngages = 0

    // MARK: Test controls and inspection

    var recordedEvents: [String] { lock.withLock { events } }
    var btfoWrites: [UInt32] {
        recordedEvents.compactMap { $0 == "btfo=1" ? 1 : ($0 == "btfo=0" ? 0 : nil) }
    }
    var currentSampleRate: Double { lock.withLock { sampleRate } }
    var callsOnMainThread: [String] { lock.withLock { mainThreadCalls } }
    var discoveries: Int { lock.withLock { discoveryCount } }

    /// The link as a crashed NotchTune leaves it: in High Stereo, with
    /// nobody left to send btfo=0.
    func leaveInHighStereo(sampleRate rate: Double = 48_000) {
        lock.withLock {
            profile = .sco
            sampleRate = rate
        }
    }

    func record(_ event: String) {
        lock.withLock { events.append(event) }
    }

    var profileName: String {
        lock.withLock { BluetoothAudioProfile.fourCCString(profile.rawValue) }
    }

    func setOutputRunning(_ running: Bool) {
        lock.withLock { outputRunning = running }
        fireListeners()
    }

    func setInputRunning(_ running: Bool) {
        lock.withLock { inputRunning = running }
    }

    /// IO stops asynchronously after AudioDeviceStop, like the real input shim's IO count.
    func stopInputSoon() {
        linkQueue.asyncAfter(deadline: .now() + inputStopDelay) { [self] in
            setInputRunning(false)
            fireListeners()
        }
    }

    func fireListeners() {
        let blocks = lock.withLock { listeners }
        for block in blocks { block() }
    }

    private func touch(_ name: String) {
        if Thread.isMainThread {
            lock.withLock { mainThreadCalls.append(name) }
        }
    }

    // MARK: BluetoothAudioHardwareProviding

    func allDevices() -> [AudioDeviceID] { touch("allDevices"); return [Self.outputID, Self.inputID] }
    func defaultOutputDeviceID() -> AudioDeviceID { touch("defaultOutputDeviceID"); return Self.outputID }
    func defaultInputDeviceID() -> AudioDeviceID { touch("defaultInputDeviceID"); return Self.inputID }
    func isAlive(_ deviceID: AudioDeviceID) -> Bool { touch("isAlive"); return true }

    func isRunningSomewhere(_ deviceID: AudioDeviceID) -> Bool {
        touch("isRunningSomewhere")
        return lock.withLock { deviceID == Self.outputID ? outputRunning : inputRunning }
    }

    func transportType(_ deviceID: AudioDeviceID) -> UInt32? { touch("transportType"); return kAudioDeviceTransportTypeBluetooth }
    func deviceName(_ deviceID: AudioDeviceID) -> String? { touch("deviceName"); return "Test AirPods Pro" }
    func deviceUID(_ deviceID: AudioDeviceID) -> String? {
        touch("deviceUID")
        return deviceID == Self.outputID ? "TEST:output" : "TEST:input"
    }
    func nominalSampleRate(_ deviceID: AudioDeviceID) -> Double { touch("nominalSampleRate"); return currentSampleRate }
    func streamCount(_ deviceID: AudioDeviceID, scope: AudioObjectPropertyScope) -> Int { touch("streamCount"); return 1 }
    func relatedDevices(_ deviceID: AudioDeviceID) -> [AudioDeviceID] { touch("relatedDevices"); return [Self.inputID] }
    func stereoHFPSupported(_ deviceID: AudioDeviceID) -> Bool { touch("stereoHFPSupported"); return true }
    func stereoHFPEnabled(_ deviceID: AudioDeviceID) -> Bool { touch("stereoHFPEnabled"); return true }
    func stereoHFPAllowed(_ deviceID: AudioDeviceID) -> Bool? { touch("stereoHFPAllowed"); return true }
    func isFormatSettable(_ deviceID: AudioDeviceID) -> Bool { touch("isFormatSettable"); return true }

    func currentAudioProfile(_ deviceID: AudioDeviceID) -> UInt32? {
        touch("currentAudioProfile")
        return lock.withLock { profile.rawValue }
    }

    @discardableResult
    func setBluetoothFormat(_ deviceID: AudioDeviceID, format: UInt32) -> OSStatus {
        touch("setBluetoothFormat")
        record("btfo=\(format)")
        if format == BluetoothAudioProperty.formatStereoHFP {
            let (alreadySCO, lowStereo): (Bool, Bool) = lock.withLock {
                if profile == .sco { return (true, false) }
                let forced = forcedLowStereoEngages > 0
                if forced { forcedLowStereoEngages -= 1 }
                return (false, outputRunning || forced)
            }
            if alreadySCO {
                record("btfo=1 ignored (already tsco)")
                return noErr
            }
            linkQueue.asyncAfter(deadline: .now() + scoDelay) { [self] in
                lock.withLock {
                    profile = .sco
                    sampleRate = lowStereo ? 24_000 : 48_000
                    events.append("avcp=tsco")
                }
                fireListeners()
            }
        } else {
            if lock.withLock({ inputRunning }) {
                record("btfo=0 ignored (input IO running)")
                return noErr
            }
            linkQueue.asyncAfter(deadline: .now() + a2dpDelay) { [self] in
                lock.withLock {
                    profile = .a2dp
                    sampleRate = 48_000
                    events.append("avcp=tacl")
                }
                fireListeners()
            }
        }
        return noErr
    }

    func getVirtualMainVolume(_ deviceID: AudioDeviceID) -> Float? { touch("getVirtualMainVolume"); return 0.5 }
    func hasSettableVirtualMainVolume(_ deviceID: AudioDeviceID) -> Bool { touch("hasSettableVirtualMainVolume"); return true }
    func hasSettableVolume(_ deviceID: AudioDeviceID, element: AudioObjectPropertyElement) -> Bool { touch("hasSettableVolume"); return true }
    func getChannelVolume(_ deviceID: AudioDeviceID, element: AudioObjectPropertyElement) -> Float? { touch("getChannelVolume"); return 0.5 }
    func setChannelVolume(_ deviceID: AudioDeviceID, element: AudioObjectPropertyElement, volume: Float) -> OSStatus {
        touch("setChannelVolume")
        return noErr
    }
    func setVirtualMainVolume(_ deviceID: AudioDeviceID, volume: Float) -> OSStatus { touch("setVirtualMainVolume"); return noErr }

    func addPropertyListener(
        objectID: AudioObjectID,
        address: AudioObjectPropertyAddress,
        queue: DispatchQueue,
        block: @escaping @Sendable () -> Void
    ) -> CoreAudioListenerToken? {
        touch("addPropertyListener")
        lock.withLock { listeners.append(block) }
        return nil
    }

    func discoverBluetoothHeadsets() -> [BluetoothHeadsetDevice] {
        touch("discoverBluetoothHeadsets")
        if discoveryDelay > 0 {
            Thread.sleep(forTimeInterval: discoveryDelay)
        }
        return lock.withLock {
            discoveryCount += 1
            return [BluetoothHeadsetDevice(
                outputDeviceID: Self.outputID,
                inputDeviceID: Self.inputID,
                name: "Test AirPods Pro",
                outputUID: "TEST:output",
                transportType: kAudioDeviceTransportTypeBluetooth,
                stereoHFPSupported: true,
                stereoHFPEnabled: true,
                formatSettable: true,
                currentProfileRaw: profile.rawValue,
                nominalSampleRate: sampleRate,
                isOutputRunning: outputRunning,
                isInputRunning: inputRunning,
                isDefaultOutput: true
            )]
        }
    }
}

final class RecordingInputKeeper: InputKeeperControlling, @unchecked Sendable {
    private let hardware: ScriptedHeadsetHardware
    private let lock = NSLock()
    private var holding = false

    var onDeviceDied: (@Sendable (AudioDeviceID) -> Void)?

    init(hardware: ScriptedHeadsetHardware) {
        self.hardware = hardware
    }

    var isHolding: Bool { lock.withLock { holding } }

    func startHolding(inputDeviceID: AudioDeviceID) -> Bool {
        if lock.withLock({ holding }) { return true }
        hardware.record("keeper.start(avcp=\(hardware.profileName))")
        hardware.setInputRunning(true)
        lock.withLock { holding = true }
        return true
    }

    func stopHolding() {
        let wasHolding = lock.withLock {
            let was = holding
            holding = false
            return was
        }
        guard wasHolding else { return }
        hardware.record("keeper.stop")
        hardware.stopInputSoon()
    }
}

@MainActor
final class HighStereoTransitionTests: XCTestCase {
    private var hardware: ScriptedHeadsetHardware!
    private var keeper: RecordingInputKeeper!

    override func setUp() {
        super.setUp()
        hardware = ScriptedHeadsetHardware()
        keeper = RecordingInputKeeper(hardware: hardware)
    }

    private static var fastVolumeConfig: StereoHFPTransitionConfig {
        var config = StereoHFPTransitionConfig.default
        config.fadeOutDuration = 0.01
        config.fadeOutSteps = 2
        config.fadeOutMaxDuration = 0.02
        config.postFadeOutSettle = 0
        config.entryFadeInDuration = 0.01
        config.entryFadeInSteps = 2
        config.entrySettleDelay = 0.05
        config.volumeSyncInterval = 0.01
        config.volumeSyncTimeout = 0.1
        config.rebalanceCheckDelays = []
        return config
    }

    private static var timing: HighStereoTimingConfig {
        var timing = HighStereoTimingConfig.default
        timing.audioPauseRecheckDelay = 0.03
        timing.postEngageRefreshDelays = []
        return timing
    }

    private func makeController(
        micAuthorization: @escaping () -> AVAuthorizationStatus = { .authorized },
        requestMicAccess: @escaping (@escaping @Sendable (Bool) -> Void) -> Void = { _ in },
        instantMic: Bool = true
    ) -> HighStereoController {
        let suite = "HighStereoTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: scratchSuite(suite))!
        addTeardownBlock { defaults.removePersistentDomain(forName: scratchSuite(suite)) }
        let controller = HighStereoController(
            hardware: hardware,
            inputKeeper: keeper,
            defaults: defaults,
            timing: Self.timing,
            volumeConfig: Self.fastVolumeConfig,
            micAuthorization: micAuthorization,
            requestMicAccess: requestMicAccess,
            platformSupported: true,
            integratesWithSystem: false
        )
        // Airband's default; NotchTune ships it off.
        controller.prewarmMic = instantMic
        controller.refreshDevices()
        waitUntil("first device scan") { controller.selectedHeadset != nil }
        return controller
    }

    private func spin(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func index(of event: String, in events: [String], after start: Int = 0) -> Int? {
        events.indices.dropFirst(start).first { events[$0] == event }
    }

    // (a) Apple only upgrades to 48 kHz when output IO is idle at btfo=1.
    func testEngagingWhileAudioPlaysWaitsForPauseThenEngages48k() {
        hardware.setOutputRunning(true)
        let controller = makeController()

        controller.isEnabled = true
        XCTAssertEqual(controller.state, .pendingAudioPause)

        // Listener storms and rescans while music keeps playing must not send btfo=1.
        hardware.fireListeners()
        spin(0.3)
        XCTAssertEqual(controller.state, .pendingAudioPause)
        XCTAssertEqual(hardware.btfoWrites, [])

        hardware.setOutputRunning(false)
        waitUntil("auto-engages once playback pauses") { controller.state == .activeHighStereo }
        XCTAssertEqual(hardware.btfoWrites, [1])
        XCTAssertEqual(hardware.currentSampleRate, 48_000)
        XCTAssertEqual(hardware.callsOnMainThread, [])
    }

    func testEngineRechecksOutputIOOnHardwareQueueBeforeBtfo() {
        let volume = StereoHFPVolumeController(hardware: hardware, config: Self.fastVolumeConfig)
        let engine = HighStereoTransitionEngine(
            hardware: hardware,
            keeper: keeper,
            volume: volume,
            timing: Self.timing,
            queue: DispatchQueue(label: "test.engine")
        )
        // Playback started after the main actor's snapshot said idle.
        hardware.setOutputRunning(true)
        engine.noteRequest(generation: 1)

        let done = expectation(description: "engage outcome")
        engine.engage(
            outputID: ScriptedHeadsetHardware.outputID,
            inputID: ScriptedHeadsetHardware.inputID,
            holdInput: true,
            generation: 1
        ) { outcome in
            XCTAssertEqual(outcome, .outputBusy)
            done.fulfill()
        }
        wait(for: [done], timeout: 2)
        XCTAssertEqual(hardware.btfoWrites, [])
        XCTAssertFalse(keeper.isHolding)
    }

    // (b) A quick OFF -> ON must still run stopHolding + btfo=0, and wait for 'tacl' before btfo=1.
    func testRapidOffOnCompletesReleaseAndWaitsForA2DPBeforeReengaging() {
        hardware.a2dpDelay = 0.15
        let controller = makeController()

        controller.isEnabled = true
        waitUntil("first engage") { controller.state == .activeHighStereo && controller.isKeeperHolding }

        controller.isEnabled = false
        XCTAssertEqual(controller.state, .disabling)
        controller.isEnabled = true

        waitUntil("re-engaged at 48 kHz", timeout: 5) {
            controller.state == .activeHighStereo && controller.isKeeperHolding && self.hardware.btfoWrites == [1, 0, 1]
        }

        let events = hardware.recordedEvents
        XCTAssertFalse(events.contains { $0.contains("ignored") }, "BTAudioHALPlugin would have ignored a write: \(events)")
        guard let firstStart = index(of: "keeper.start(avcp=tsco)", in: events),
              let stop = index(of: "keeper.stop", in: events, after: firstStart),
              let release = index(of: "btfo=0", in: events, after: stop),
              let backToA2DP = index(of: "avcp=tacl", in: events, after: release),
              let reengage = index(of: "btfo=1", in: events, after: backToA2DP),
              let secondStart = index(of: "keeper.start(avcp=tsco)", in: events, after: reengage)
        else {
            return XCTFail("Unexpected transition order: \(events)")
        }
        XCTAssertLessThan(stop, release)
        XCTAssertLessThan(backToA2DP, reengage)
        XCTAssertLessThan(reengage, secondStart)
        XCTAssertEqual(hardware.callsOnMainThread, [])
    }

    // Turning off shows "Turning Off…" (and the menu spinner) until btfo=0 has landed in 'tacl'.
    func testDisableShowsDisablingUntilReleaseFinishes() {
        hardware.a2dpDelay = 0.2
        let controller = makeController()

        controller.isEnabled = true
        XCTAssertEqual(controller.state, .enabling)
        XCTAssertTrue(controller.state.isTransitioning)
        waitUntil("engaged") { controller.state == .activeHighStereo }
        XCTAssertFalse(controller.state.isTransitioning)

        controller.isEnabled = false
        XCTAssertEqual(controller.state, .disabling)
        XCTAssertTrue(controller.state.isTransitioning)
        XCTAssertFalse(controller.state.isActivelyEngaged)

        waitUntil("release finished") { controller.state == .off }
        XCTAssertEqual(hardware.btfoWrites, [1, 0])
        XCTAssertEqual(hardware.profileName, "tacl")
        XCTAssertFalse(controller.state.isTransitioning)
    }

    // (c) InputKeeper must not race BTAudioHALPlugin's async SCO reconfigure.
    func testInputKeeperStartsOnlyAfterProfileReachesSCO() {
        hardware.scoDelay = 0.25
        let controller = makeController()

        controller.isEnabled = true
        XCTAssertEqual(controller.state, .enabling)
        waitUntil("keeper holding") { controller.isKeeperHolding }

        let events = hardware.recordedEvents
        guard let btfo = index(of: "btfo=1", in: events),
              let sco = index(of: "avcp=tsco", in: events),
              let start = events.firstIndex(where: { $0.hasPrefix("keeper.start") })
        else {
            return XCTFail("Unexpected transition order: \(events)")
        }
        XCTAssertLessThan(btfo, sco)
        XCTAssertLessThan(sco, start)
        XCTAssertEqual(events[start], "keeper.start(avcp=tsco)")
        waitUntil("reports High Stereo") { controller.state == .activeHighStereo }
    }

    // Instant Mic switched while the headset is still changing over.
    func testInstantMicTurnedOffWhileEngagingLetsTheMicGo() {
        hardware.scoDelay = 0.25
        let controller = makeController()
        controller.isEnabled = true
        waitUntil("changing over") { self.hardware.btfoWrites == [1] }
        controller.prewarmMic = false

        waitUntil("engaged") { controller.state == .activeHighStereo }
        waitUntil("the mic is let go") { !self.keeper.isHolding && !controller.isKeeperHolding }
        spin(0.2)
        XCTAssertFalse(keeper.isHolding)
    }

    func testInstantMicTurnedOnWhileEngagingStarts() {
        hardware.scoDelay = 0.25
        let controller = makeController(instantMic: false)
        controller.isEnabled = true
        waitUntil("changing over") { self.hardware.btfoWrites == [1] }
        controller.prewarmMic = true

        waitUntil("the mic is held") { self.keeper.isHolding && controller.isKeeperHolding }
        waitUntil("engaged") { controller.state == .activeHighStereo }
    }

    func testChoosingNeverEndsAnIdlePause() {
        let controller = makeController()
        controller.isEnabled = true
        waitUntil("engaged") { controller.state == .activeHighStereo }
        controller.idleTimeout = .fiveMinutes
        controller.checkUserIdle(idleSeconds: 600)
        waitUntil("paused") { controller.state == .paused(.idle) }

        controller.idleTimeout = .never
        waitUntil("engaged again") { controller.state == .activeHighStereo }
        XCTAssertEqual(hardware.btfoWrites, [1, 0, 1])
    }

    func testLandingInLowStereoRecoversOnceWhenOutputIsIdle() {
        hardware.forcedLowStereoEngages = 1
        let controller = makeController()

        controller.isEnabled = true
        waitUntil("recovered to 48 kHz", timeout: 5) {
            controller.state == .activeHighStereo && self.hardware.btfoWrites == [1, 0, 1]
        }
        XCTAssertEqual(hardware.currentSampleRate, 48_000)
        XCTAssertFalse(hardware.recordedEvents.contains { $0.contains("ignored") })
    }

    func testLowStereoRecoveryRunsAtMostOncePerEnable() {
        hardware.forcedLowStereoEngages = 2
        let controller = makeController()

        controller.isEnabled = true
        waitUntil("settles in Low Stereo after one recovery", timeout: 5) {
            controller.state == .activeLowOrDegraded(sampleRate: 24_000) && self.hardware.btfoWrites == [1, 0, 1]
        }
        hardware.fireListeners()
        spin(0.5)
        XCTAssertEqual(hardware.btfoWrites, [1, 0, 1])
    }

    func testListenerStormCoalescesIntoFewScansOffMainThread() {
        hardware.discoveryDelay = 0.05
        let controller = makeController()
        let before = hardware.discoveries

        for _ in 0..<50 {
            hardware.fireListeners()
            controller.refreshDevices()
        }
        spin(0.4)

        // One scan in flight plus one pending rescan.
        XCTAssertLessThanOrEqual(hardware.discoveries - before, 2)
        XCTAssertEqual(hardware.callsOnMainThread, [])
    }

    func testShutdownReleasesSynchronously() {
        let controller = makeController()
        controller.isEnabled = true
        waitUntil("engaged") { controller.state == .activeHighStereo && controller.isKeeperHolding }

        controller.shutdownForTermination()

        let events = hardware.recordedEvents
        XCTAssertEqual(hardware.btfoWrites, [1, 0])
        XCTAssertFalse(keeper.isHolding)
        XCTAssertFalse(events.contains { $0.contains("ignored") }, "\(events)")
    }

    // NotchTune: an engage never asks for the microphone; only turning Instant Mic on does.
    func testEngagingNeverPromptsForTheMicrophone() {
        var requests = 0
        let controller = makeController(
            micAuthorization: { .notDetermined },
            requestMicAccess: { _ in requests += 1 },
            instantMic: false
        )
        controller.isEnabled = true
        waitUntil("engaged") { controller.state == .activeHighStereo }
        XCTAssertEqual(requests, 0)
        XCTAssertFalse(controller.isKeeperHolding)

        controller.prewarmMic = true
        XCTAssertEqual(requests, 1)
        // Still no permission: High Stereo stays, the mic isn't held.
        spin(0.2)
        XCTAssertFalse(keeper.isHolding)
    }

    // NotchTune: off means nothing installed, and turning it off tears down once the release lands.
    func testListenersExistOnlyWhileOn() {
        let controller = makeController()
        XCTAssertFalse(controller.isActive)
        XCTAssertEqual(hardware.btfoWrites, [])

        controller.isEnabled = true
        XCTAssertTrue(controller.isActive)
        waitUntil("engaged") { controller.state == .activeHighStereo }

        controller.isEnabled = false
        XCTAssertTrue(controller.isActive, "stays installed until btfo=0 has landed")
        waitUntil("released and torn down") { controller.state == .off && !controller.isActive }
        XCTAssertEqual(hardware.btfoWrites, [1, 0])
    }

    /// NotchTune crashed (or was force quit) with the AirPods in High Stereo:
    /// the next launch takes them over, so quitting or turning it off still
    /// hands them back.
    private func relaunchAfterACrash(sampleRate: Double = 48_000) -> HighStereoController {
        let suite = "HighStereoTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: scratchSuite(suite))!
        addTeardownBlock { defaults.removePersistentDomain(forName: scratchSuite(suite)) }
        func launch() -> HighStereoController {
            HighStereoController(
                hardware: hardware,
                inputKeeper: keeper,
                defaults: defaults,
                timing: Self.timing,
                volumeConfig: Self.fastVolumeConfig,
                micAuthorization: { .authorized },
                requestMicAccess: { _ in },
                platformSupported: true,
                integratesWithSystem: false
            )
        }
        var crashed: HighStereoController? = launch()
        crashed?.isEnabled = true
        waitUntil("engaged") { crashed?.state == .activeHighStereo }
        crashed = nil
        hardware.leaveInHighStereo(sampleRate: sampleRate)
        return launch()
    }

    func testARelaunchAfterACrashTakesHighStereoOver() {
        let controller = relaunchAfterACrash()
        waitUntil("taken over") { controller.state == .activeHighStereo }
        XCTAssertEqual(hardware.btfoWrites, [1], "no second switch, so no gap in the sound")

        controller.isEnabled = false
        waitUntil("handed back") { controller.state == .off && !controller.isActive }
        XCTAssertEqual(hardware.btfoWrites, [1, 0])
        XCTAssertEqual(hardware.profileName, "tacl")
    }

    func testQuittingAfterARelaunchHandsTheAirPodsBack() {
        let controller = relaunchAfterACrash()
        waitUntil("taken over") { controller.state == .activeHighStereo }
        controller.shutdownForTermination()
        XCTAssertEqual(hardware.btfoWrites, [1, 0])
    }

    /// The same AirPods in another app's call after the crash: not ours.
    func testACallAfterACrashIsLeftAlone() {
        let controller = relaunchAfterACrash(sampleRate: 24_000)
        waitUntil("waiting for the call") { controller.state == .pendingMicReset }
        spin(0.2)
        XCTAssertEqual(hardware.btfoWrites, [1])
    }

    func testUnsupportedPlatformCannotBeTurnedOn() {
        let suite = "HighStereoTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: scratchSuite(suite))!
        addTeardownBlock { defaults.removePersistentDomain(forName: scratchSuite(suite)) }
        defaults.set(true, forKey: "gadgets.highStereo.enabled")
        let controller = HighStereoController(
            hardware: hardware,
            inputKeeper: keeper,
            defaults: defaults,
            platformSupported: false,
            integratesWithSystem: false
        )
        XCTAssertFalse(controller.isEnabled)
        controller.isEnabled = true
        XCTAssertFalse(controller.isEnabled)
        XCTAssertFalse(controller.isActive)
        spin(0.1)
        XCTAssertEqual(hardware.btfoWrites, [])
    }
}
