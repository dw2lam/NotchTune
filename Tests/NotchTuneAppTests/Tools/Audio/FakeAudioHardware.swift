import CoreAudio
import Foundation
import Observation
@testable import NotchTuneApp

/// Speakers, headphones and mics that exist only in memory.
final class FakeAudioHardware: AudioHardware, @unchecked Sendable {
    struct Mic {
        var controls: [MicControl]
        /// Controls that accept a write and ignore it.
        var ignoresWrites = false
        /// How many more writes it turns down.
        var refusals = 0
    }

    struct World {
        var outputs: [AudioDevice] = [.speakers, .headphones]
        var inputs: [AudioDevice] = [.builtInMic, .headsetMic]
        var outputUID: String? = AudioDevice.speakers.uid
        var inputUID: String? = AudioDevice.builtInMic.uid
        var volumes: [String: Double] = [AudioDevice.speakers.uid: 0.6, AudioDevice.headphones.uid: 0.4]
        var mutes: [String: Bool] = [AudioDevice.speakers.uid: false]
        var mics: [String: Mic] = [
            AudioDevice.builtInMic.uid: Mic(controls: [
                MicControl(kind: .mute, element: 0, value: 0), MicControl(kind: .gain, element: 0, value: 0.27),
            ]),
            AudioDevice.headsetMic.uid: Mic(controls: [
                MicControl(kind: .gain, element: 1, value: 0.8), MicControl(kind: .gain, element: 2, value: 0.75),
            ]),
        ]
        var processes: [AudioProcess] = []
        var access = AudioCaptureAccess.granted
        var answer = AudioCaptureAccess.granted
        var enginesWork = true
        /// Makes building one wait, as a busy audio daemon does.
        var engineGate: DispatchSemaphore?
        var buildsStarted = 0
        /// Every change made, in order.
        var log: [String] = []
        var requests = 0
        var engines: [FakeEngine] = []
        var observers: [ObjectIdentifier: (topics: Set<AudioTopic>, handler: @Sendable () -> Void)] = [:]
    }

    let world = LockedBox(World())
    let supportsEngines: Bool

    init(supportsEngines: Bool = true) { self.supportsEngines = supportsEngines }

    subscript<T>(_ path: WritableKeyPath<World, T>) -> T {
        get { world.withLock { $0[keyPath: path] } }
        set { world.withLock { $0[keyPath: path] = newValue } }
    }

    /// Everything someone listens to.
    var watched: Set<AudioTopic> { self[\.observers].values.reduce(into: []) { $0.formUnion($1.topics) } }
    var runningEngines: [FakeEngine] { self[\.engines].filter { !$0.isStopped } }

    /// Changes something and tells whoever watches it.
    func change(_ topic: AudioTopic, _ body: (inout World) -> Void) {
        let handlers = world.withLock { world in
            body(&world)
            return world.observers.values.filter { $0.topics.contains(topic) }.map(\.handler)
        }
        for handler in handlers { handler() }
    }

    func readState() -> AudioState {
        world.withLock { world in
            var state = AudioState(outputs: world.outputs, inputs: world.inputs, outputUID: world.outputUID, inputUID: world.inputUID)
            if let uid = world.outputUID { state.outputLevel = AudioLevel(volume: world.volumes[uid], isMuted: world.mutes[uid]) }
            if let uid = world.inputUID, let mic = world.mics[uid] {
                state.inputLevel = AudioLevel(
                    volume: mic.controls.first { $0.kind == .gain }.map { Double($0.value) },
                    isMuted: mic.controls.first { $0.kind == .mute }.map { $0.value != 0 })
            }
            return state
        }
    }

    func use(_ device: AudioDevice, as direction: AudioDirection) -> Bool {
        world.withLock { world in
            let isThere = (direction == .output ? world.outputs : world.inputs).contains(device)
            guard isThere else { return false }
            if direction == .output { world.outputUID = device.uid } else { world.inputUID = device.uid }
            world.log.append("use \(device.uid)")
            return true
        }
    }

    func level(of device: AudioDevice, _ direction: AudioDirection) -> AudioLevel {
        world.withLock { AudioLevel(volume: $0.volumes[device.uid], isMuted: $0.mutes[device.uid]) }
    }

    func setVolume(_ volume: Double, of device: AudioDevice, _ direction: AudioDirection) -> Bool {
        world.withLock {
            $0.volumes[device.uid] = volume
            $0.log.append("volume \(device.uid) \(volume)")
        }
        return true
    }

    func setMuted(_ muted: Bool, of device: AudioDevice, _ direction: AudioDirection) -> Bool {
        world.withLock {
            $0.mutes[device.uid] = muted
            $0.log.append("mute \(device.uid) \(muted)")
        }
        return true
    }

    func micControls(of device: AudioDevice) -> [MicControl] {
        world.withLock { $0.mics[device.uid]?.controls ?? [] }
    }

    func write(_ control: MicControl, to device: AudioDevice) -> Bool {
        world.withLock { world in
            guard let mic = world.mics[device.uid],
                  let index = mic.controls.firstIndex(where: { $0.kind == control.kind && $0.element == control.element })
            else { return false }
            if mic.refusals > 0 {
                world.mics[device.uid]?.refusals -= 1
                return false
            }
            if !mic.ignoresWrites { world.mics[device.uid]?.controls[index].value = control.value }
            return true
        }
    }

    final class Observation: AudioObservation, @unchecked Sendable {
        weak var hardware: FakeAudioHardware?
        init(_ hardware: FakeAudioHardware) { self.hardware = hardware }
        func cancel() { hardware?.world.withLock { $0.observers[ObjectIdentifier(self)] = nil } }
        deinit { cancel() }
    }

    func observe(_ topics: Set<AudioTopic>, _ handler: @escaping @Sendable () -> Void) -> any AudioObservation {
        let observation = Observation(self)
        world.withLock { $0.observers[ObjectIdentifier(observation)] = (topics, handler) }
        return observation
    }

    func processes() -> [AudioProcess] { self[\.processes] }
    func captureAccess() -> AudioCaptureAccess { self[\.access] }

    func requestCaptureAccess(_ done: @escaping @Sendable (AudioCaptureAccess) -> Void) {
        let answer = world.withLock { world in
            world.requests += 1
            world.access = world.answer
            return world.answer
        }
        done(answer)
    }

    func makeEngine(
        _ path: AudioEnginePath, gain: Float, compensation: Float, onInvalidated: @escaping @Sendable () -> Void
    ) -> (any AudioEngine)? {
        world.withLock { world in
            world.buildsStarted += 1
            return world.engineGate
        }?.wait()
        return world.withLock { world in
            guard world.enginesWork else { return nil }
            let engine = FakeEngine(path, gain: gain, compensation: compensation, onInvalidated: onInvalidated)
            world.engines.append(engine)
            return engine
        }
    }
}

final class FakeEngine: AudioEngine, @unchecked Sendable {
    let path: AudioEnginePath
    let firstGain: Float
    private let invalidate: @Sendable () -> Void
    private let state: LockedBox<(gain: Float, compensation: Float, cycles: UInt64, signal: UInt64, stopped: Bool)>
    /// Counts up at every look, like one that is playing.
    let isHealthy = LockedBox(true)
    let hearsSound = LockedBox(true)

    init(_ path: AudioEnginePath, gain: Float, compensation: Float, onInvalidated: @escaping @Sendable () -> Void) {
        self.path = path
        firstGain = gain
        invalidate = onInvalidated
        state = LockedBox((gain, compensation, 0, 0, false))
    }

    var gain: Float { state.withLock { $0.gain } }
    var compensation: Float { state.withLock { $0.compensation } }
    var isStopped: Bool { state.withLock { $0.stopped } }

    func setGain(_ gain: Float) { state.withLock { $0.gain = gain } }
    func setCompensation(_ compensation: Float) { state.withLock { $0.compensation = compensation } }

    var cycles: UInt64 {
        let step: UInt64 = isHealthy.withLock { $0 } ? 1 : 0
        let hears = hearsSound.withLock { $0 }
        return state.withLock {
            $0.cycles += step
            if hears { $0.signal += step }
            return $0.cycles
        }
    }

    var signalCycles: UInt64 { state.withLock { $0.signal } }
    func stop() { state.withLock { $0.stopped = true } }

    /// The output changed under it.
    func outputChanged() {
        stop()
        invalidate()
    }
}

extension AudioDevice {
    static let speakers = AudioDevice(uid: "speakers", object: 1, name: "MacBook Pro Speakers", transport: .builtIn)
    static let headphones = AudioDevice(uid: "airpods", object: 2, name: "AirPods Pro", transport: .bluetooth, isHeadphones: true)
    static let display = AudioDevice(uid: "display", object: 3, name: "Studio Display", transport: .display)
    static let builtInMic = AudioDevice(uid: "mic", object: 11, name: "MacBook Pro Microphone", transport: .builtIn)
    static let headsetMic = AudioDevice(uid: "headset", object: 12, name: "USB Headset", transport: .usb)
    static let iPhoneMic = AudioDevice(uid: "iphone", object: 13, name: "iPhone Microphone", transport: .iPhone)
    static let loopback = AudioDevice(uid: "loopback", object: 14, name: "Loopback", transport: .virtual)
}

/// Shortcuts that take no real keys.
@MainActor
func fakeShortcuts() -> ToolShortcutCenter {
    ToolShortcutCenter(registrar: .init(register: { _, number in OpaquePointer(bitPattern: UInt(number)) }, unregister: { _ in }))
}

@MainActor
func audioContext(_ defaults: UserDefaults, isTrusted: LockedBox<Bool> = LockedBox(true)) -> ToolContext {
    ToolContext(
        store: ToolFeatureStore(defaults: defaults),
        permissions: PermissionCenter(probe: PermissionProbe(
            // As on a real Mac, only the audio permission can't be read here.
            // Nothing is ever missing, so nothing is ever asked for.
            status: { kind in
                switch kind {
                case .audioCapture: .whenUsed
                case .accessibility: isTrusted.withLock { $0 } ? .allowed : .denied
                default: .allowed
                }
            },
            notifications: { .allowed })))
}

@MainActor
func audioHub(_ hardware: FakeAudioHardware) -> AudioHub {
    let hub = AudioHub(hardware: hardware)
    hub.settleDelay = .zero
    hub.levelHold = .zero
    return hub
}

/// Defaults of their own for an async test.
@MainActor
func withAudioDefaults(_ body: @MainActor (UserDefaults) async throws -> Void) async rethrows {
    let name = "notchtune.tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: scratchSuite(name))!
    defer { defaults.removePersistentDomain(forName: scratchSuite(name)) }
    try await body(defaults)
}

/// Whether a view that reads this is drawn again after the change.
@MainActor
func redraws(_ read: () -> Void, when change: () -> Void) -> Bool {
    let changed = LockedBox(false)
    withObservationTracking(read) { changed.withLock { $0 = true } }
    change()
    return changed.withLock { $0 }
}

/// Waits for something a notification sets off.
@MainActor
func becomesTrue(_ condition: @MainActor () -> Bool) async -> Bool {
    // Long enough for a Mac busy with other builds.
    let deadline = ContinuousClock.now + .seconds(30)
    while .now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
}
