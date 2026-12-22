// Ported from Vorssaint (Services/Notch/NotchAudioLevelService.swift and
// NotchAudioLevelSupport.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import Accelerate
import CoreAudio
import os

/// How the spectrum is cut into bars.
enum SpectrumBands {
    struct Band: Equatable, Sendable {
        /// Bins of the transform, never the first (the DC offset).
        var lower: Int
        var upper: Int
        /// Decibels added: music holds less energy the higher it goes, and
        /// without this the right half of the bars would hardly move.
        var tilt: Float
    }

    static let lowest = 45.0
    static let highest = 15_000.0
    static let tiltPerOctave = 3.0

    /// `count` bands, evenly spaced to the ear. Each has bins of its own, so
    /// no two bars ever move as one.
    static func bands(count: Int, sampleRate: Double, size: Int) -> [Band] {
        let bins = size / 2, count = min(max(1, count), max(1, bins - 1))
        let rate = sampleRate.isFinite && sampleRate > 0 ? sampleRate : 48_000
        let width = rate / Double(size)
        let top = max(lowest * 2, min(highest, rate / 2 * 0.95))
        func edge(_ index: Int) -> Double { lowest * pow(top / lowest, Double(index) / Double(count)) }

        var bands: [Band] = []
        var next = 1
        for index in 0..<count {
            // Leaves a bin for each band still to come.
            let lower = min(max(next, Int(edge(index) / width)), bins - (count - index))
            let upper = min(max(lower + 1, Int(edge(index + 1) / width)), bins - (count - index - 1))
            next = upper
            let centre = (Double(lower) + Double(upper)) / 2 * width
            let tilt = min(12, max(-9, log2(centre / 1000) * tiltPerOctave))
            bands.append(Band(lower: lower, upper: upper, tilt: Float(tilt)))
        }
        return bands
    }
}

/// The audio thread's half: takes the tap's buffers, and about forty times a
/// second turns the latest samples into one level per band. Everything is
/// allocated before the callback starts, and the struct holds only plain
/// pointers and numbers, so a callback allocates nothing, counts no
/// references and never waits.
struct SpectrumCore {
    static let log2Size = 11
    static let size = 1 << log2Size
    /// Levels this far under full scale are silence.
    static let floorDecibels: Float = 66
    /// Anything over this is sound. Without the permission a tap delivers
    /// exact zeros.
    static let audible: Float = 0.0005

    /// What the main thread reads.
    struct Result {
        var lock = os_unfair_lock()
        var analyses: UInt64 = 0
        var hasHeard = false
    }

    let result: UnsafeMutablePointer<Result>
    let levels: UnsafeMutablePointer<Float>
    let bandCount: Int
    private let bands: UnsafeMutablePointer<SpectrumBands.Band>
    private let fresh: UnsafeMutablePointer<Float>
    private let history: UnsafeMutablePointer<Float>
    private let window: UnsafeMutablePointer<Float>
    private let windowed: UnsafeMutablePointer<Float>
    private let real: UnsafeMutablePointer<Float>
    private let imaginary: UnsafeMutablePointer<Float>
    private let magnitudes: UnsafeMutablePointer<Float>
    private let transform: FFTSetup
    private let channels: Int
    /// New frames before the next analysis.
    private let hop: Int
    private let scale: Float
    private var head = 0
    private var filled = 0
    private var pending = 0
    private var hasHeard = false

    init?(bands layout: [SpectrumBands.Band], channels: Int, sampleRate: Double) {
        guard !layout.isEmpty, channels > 0,
              let transform = vDSP_create_fftsetup(vDSP_Length(Self.log2Size), FFTRadix(kFFTRadix2)) else { return nil }
        func floats(_ count: Int) -> UnsafeMutablePointer<Float> {
            let pointer = UnsafeMutablePointer<Float>.allocate(capacity: count)
            pointer.initialize(repeating: 0, count: count)
            return pointer
        }
        self.transform = transform
        self.channels = channels
        bandCount = layout.count
        bands = .allocate(capacity: layout.count)
        for (index, band) in layout.enumerated() { (bands + index).initialize(to: band) }
        result = .allocate(capacity: 1)
        result.initialize(to: Result())
        levels = floats(layout.count)
        fresh = floats(layout.count)
        history = floats(Self.size)
        window = floats(Self.size)
        windowed = floats(Self.size)
        real = floats(Self.size / 2)
        imaginary = floats(Self.size / 2)
        magnitudes = floats(Self.size / 2)
        vDSP_hann_window(window, vDSP_Length(Self.size), Int32(vDSP_HANN_NORM))
        // A little under a common 1024-frame buffer, so that one is enough.
        hop = max(256, Int(sampleRate / 48))
        // Two channels are added, not averaged, and this transform doubles.
        scale = (channels == 1 ? 1 : 0.5) / Float(2 * Self.size)
    }

    func deallocate() {
        vDSP_destroy_fftsetup(transform)
        for pointer in [levels, fresh, history, window, windowed, real, imaginary, magnitudes] { pointer.deallocate() }
        bands.deallocate()
        result.deallocate()
    }

    /// One callback's input. An aggregate device lists what its output
    /// records first (a headset's microphone) and the tap last.
    mutating func process(_ input: UnsafePointer<AudioBufferList>) {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        var index = buffers.count
        while index > 0 {
            index -= 1
            let buffer = buffers[index]
            guard Int(buffer.mNumberChannels) == channels else { continue }
            guard let data = buffer.mData else { return }
            append(data.assumingMemoryBound(to: Float.self),
                   frames: Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * channels))
            return
        }
    }

    private mutating func append(_ samples: UnsafePointer<Float>, frames: Int) {
        guard frames > 0 else { return }
        // Only the newest can matter.
        var taken = max(0, frames - Self.size)
        while taken < frames {
            let count = min(frames - taken, Self.size - head)
            let source = samples + taken * channels, target = history + head
            if channels == 1 {
                vDSP_mmov(source, target, vDSP_Length(count), 1, vDSP_Length(count), vDSP_Length(count))
            } else {
                vDSP_vadd(source, channels, source + 1, channels, target, 1, vDSP_Length(count))
            }
            if !hasHeard {
                var peak: Float = 0
                vDSP_maxmgv(target, 1, &peak, vDSP_Length(count))
                hasHeard = peak > Self.audible
            }
            head = (head + count) % Self.size
            taken += count
        }
        filled = min(Self.size, filled + frames)
        pending += frames
        guard filled == Self.size, pending >= hop else { return }
        pending = 0
        analyse()
        publish()
    }

    private func analyse() {
        let size = Self.size, half = vDSP_Length(size / 2), older = size - head
        // Oldest first, tapered at both ends.
        vDSP_vmul(history + head, 1, window, 1, windowed, 1, vDSP_Length(older))
        if head > 0 { vDSP_vmul(history, 1, window + older, 1, windowed + older, 1, vDSP_Length(head)) }

        var split = DSPSplitComplex(realp: real, imagp: imaginary)
        windowed.withMemoryRebound(to: DSPComplex.self, capacity: size / 2) { vDSP_ctoz($0, 2, &split, 1, half) }
        vDSP_fft_zrip(transform, &split, 1, vDSP_Length(Self.log2Size), FFTDirection(FFT_FORWARD))
        vDSP_zvabs(&split, 1, magnitudes, 1, half)

        for index in 0..<bandCount {
            let band = bands[index]
            var mean: Float = 0
            vDSP_meanv(magnitudes + band.lower, 1, &mean, vDSP_Length(band.upper - band.lower))
            let loudness = mean * scale
            let decibels = loudness > 0.000_000_1 ? 20 * log10f(loudness) + band.tilt : -Self.floorDecibels
            fresh[index] = min(1, max(0, (decibels + Self.floorDecibels) / Self.floorDecibels))
        }
    }

    /// Skips a turn rather than wait for the main thread.
    private func publish() {
        guard os_unfair_lock_trylock(&result.pointee.lock) else { return }
        levels.update(from: fresh, count: bandCount)
        result.pointee.analyses &+= 1
        result.pointee.hasHeard = hasHeard
        os_unfair_lock_unlock(&result.pointee.lock)
    }
}

/// Owns a core's memory, and reads its result from the main thread.
final class SpectrumAnalyser: @unchecked Sendable {
    /// What the audio callback is given.
    let core: UnsafeMutablePointer<SpectrumCore>
    // Copied out once: the core itself belongs to the audio thread.
    private let result: UnsafeMutablePointer<SpectrumCore.Result>
    private let levels: UnsafeMutablePointer<Float>
    let bandCount: Int

    init?(bandCount: Int, channels: Int, sampleRate: Double) {
        let bands = SpectrumBands.bands(count: bandCount, sampleRate: sampleRate, size: SpectrumCore.size)
        guard let core = SpectrumCore(bands: bands, channels: channels, sampleRate: sampleRate) else { return nil }
        self.core = .allocate(capacity: 1)
        self.core.initialize(to: core)
        result = core.result
        levels = core.levels
        self.bandCount = core.bandCount
    }

    /// Only once no callback can run again.
    deinit {
        core.pointee.deallocate()
        core.deinitialize(count: 1)
        core.deallocate()
    }

    /// Copies the latest levels. Returns how many analyses there have been,
    /// so a tap that went quiet can be told from a steady tone.
    func read(into output: UnsafeMutableBufferPointer<Float>) -> UInt64 {
        os_unfair_lock_lock(&result.pointee.lock)
        defer { os_unfair_lock_unlock(&result.pointee.lock) }
        if let base = output.baseAddress { base.update(from: levels, count: min(output.count, bandCount)) }
        return result.pointee.analyses
    }

    var hasHeard: Bool {
        os_unfair_lock_lock(&result.pointee.lock)
        defer { os_unfair_lock_unlock(&result.pointee.lock) }
        return result.pointee.hasHeard
    }
}
