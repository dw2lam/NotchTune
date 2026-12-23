import Foundation

/// Key presses to answer, in quarters of a step. Those that come while one is
/// being answered add up, instead of starting from the same level.
@MainActor
final class StepQueue {
    private var pending = 0
    private var isBusy = false

    /// `direction` is 1 or -1; a fine step is a quarter of one. `answer`
    /// takes what's pending (`take`) once it knows where it starts from, and
    /// is called again for what came since; false when there's nothing to
    /// move.
    func add(_ direction: Int, isFine: Bool, answer: @escaping () async -> Bool) {
        pending += direction * (isFine ? 1 : 4)
        guard !isBusy else { return }
        isBusy = true
        Task {
            while pending != 0 { if await !answer() { pending = 0 } }
            isBusy = false
        }
    }

    func take() -> Int {
        defer { pending = 0 }
        return pending
    }

    func clear() { pending = 0 }
}

/// What the volume keys do while NotchTune answers them: they move the sound
/// output, or, where macOS has no volume for it, the monitor's own speakers
/// over its cable, and the notch shows the level.
@MainActor
final class VolumeKeys {
    private enum Speakers: Equatable {
        case mac
        case monitor(UInt32)
    }

    private let audio: AudioHub
    private let gauge: NotchGauge
    private let uptime: @MainActor () -> TimeInterval
    private let tick: @MainActor () -> Void
    private let displays: @MainActor () -> [DisplayReading]
    private let setMonitor: @MainActor (Double, UInt32) -> Void
    private let steps = StepQueue()
    private var isOn = false
    private var knownAt: TimeInterval?
    /// What a monitor goes back to when its speakers are unmuted.
    private var mutedLevels: [UInt32: Double] = [:]

    init(
        audio: AudioHub, gauge: NotchGauge, uptime: @escaping @MainActor () -> TimeInterval, tick: @escaping @MainActor () -> Void,
        displays: @escaping @MainActor () -> [DisplayReading], setMonitor: @escaping @MainActor (Double, UInt32) -> Void
    ) {
        self.audio = audio
        self.gauge = gauge
        self.uptime = uptime
        self.tick = tick
        self.displays = displays
        self.setMonitor = setMonitor
    }

    /// `onChange` is called when the keys may do more, or less, than before.
    func start(onChange: @escaping @MainActor () -> Void) {
        guard !isOn else { return }
        isOn = true
        audio.attach(.displays) { _, _ in onChange() }
    }

    func stop() {
        isOn = false
        steps.clear()
        audio.detach(.displays)
    }

    /// The displays are let go of, muted ones included.
    func forgetMonitors() { mutedLevels = [:] }

    /// The keys that would do something now.
    var answered: Set<LevelKey> {
        guard isOn, let speakers else { return [] }
        let canMute = speakers != .mac || audio.state.outputLevel.isMuted != nil
        return canMute ? [.volumeUp, .volumeDown, .mute] : [.volumeUp, .volumeDown]
    }

    func press(_ key: LevelKey, isFine: Bool, isRepeat: Bool) {
        guard isOn else { return }
        switch key {
        case .brightnessUp, .brightnessDown: return
        case .mute:
            if !isRepeat { Task { await toggleMute() } }
        case .volumeUp, .volumeDown:
            steps.add(key == .volumeUp ? 1 : -1, isFine: isFine) { [weak self] in await self?.move() ?? false }
            if !isRepeat { tick() }
        }
    }

    /// Whose volume the keys move.
    private var speakers: Speakers? {
        guard audio.isLoaded, let output = audio.state.output else { return nil }
        if audio.state.outputLevel.volume != nil { return .mac }
        guard output.transport == .display else { return nil }
        let monitors = displays().filter { $0.volume != nil }
        let match = monitors.first { $0.name == output.name } ?? (monitors.count == 1 ? monitors.first : nil)
        return match.map { .monitor($0.id) }
    }

    private func volume(of monitor: UInt32) -> Double { displays().first { $0.id == monitor }?.volume ?? 0 }

    /// The volume may have been moved in Control Center or by an app since.
    private func freshen() async {
        let now = uptime()
        if knownAt.map({ now - $0 >= 1 }) ?? true { await audio.refresh().value }
        knownAt = uptime()
    }

    private func move() async -> Bool {
        await freshen()
        let quarters = steps.take()
        guard isOn, let speakers else { return false }
        func stepped(_ level: Double) -> Double { DisplaysModule.stepped(level, by: quarters, step: DisplaysModule.systemStep) }
        let old: Double, new: Double
        switch speakers {
        case .mac:
            old = audio.state.outputLevel.volume ?? 0
            new = stepped(old)
            audio.setVolume(new, .output)
        case let .monitor(id):
            old = volume(of: id)
            // From mute, up starts where it was.
            new = stepped(old == 0 && quarters > 0 ? mutedLevels[id] ?? 0 : old)
            mutedLevels[id] = nil
            setMonitor(new, id)
        }
        show(speakers, isAtLimit: abs(new - old) < 0.001)
        return true
    }

    private func toggleMute() async {
        await freshen()
        guard isOn, let speakers else { return }
        switch speakers {
        case .mac:
            audio.setMuted(!(audio.state.outputLevel.isMuted ?? false), .output)
        case let .monitor(id):
            let level = volume(of: id)
            if level > 0 { mutedLevels[id] = level }
            setMonitor(level > 0 ? 0 : mutedLevels.removeValue(forKey: id) ?? 0.25, id)
        }
        show(speakers)
    }

    /// By hand, on the level in the notch.
    private func move(_ speakers: Speakers, of output: String, to level: Double) {
        // Another output may have come since, with a level of its own.
        guard isOn, audio.state.output?.uid == output, speakers == self.speakers else { return }
        switch speakers {
        case .mac:
            audio.setVolume(level, .output)
        case let .monitor(id):
            mutedLevels[id] = nil
            setMonitor(level, id)
        }
    }

    private func show(_ speakers: Speakers, isAtLimit: Bool = false) {
        guard let output = audio.state.output else { return }
        let move: @MainActor (Double) -> Void = { [weak self] in self?.move(speakers, of: output.uid, to: $0) }
        switch speakers {
        case .mac:
            let level = audio.state.outputLevel
            guard let volume = level.volume else { return }
            gauge.show(NotchGauge.Reading(
                kind: .volume, level: volume, isMuted: level.isMuted ?? false,
                name: output.transport == .builtIn ? nil : output.name
            ), isAtLimit: isAtLimit, move: move)
        case let .monitor(id):
            guard let monitor = displays().first(where: { $0.id == id }), let volume = monitor.volume else { return }
            gauge.show(NotchGauge.Reading(kind: .volume, level: volume, name: monitor.name, display: id), isAtLimit: isAtLimit, move: move)
        }
    }
}
