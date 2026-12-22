import AppKit
import CoreAudio
import SwiftUI
import Testing
@testable import NotchTuneApp

/// Hands an analyser made-up sound the way a tap would. No device, no tap.
final class SpectrumFeeder {
    let analyser: SpectrumAnalyser
    private let channels: Int
    private let rate: Double
    private let frames: Int
    private let samples: UnsafeMutablePointer<Float>
    private let microphone: UnsafeMutablePointer<Float>
    private let list: UnsafeMutableAudioBufferListPointer
    private var phase = 0

    init(bands: Int = 24, channels: Int = 2, rate: Double = 48_000, frames: Int = 1066, headset: Bool = false) {
        analyser = SpectrumAnalyser(bandCount: bands, channels: channels, sampleRate: rate)!
        self.channels = channels
        self.rate = rate
        self.frames = frames
        samples = .allocate(capacity: frames * channels)
        samples.initialize(repeating: 0, count: frames * channels)
        microphone = .allocate(capacity: frames)
        microphone.initialize(repeating: 1, count: frames)
        list = AudioBufferList.allocate(maximumBuffers: headset ? 2 : 1)
        if headset { list[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(frames * 4), mData: microphone) }
        list[headset ? 1 : 0] = AudioBuffer(mNumberChannels: UInt32(channels), mDataByteSize: UInt32(frames * channels * 4), mData: samples)
    }

    deinit {
        samples.deallocate()
        microphone.deallocate()
        free(list.unsafeMutablePointer)
    }

    func fill(_ wave: (Double) -> Float) {
        for frame in 0..<frames {
            let value = wave(Double(phase + frame) / rate)
            for channel in 0..<channels { samples[frame * channels + channel] = value }
        }
        phase += frames
    }

    func process() { analyser.core.pointee.process(UnsafePointer(list.unsafeMutablePointer)) }

    func play(seconds: Double = 0.25, _ wave: (Double) -> Float) {
        for _ in 0..<Int(seconds * rate / Double(frames)) {
            fill(wave)
            process()
        }
    }

    func levels() -> [Float] {
        var output = [Float](repeating: 0, count: analyser.bandCount)
        _ = output.withUnsafeMutableBufferPointer { analyser.read(into: $0) }
        return output
    }
}

private func sine(_ frequency: Double, _ level: Float = 0.5) -> (Double) -> Float {
    { Float(sin(2 * .pi * frequency * $0)) * level }
}

/// Noise that's the same every run.
private struct FixedNoise {
    var state: UInt64 = 0x9E37_79B9_7F4A_7C15
    mutating func next(_ level: Float) -> Float {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return (Float(state % 20_001) / 10_000 - 1) * level
    }
}

struct SpectrumAnalyserTests {
    @Test(arguments: [16, 24, 32, 48], [44_100.0, 48_000, 96_000])
    func everyBarHasBinsOfItsOwn(count: Int, rate: Double) {
        let bands = SpectrumBands.bands(count: count, sampleRate: rate, size: SpectrumCore.size)
        #expect(bands.count == count && bands[0].lower >= 1)
        #expect(bands.allSatisfy { $0.upper > $0.lower && $0.upper <= SpectrumCore.size / 2 })
        #expect(zip(bands, bands.dropFirst()).allSatisfy { $0.upper == $1.lower })
        #expect(!SpectrumBands.bands(count: 48, sampleRate: 0, size: 64).isEmpty)
    }

    @Test(arguments: [1, 2])
    func aToneLightsItsOwnBar(channels: Int) {
        for frequency in [120.0, 1000, 6000] {
            let feeder = SpectrumFeeder(channels: channels)
            feeder.play(sine(frequency))
            let levels = feeder.levels()
            let bands = SpectrumBands.bands(count: 24, sampleRate: 48_000, size: SpectrumCore.size)
            let bin = Int((frequency / (48_000 / Double(SpectrumCore.size))).rounded())
            let expected = bands.firstIndex { ($0.lower..<$0.upper).contains(bin) } ?? -1
            let loudest = levels.firstIndex(of: levels.max()!) ?? -1
            #expect(abs(loudest - expected) <= 1, "\(frequency) Hz lit bar \(loudest), not \(expected)")
            #expect(feeder.analyser.hasHeard)
        }
    }

    /// Loud, quiet and mono sound all land on one scale.
    @Test
    func levelsFollowLoudness() {
        func peak(_ level: Float, channels: Int = 2) -> Float {
            let feeder = SpectrumFeeder(channels: channels)
            feeder.play(sine(1000, level))
            return feeder.levels().max()!
        }
        #expect(peak(1) > peak(0.1) && peak(0.1) > peak(0.01) && peak(1) <= 1)
        #expect(abs(peak(0.5) - peak(0.5, channels: 1)) < 0.02)
    }

    @Test
    func silenceIsNotSound() {
        let feeder = SpectrumFeeder()
        feeder.play { _ in 0 }
        #expect(!feeder.analyser.hasHeard && feeder.levels().allSatisfy { $0 == 0 })
        var output = [Float](repeating: 0, count: 24)
        #expect(output.withUnsafeMutableBufferPointer { feeder.analyser.read(into: $0) } > 5)
    }

    /// A headset's microphone comes before the tap in the same buffer list.
    @Test
    func aMicrophoneIsNeverRead() {
        let feeder = SpectrumFeeder(headset: true)
        feeder.play { _ in 0 }
        #expect(!feeder.analyser.hasHeard)
        let mono = SpectrumFeeder(channels: 1, headset: true)
        mono.play { _ in 0 }
        #expect(!mono.analyser.hasHeard)
    }

    /// The analysis has 22 ms before the next buffer. It must need next to
    /// none of it, even in a debug build on a busy Mac.
    @Test
    func analysingIsCheap() {
        let feeder = SpectrumFeeder(bands: 48)
        var noise = FixedNoise()
        feeder.fill { _ in noise.next(0.5) }
        feeder.process()
        let rounds = 2000
        func cpu() -> Double {
            var time = timespec()
            clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
            return Double(time.tv_sec) * 1e6 + Double(time.tv_nsec) / 1000
        }
        let before = cpu()
        for _ in 0..<rounds { feeder.process() }
        let perBuffer = (cpu() - before) / Double(rounds)
        print("equalizer analysis: \(perBuffer) µs per buffer, \(perBuffer * 45 / 10_000)% of one core at 45 a second")
        #expect(perBuffer < 400)
    }

    @Test
    func resultsCanBeReadWhileSoundArrives() async {
        let feeder = SpectrumFeeder()
        let analyser = feeder.analyser
        let reader = Task.detached {
            var output = [Float](repeating: 0, count: 24), last: UInt64 = 0
            while !Task.isCancelled {
                let now = output.withUnsafeMutableBufferPointer { analyser.read(into: $0) }
                if now < last { return false }
                last = now
                await Task.yield()
            }
            return true
        }
        feeder.play(seconds: 10, sine(440))
        reader.cancel()
        #expect(await reader.value)
    }
}

struct EqualizerMotionTests {
    private func settled(_ reading: [Float], count: Int, sensitivity: Float = 1, frames: Float = 1, steps: Int = 60) -> EqualizerMotion {
        var motion = EqualizerMotion(count: count)
        for _ in 0..<steps { reading.withUnsafeBufferPointer { motion.advance($0, sensitivity: sensitivity, frames: frames) } }
        return motion
    }

    @Test
    func risesFastFallsSlowlyAndComesToRest() {
        var motion = EqualizerMotion(count: 1)
        [Float(0.8)].withUnsafeBufferPointer { motion.advance($0, sensitivity: 1, frames: 1) }
        let up = motion.levels[0]
        #expect(up > 0.45)
        let none = UnsafeBufferPointer<Float>(start: nil, count: 0)
        motion.advance(none, sensitivity: 1, frames: 1)
        #expect(motion.levels[0] > up * 0.8)
        for _ in 0..<90 { motion.advance(none, sensitivity: 1, frames: 1) }
        #expect(motion.isAtRest && motion.levels == [0])
    }

    @Test
    func movesAtOneSpeedWhateverTheFrameRate() {
        let fast = settled([0.8], count: 1, frames: 1, steps: 4), slow = settled([0.8], count: 1, frames: 2, steps: 2)
        #expect(abs(fast.levels[0] - slow.levels[0]) < 0.01)
    }

    @Test
    func quietMusicFillsTheBarsToo() {
        let loud = settled([0.9, 0.45], count: 2), quiet = settled([0.4, 0.2], count: 2)
        #expect(abs(loud.levels[0] - quiet.levels[0]) < 0.02 && abs(loud.levels[1] - quiet.levels[1]) < 0.02)
        #expect(settled([0.02], count: 1).levels[0] < 0.05)
        #expect(settled([0.5, 0.25], count: 2, sensitivity: 1.35).levels[1] > settled([0.5, 0.25], count: 2, sensitivity: 0.7).levels[1])
    }

    /// The closed notch's four bars share the bands of the tab's many.
    @Test
    func fewerBarsShareTheBands() {
        let motion = settled([0, 0, 0, 0, 0, 0.9, 0, 0], count: 4)
        #expect(motion.levels[2] > 0.9 && motion.levels[0] == 0 && motion.levels[1] == 0 && motion.levels[3] == 0)
        #expect(settled([], count: 4).levels == [0, 0, 0, 0])
    }

    @Test @MainActor
    func optionsFallBack() {
        withScratchDefaults { defaults in
            #expect(EqualizerOptions(defaults) == EqualizerOptions())
            var options = EqualizerOptions()
            options.barCount = 48
            options.sensitivity = .high
            options.tint = .accent
            options.savesBattery = false
            options.save(to: defaults)
            #expect(EqualizerOptions(defaults) == options)
            defaults.set(7, forKey: EqualizerOptions.key("bars"))
            defaults.set("loudest", forKey: EqualizerOptions.key("sensitivity"))
            #expect(EqualizerOptions(defaults).barCount == 24 && EqualizerOptions(defaults).sensitivity == .normal)
        }
    }

    @Test
    func colorsCanBeReadOnBlack() {
        #expect(EqualizerTint.readable(.gray) == EqualizerTint.paper)
        #expect(EqualizerTint.artwork.color(artwork: nil) == EqualizerTint.paper)
        let lifted = EqualizerTint.readable(NSColor(srgbRed: 0.1, green: 0.05, blue: 0.3, alpha: 1))
        #expect(lifted.brightnessComponent >= 0.88 && lifted.saturationComponent <= 0.72)
    }

    @Test
    func onlyThePlayersProcessesBelong() {
        #expect(EqualizerProcesses.belongs("com.spotify.client", to: "com.spotify.client"))
        #expect(EqualizerProcesses.belongs("com.spotify.client.helper", to: "com.spotify.client"))
        #expect(EqualizerProcesses.belongs("com.apple.music", to: "com.apple.Music"))
        #expect(!EqualizerProcesses.belongs("com.apple.MusicRecognition", to: "com.apple.Music"))
        #expect(!EqualizerProcesses.belongs(nil, to: "com.apple.Music"))
    }
}

/// The description alone: it makes no tap and needs no permission.
@Test
func theTapDescriptionHoldsWhatWasAsked() throws {
    guard #available(macOS 14.4, *) else { return }
    let description = try #require(EqualizerTapDescription.make([41, 42]))
    #expect(description.value(forKey: "processes") as? [NSNumber] == [41, 42])
    #expect(description.value(forKey: "exclusive") as? Bool == false)
    #expect(description.value(forKey: "mixdown") as? Bool == true)
    #expect(description.value(forKey: "mono") as? Bool == false)
    #expect(description.value(forKey: "private") as? Bool == true)
    #expect(description.value(forKey: "muteBehavior") as? Int == 0)
    #expect(EqualizerTapDescription.uid(description) != nil)
}

@MainActor
struct EqualizerModuleTests {
    final class FakeSource: SpectrumSource {
        let state = EqualizerGuarded((starts: 0, stops: 0, hears: true, analyses: UInt64(0)))
        func start() { state.withLock { $0.starts += 1 } }
        func stop() { state.withLock { $0.stops += 1 } }
        var hasHeard: Bool { state.withLock { $0.hears } }
        func read(into output: UnsafeMutableBufferPointer<Float>) -> UInt64 {
            for index in output.indices { output[index] = 0.8 }
            return state.withLock { $0.analyses += 1; return $0.analyses }
        }
    }

    @MainActor
    private final class Rig {
        let player = FakeMusicToolsPlayer()
        let clock = FakeMusicToolsClock()
        let notices = NotificationCenter()
        let access = EqualizerGuarded((answer: EqualizerAccess.granted, requests: 0))
        var sources: [FakeSource] = []
        var made: [(MusicPlayerKind, Int)] = []
        var energyWatchers = 0
        var isSaving = false
        var hears = true
        private(set) var module: EqualizerModule!
        let view = NSObject()
        var opened: [URL] = []

        init(_ defaults: UserDefaults, access answer: EqualizerAccess = .granted, isSupported: Bool = true, offersClosedBars: Bool = true) {
            access.withLock { $0.answer = answer }
            let system = EqualizerSystem(
                isSupported: isSupported,
                access: { [access] in access.withLock { $0.answer } },
                request: { [access] in access.withLock { $0.requests += 1; $0.answer = .granted; return $0.answer } },
                makeSource: { [unowned self] player, count in
                    let source = FakeSource()
                    source.state.withLock { $0.hears = self.hears }
                    self.sources.append(source)
                    self.made.append((player, count))
                    return source
                },
                isSavingEnergy: { [unowned self] in self.isSaving },
                watchEnergy: { [unowned self] _ in
                    self.energyWatchers += 1
                    return { self.energyWatchers -= 1 }
                }
            )
            module = EqualizerModule(
                context: musicToolsContext(defaults, opened: { [unowned self] in self.opened.append($0) }), player: player, system: system, clock: clock.clock,
                screen: isolatedMusicToolsScreen(notices), offersClosedBars: offersClosedBars)
        }

        var running: Int { sources.filter { $0.state.withLock { $0.starts > $0.stops } }.count }
        var requests: Int { access.withLock { $0.requests } }

        func show(_ shows: Bool = true) { module.setShowing(ObjectIdentifier(view), shows) }

        func begin() async {
            module.start()
            module.readAccess()
            await musicToolsSettle()
            show()
        }
    }

    @Test
    func listensOnlyWhileMusicPlaysAndBarsShow() async {
        await withScratchDefaults { defaults in
            let rig = Rig(defaults)
            rig.module.start()
            rig.module.readAccess()
            await musicToolsSettle()
            #expect(rig.sources.isEmpty && rig.energyWatchers == 0 && rig.clock.waiting == 0)

            rig.show()
            #expect(rig.running == 1 && rig.module.isListening && rig.energyWatchers == 1)
            #expect(rig.made.first?.0 == .spotify && rig.made.first?.1 == 24)
            rig.player.isPlaying = false
            await musicToolsSettle()
            #expect(rig.running == 0 && !rig.module.isListening && rig.clock.waiting == 0)
            rig.player.isPlaying = true
            await musicToolsSettle()
            #expect(rig.running == 1)
            // The next song keeps the tap it has.
            rig.player.track = .other
            await musicToolsSettle()
            #expect(rig.sources.count == 2)
            rig.show(false)
            #expect(rig.running == 0 && rig.energyWatchers == 0)
            rig.show()
            rig.notices.post(name: Notification.Name("com.apple.screenIsLocked"), object: nil)
            #expect(rig.running == 0)
            rig.notices.post(name: Notification.Name("com.apple.screenIsUnlocked"), object: nil)
            #expect(rig.running == 1)
            rig.player.track = nil
            await musicToolsSettle()
            #expect(rig.running == 0 && rig.module.display == .hidden && rig.module.notchSection(isLive: true) == nil)
            rig.player.track = .sample
            await musicToolsSettle()
            #expect(rig.running == 1)

            rig.module.stop()
            #expect(rig.running == 0 && rig.energyWatchers == 0 && rig.clock.waiting == 0)
            rig.player.isPlaying = false
            rig.player.isPlaying = true
            await musicToolsSettle()
            #expect(rig.running == 0 && rig.requests == 0)
        }
    }

    @Test
    func neverAsksWithoutAClick() async {
        await withScratchDefaults { defaults in
            let rig = Rig(defaults, access: .notAsked)
            await rig.begin()
            _ = rig.module.settingsView
            rig.module.tryAgain()
            await musicToolsSettle()
            #expect(rig.module.display == .needsAccess && rig.requests == 0 && rig.sources.isEmpty)
            rig.module.askForAccess()
            rig.module.askForAccess()
            await musicToolsSettle()
            #expect(rig.requests == 1 && rig.running == 1 && rig.module.display == .bars && rig.opened.isEmpty)
        }
    }

    @Test
    func aRefusalIsRespected() async {
        await withScratchDefaults { defaults in
            let rig = Rig(defaults, access: .denied)
            await rig.begin()
            #expect(rig.module.display == .denied && rig.sources.isEmpty && rig.requests == 0)
            rig.module.openPermissionSettings()
            #expect(rig.opened == [PermissionKind.audioCapture.settingsURL])
            // Turned on in System Settings, seen the next time the notch opens.
            rig.access.withLock { $0.answer = .granted }
            rig.module.readAccess()
            await musicToolsSettle()
            #expect(rig.running == 1)
        }
    }

    /// Where macOS won't say, opening a tap could prompt: a click comes first.
    @Test
    func anUnknownAnswerWaitsForAClick() async {
        await withScratchDefaults { defaults in
            let rig = Rig(defaults, access: .unknown)
            await rig.begin()
            #expect(rig.module.display == .needsAccess && rig.sources.isEmpty)
            rig.module.askForAccess()
            #expect(rig.running == 1 && rig.requests == 0)
            let again = Rig(defaults, access: .unknown)
            await again.begin()
            #expect(again.running == 1)
        }
    }

    @Test
    func givesUpOnSilenceUntilTheNextTrack() async {
        await withScratchDefaults { defaults in
            let rig = Rig(defaults)
            rig.hears = false
            await rig.begin()
            #expect(rig.running == 1 && rig.clock.waiting == 1)
            rig.clock.advance(by: EqualizerModule.silenceAfter + 0.1)
            #expect(rig.running == 0 && rig.module.display == .silent && rig.clock.waiting == 0)
            rig.show(false)
            rig.show()
            #expect(rig.running == 0)
            rig.player.track = .other
            await musicToolsSettle()
            #expect(rig.running == 1 && rig.module.display == .bars)
            rig.hears = true
            rig.player.track = .sample
            await musicToolsSettle()
            rig.clock.advance(by: 20)
            #expect(rig.module.silentTrack == .other || rig.running == 0)
            rig.module.tryAgain()
            await musicToolsSettle()
            rig.clock.advance(by: 20)
            #expect(rig.running == 1 && rig.module.display == .bars && rig.clock.waiting == 0)
        }
    }

    @Test
    func optionsReachTheTapAndTheFrames() async {
        await withScratchDefaults { defaults in
            let rig = Rig(defaults)
            rig.isSaving = true
            await rig.begin()
            #expect(rig.module.framesPerSecond == EqualizerOptions.batteryFramesPerSecond)
            rig.module.options.savesBattery = false
            #expect(rig.module.framesPerSecond == 30 && rig.sources.count == 1)
            rig.module.options.barCount = 48
            #expect(rig.sources.count == 2 && rig.running == 1 && rig.made.last?.1 == 48)
        }
    }

    @Test
    func theClosedNotchKeepsItsBarsUntilLiveOnesWork() async {
        await withScratchDefaults { defaults in
            let rig = Rig(defaults)
            #expect(rig.module.closedBars(isPlaying: true, color: .white) == nil)
            rig.module.start()
            await musicToolsSettle()
            #expect(rig.module.closedBars(isPlaying: true, color: .white) != nil && rig.sources.isEmpty)
            rig.module.options.usesClosedNotch = false
            #expect(rig.module.closedBars(isPlaying: true, color: .white) == nil)
            let refused = Rig(defaults, access: .denied)
            refused.module.start()
            await musicToolsSettle()
            #expect(refused.module.closedBars(isPlaying: true, color: .white) == nil)
            let unwired = Rig(defaults, offersClosedBars: false)
            unwired.module.start()
            await musicToolsSettle()
            #expect(unwired.module.access == nil && unwired.module.closedBars(isPlaying: true, color: .white) == nil)
        }
    }

    @Test
    func olderMacsAreTold() {
        withScratchDefaults { defaults in
            let rig = Rig(defaults, isSupported: false)
            #expect(rig.module.unavailableReason == "Needs macOS 14.4 or later")
            rig.module.start()
            rig.show()
            #expect(rig.sources.isEmpty && !rig.module.isStarted)
        }
    }

    // MARK: The bars

    @Test
    func framesMoveTheBarsAndStopWithoutAScreen() async {
        await withScratchDefaults { defaults in
            let rig = Rig(defaults)
            await rig.begin()
            let view = EqualizerBarsView(module: rig.module)
            view.frame = NSRect(x: 0, y: 0, width: 240, height: 44)
            view.configure(count: 24, color: .white, barWidth: nil, pose: nil)
            view.isActive = true
            view.isListening = true
            // No window: no display link.
            #expect(!view.isMoving)
            let bars = view.layer?.sublayers ?? []
            #expect(bars.count == 24)
            let rest = bars[3].bounds.height
            for frame in 0..<10 { view.step(at: 100 + Double(frame) / 30) }
            #expect(bars[3].bounds.height > rest * 3 && bars[3].bounds.height <= 44)
            rig.module.stop()
            for frame in 0..<120 { view.step(at: 101 + Double(frame) / 30) }
            #expect(bars[3].bounds.height == rest)
        }
    }

    /// What each drawn frame costs the main thread.
    @Test
    func framesAreCheap() async {
        await withScratchDefaults { defaults in
            let rig = Rig(defaults)
            rig.module.options.barCount = 48
            await rig.begin()
            let view = EqualizerBarsView(module: rig.module)
            view.frame = NSRect(x: 0, y: 0, width: 480, height: 44)
            view.configure(count: 48, color: .white, barWidth: nil, pose: nil)
            func cpu() -> Double {
                var time = timespec()
                clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
                return Double(time.tv_sec) * 1e6 + Double(time.tv_nsec) / 1000
            }
            let before = cpu()
            for frame in 0..<600 { view.step(at: 100 + Double(frame) / 30) }
            let perFrame = (cpu() - before) / 600
            print("equalizer frame: \(perFrame) µs, \(perFrame * 30 / 10_000)% of one core at 30 a second")
            #expect(perFrame < 3000)
        }
    }

    @Test
    func barsFitTheirSpace() {
        for count in EqualizerOptions.barCounts {
            let layout = EqualizerBarsView.layout(count: count, width: 480, barWidth: nil)
            #expect(layout.bar < layout.pitch && layout.start - layout.bar / 2 >= 0)
            #expect(layout.start + CGFloat(count - 1) * layout.pitch + layout.bar / 2 <= 480)
        }
        let closed = EqualizerBarsView.layout(count: 4, width: 20, barWidth: 2.2)
        #expect(abs(closed.start - closed.bar / 2 - (20 - (closed.pitch * 3 + closed.bar)) / 2) < 0.001 && closed.pitch == 4.2)
    }

    // MARK: Pictures

    @Test
    func renders() async throws {
        try await withScratchDefaults { defaults in
            let rig = Rig(defaults, offersClosedBars: false)
            rig.player.artworkColor = NSColor(srgbRed: 0.20, green: 0.32, blue: 0.55, alpha: 1)
            await rig.begin()
            func pose(_ count: Int, _ level: Float) -> [Float] {
                (0..<count).map { index in
                    let x = Double(index) / Double(count)
                    return level * Float(max(0.04, (0.55 + 0.45 * sin(x * 23)) * (1 - 0.55 * x)))
                }
            }
            for (name, count, level) in [("rest", 24, Float(0)), ("low", 24, 0.35), ("high", 24, 1), ("16", 16, 0.9), ("48", 48, 0.9)] {
                try renderToolView(ToolCard {
                    EqualizerBars(module: rig.module, isActive: false, count: count, color: rig.module.barColor, pose: pose(count, level))
                        .frame(height: EqualizerSection.height)
                }, name: "equalizer-\(name)")
            }
            try renderToolView(
                EqualizerBars(module: rig.module, isActive: false, count: 4, color: EqualizerTint.paper, barWidth: 2.2, pose: [0.5, 1, 0.7, 0.3])
                    .frame(width: 20, height: 14), name: "equalizer-closed", width: 60)

            @MainActor func section(_ name: String, _ rig: Rig) throws {
                let size = try renderToolView(EqualizerSection(module: rig.module, isLive: true), name: name)
                #expect(size.height > 60)
            }
            try section("equalizer-section", rig)
            try renderToolView(VStack(alignment: .leading, spacing: 0) { EqualizerSettings(module: rig.module) }, name: "equalizer-settings", width: 560)

            for (name, answer) in [("equalizer-ask", EqualizerAccess.notAsked), ("equalizer-denied", .denied)] {
                let rig = Rig(defaults, access: answer)
                await rig.begin()
                try section(name, rig)
                if answer == .notAsked {
                    try renderToolView(VStack(alignment: .leading, spacing: 0) { EqualizerSettings(module: rig.module) }, name: "equalizer-settings-ask", width: 560)
                }
            }
            let silent = Rig(defaults)
            silent.hears = false
            await silent.begin()
            silent.clock.advance(by: 9)
            try section("equalizer-silent", silent)
        }
    }
}

@MainActor
struct MusicToolsModulesTests {
    @Test
    func bothAreBuiltAndOffByDefault() {
        withScratchDefaults { defaults in
            let context = musicToolsContext(defaults)
            let modules = MusicTools.modules(context)
            #expect(modules.map(\.id) == [.lyrics, .equalizer])
            for module in modules {
                #expect(!context.store.isEnabled(module.id) && module.id.home == .music)
                #expect(module.closedActivity == nil && module.notchSection(isLive: true) == nil && module.settingsView != nil)
                module.start()
                module.start()
                module.stop()
                module.stop()
            }
        }
    }
}
