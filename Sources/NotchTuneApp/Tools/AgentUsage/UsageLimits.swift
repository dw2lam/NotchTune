// Ported from Vorssaint (Services/AgentUsage/AgentUsageSummary.swift, Services/Notch/NotchAgentSupport.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import Foundation
import NotchTuneCore

/// One window of a plan's allowance.
struct UsageLimit: Equatable, Identifiable, Sendable {
    let id: String
    let label: String
    /// 0…100
    let used: Double
    let resetsAt: Date?

    /// A reading outlives its window when the agent hasn't run since. That
    /// allowance has started over. No window is a year long, so a reset
    /// further off is a damaged number, and isn't shown.
    func current(at now: Date) -> UsageLimit {
        guard let resetsAt else { return self }
        if resetsAt <= now { return UsageLimit(id: id, label: label, used: 0, resetsAt: nil) }
        return resetsAt.timeIntervalSince(now) < 366 * 86_400 ? self : UsageLimit(id: id, label: label, used: used, resetsAt: nil)
    }

    enum Level: Int, Comparable, Sendable {
        case normal, warning, critical
        static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    func level(warnAt: Int) -> Level {
        guard warnAt > 0, used >= Double(warnAt) else { return .normal }
        return used >= 95 ? .critical : .warning
    }
}

/// One account's allowances.
struct UsageLimitGroup: Equatable, Identifiable, Sendable {
    let id: String
    let agent: UsageAgent
    let title: String
    var plan: String?
    let limits: [UsageLimit]
    let observedAt: Date?
}

/// The readings NotchTune already keeps for its header.
struct UsageLimitReadings: Equatable {
    var claude: ClaudeUsageSnapshot?
    var codex: CodexUsageSnapshot?
    var gemini: GeminiUsageSnapshot?
}

enum UsageLimits {
    static func groups(_ readings: UsageLimitReadings, extraCodex: [String: UsageCodexReading], options: UsageOptions,
                       now: Date) -> [UsageLimitGroup] {
        var groups: [UsageLimitGroup] = []
        func add(_ id: String, _ agent: UsageAgent, title: String? = nil, plan: String? = nil, observedAt: Date?, _ limits: [UsageLimit]) {
            guard options.agents.contains(agent), !limits.isEmpty else { return }
            groups.append(UsageLimitGroup(id: id, agent: agent, title: title ?? agent.title, plan: plan,
                                          limits: limits.map { $0.current(at: now) }, observedAt: observedAt))
        }
        if let claude = readings.claude {
            var limits: [UsageLimit] = []
            func window(_ window: ClaudeUsageWindow?, _ id: String, _ label: String) {
                guard let window else { return }
                limits.append(UsageLimit(id: "claude-\(id)", label: label, used: clamp(window.usedPercentage), resetsAt: window.resetsAt))
            }
            window(claude.fiveHour, "5h", "5h")
            window(claude.sevenDay, "7d", "7d")
            if options.showsModelLimits {
                for model in claude.modelWeekly ?? [] { window(model.window, "model-\(model.model)", model.displayName) }
            }
            add("claude", .claude, observedAt: claude.cachedAt, limits)
        }
        if let codex = readings.codex {
            add("codex", .codex, plan: plan(codex.planType), observedAt: codex.capturedAt, codex.windows.map {
                UsageLimit(id: "codex-\($0.key)", label: $0.label, used: clamp($0.usedPercentage), resetsAt: $0.resetsAt)
            })
        }
        for home in options.codexHomes {
            guard let reading = extraCodex[home] else { continue }
            add("codex:\(home)", .codex, title: "Codex, \(homeName(home))", plan: plan(reading.plan), observedAt: reading.observedAt,
                reading.windows.enumerated().map { index, window in
                    UsageLimit(id: "codex:\(home)-\(index)", label: label(minutes: window.minutes), used: clamp(window.usedPercent),
                               resetsAt: window.resetsAt)
                })
        }
        if let gemini = readings.gemini {
            add("gemini", .gemini, observedAt: gemini.cachedAt, gemini.windows.map {
                UsageLimit(id: "gemini-\($0.label)", label: $0.label, used: clamp($0.usedPercentage), resetsAt: $0.resetsAt)
            })
        }
        return groups
    }

    private static func clamp(_ percent: Double) -> Double { percent.isFinite ? min(100, max(0, percent)) : 0 }

    /// "~/.codex-work" reads "work".
    static func homeName(_ path: String) -> String {
        let name = (path as NSString).lastPathComponent
        for prefix in [".codex-", "codex-", "."] where name.hasPrefix(prefix) && name.count > prefix.count {
            return String(name.dropFirst(prefix.count))
        }
        return name
    }

    static func label(minutes: Int?) -> String {
        guard let minutes, minutes > 0 else { return "Limit" }
        if minutes.isMultiple(of: 1440) { return "\(minutes / 1440)d" }
        if minutes.isMultiple(of: 60) { return "\(minutes / 60)h" }
        return "\(minutes)m"
    }

    static func plan(_ raw: String?) -> String? {
        guard let raw = raw?.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces), !raw.isEmpty,
              raw.lowercased() != "unknown" else { return nil }
        return raw.capitalized
    }

    /// Limits that passed `threshold` since `previous`. A limit seen for the
    /// first time isn't news, whatever it reads.
    static func crossings(from previous: [String: Double], to groups: [UsageLimitGroup],
                          threshold: Int) -> [(group: UsageLimitGroup, limit: UsageLimit)] {
        guard threshold > 0 else { return [] }
        return groups.flatMap { group in
            group.limits.compactMap { limit in
                guard let before = previous[limit.id], before < Double(threshold), limit.used >= Double(threshold) else { return nil }
                return (group, limit)
            }
        }
    }
}

/// Numbers as the card writes them.
enum UsageFormat {
    static func tokens(_ count: Int) -> String {
        let value = Double(max(0, count))
        func short(_ value: Double, _ unit: String) -> String {
            String(format: value < 99.95 ? "%.1f" : "%.0f", locale: .current, value) + unit
        }
        switch value {
        case ..<1000: return "\(max(0, count))"
        case ..<9_950: return short(value / 1000, "K")
        case ..<999_500: return String(format: "%.0f", locale: .current, value / 1000) + "K"
        case ..<999_500_000: return short(value / 1_000_000, "M")
        default: return short(value / 1_000_000_000, "B")
        }
    }

    static func value(_ dollars: Double, isPartial: Bool = false) -> String {
        let amount: String
        if dollars > 0 && dollars < 0.005 {
            amount = "<$0.01"
        } else if dollars < 1000 {
            amount = "$" + String(format: "%.2f", locale: .current, max(0, dollars))
        } else {
            // Whatever a log claims has to fit in a whole number.
            amount = "$" + Int(Double.minimum(dollars, 1e12).rounded()).formatted(.number)
        }
        return isPartial && dollars > 0 ? "\(amount)+" : amount
    }

    static func percent(_ value: Double) -> String { "\(Int(value.rounded()))%" }

    /// "4h 43m", "1d 5h", "12m".
    static func remaining(until date: Date, from now: Date) -> String? {
        guard let minutes = Int(exactly: (date.timeIntervalSince(now) / 60).rounded(.up)), minutes > 0 else { return nil }
        let days = minutes / 1440, hours = minutes % 1440 / 60
        if days > 0 { return hours > 0 ? "\(days)d \(hours)h" : "\(days)d" }
        if hours > 0 { return minutes % 60 > 0 ? "\(hours)h \(minutes % 60)m" : "\(hours)h" }
        return "\(minutes)m"
    }

    static func spokenRemaining(until date: Date, from now: Date) -> String? {
        guard date > now else { return nil }
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.allowedUnits = [.day, .hour, .minute]
        formatter.maximumUnitCount = 2
        return formatter.string(from: now, to: max(date, now.addingTimeInterval(60)))
    }
}
