// Ported from Vorssaint (Sources/Vorssaint/Services/KeepAwakeAutomationSupport.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import Foundation

/// What can start a session by itself.
enum KeepAwakeRule: String, CaseIterable, Codable, Sendable {
    case agents, apps, power, display
}

struct KeepAwakePower: Equatable, Sendable {
    /// Nil on a Mac with no battery.
    var percent: Int?
    var isPluggedIn: Bool
}

struct KeepAwakeAgents: Equatable, Sendable {
    var isWorking = false
    /// One asked for approval or an answer.
    var isWaiting = false
}

/// A cable knocked loose for a moment isn't an unplug: losing power counts
/// only after a wait, and plugging back in starts the wait over.
struct KeepAwakePowerGrace: Equatable {
    private var unpluggedAt: Date?

    /// Until when power still counts as there; nil when there's no grace.
    mutating func deadline(wasPluggedIn: Bool, isPluggedIn: Bool, delay: TimeInterval, now: Date) -> Date? {
        guard !isPluggedIn, delay > 0 else {
            unpluggedAt = nil
            return nil
        }
        if wasPluggedIn { unpluggedAt = now }
        guard let unpluggedAt else { return nil }
        let deadline = unpluggedAt + delay
        guard now < deadline else {
            self.unpluggedAt = nil
            return nil
        }
        return deadline
    }
}

enum KeepAwakeMath {
    /// Longest set time, in minutes.
    static let maxMinutes = 24 * 60

    static func hasExternalDisplay(builtInFlags: [Bool]) -> Bool { builtInFlags.contains(false) }

    static func isScreenLocked(sessionDictionary: [String: Any]?) -> Bool {
        (sessionDictionary?["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue ?? false
    }

    /// Whether the rules want the Mac awake: any one that holds, or all of
    /// them. With "all", one that stops holding is also what ends it.
    static func isSatisfied(matching: Set<KeepAwakeRule>, enabled: Set<KeepAwakeRule>, requiresAll: Bool) -> Bool {
        guard !matching.isEmpty else { return false }
        return requiresAll ? matching == enabled : true
    }

    /// The battery is at the floor and draining.
    static func isBelowFloor(_ power: KeepAwakePower?, floor: Int) -> Bool {
        guard floor > 0, let power, !power.isPluggedIn, let percent = power.percent else { return false }
        return percent <= floor
    }

    /// The next time the clock reads `minutesOfDay`: today if it's still
    /// ahead, else tomorrow.
    static func next(minutesOfDay: Int, after now: Date, calendar: Calendar = .current) -> Date? {
        guard (0..<1440).contains(minutesOfDay) else { return nil }
        return calendar.nextDate(
            after: now, matching: DateComponents(hour: minutesOfDay / 60, minute: minutesOfDay % 60, second: 0),
            matchingPolicy: .nextTime
        )
    }

    /// A first guess for "Until…": the half hour at least an hour away.
    static func suggestedEnd(after now: Date, calendar: Calendar = .current) -> Int {
        let parts = calendar.dateComponents([.hour, .minute], from: now + 3600)
        let minutes = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        return (minutes + 29) / 30 * 30 % 1440
    }

    /// Reads a typed time of day: "5pm", "5:30 pm", "17:30", "1730", "9".
    /// Without am or pm, an hour up to 12 is whichever comes next.
    static func minutesOfDay(from text: String, now: Date, calendar: Calendar = .current) -> Int? {
        var text = text.lowercased().filter { !$0.isWhitespace && $0 != "." }
        var isAfternoon: Bool?
        for (suffix, value) in [("am", false), ("pm", true), ("a", false), ("p", true)] where text.hasSuffix(suffix) {
            text.removeLast(suffix.count)
            isAfternoon = value
            break
        }
        let hour: Int, minute: Int
        let fields = text.split(separator: ":", omittingEmptySubsequences: false)
        guard fields.allSatisfy({ !$0.isEmpty && $0.allSatisfy { ("0"..."9").contains($0) } }) else { return nil }
        if fields.count == 2, fields[1].count == 2, let h = Int(fields[0]), let m = Int(fields[1]) {
            (hour, minute) = (h, m)
        } else if fields.count == 1, let number = Int(fields[0]) {
            // "1730", "930"; one or two digits are an hour.
            (hour, minute) = fields[0].count > 2 ? (number / 100, number % 100) : (number, 0)
        } else {
            return nil
        }
        guard minute < 60 else { return nil }
        if let isAfternoon {
            guard (1...12).contains(hour) else { return nil }
            return (hour % 12 + (isAfternoon ? 12 : 0)) * 60 + minute
        }
        guard hour < 24 else { return nil }
        let morning = hour * 60 + minute
        // A leading zero or 13 and up is already a 24-hour time.
        guard (1...12).contains(hour), fields[0].first != "0" else { return morning }
        let other = (morning + 720) % 1440
        guard let first = next(minutesOfDay: morning, after: now, calendar: calendar),
              let second = next(minutesOfDay: other, after: now, calendar: calendar) else { return morning }
        return first <= second ? morning : other
    }

    /// "45m", "1h", "1h 35m": whole minutes left, rounded up, so the last
    /// one reads 1m until the session ends.
    static func left(until end: Date, now: Date) -> String {
        TimerText.short(minutesLeft(until: end, now: now) * 60)
    }

    static func minutesLeft(until end: Date, now: Date) -> Int {
        max(1, Int((min(end.timeIntervalSince(now), 366 * 86_400) / 60).rounded(.up)))
    }

    /// Once a minute, exactly when "left" changes.
    static func tickStart(until end: Date, now: Date) -> Date {
        end.addingTimeInterval(-TimeInterval(minutesLeft(until: end, now: now)) * 60)
    }
}
