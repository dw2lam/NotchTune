// Ported from Vorssaint (Services/Recorder/RecorderSupport.swift, RecorderSampleTiming.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import CoreMedia
import Foundation

/// Takes pauses out of a recording without stopping the stream: samples
/// inside a pause are dropped, and everything after it moves back by exactly
/// the time that was left out. Times are seconds on the Mac's host clock.
final class RecordingClock: @unchecked Sendable {
    private let lock = NSLock()
    private var origin: Double?
    private var pauses: [(start: Double, end: Double)] = []
    private var pausedAt: Double?

    static var now: Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }

    var hasBegun: Bool { lock.withLock { origin != nil } }
    var isPaused: Bool { lock.withLock { pausedAt != nil } }

    func begin(at time: Double) {
        lock.withLock { if origin == nil, time.isFinite { origin = time } }
    }

    @discardableResult
    func pause(at time: Double) -> Bool {
        lock.withLock {
            guard origin != nil, pausedAt == nil, time.isFinite else { return false }
            pausedAt = time
            return true
        }
    }

    @discardableResult
    func resume(at time: Double) -> Bool {
        lock.withLock {
            guard let start = pausedAt, time.isFinite else { return false }
            pauses.append((start, max(start, time)))
            pausedAt = nil
            return true
        }
    }

    /// Recorded time so far. Stands still during a pause.
    func elapsed(at time: Double) -> Double {
        lock.withLock { elapsedLocked(at: time) }
    }

    /// Where a sample belongs in the file, or nil if it's from before the
    /// start or touches a pause. A sound buffer that crosses a pause's edge
    /// goes whole, or it would overlap the first one after it.
    func position(start: Double, duration: Double) -> Double? {
        lock.withLock {
            guard let origin, start.isFinite, duration.isFinite, start >= origin else { return nil }
            let end = start + max(0, duration)
            func touches(_ from: Double, _ to: Double) -> Bool {
                end <= start ? start >= from && start < to : start < to && end > from
            }
            if pauses.contains(where: { touches($0.start, $0.end) }) { return nil }
            if let pausedAt, touches(pausedAt, .infinity) { return nil }
            return elapsedLocked(at: start)
        }
    }

    private func elapsedLocked(at time: Double) -> Double {
        guard let origin, time > origin else { return 0 }
        var left = pauses.reduce(0) { $0 + max(0, min(time, $1.end) - max(origin, $1.start)) }
        if let pausedAt { left += max(0, time - max(origin, pausedAt)) }
        return max(0, time - origin - left)
    }

    /// "0:07", "12:40", "1:02:03".
    static func label(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        let (hours, minutes, rest) = (total / 3600, total / 60 % 60, total % 60)
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
    }
}

enum RecordingTiming {
    static func converted(_ sample: CMSampleBuffer, from source: CMClock, to target: CMClock) -> CMSampleBuffer? {
        guard source !== target else { return sample }
        return moved(sample, to: CMSyncConvertTime(CMSampleBufferGetPresentationTimeStamp(sample), from: source, to: target))
    }

    /// The same sample at another time. Every timing entry moves by the same
    /// amount: a duration is per sample even when one entry covers a whole
    /// sound buffer.
    static func moved(_ sample: CMSampleBuffer, to time: CMTime) -> CMSampleBuffer? {
        let start = CMSampleBufferGetPresentationTimeStamp(sample)
        guard start.isNumeric, time.isNumeric, var timing = try? sample.sampleTimingInfos(), !timing.isEmpty else { return nil }
        let offset = time - start
        for index in timing.indices {
            if timing[index].presentationTimeStamp.isNumeric { timing[index].presentationTimeStamp = timing[index].presentationTimeStamp + offset }
            if timing[index].decodeTimeStamp.isNumeric { timing[index].decodeTimeStamp = timing[index].decodeTimeStamp + offset }
        }
        return try? CMSampleBuffer(copying: sample, withNewTiming: timing)
    }
}
