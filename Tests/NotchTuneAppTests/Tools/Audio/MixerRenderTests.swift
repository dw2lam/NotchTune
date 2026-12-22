import CoreAudio
import NotchTuneAudioTap
import Testing

/// The audio-thread code, run on made-up buffers.
struct MixerRenderTests {
    /// One callback's buffers: what the aggregate delivers and wants back.
    private final class Buffers {
        let list: UnsafeMutableAudioBufferListPointer

        init(_ channels: [[Float]], widths: [Int]) {
            list = AudioBufferList.allocate(maximumBuffers: channels.count)
            for (index, samples) in channels.enumerated() {
                let data = UnsafeMutablePointer<Float>.allocate(capacity: max(samples.count, 1))
                data.initialize(from: samples, count: samples.count)
                list[index] = AudioBuffer(
                    mNumberChannels: UInt32(widths[index]), mDataByteSize: UInt32(samples.count * 4), mData: data)
            }
        }

        subscript(_ index: Int) -> [Float] {
            Array(UnsafeBufferPointer(
                start: list[index].mData!.assumingMemoryBound(to: Float.self), count: Int(list[index].mDataByteSize) / 4))
        }

        deinit {
            for buffer in list { buffer.mData?.deallocate() }
            free(list.unsafeMutablePointer)
        }
    }

    private let lookahead = Int(NT_MIXER_LOOKAHEAD)

    private func mixer(outputs: Int = 2, left: Int = 0, right: Int = 1, gain: Float = 1) -> OpaquePointer {
        let mixer = nt_mixer_create(2, UInt32(outputs), UInt32(left), UInt32(right), 48000)!
        nt_mixer_set_gain(mixer, gain)
        return mixer
    }

    /// Plays `stereo` in blocks and returns the output without the limiter's delay.
    private func play(_ mixer: OpaquePointer, _ stereo: [Float], block: Int = 512) -> [Float] {
        let padded = stereo + [Float](repeating: 0, count: lookahead * 2)
        var played: [Float] = []
        var start = 0
        while start < padded.count {
            let samples = Array(padded[start..<min(start + block * 2, padded.count)])
            let input = Buffers([samples], widths: [2])
            let output = Buffers([[Float](repeating: 9, count: samples.count)], widths: [2])
            nt_mixer_render(mixer, input.list.unsafePointer, output.list.unsafeMutablePointer)
            played += output[0]
            start += block * 2
        }
        return Array(played.dropFirst(lookahead * 2))
    }

    private func tone(_ level: Float, frames: Int = 4096) -> [Float] {
        (0..<frames).flatMap { frame -> [Float] in
            let sample = level * sin(Float(frame) * 0.09)
            return [sample, sample * 0.5]
        }
    }

    @Test
    func unityPassesTheAppThroughUntouched() {
        let mixer = mixer()
        defer { nt_mixer_destroy(mixer) }
        let sound = tone(0.98)
        #expect(play(mixer, sound) == sound)
        #expect(nt_mixer_cycles(mixer) > 0 && nt_mixer_signal_cycles(mixer) > 0)
    }

    @Test
    func aQuieterGainScalesEverySample() {
        let mixer = mixer(gain: 0.25)
        defer { nt_mixer_destroy(mixer) }
        let sound = tone(0.8)
        for (played, original) in zip(play(mixer, sound), sound) { #expect(abs(played - original * 0.25) < 1e-6) }
    }

    @Test(arguments: [Float(1.5), 2, 4])
    func aBoostNeverPassesTheCeiling(gain: Float) {
        let mixer = mixer(gain: gain)
        defer { nt_mixer_destroy(mixer) }
        // Quiet, then a sudden full-scale burst: the hardest thing to catch.
        let sound = tone(0.05) + tone(1) + tone(0.05)
        let played = play(mixer, sound)
        #expect(played.map(abs).max()! <= Float(NT_MIXER_CEILING))
        // The quiet part before it gets the whole boost.
        let index = 1000
        #expect(abs(played[index] - sound[index] * gain) < 1e-5)
        // Limiting turns both sides down alike.
        for frame in stride(from: 8192, to: 16000, by: 97) where abs(played[frame & ~1]) > 0.01 {
            #expect(abs(played[(frame & ~1) + 1] / played[frame & ~1] - 0.5) < 1e-3)
        }
    }

    @Test
    func theLimiterLetsGoAgain() {
        let mixer = mixer(gain: 4)
        defer { nt_mixer_destroy(mixer) }
        let quiet = tone(0.02, frames: 96000)
        let sound = tone(1) + quiet
        let played = play(mixer, sound)
        let index = sound.count - 1001
        #expect(abs(played[index] - sound[index] * 4) < 1e-3)
    }

    @Test
    func aDragSlidesInsteadOfStepping() {
        let mixer = mixer()
        defer { nt_mixer_destroy(mixer) }
        let flat = [Float](repeating: 0.5, count: 1024)
        _ = play(mixer, flat)
        // `play` ends in silence at gain 1; the next block starts there.
        nt_mixer_set_gain(mixer, 0)
        let played = play(mixer, flat, block: 512)
        let steps = zip(played.dropFirst(2), played).map { abs($0 - $1) }
        #expect(steps.max()! < 0.002)
        #expect(abs(played[1023]) < 0.001)
    }

    @Test
    func missingShortAndBrokenAudioLeavesNoGarbage() {
        let mixer = mixer()
        defer { nt_mixer_destroy(mixer) }
        // No tap buffer at all.
        let output = Buffers([[Float](repeating: 7, count: 256)], widths: [2])
        nt_mixer_render(mixer, nil, output.list.unsafeMutablePointer)
        #expect(output[0].allSatisfy { $0 == 0 })
        #expect(nt_mixer_cycles(mixer) == 0)
        // Shorter than the output, and not a number.
        let input = Buffers([[.nan, .infinity, 0.5, 0.5]], widths: [2])
        for _ in 0..<8 {
            let output = Buffers([[Float](repeating: 7, count: 256)], widths: [2])
            nt_mixer_render(mixer, input.list.unsafePointer, output.list.unsafeMutablePointer)
            #expect(output[0].allSatisfy { $0.isFinite && abs($0) <= 1 })
        }
    }

    @Test
    func aHeadsetsMicrophoneIsNeverPlayed() {
        let mixer = mixer()
        defer { nt_mixer_destroy(mixer) }
        let mic = [Float](repeating: 0.9, count: 1024), app = [Float](repeating: 0.25, count: 1024)
        for _ in 0..<3 {
            let input = Buffers([mic, app], widths: [2, 2])
            let output = Buffers([[Float](repeating: 0, count: 1024)], widths: [2])
            nt_mixer_render(mixer, input.list.unsafePointer, output.list.unsafeMutablePointer)
            #expect(output[0].allSatisfy { $0 == 0 || $0 == 0.25 })
        }
        // The tap's own buffer empty: silence, not the microphone.
        let input = Buffers([mic, app], widths: [2, 2])
        input.list[1].mData?.deallocate()
        input.list[1].mData = nil
        let output = Buffers([[Float](repeating: 0, count: 1024)], widths: [2])
        nt_mixer_render(mixer, input.list.unsafePointer, output.list.unsafeMutablePointer)
        #expect(!output[0].contains(0.9))
    }

    @Test
    func wideAndSplitOutputsGetTheStereoPair() {
        let mixer = mixer(outputs: 6, left: 2, right: 3)
        defer { nt_mixer_destroy(mixer) }
        let frames = 512
        let sound: [Float] = (0..<frames).flatMap { _ in [Float(0.3), Float(0.6)] }
        var last: Buffers?
        for _ in 0..<2 {
            let input = Buffers([sound], widths: [2])
            // Three stereo streams rather than one of six channels.
            let output = Buffers([[Float]](repeating: [Float](repeating: 5, count: frames * 2), count: 3), widths: [2, 2, 2])
            nt_mixer_render(mixer, input.list.unsafePointer, output.list.unsafeMutablePointer)
            last = output
        }
        #expect(last![0].allSatisfy { $0 == 0 } && last![2].allSatisfy { $0 == 0 })
        #expect(Array(last![1].suffix(2)) == [0.3, 0.6])
    }

    @Test
    func anOutputWiderThanPromisedStaysSilentAndUncounted() {
        let mixer = mixer(outputs: 2, gain: 4)
        defer { nt_mixer_destroy(mixer) }
        let input = Buffers([[Float](repeating: 0.9, count: 1024)], widths: [2])
        let output = Buffers([[Float](repeating: 5, count: 512 * 8)], widths: [8])
        nt_mixer_render(mixer, input.list.unsafePointer, output.list.unsafeMutablePointer)
        #expect(output[0].allSatisfy { $0 == 0 } && nt_mixer_cycles(mixer) == 0)
    }

    @Test
    func aMonoOutputGetsBothSides() {
        let mixer = mixer(outputs: 1)
        defer { nt_mixer_destroy(mixer) }
        var last: [Float] = []
        for _ in 0..<2 {
            let sound: [Float] = (0..<512).flatMap { _ in [Float(0.2), Float(0.6)] }
            let input = Buffers([sound], widths: [2])
            let output = Buffers([[Float](repeating: 5, count: 512)], widths: [1])
            nt_mixer_render(mixer, input.list.unsafePointer, output.list.unsafeMutablePointer)
            last = output[0]
        }
        #expect(abs(last.last! - 0.4) < 1e-6)
    }

    @Test
    func aSuspendedMixerIsSilentAndStartsClean() {
        let mixer = mixer()
        defer { nt_mixer_destroy(mixer) }
        let loud = [Float](repeating: 0.7, count: 1024)
        _ = play(mixer, loud)
        nt_mixer_set_suspended(mixer, true)
        #expect(play(mixer, loud).allSatisfy { $0 == 0 })
        nt_mixer_set_suspended(mixer, false)
        let input = Buffers([[Float](repeating: 0.1, count: 1024)], widths: [2])
        let output = Buffers([[Float](repeating: 5, count: 1024)], widths: [2])
        nt_mixer_render(mixer, input.list.unsafePointer, output.list.unsafeMutablePointer)
        #expect(!output[0].contains(0.7))
    }

    @Test
    func aWildGainIsHeldInRange() {
        let mixer = mixer()
        defer { nt_mixer_destroy(mixer) }
        for (asked, got) in [(Float.nan, Float(1)), (.infinity, 1), (-3, 0), (99, 4)] {
            nt_mixer_set_gain(mixer, asked)
            #expect(nt_mixer_gain(mixer) == got)
        }
        #expect(nt_mixer_create(0, 2, 0, 1, 48000) == nil && nt_mixer_create(6, 2, 0, 1, 48000) == nil)
    }
}
