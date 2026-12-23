import CoreAudio
import Foundation
import Observation

/// Runs one job at a time and remembers at most one more, so a burst of
/// notifications ends in one fresh read, never a queue of stale ones.
@MainActor
final class LatestJob {
    private var running: Task<Void, Never>?
    private var queued: Task<Void, Never>?

    @discardableResult
    func run(after delay: Duration = .zero, _ job: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        if let queued { return queued }
        let previous = running
        let task = Task { [weak self] in
            await previous?.value
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard let self, !Task.isCancelled else { return }
            running = queued
            queued = nil
            await job()
        }
        queued = task
        return task
    }

    func cancel() {
        queued?.cancel()
        queued = nil
        running = nil
    }

    /// Waits for whatever is running or queued.
    func finish() async {
        await queued?.value
        await running?.value
    }
}

/// The audio devices, shared by the mixer, the output switcher and the
/// microphone: read once, watched once, and only while one of them is on.
@MainActor
@Observable
final class AudioHub {
    private(set) var state = AudioState()
    private(set) var isLoaded = false

    @ObservationIgnored let hardware: any AudioHardware
    /// Device changes come in bursts: wait this long for the last one.
    @ObservationIgnored var settleDelay: Duration = .milliseconds(50)
    /// A level just set reads back a moment late; until then the one set counts.
    @ObservationIgnored var levelHold: Duration = .milliseconds(300)

    typealias Change = @MainActor (_ old: AudioState?, _ new: AudioState) -> Void

    private struct Client {
        let onChange: Change
        var seen: AudioState?
    }

    @ObservationIgnored private var clients: [ToolFeatureID: Client] = [:]
    /// Features whose level slider is on screen.
    @ObservationIgnored private var shown: Set<ToolFeatureID> = []
    @ObservationIgnored private let queue = DispatchQueue(label: "app.notchtune.audio", qos: .userInitiated)
    @ObservationIgnored private let reads = LatestJob()
    @ObservationIgnored private var observation: (any AudioObservation)?
    @ObservationIgnored private var topics: Set<AudioTopic> = []
    @ObservationIgnored private var wantedVolumes: [AudioDirection: (device: AudioDevice, volume: Double)] = [:]
    @ObservationIgnored private var volumeWrites: [AudioDirection: Task<Void, Never>] = [:]
    @ObservationIgnored private var writes: [AudioDirection: Writes] = [:]

    /// Level changes made here. A read that began before the last of them
    /// was done doesn't know it, and can come back after it.
    private struct Writes: Equatable {
        private(set) var underWay = 0
        private var turns = 0

        mutating func begin() { (underWay, turns) = (underWay + 1, turns + 1) }
        mutating func end() { (underWay, turns) = (underWay - 1, turns + 1) }
    }

    init(hardware: any AudioHardware) {
        self.hardware = hardware
    }

    var isWatching: Bool { !clients.isEmpty }

    /// Starts telling `feature` about the devices, beginning with how they
    /// are now (`old` is nil).
    func attach(_ feature: ToolFeatureID, onChange: @escaping Change) {
        clients[feature] = Client(onChange: onChange)
        refresh()
    }

    func detach(_ feature: ToolFeatureID) {
        clients[feature] = nil
        shown.remove(feature)
        guard clients.isEmpty else { return }
        reads.cancel()
        observation?.cancel()
        observation = nil
        topics = []
        isLoaded = false
        state = AudioState()
    }

    /// The volume and input level are followed only while a slider shows
    /// them: every press of a volume key would wake NotchTune otherwise.
    func setShown(_ feature: ToolFeatureID, _ isShown: Bool) {
        let wasNeeded = !shown.isEmpty
        if isShown, clients[feature] != nil { shown.insert(feature) } else { shown.remove(feature) }
        if isWatching, wasNeeded != !shown.isEmpty { refresh() }
    }

    /// Runs Core Audio calls in order, off the main thread.
    func perform<T: Sendable>(_ work: @escaping @Sendable (any AudioHardware) -> T) async -> T {
        let hardware = hardware
        return await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work(hardware)) }
        }
    }

    /// The same, waited for: quitting and turning a feature off must finish
    /// their work, but never hang on a stuck audio daemon.
    @discardableResult
    func performNow<T: Sendable>(timeout: TimeInterval = 1, _ work: @escaping @Sendable (any AudioHardware) -> T) -> T? {
        let hardware = hardware
        let result = LockedBox<T?>(nil)
        let done = DispatchSemaphore(value: 0)
        queue.async {
            let value = work(hardware)
            result.withLock { $0 = value }
            done.signal()
        }
        guard done.wait(timeout: .now() + timeout) == .success else { return nil }
        return result.withLock { $0 }
    }

    @discardableResult
    func refresh(after delay: Duration = .zero) -> Task<Void, Never> {
        reads.run(after: delay) { [weak self] in
            guard let self, isWatching else { return }
            let before = writes
            let state = await perform { $0.readState() }
            guard isWatching else { return }
            await watch(state)
            guard isWatching else { return }
            publish(state, since: before)
        }
    }

    /// For tests: waits for reads and level changes under way.
    func settle() async {
        for write in volumeWrites.values { await write.value }
        await reads.finish()
    }

    private func publish(_ read: AudioState, since before: [AudioDirection: Writes]) {
        var new = read
        for direction in [AudioDirection.output, .input] where writes[direction] != before[direction] || writes[direction]?.underWay ?? 0 > 0 {
            if new.current(direction)?.uid == state.current(direction)?.uid { new.setLevel(state.level(direction), direction) }
        }
        if new != state { state = new }
        isLoaded = true
        for id in Array(clients.keys) {
            guard let client = clients[id], client.seen != new else { continue }
            clients[id]?.seen = new
            client.onChange(client.seen, new)
        }
    }

    private func watch(_ state: AudioState) async {
        var wanted: Set<AudioTopic> = [.devices]
        if let output = state.output { wanted.insert(.jack(output.object)) }
        if !shown.isEmpty {
            if let output = state.output { wanted.insert(.level(output.object, .output)) }
            if let input = state.input { wanted.insert(.level(input.object, .input)) }
        }
        guard wanted != topics else { return }
        topics = wanted
        let topics = wanted
        let delay = settleDelay
        let old = observation
        let changed: @Sendable () -> Void = { [weak self] in
            Task { @MainActor in self?.refresh(after: delay) }
        }
        observation = await perform { hardware in
            old?.cancel()
            return hardware.observe(topics, changed)
        }
        if !isWatching {
            observation?.cancel()
            observation = nil
            self.topics = []
        }
    }

    // MARK: Changes the user makes

    @discardableResult
    func use(_ device: AudioDevice, as direction: AudioDirection) async -> Bool {
        let worked = await perform { $0.use(device, as: direction) }
        await refresh().value
        return worked
    }

    /// Follows a slider: only the newest value is written.
    func setVolume(_ volume: Double, _ direction: AudioDirection) {
        guard volume.isFinite, let device = state.current(direction), state.level(direction).volume != nil else { return }
        let volume = min(max(volume, 0), 1)
        var level = state.level(direction)
        level.volume = volume
        // Some speakers still play at 0%, so the bottom of the slider mutes
        // too, as the volume keys do.
        let mutes = direction == .output && level.isMuted != nil ? volume < 0.005 : level.isMuted
        let changesMute = mutes != level.isMuted
        level.isMuted = mutes
        state.setLevel(level, direction)
        wantedVolumes[direction] = (device, volume)
        if changesMute, let mutes { writeMute(mutes, of: device, direction) }
        guard volumeWrites[direction] == nil else { return }
        writes[direction, default: Writes()].begin()
        volumeWrites[direction] = Task { [weak self] in
            while let self, let (device, volume) = wantedVolumes.removeValue(forKey: direction) {
                _ = await perform { $0.setVolume(volume, of: device, direction) }
                if wantedVolumes[direction] == nil { try? await Task.sleep(for: levelHold) }
            }
            self?.volumeWrites[direction] = nil
            self?.writes[direction]?.end()
            self?.refresh()
        }
    }

    func setMuted(_ muted: Bool, _ direction: AudioDirection) {
        guard let device = state.current(direction), state.level(direction).isMuted != nil else { return }
        var level = state.level(direction)
        level.isMuted = muted
        state.setLevel(level, direction)
        let write = writeMute(muted, of: device, direction)
        Task {
            await write.value
            refresh()
        }
    }

    @discardableResult
    private func writeMute(_ muted: Bool, of device: AudioDevice, _ direction: AudioDirection) -> Task<Void, Never> {
        writes[direction, default: Writes()].begin()
        return Task {
            _ = await perform { $0.setMuted(muted, of: device, direction) }
            writes[direction]?.end()
        }
    }
}
