// Ported from Vorssaint (Sources/Vorssaint/Services/Notch/NotchTimerSupport.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import Foundation

enum TimerKind: String, Codable, CaseIterable, Sendable {
    case timer, focus, stopwatch
}

/// What a focus session does next: work, a break, or the long break.
enum FocusPhase: String, Codable, Sendable {
    case focus, shortBreak, longBreak

    var title: String {
        switch self {
        case .focus: "Focus"
        case .shortBreak: "Break"
        case .longBreak: "Long break"
        }
    }
}

/// Work and break lengths. Changing them describes the next session; one
/// that's running keeps its own copy.
struct FocusPlan: Codable, Equatable, Sendable {
    static let focusRange = 1...180
    static let breakRange = 1...60
    static let roundRange = 1...24

    var focusMinutes = 25
    var shortBreakMinutes = 5
    var longBreakMinutes = 15
    var longBreakEvery = 4
    var rounds = 4

    var clamped: FocusPlan {
        func clamp(_ value: Int, _ range: ClosedRange<Int>) -> Int {
            min(range.upperBound, max(range.lowerBound, value))
        }
        return FocusPlan(
            focusMinutes: clamp(focusMinutes, Self.focusRange),
            shortBreakMinutes: clamp(shortBreakMinutes, Self.breakRange),
            longBreakMinutes: clamp(longBreakMinutes, Self.breakRange),
            longBreakEvery: clamp(longBreakEvery, Self.roundRange),
            rounds: clamp(rounds, Self.roundRange)
        )
    }

    func minutes(_ phase: FocusPhase) -> Int {
        switch phase {
        case .focus: focusMinutes
        case .shortBreak: shortBreakMinutes
        case .longBreak: longBreakMinutes
        }
    }

    /// From the first round to the end of the last (no break after it).
    var totalMinutes: Int {
        let plan = clamped
        let breaks = (1..<max(1, plan.rounds)).reduce(0) { total, round in
            total + (round.isMultiple(of: plan.longBreakEvery) ? plan.longBreakMinutes : plan.shortBreakMinutes)
        }
        return plan.focusMinutes * plan.rounds + breaks
    }
}

/// One countdown, focus session or stopwatch. The anchor is a date (a
/// countdown's end, or when a stopwatch read zero), so nothing subtracts
/// ticks: sleep, busy moments and a relaunch can't make it drift.
struct TimerItem: Codable, Identifiable, Equatable, Sendable {
    static let range: ClosedRange<TimeInterval> = 1...(24 * 3600)

    let id: UUID
    let kind: TimerKind
    var label: String
    /// A countdown's full length, with any minutes added since.
    private(set) var duration: TimeInterval
    private(set) var anchor: Date?
    private(set) var pausedReading: TimeInterval?
    private(set) var finishedAt: Date?
    private(set) var plan: FocusPlan?
    private(set) var phase: FocusPhase = .focus
    private(set) var focusesDone = 0

    static func countdown(_ seconds: TimeInterval, label: String = "", now: Date) -> TimerItem {
        let duration = clamp(seconds)
        return TimerItem(id: UUID(), kind: .timer, label: label, duration: duration, anchor: now + duration)
    }

    static func focus(_ plan: FocusPlan, now: Date) -> TimerItem {
        let plan = plan.clamped
        let duration = Double(plan.focusMinutes) * 60
        return TimerItem(id: UUID(), kind: .focus, label: "", duration: duration, anchor: now + duration, plan: plan)
    }

    static func stopwatch(now: Date) -> TimerItem {
        TimerItem(id: UUID(), kind: .stopwatch, label: "", duration: 0, anchor: now)
    }

    private static func clamp(_ seconds: TimeInterval) -> TimeInterval {
        seconds.isFinite ? min(range.upperBound, max(range.lowerBound, seconds)) : 300
    }

    var countsUp: Bool { kind == .stopwatch }
    var isRunning: Bool { anchor != nil }
    var isPaused: Bool { pausedReading != nil }
    var isFinished: Bool { finishedAt != nil }
    /// When a running countdown ends.
    var endsAt: Date? { countsUp ? nil : anchor }

    /// Every round is done.
    var isSessionDone: Bool { isFinished && focusesDone >= (plan?.rounds ?? .max) }
    var canStartNext: Bool { kind == .focus && isFinished && !isSessionDone }
    /// Which round this is, from 1.
    var round: Int { min(plan?.rounds ?? 1, focusesDone + (phase == .focus && !isFinished ? 1 : 0)) }

    /// Seconds left, or elapsed on a stopwatch.
    func reading(at now: Date) -> TimeInterval {
        if let anchor {
            return max(0, countsUp ? now.timeIntervalSince(anchor) : anchor.timeIntervalSince(now))
        }
        return pausedReading ?? 0
    }

    /// How much of a countdown is gone, 0…1.
    func progress(at now: Date) -> Double {
        guard !countsUp, duration > 0 else { return 0 }
        if isFinished { return 1 }
        return min(1, max(0, 1 - reading(at: now) / duration))
    }

    mutating func pause(at now: Date) {
        guard isRunning else { return }
        pausedReading = reading(at: now)
        anchor = nil
    }

    mutating func resume(at now: Date) {
        guard let reading = pausedReading else { return }
        pausedReading = nil
        anchor = countsUp ? now - reading : now + reading
    }

    /// More time on a countdown, running or paused. A finished one runs
    /// again for just that long.
    mutating func add(_ seconds: TimeInterval, at now: Date) {
        guard !countsUp, seconds > 0 else { return }
        if isFinished {
            finishedAt = nil
            // Snoozing the round doesn't count it twice.
            if kind == .focus, phase == .focus { focusesDone = max(0, focusesDone - 1) }
            duration = Self.clamp(seconds)
            anchor = now + duration
            return
        }
        let added = min(seconds, Self.range.upperBound - reading(at: now))
        guard added > 0 else { return }
        duration += added
        if let anchor { self.anchor = anchor + added }
        if let pausedReading { self.pausedReading = pausedReading + added }
    }

    /// The same countdown from the top.
    mutating func restart(at now: Date) {
        guard kind == .timer else { return }
        pausedReading = nil
        finishedAt = nil
        anchor = now + duration
    }

    @discardableResult
    mutating func finishIfDue(at now: Date) -> Bool {
        guard let end = endsAt, now >= end else { return false }
        anchor = nil
        pausedReading = nil
        finishedAt = end
        if kind == .focus, phase == .focus { focusesDone += 1 }
        return true
    }

    var nextPhase: FocusPhase {
        guard phase == .focus else { return .focus }
        return focusesDone.isMultiple(of: plan?.longBreakEvery ?? 4) ? .longBreak : .shortBreak
    }

    mutating func startNext(at now: Date) {
        guard canStartNext, let plan else { return }
        phase = nextPhase
        duration = Double(plan.minutes(phase)) * 60
        finishedAt = nil
        anchor = now + duration
    }

    /// Whether a saved timer still makes sense: one clock, sane numbers.
    var isValid: Bool {
        let states = [anchor != nil, pausedReading != nil, finishedAt != nil].filter { $0 }.count
        guard states == 1 else { return false }
        if countsUp { return (pausedReading ?? 0) >= 0 && !isFinished }
        guard duration.isFinite, duration > 0, duration <= Self.range.upperBound * 2 else { return false }
        if let pausedReading, !(0...Self.range.upperBound).contains(pausedReading) { return false }
        return kind != .focus || plan == plan?.clamped && plan != nil
    }
}

enum TimerText {
    /// "4:59", "1:04:59". A countdown rounds up, so it reads 0:00 only when
    /// it's over.
    static func countdown(_ seconds: TimeInterval) -> String {
        clock(Int(bounded(seconds).rounded(.up)))
    }

    /// Rounds down: a stopwatch can't show a second that hasn't passed.
    static func stopwatch(_ seconds: TimeInterval) -> String {
        clock(Int(bounded(seconds).rounded(.down)))
    }

    static func reading(_ item: TimerItem, at now: Date) -> String {
        item.countsUp ? stopwatch(item.reading(at: now)) : countdown(item.reading(at: now))
    }

    private static func bounded(_ seconds: TimeInterval) -> TimeInterval {
        seconds.isFinite ? min(100 * 3600 - 1, max(0, seconds)) : 0
    }

    private static func clock(_ seconds: Int) -> String {
        seconds >= 3600
            ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
            : String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    /// "10m", "1h", "1h 30m", "45s": a preset's name.
    static func short(_ seconds: Int) -> String {
        let parts = [(seconds / 3600, "h"), (seconds / 60 % 60, "m"), (seconds % 60, "s")]
        let text = parts.filter { $0.0 > 0 }.map { "\($0.0)\($0.1)" }.joined(separator: " ")
        return text.isEmpty ? "0s" : text
    }

    /// "10 minutes", "1 hour, 30 minutes": spoken, and in help tags.
    static func spoken(_ seconds: Int) -> String {
        func part(_ value: Int, _ unit: String) -> String? {
            value > 0 ? "\(value) \(unit)\(value == 1 ? "" : "s")" : nil
        }
        let text = [part(seconds / 3600, "hour"), part(seconds / 60 % 60, "minute"), part(seconds % 60, "second")]
            .compactMap { $0 }.joined(separator: ", ")
        return text.isEmpty ? "0 seconds" : text
    }

    /// When the clock should next redraw: ticks a second apart that land on
    /// the reading's own whole seconds, so none is skipped or shown twice.
    static func tickStart(_ item: TimerItem, now: Date) -> Date {
        let fraction = item.reading(at: now).truncatingRemainder(dividingBy: 1)
        let ahead = item.countsUp ? 1 - fraction : (fraction > 0 ? fraction : 1)
        return now + ahead - 1
    }
}

/// Reads a typed duration: "25", "7:30", "1:15:00", "90s", "1h30", "1.5 h",
/// "2 hours 5 min". A bare number is minutes. Nil when it isn't one.
enum TimerDurationParser {
    static func seconds(from text: String) -> TimeInterval? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: ",", with: ".")
        guard !text.isEmpty else { return nil }
        guard let seconds = text.contains(":") ? clock(text) : units(text),
              seconds.isFinite, TimerItem.range.contains(seconds) else { return nil }
        return seconds.rounded()
    }

    private static func clock(_ text: String) -> TimeInterval? {
        let fields = text.split(separator: ":", omittingEmptySubsequences: false)
        let numbers = fields.compactMap { field in field.allSatisfy(\.isNumber) ? Int(field) : nil }
        guard numbers.count == fields.count, (2...3).contains(numbers.count),
              numbers.dropFirst().allSatisfy({ $0 < 60 }), numbers[0] < 1_000 else { return nil }
        return Double(numbers.reduce(0) { $0 * 60 + $1 })
    }

    private static func units(_ text: String) -> TimeInterval? {
        let scanner = Scanner(string: text)
        scanner.locale = Locale(identifier: "en_US_POSIX")
        var total = 0.0
        // The unit a bare number after another takes: "1h30", "2m15".
        var implied: Double? = 60
        var last = Double.infinity
        while !scanner.isAtEnd {
            guard let value = scanner.scanDouble(), value >= 0 else { return nil }
            let unit: Double
            if let word = scanner.scanCharacters(from: .letters) {
                switch word {
                case "h", "hr", "hrs", "hour", "hours": unit = 3600
                case "m", "min", "mins", "minute", "minutes": unit = 60
                case "s", "sec", "secs", "second", "seconds": unit = 1
                default: return nil
                }
            } else {
                guard let implied else { return nil }
                unit = implied
            }
            guard unit < last else { return nil }
            last = unit
            total += value * unit
            implied = unit == 3600 ? 60 : unit == 60 ? 1 : nil
        }
        return total
    }
}

/// The ruler's geometry: one tick a minute, 1 to 180.
enum TimerRulerScale {
    static let spacing = 9.0
    static let range = 1...180

    static func moving(_ value: Double, by points: Double) -> Double {
        guard value.isFinite, points.isFinite else { return 1 }
        return min(Double(range.upperBound), max(Double(range.lowerBound), value - points / spacing))
    }

    static func minute(_ value: Double) -> Int { Int(moving(value, by: 0).rounded()) }

    static func offset(of minute: Int, selected: Int) -> Double { (Double(minute) - Double(selected)) * spacing }

    /// Where the chosen minute sits. Near either end the ruler stays filled
    /// instead of centering a short time over an empty half.
    static func selectionX(selected: Int, width: Double) -> Double {
        guard width.isFinite, width > 0 else { return 0 }
        let inset = min(14, width / 2)
        let selected = min(range.upperBound, max(range.lowerBound, selected))
        let leading = Double(selected - 1) * spacing
        let trailing = Double(range.upperBound - selected) * spacing
        if leading + trailing <= width - 2 * inset {
            return (width - leading - trailing) / 2 + leading
        }
        return min(inset + leading, max(width / 2, width - inset - trailing))
    }

    /// "45", then "1h", "1h15": never "1:15", which beside a clock would
    /// pass for a minute and fifteen seconds.
    static func label(_ minute: Int) -> String {
        guard minute >= 60 else { return String(minute) }
        return minute.isMultiple(of: 60) ? "\(minute / 60)h" : String(format: "%dh%02d", minute / 60, minute % 60)
    }
}
