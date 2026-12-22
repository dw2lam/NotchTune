// Ported from Airband (https://tangled.org/kaeden.codes/airband),
// Sources/Airband/Audio/AirbandController.swift.
// Copyright (c) 2026 Kaeden Murphy. MIT License; see THIRD_PARTY_NOTICES.md.
//
// Changes for NotchTune:
// - No menu bar, updater, Launch at Login, diagnostics menu, device picker or
//   auto-enable-on-connect: NotchTune's Gadgets tab and Settings drive it.
// - Off by default, and so is Instant Mic. The Microphone permission is asked
//   for only when the user turns Instant Mic on, never by an engage.
// - Nothing runs while it's off: CoreAudio listeners, sleep/lock observers and
//   the idle check are installed when it's turned on and removed once the
//   release after turning it off has finished. The idle check only ticks while
//   High Stereo is engaged (or paused for idle), never while just waiting.
// - Gated on Apple silicon and macOS 26+ (Stereo HFP's BTAudioHALPlugin).
// - @Observable instead of ObservableObject; UserDefaults keys are
//   `gadgets.highStereo.*`.

import AppKit
import AVFoundation
import CoreAudio
import CoreGraphics
import Foundation
import Observation

public enum HighStereoState: Equatable, Sendable {
    case off
    case noSupportedDevice
    case enabling
    /// Turned off; btfo=0 and the wait for 'tacl' haven't finished yet.
    case disabling
    case activeHighStereo
    case activeLowOrDegraded(sampleRate: Double)
    /// Another app's mic session holds 'tsco'; High Stereo waits for it to end.
    case pendingMicReset
    /// Output is playing; btfo=1 now would land in 24 kHz Low Stereo, so wait for a pause.
    case pendingAudioPause
    case paused(HighStereoPauseReason)
    /// The headset supports Stereo HFP but BTAudioHALPlugin reports 'shal' = 0
    /// because a Bluetooth keyboard, mouse or controller is connected. Picks
    /// up again on its own once 'shal' returns to 1 (Airband 2026-12-04).
    case blockedByBluetoothHID

    /// CoreAudio/Bluetooth is mid-switch.
    public var isTransitioning: Bool {
        switch self {
        case .enabling, .disabling: return true
        default: return false
        }
    }

    public var isActivelyEngaged: Bool {
        switch self {
        case .enabling, .activeHighStereo, .activeLowOrDegraded:
            return true
        case .off, .disabling, .noSupportedDevice, .pendingMicReset, .pendingAudioPause, .paused,
             .blockedByBluetoothHID:
            return false
        }
    }
}

public enum HighStereoPauseReason: String, Equatable, Sendable {
    case sleep
    case locked
    case idle
}

public enum HighStereoIdleTimeout: Int, CaseIterable, Identifiable, Sendable {
    case never = 0
    case fiveMinutes = 5
    case tenMinutes = 10
    case thirtyMinutes = 30

    public var id: Int { rawValue }
}

/// What the Gadgets tab shows about the headset High Stereo works on.
public struct HighStereoHeadset: Equatable, Sendable {
    public let name: String
    public let sampleRate: Double
    /// 'tacl' (A2DP), 'tsco' (Stereo HFP) and so on.
    public let profile: String
    public let isInSCO: Bool
    public let supportsHighStereo: Bool

    public init(name: String, sampleRate: Double, profile: String, isInSCO: Bool, supportsHighStereo: Bool) {
        self.name = name
        self.sampleRate = sampleRate
        self.profile = profile
        self.isInSCO = isInSCO
        self.supportsHighStereo = supportsHighStereo
    }
}

@MainActor
@Observable
public final class HighStereoController {
    public private(set) var state: HighStereoState = .noSupportedDevice
    public private(set) var isKeeperHolding = false
    public private(set) var micAuthStatus: AVAuthorizationStatus
    /// The headset in use (the first that supports Stereo HFP), if any.
    public var headset: HighStereoHeadset? {
        if let previewHeadset { return previewHeadset }
        return selectedHeadset.map {
            HighStereoHeadset(
                name: $0.name,
                sampleRate: $0.nominalSampleRate,
                profile: BluetoothAudioProfile.fourCCString($0.currentProfileRaw ?? 0),
                isInSCO: $0.isInSCO,
                // The capability, not whether it can switch right now: a
                // Bluetooth keyboard or mouse only blocks it for a while.
                supportsHighStereo: $0.stereoHFPSupported
            )
        }
    }

    @ObservationIgnored private var previewHeadset: HighStereoHeadset?
    @ObservationIgnored private(set) var headsets: [BluetoothHeadsetDevice] = []
    private(set) var selectedHeadset: BluetoothHeadsetDevice?

    /// Keep supported AirPods in 48 kHz High Stereo (Stereo HFP).
    public var isEnabled: Bool {
        didSet {
            if isEnabled && !platformSupported { isEnabled = false }
            if isPreview { return }
            defaults.set(isEnabled, forKey: Keys.isEnabled)
            if isEnabled != oldValue {
                handleToggleChanged()
            }
        }
    }

    /// "Instant Mic": hold a silent zero-stream input IOProc on the AirPods mic.
    public var prewarmMic: Bool {
        didSet {
            if isPreview { return }
            defaults.set(prewarmMic, forKey: Keys.prewarmMic)
            if prewarmMic != oldValue {
                handlePrewarmChanged()
            }
        }
    }

    /// Release High Stereo when the Mac goes to sleep (default on).
    public var pauseOnSleep: Bool {
        didSet {
            defaults.set(pauseOnSleep, forKey: Keys.pauseOnSleep)
            if pauseOnSleep != oldValue { recomputeState() }
        }
    }

    /// Release High Stereo when the screen locks (default off).
    public var pauseOnScreenLock: Bool {
        didSet {
            defaults.set(pauseOnScreenLock, forKey: Keys.pauseOnScreenLock)
            if pauseOnScreenLock != oldValue { recomputeState() }
        }
    }

    public var deferReleaseWhilePlaying: Bool {
        didSet {
            defaults.set(deferReleaseWhilePlaying, forKey: Keys.deferReleaseWhilePlaying)
        }
    }

    public var idleTimeout: HighStereoIdleTimeout {
        didSet {
            defaults.set(idleTimeout.rawValue, forKey: Keys.idleTimeout)
            if idleTimeout == .never, isIdlePaused {
                // The timer that would end this pause is about to stop.
                isIdlePaused = false
                refreshDevices()
            }
            updateIdleTimer()
        }
    }

    enum Keys {
        static let isEnabled = "gadgets.highStereo.enabled"
        static let prewarmMic = "gadgets.highStereo.instantMic"
        static let pauseOnSleep = "gadgets.highStereo.pauseOnSleep"
        static let pauseOnScreenLock = "gadgets.highStereo.pauseOnScreenLock"
        static let deferReleaseWhilePlaying = "gadgets.highStereo.deferReleaseWhilePlaying"
        static let idleTimeout = "gadgets.highStereo.idleMinutes"
        /// The headset's UID while it's engaged; still there at launch after a crash.
        static let engagedDevice = "gadgets.highStereo.engagedDevice"
    }

    /// Stereo HFP's High Stereo exists on Apple silicon Macs running macOS 26 or later.
    public nonisolated static var isPlatformSupported: Bool {
        #if arch(arm64)
        if #available(macOS 26, *) { return true }
        #endif
        return false
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let hardware: BluetoothAudioHardwareProviding
    @ObservationIgnored private let timing: HighStereoTimingConfig
    @ObservationIgnored private let micAuthorization: () -> AVAuthorizationStatus
    @ObservationIgnored private let requestMicAccess: (@escaping @Sendable (Bool) -> Void) -> Void
    @ObservationIgnored private let volumeController: StereoHFPVolumeController
    @ObservationIgnored private let engine: HighStereoTransitionEngine
    @ObservationIgnored private let platformSupported: Bool
    @ObservationIgnored private let integratesWithSystem: Bool
    /// Device scans and listener (re)registration; kept off the engine's queue so a scan never waits behind a transition.
    @ObservationIgnored private let discoveryQueue = DispatchQueue(label: "app.notchtune.highStereo.discovery", qos: .userInitiated)
    @ObservationIgnored private let listenerRegistry: DeviceListenerRegistry

    // Transition bookkeeping (main actor). The engine owns the hardware truth on its queue.
    @ObservationIgnored private var opGeneration: UInt64 = 0
    @ObservationIgnored private var activeBtfoDeviceID: AudioDeviceID = 0 {
        didSet {
            if activeBtfoDeviceID == 0, oldValue != 0 { defaults.removeObject(forKey: Keys.engagedDevice) }
        }
    }
    /// The headset a crashed run left in High Stereo; nothing else will ever
    /// switch it back. Only good for the first scan: after that, 'tsco' is
    /// another app's.
    @ObservationIgnored private var leftEngagedUID: String?
    @ObservationIgnored private var activeInputDeviceID: AudioDeviceID = 0
    @ObservationIgnored private var engageInFlight = false
    @ObservationIgnored private var releasesInFlight = 0
    /// Waiting for another app's mic session to end ('tsco' -> 'tacl') before btfo=1.
    @ObservationIgnored private var pendingDeviceID: AudioDeviceID = 0
    /// Waiting for output playback to stop before btfo=1.
    @ObservationIgnored private var pendingAudioPauseDeviceID: AudioDeviceID = 0
    @ObservationIgnored private var audioPauseRecheck: Task<Void, Never>?
    /// InputKeeper was skipped because 'avcp' hadn't reached 'tsco'; start it once discovery sees 'tsco'.
    @ObservationIgnored private var keeperDeferredUntilSCO = false
    @ObservationIgnored private var lowStereoRecoveryUsed = false
    @ObservationIgnored private var wasBlockedByHID = false
    @ObservationIgnored private var lowStereoLoggedForGeneration: UInt64?

    @ObservationIgnored private var discoveryInFlight = false
    @ObservationIgnored private var discoveryPending = false

    @ObservationIgnored private var isScreenLocked = false
    @ObservationIgnored private var isSleeping = false
    @ObservationIgnored private var isIdlePaused = false

    /// Listeners and observers are installed (the feature is on, or its release is finishing).
    @ObservationIgnored private(set) var isActive = false
    @ObservationIgnored private var idleTimer: Timer?
    @ObservationIgnored private var workspaceObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var distributedObservers: [NSObjectProtocol] = []

    /// - Parameter integratesWithSystem: Pass `false` in tests to skip sleep/lock observers and the idle check.
    public convenience init(defaults: UserDefaults = .standard) {
        self.init(
            hardware: CoreAudioBluetoothHardware.shared,
            inputKeeper: InputKeeper(),
            defaults: defaults
        )
    }

    init(
        hardware: BluetoothAudioHardwareProviding,
        inputKeeper: InputKeeperControlling,
        defaults: UserDefaults,
        timing: HighStereoTimingConfig = .default,
        volumeConfig: StereoHFPTransitionConfig = .default,
        micAuthorization: @escaping () -> AVAuthorizationStatus = { AVCaptureDevice.authorizationStatus(for: .audio) },
        requestMicAccess: @escaping (@escaping @Sendable (Bool) -> Void) -> Void = { done in
            AVCaptureDevice.requestAccess(for: .audio, completionHandler: done)
        },
        platformSupported: Bool = HighStereoController.isPlatformSupported,
        integratesWithSystem: Bool = true
    ) {
        defaults.register(defaults: [
            Keys.isEnabled: false,
            Keys.prewarmMic: false,
            Keys.pauseOnSleep: true,
            Keys.pauseOnScreenLock: false,
            Keys.deferReleaseWhilePlaying: true,
            Keys.idleTimeout: HighStereoIdleTimeout.tenMinutes.rawValue,
        ])

        self.defaults = defaults
        self.hardware = hardware
        self.timing = timing
        self.micAuthorization = micAuthorization
        self.requestMicAccess = requestMicAccess
        self.micAuthStatus = micAuthorization()
        self.platformSupported = platformSupported
        self.integratesWithSystem = integratesWithSystem

        self.isEnabled = platformSupported && defaults.bool(forKey: Keys.isEnabled)
        self.prewarmMic = defaults.bool(forKey: Keys.prewarmMic)
        self.pauseOnSleep = defaults.bool(forKey: Keys.pauseOnSleep)
        self.pauseOnScreenLock = defaults.bool(forKey: Keys.pauseOnScreenLock)
        self.deferReleaseWhilePlaying = defaults.bool(forKey: Keys.deferReleaseWhilePlaying)
        self.idleTimeout = HighStereoIdleTimeout(rawValue: defaults.integer(forKey: Keys.idleTimeout)) ?? .tenMinutes
        self.leftEngagedUID = defaults.string(forKey: Keys.engagedDevice)

        let hwQueue = DispatchQueue(label: "app.notchtune.highStereo.hardwareOps", qos: .userInitiated)
        let volume = StereoHFPVolumeController(hardware: hardware, config: volumeConfig)
        self.volumeController = volume
        self.engine = HighStereoTransitionEngine(
            hardware: hardware,
            keeper: inputKeeper,
            volume: volume,
            timing: timing,
            queue: hwQueue
        )
        self.listenerRegistry = DeviceListenerRegistry(
            hardware: hardware,
            listenerQueue: DispatchQueue(label: "app.notchtune.highStereo.deviceListeners", qos: .userInitiated)
        )

        inputKeeper.onDeviceDied = { [weak self] deadID in
            Task { @MainActor in
                self?.handleInputDeviceDied(deadID)
            }
        }
        listenerRegistry.onChange = { [weak self] in
            Task { @MainActor in
                self?.refreshDevices()
            }
        }

        if isEnabled {
            // Left on last time: listen, and the first scan engages.
            activate()
        }
    }

    /// A controller frozen in one state, for renders and previews: no
    /// listeners, no CoreAudio, and nothing saved.
    public static func preview(
        state: HighStereoState,
        enabled: Bool,
        instantMic: Bool,
        headset: HighStereoHeadset?
    ) -> HighStereoController {
        let suite = "app.notchtune.highStereo.preview.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        let controller = HighStereoController(
            hardware: CoreAudioBluetoothHardware.shared,
            inputKeeper: InputKeeper(),
            defaults: defaults,
            micAuthorization: { .authorized },
            requestMicAccess: { _ in },
            platformSupported: true,
            integratesWithSystem: false
        )
        defaults.removePersistentDomain(forName: suite)
        controller.previewHeadset = headset
        controller.state = state
        // Through a flag that keeps their didSet from engaging anything.
        controller.setPreviewToggles(enabled: enabled, instantMic: instantMic)
        return controller
    }

    @ObservationIgnored private var isPreview = false

    private func setPreviewToggles(enabled: Bool, instantMic: Bool) {
        isPreview = true
        isEnabled = enabled
        prewarmMic = instantMic
    }

    // MARK: - Public Actions

    /// Asks for the Microphone permission (Instant Mic). Called only when the user turns Instant Mic on.
    public func requestMicrophonePermission() {
        requestMicAccess { [weak self] granted in
            Task { @MainActor in
                guard let self else { return }
                self.micAuthStatus = self.micAuthorization()
                HighStereoLog.log("Microphone permission \(granted ? "granted" : "denied")")
                if granted && self.isEnabled && self.prewarmMic && self.activeBtfoDeviceID != 0 && !self.engageInFlight {
                    self.startKeeperForCurrentDevice()
                }
            }
        }
    }

    /// Blocks until InputKeeper is stopped and btfo=0 is sent (after any queued transitions), so
    /// AirPods aren't left in Stereo HFP when the app quits. Safe to call more than once.
    public func shutdownForTermination() {
        guard activeBtfoDeviceID != 0 || isKeeperHolding || engageInFlight || releasesInFlight > 0 else { return }
        HighStereoLog.log("App terminating; cleaning up Stereo HFP")
        bumpGeneration()
        cancelAudioPauseRecheck()
        let inputID = activeInputDeviceID
        activeBtfoDeviceID = 0
        activeInputDeviceID = 0
        engageInFlight = false
        engine.shutdownSynchronously(inputID: inputID)
        volumeController.reset()
    }

    // MARK: - Activation

    /// Installs the CoreAudio listeners and sleep/lock observers while the feature is on.
    private func activate() {
        guard !isActive else { return }
        isActive = true
        let registry = listenerRegistry
        discoveryQueue.async {
            registry.installSystemListeners()
        }
        if integratesWithSystem {
            installLifecycleObservers()
        }
        // Engage at once on a headset an earlier scan found; the fresh scan catches up with any change.
        engageIfPossible()
        refreshDevices()
    }

    /// Removes everything `activate` installed, once it's off and nothing is in flight.
    private func deactivateIfSettled() {
        guard isActive, !isEnabled, releasesInFlight == 0, activeBtfoDeviceID == 0 else { return }
        isActive = false
        let registry = listenerRegistry
        discoveryQueue.async {
            registry.removeAll()
        }
        let ws = NSWorkspace.shared.notificationCenter
        workspaceObservers.forEach { ws.removeObserver($0) }
        workspaceObservers.removeAll()
        let dnc = DistributedNotificationCenter.default()
        distributedObservers.forEach { dnc.removeObserver($0) }
        distributedObservers.removeAll()
        updateIdleTimer()
    }

    // MARK: - Device Discovery

    /// Schedules a device scan off the main thread and publishes the result on the main actor.
    /// Bursts collapse to at most one scan in flight plus one pending rescan.
    public func refreshDevices() {
        if discoveryInFlight {
            discoveryPending = true
            return
        }
        discoveryInFlight = true

        let hw = hardware
        let registry = listenerRegistry
        let observes = isActive
        discoveryQueue.async { [weak self] in
            let discovered = autoreleasepool {
                let found = hw.discoverBluetoothHeadsets()
                if observes {
                    registry.observe(Self.resolveSelection(in: found))
                }
                return found
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.finishDiscovery(discovered)
                }
            }
        }
    }

    private nonisolated static func resolveSelection(in discovered: [BluetoothHeadsetDevice]) -> BluetoothHeadsetDevice? {
        // `discoverBluetoothHeadsets` sorts Stereo HFP-capable and default-output devices first.
        discovered.first
    }

    private func finishDiscovery(_ discovered: [BluetoothHeadsetDevice]) {
        discoveryInFlight = false
        applyDiscovery(discovered)
        if leftEngagedUID != nil, activeBtfoDeviceID == 0 { defaults.removeObject(forKey: Keys.engagedDevice) }
        leftEngagedUID = nil
        if discoveryPending {
            discoveryPending = false
            refreshDevices()
        }
    }

    private func applyDiscovery(_ discovered: [BluetoothHeadsetDevice]) {
        headsets = discovered
        let selected = Self.resolveSelection(in: discovered)
        if selected != selectedHeadset {
            selectedHeadset = selected
        }
        let auth = micAuthorization()
        if auth != micAuthStatus { micAuthStatus = auth }

        // Clean up if our previously active btfo device disappeared
        if activeBtfoDeviceID != 0 && !discovered.contains(where: { $0.outputDeviceID == activeBtfoDeviceID }) {
            HighStereoLog.log("Active Stereo HFP device \(activeBtfoDeviceID) disconnected")
            let goneID = activeBtfoDeviceID
            bumpGeneration()
            activeBtfoDeviceID = 0
            activeInputDeviceID = 0
            engageInFlight = false
            isKeeperHolding = false
            engine.forget(outputID: goneID)
        }

        handleHIDBlocking()

        guard isEnabled, !isPausedForSystemEvent,
              let headset = selectedHeadset, headset.canUseStereoHFP
        else {
            recomputeState()
            return
        }
        let outputID = headset.outputDeviceID

        // Another app's mic session holds 'tsco'; btfo=1 waits until it drops back to A2DP ('tacl').
        if pendingDeviceID == outputID {
            if headset.isInA2DP {
                HighStereoLog.log("Mic went idle (returned to A2DP); applying pending btfo=1 on \(headset.name)")
                pendingDeviceID = 0
                engage(headset: headset)
            } else {
                recomputeState()
            }
            return
        }

        // Output was playing; engage once DeviceIsRunningSomewhere reports it idle.
        if pendingAudioPauseDeviceID == outputID {
            if headset.isOutputRunning {
                cancelAudioPauseRecheck()
            } else {
                scheduleAudioPauseRecheck()
            }
            recomputeState()
            return
        }

        if activeBtfoDeviceID != outputID {
            // Idle, or a different headset became the first choice.
            engage(headset: headset)
            return
        }

        if keeperDeferredUntilSCO && headset.isInSCO && !engageInFlight {
            keeperDeferredUntilSCO = false
            if prewarmMic {
                startKeeperForCurrentDevice()
            }
        }

        recoverFromLowStereoIfNeeded(headset)
        recomputeState()
    }

    // MARK: - Core State Machine

    private var isPausedForSystemEvent: Bool {
        (pauseOnSleep && isSleeping) || (pauseOnScreenLock && isScreenLocked) || isIdlePaused
    }

    private func handleToggleChanged() {
        isIdlePaused = false
        pendingDeviceID = 0
        pendingAudioPauseDeviceID = 0
        cancelAudioPauseRecheck()
        if isEnabled {
            lowStereoRecoveryUsed = false
            if isActive {
                engageIfPossible()
            } else {
                activate()
            }
        } else {
            disengage(reason: "manual toggle off")
            deactivateIfSettled()
        }
    }

    private func handlePrewarmChanged() {
        if prewarmMic && micAuthorization() == .notDetermined {
            // The one place NotchTune asks for the microphone: the user just turned Instant Mic on.
            requestMicrophonePermission()
        }
        guard isEnabled, activeBtfoDeviceID != 0, !engageInFlight else { return }
        if prewarmMic {
            startKeeperForCurrentDevice()
        } else {
            stopKeeper()
        }
    }

    private func stopKeeper() {
        keeperDeferredUntilSCO = false
        engine.stopKeeper { [weak self] in
            Self.onMain { self?.isKeeperHolding = false }
        }
    }

    private func engageIfPossible() {
        guard isEnabled, !isPausedForSystemEvent,
              let headset = selectedHeadset, headset.canUseStereoHFP
        else {
            recomputeState()
            return
        }
        engage(headset: headset)
    }

    private func engage(headset: BluetoothHeadsetDevice) {
        let outputID = headset.outputDeviceID
        guard outputID != 0, headset.canUseStereoHFP else {
            recomputeState()
            return
        }

        // Already engaged (or engaging) on this device
        if activeBtfoDeviceID == outputID {
            if !engageInFlight && prewarmMic && !isKeeperHolding && headset.isInSCO {
                startKeeperForCurrentDevice()
            }
            recomputeState()
            return
        }

        // Release any previous device first; the engine runs the release before this engage.
        if activeBtfoDeviceID != 0 {
            disengage(reason: "switching devices")
        }

        let takesOver = headset.isHighStereo && leftEngagedUID == headset.outputUID

        // Apple only upgrades to 48 kHz High Stereo when output IO is idle at btfo=1
        // (BTUnifiedAudioDevice::SetFormat checks the virtual output device's IO count).
        if headset.isOutputRunning, !takesOver {
            if pendingAudioPauseDeviceID != outputID {
                HighStereoLog.log(
                    "Audio is playing on \(headset.name); waiting for playback to pause before btfo=1 so it lands in 48 kHz instead of 24 kHz"
                )
            }
            pendingAudioPauseDeviceID = outputID
            recomputeState()
            return
        }

        pendingDeviceID = 0
        pendingAudioPauseDeviceID = 0
        cancelAudioPauseRecheck()

        let gen = bumpGeneration()
        let inputID = headset.inputDeviceID ?? 0
        activeBtfoDeviceID = outputID
        activeInputDeviceID = inputID
        defaults.set(headset.outputUID, forKey: Keys.engagedDevice)
        engageInFlight = true
        keeperDeferredUntilSCO = false
        state = .enabling

        let micAuth = micAuthorization()
        if micAuth != micAuthStatus { micAuthStatus = micAuth }
        // Never prompts here: only the Instant Mic switch asks for the microphone.
        let holdInput = prewarmMic && inputID != 0 && micAuth == .authorized

        HighStereoLog.log("Engaging High Stereo HFP on \(headset.name) (output=\(outputID), input=\(inputID))")

        engine.engage(
            outputID: outputID, inputID: inputID, holdInput: holdInput, takesOver: takesOver, generation: gen
        ) { [weak self] outcome in
            Self.onMain {
                self?.handleEngageOutcome(outcome, outputID: outputID, generation: gen, wantedKeeper: holdInput)
            }
        }
    }

    private func handleEngageOutcome(
        _ outcome: HighStereoEngageOutcome,
        outputID: AudioDeviceID,
        generation gen: UInt64,
        wantedKeeper: Bool
    ) {
        guard gen == opGeneration, activeBtfoDeviceID == outputID else { return }
        engageInFlight = false

        switch outcome {
        case .engaged(let keeperHolding, let reachedSCO):
            isKeeperHolding = keeperHolding
            keeperDeferredUntilSCO = prewarmMic && !reachedSCO
            // Instant Mic was switched while the headset changed over.
            if keeperHolding, !prewarmMic {
                stopKeeper()
            } else if prewarmMic, !wantedKeeper, reachedSCO {
                startKeeperForCurrentDevice()
            }
            refreshDevices()
            for delay in timing.postEngageRefreshDelays {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.opGeneration == gen else { return }
                        self.refreshDevices()
                    }
                }
            }
        case .outputBusy:
            activeBtfoDeviceID = 0
            activeInputDeviceID = 0
            pendingAudioPauseDeviceID = outputID
            refreshDevices()
        case .waitingForA2DP:
            activeBtfoDeviceID = 0
            activeInputDeviceID = 0
            pendingDeviceID = outputID
            HighStereoLog.log("Device \(outputID) is already in SCO; waiting for A2DP before setting btfo=1")
            refreshDevices()
        case .failed(let status):
            activeBtfoDeviceID = 0
            activeInputDeviceID = 0
            HighStereoLog.log("Engaging High Stereo on device \(outputID) failed (\(status))")
        case .cancelled:
            break
        }
        recomputeState()
    }

    private func disengage(reason: String) {
        bumpGeneration()
        pendingDeviceID = 0
        pendingAudioPauseDeviceID = 0
        cancelAudioPauseRecheck()
        keeperDeferredUntilSCO = false
        engageInFlight = false
        isKeeperHolding = false

        let outputID = activeBtfoDeviceID
        let inputID = activeInputDeviceID
        activeBtfoDeviceID = 0
        activeInputDeviceID = 0

        guard outputID != 0 else {
            engine.stopKeeper {}
            recomputeState()
            return
        }

        HighStereoLog.log("Disengaging High Stereo HFP on device \(outputID) (\(reason))")
        releasesInFlight += 1
        engine.release(outputID: outputID, inputID: inputID, reason: reason) { [weak self] in
            Self.onMain {
                guard let self else { return }
                self.releasesInFlight -= 1
                self.refreshDevices()
                self.deactivateIfSettled()
            }
        }
        recomputeState()
    }

    private func startKeeperForCurrentDevice() {
        let outputID = activeBtfoDeviceID
        guard outputID != 0, let inputID = selectedHeadset?.inputDeviceID, inputID != 0 else {
            return
        }
        let auth = micAuthorization()
        if auth != micAuthStatus { micAuthStatus = auth }
        switch auth {
        case .authorized:
            let gen = opGeneration
            engine.startKeeper(outputID: outputID, inputID: inputID) { [weak self] held in
                Self.onMain {
                    guard let self, self.opGeneration == gen else { return }
                    self.isKeeperHolding = held
                }
            }
        case .notDetermined, .denied, .restricted:
            HighStereoLog.log("InputKeeper skipped: microphone permission not granted (btfo=1 still active)")
            isKeeperHolding = false
        @unknown default:
            break
        }
    }

    private func handleInputDeviceDied(_ deadID: AudioDeviceID) {
        isKeeperHolding = false
        if activeBtfoDeviceID != 0, activeInputDeviceID == deadID {
            disengage(reason: "input device died")
        } else {
            refreshDevices()
        }
    }

    // MARK: - Output-idle gating and 24 kHz recovery

    private func scheduleAudioPauseRecheck() {
        guard audioPauseRecheck == nil else { return }
        let delay = timing.audioPauseRecheckDelay
        audioPauseRecheck = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            self.audioPauseRecheck = nil
            guard self.isEnabled, !self.isPausedForSystemEvent,
                  let headset = self.selectedHeadset,
                  headset.outputDeviceID == self.pendingAudioPauseDeviceID,
                  !headset.isOutputRunning
            else { return }
            // The engine re-checks output IO on its queue right before btfo=1.
            HighStereoLog.log("Playback paused on \(headset.name); engaging 48 kHz High Stereo")
            self.engage(headset: headset)
        }
    }

    private func cancelAudioPauseRecheck() {
        audioPauseRecheck?.cancel()
        audioPauseRecheck = nil
    }

    /// If btfo=1 still landed in 24 kHz Low Stereo (output started between our check and Apple's),
    /// cycle once per enable: release -> wait for 'tacl' -> re-engage while output is idle.
    private func recoverFromLowStereoIfNeeded(_ headset: BluetoothHeadsetDevice) {
        guard headset.isLowStereo, !engageInFlight, releasesInFlight == 0 else { return }

        if lowStereoLoggedForGeneration != opGeneration {
            lowStereoLoggedForGeneration = opGeneration
            HighStereoLog.log(
                "\(headset.name) settled in \(headset.formattedSampleRate) Low Stereo, not 48 kHz: BTAudioHALPlugin skips the High Stereo upgrade when output IO is running at btfo=1"
                    + (lowStereoRecoveryUsed ? "; automatic recovery already used this session" : "")
            )
        }
        guard !lowStereoRecoveryUsed else { return }
        if headset.isOutputRunning {
            return
        }
        lowStereoRecoveryUsed = true
        HighStereoLog.log("Output is idle; cycling btfo 1 -> 0 -> 1 on \(headset.name) to recover 48 kHz")
        disengage(reason: "recovering from 24 kHz Low Stereo")
        engage(headset: headset)
    }

    // MARK: - Bluetooth HID blocking

    /// A connected Bluetooth keyboard or mouse clears 'shal'. Release Stereo
    /// HFP while blocked, so the next scan after 'shal' returns to 1 runs a
    /// clean engage (Airband 2026-12-04).
    private func handleHIDBlocking() {
        let headset = selectedHeadset
        let blocked = headset?.isBlockedByHID ?? false
        if blocked != wasBlockedByHID {
            wasBlockedByHID = blocked
            if let headset {
                HighStereoLog.log(
                    blocked
                        ? "Stereo HFP blocked on \(headset.name): a Bluetooth keyboard/mouse is connected (shal=0)"
                        : "Stereo HFP allowed again on \(headset.name) (shal=1)"
                )
            }
            if !blocked { lowStereoRecoveryUsed = false }
        }
        if blocked, isEnabled,
           activeBtfoDeviceID != 0 || pendingDeviceID != 0 || pendingAudioPauseDeviceID != 0 {
            disengage(reason: "Stereo HFP blocked by Bluetooth HID")
        }
    }

    private func recomputeState() {
        let next = computeState()
        if next != state { state = next }
        updateIdleTimer()
    }

    private func computeState() -> HighStereoState {
        if let headset = selectedHeadset, headset.isBlockedByHID {
            return .blockedByBluetoothHID
        }
        guard let headset = selectedHeadset, headset.canUseStereoHFP else {
            return .noSupportedDevice
        }
        if !isEnabled {
            return releasesInFlight > 0 ? .disabling : .off
        }
        if pauseOnSleep && isSleeping {
            return .paused(.sleep)
        }
        if pauseOnScreenLock && isScreenLocked {
            return .paused(.locked)
        }
        if isIdlePaused {
            return .paused(.idle)
        }
        if pendingDeviceID == headset.outputDeviceID {
            return .pendingMicReset
        }
        if pendingAudioPauseDeviceID == headset.outputDeviceID {
            return .pendingAudioPause
        }
        if activeBtfoDeviceID == headset.outputDeviceID {
            if engageInFlight {
                return .enabling
            } else if headset.isHighStereo {
                return .activeHighStereo
            } else if headset.isInSCO {
                return .activeLowOrDegraded(sampleRate: headset.nominalSampleRate)
            }
            return .enabling
        }
        return releasesInFlight > 0 ? .enabling : .off
    }

    @discardableResult
    private func bumpGeneration() -> UInt64 {
        opGeneration &+= 1
        engine.noteRequest(generation: opGeneration)
        return opGeneration
    }

    /// Hops to the main actor in FIFO order, so engine completions apply in the order the engine ran them.
    private nonisolated static func onMain(_ body: @escaping @MainActor () -> Void) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated(body)
        }
    }

    // MARK: - Lifecycle

    private func installLifecycleObservers() {
        let ws = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(
            ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.isSleeping = true
                    if self.pauseOnSleep && self.activeBtfoDeviceID != 0 {
                        self.disengage(reason: "system sleep")
                    } else {
                        self.recomputeState()
                    }
                }
            }
        )
        workspaceObservers.append(
            ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.isSleeping = false
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    // Device IDs can change across sleep; the fresh scan re-engages if enabled.
                    self.refreshDevices()
                }
            }
        )

        let dnc = DistributedNotificationCenter.default()
        distributedObservers.append(
            dnc.addObserver(forName: NSNotification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.isScreenLocked = true
                    if self.pauseOnScreenLock && self.activeBtfoDeviceID != 0 {
                        self.disengage(reason: "screen locked")
                    } else {
                        self.recomputeState()
                    }
                }
            }
        )
        distributedObservers.append(
            dnc.addObserver(forName: NSNotification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.isScreenLocked = false
                    self.isIdlePaused = false
                    self.refreshDevices()
                }
            }
        )
    }

    /// The idle check ticks only while it can matter: on, with an idle timeout, and High Stereo engaged
    /// (to release it) or paused for idle (to bring it back when the user returns).
    private func updateIdleTimer() {
        let needed = integratesWithSystem && isActive && isEnabled && idleTimeout != .never
            && (activeBtfoDeviceID != 0 || isIdlePaused)
        if needed, idleTimer == nil {
            let timer = Timer(timeInterval: 15.0, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.checkUserIdle(idleSeconds: self.currentUserIdleSeconds())
                }
            }
            timer.tolerance = 5
            RunLoop.main.add(timer, forMode: .common)
            idleTimer = timer
        } else if !needed, let timer = idleTimer {
            timer.invalidate()
            idleTimer = nil
        }
    }

    func checkUserIdle(idleSeconds: TimeInterval) {
        guard isEnabled, idleTimeout != .never else {
            if isIdlePaused {
                isIdlePaused = false
                refreshDevices()
            }
            return
        }

        let limitSeconds = Double(idleTimeout.rawValue * 60)

        if idleSeconds >= limitSeconds {
            guard activeBtfoDeviceID != 0 else { return }
            if deferReleaseWhilePlaying,
               let headset = selectedHeadset,
               headset.isOutputRunning {
                HighStereoLog.log("Idle timeout reached, deferring Stereo HFP release while audio is playing")
                return
            }
            isIdlePaused = true
            disengage(reason: "user idle \(idleTimeout.rawValue) min")
        } else if isIdlePaused && idleSeconds < 30.0 {
            HighStereoLog.log("User activity resumed; re-engaging High Stereo HFP")
            isIdlePaused = false
            refreshDevices()
        }
    }

    private func currentUserIdleSeconds() -> TimeInterval {
        let events: [CGEventType] = [
            .keyDown,
            .mouseMoved,
            .leftMouseDown,
            .rightMouseDown,
            .scrollWheel,
            .flagsChanged,
        ]
        var minSeconds = TimeInterval.greatestFiniteMagnitude
        for type in events {
            let secs = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: type)
            if secs < minSeconds {
                minSeconds = secs
            }
        }
        return minSeconds == .greatestFiniteMagnitude ? 0 : minSeconds
    }
}

/// CoreAudio property listeners that trigger rescans. Confined to the controller's discovery queue,
/// since adding and removing listeners are blocking CoreAudio calls.
private final class DeviceListenerRegistry: @unchecked Sendable {
    private let hardware: BluetoothAudioHardwareProviding
    private let listenerQueue: DispatchQueue
    /// Set once on the main actor before any listener is installed.
    var onChange: (@Sendable () -> Void)?

    private var systemListeners: [CoreAudioListenerToken] = []
    private var deviceListeners: [CoreAudioListenerToken] = []
    private var observedOutputID: AudioDeviceID = 0
    private var observedInputID: AudioDeviceID = 0

    init(hardware: BluetoothAudioHardwareProviding, listenerQueue: DispatchQueue) {
        self.hardware = hardware
        self.listenerQueue = listenerQueue
    }

    func installSystemListeners() {
        guard systemListeners.isEmpty else { return }
        let sysObj = AudioObjectID(kAudioObjectSystemObject)
        for sel in [
            kAudioHardwarePropertyDevices,
            kAudioHardwarePropertyDefaultOutputDevice,
            kAudioHardwarePropertyDefaultInputDevice,
        ] {
            if let token = addListener(objectID: sysObj, selector: sel) {
                systemListeners.append(token)
            }
        }
    }

    func removeAll() {
        systemListeners.forEach { $0.invalidate() }
        systemListeners.removeAll()
        deviceListeners.forEach { $0.invalidate() }
        deviceListeners.removeAll()
        observedOutputID = 0
        observedInputID = 0
    }

    func observe(_ headset: BluetoothHeadsetDevice?) {
        let outID = headset?.outputDeviceID ?? 0
        let inID = headset?.inputDeviceID ?? 0
        if outID == observedOutputID && inID == observedInputID {
            return
        }

        deviceListeners.forEach { $0.invalidate() }
        deviceListeners.removeAll()
        observedOutputID = outID
        observedInputID = inID

        if outID != 0 {
            for sel in [
                BluetoothAudioProperty.currentAudioProfile,
                BluetoothAudioProperty.stereoHFPSupported,
                BluetoothAudioProperty.stereoHFPAllowed,
                BluetoothAudioProperty.stereoHFPEnabled,
                kAudioDevicePropertyNominalSampleRate,
                kAudioDevicePropertyDeviceIsRunningSomewhere,
                kAudioDevicePropertyDeviceIsAlive,
            ] {
                if let token = addListener(objectID: outID, selector: sel) {
                    deviceListeners.append(token)
                }
            }
        }

        if inID != 0 && inID != outID,
           let token = addListener(objectID: inID, selector: kAudioDevicePropertyDeviceIsRunningSomewhere) {
            deviceListeners.append(token)
        }
    }

    private func addListener(objectID: AudioObjectID, selector: AudioObjectPropertySelector) -> CoreAudioListenerToken? {
        let address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        return hardware.addPropertyListener(objectID: objectID, address: address, queue: listenerQueue) { [weak self] in
            self?.onChange?()
        }
    }
}
