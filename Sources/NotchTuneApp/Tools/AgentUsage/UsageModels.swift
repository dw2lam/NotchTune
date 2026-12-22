// Ported from Vorssaint (Services/AgentUsage/AgentUsageModels.swift, AgentUsageSummary.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import Foundation

/// The coding agents the card covers.
enum UsageAgent: String, CaseIterable, Identifiable, Codable, Sendable {
    case claude, codex, gemini, opencode, copilot, cursor

    var id: String { rawValue }

    /// Also the name `AgentAppIconProvider` knows it by.
    var title: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .gemini: "Gemini"
        case .opencode: "OpenCode"
        case .copilot: "Copilot"
        case .cursor: "Cursor"
        }
    }

    /// Writes token counts this Mac can read.
    var hasLogs: Bool { self != .gemini }
    /// NotchTune already follows its plan limits.
    var hasLimits: Bool { self == .claude || self == .codex || self == .gemini }

    /// Stable number for the saved cache; never reordered.
    var code: UInt8 {
        switch self {
        case .claude: 0
        case .codex: 1
        case .opencode: 2
        case .copilot: 3
        case .cursor: 4
        case .gemini: 5
        }
    }

    init?(code: UInt8) {
        guard let agent = Self.allCases.first(where: { $0.code == code }) else { return nil }
        self = agent
    }
}

enum UsagePeriod: String, CaseIterable, Identifiable, Codable, Sendable {
    case today, week, month

    var id: String { rawValue }

    /// Days covered, today included.
    var days: Int {
        switch self {
        case .today: 1
        case .week: 7
        case .month: 30
        }
    }

    var title: String {
        switch self {
        case .today: "Today"
        case .week: "7 days"
        case .month: "30 days"
        }
    }
}

/// Token counts in the shape every log can be reduced to. `input` leaves out
/// cache traffic, and `output` already contains the reasoning tokens.
struct UsageTokens: Equatable, Codable, Sendable {
    var input = 0
    var cacheWrite = 0
    var cacheRead = 0
    var output = 0
    var reasoning = 0

    var total: Int { input + cacheWrite + cacheRead + output }
    /// Everything the model read, cached or not.
    var prompt: Int { input + cacheWrite + cacheRead }
    var cacheHitRate: Double? { prompt > 0 ? Double(cacheRead) / Double(prompt) : nil }

    static func += (lhs: inout Self, rhs: Self) {
        lhs.input += rhs.input
        lhs.cacheWrite += rhs.cacheWrite
        lhs.cacheRead += rhs.cacheRead
        lhs.output += rhs.output
        lhs.reasoning += rhs.reasoning
    }

    static func -= (lhs: inout Self, rhs: Self) {
        lhs.input -= rhs.input
        lhs.cacheWrite -= rhs.cacheWrite
        lhs.cacheRead -= rhs.cacheRead
        lhs.output -= rhs.output
        lhs.reasoning -= rhs.reasoning
    }

    /// Streamed replies are logged once per content block, and the earlier
    /// blocks carry the output counted so far. The largest reading is final.
    func merged(with other: Self) -> Self {
        Self(input: max(input, other.input), cacheWrite: max(cacheWrite, other.cacheWrite),
             cacheRead: max(cacheRead, other.cacheRead), output: max(output, other.output),
             reasoning: max(reasoning, other.reasoning))
    }

    /// What a running total grew by since `previous`.
    func growth(since previous: Self) -> Self {
        Self(input: max(0, input - previous.input), cacheWrite: max(0, cacheWrite - previous.cacheWrite),
             cacheRead: max(0, cacheRead - previous.cacheRead), output: max(0, output - previous.output),
             reasoning: max(0, reasoning - previous.reasoning))
    }
}

struct UsageTotals: Equatable, Codable, Sendable {
    var tokens = UsageTokens()
    /// US dollars at API list prices.
    var cost = 0.0
    /// What cache reads saved against the full input price.
    var savings = 0.0
    /// Model replies.
    var replies = 0
    /// Replies from a model without a known price, left out of `cost`.
    var unpriced = 0
    /// Replies whose log gave no token counts.
    var unmetered = 0

    /// `cost` leaves some replies out.
    var isPartial: Bool { unpriced > 0 }
    var isEmpty: Bool { replies == 0 && tokens.total == 0 }

    static func += (lhs: inout Self, rhs: Self) {
        lhs.tokens += rhs.tokens
        lhs.cost += rhs.cost
        lhs.savings += rhs.savings
        lhs.replies += rhs.replies
        lhs.unpriced += rhs.unpriced
        lhs.unmetered += rhs.unmetered
    }

    static func -= (lhs: inout Self, rhs: Self) {
        lhs.tokens -= rhs.tokens
        lhs.cost -= rhs.cost
        lhs.savings -= rhs.savings
        lhs.replies -= rhs.replies
        lhs.unpriced -= rhs.unpriced
        lhs.unmetered -= rhs.unmetered
    }

    /// Value when every reply had a price, tokens otherwise, so shares and
    /// bars never compare dollars with token counts.
    func weight(byCost: Bool) -> Double { byCost ? cost : Double(tokens.total) }
}

/// One row of a breakdown: a model, a project or an agent.
struct UsageShare: Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let agent: UsageAgent?
    var totals: UsageTotals
}

/// An hour or a day of use.
struct UsageBar: Equatable, Identifiable, Sendable {
    let start: Date
    var totals = UsageTotals()
    var id: Date { start }
}

struct UsagePeriodSummary: Equatable, Sendable {
    var total = UsageTotals()
    var agents: [UsageShare] = []
    var models: [UsageShare] = []
    var projects: [UsageShare] = []
    /// Oldest first: today's hours, or the period's days.
    var bars: [UsageBar] = []

    /// Every reply could be priced, so rows can be ranked by value.
    var isFullyPriced: Bool { total.unpriced == 0 }
}

/// What the card shows, worked out from the ledger.
struct UsageSnapshot: Equatable, Sendable {
    var date = Date.distantPast
    var periods: [UsagePeriod: UsagePeriodSummary] = [:]
    /// Agents with anything logged in the last month.
    var agents: Set<UsageAgent> = []
    /// Agents with a log folder NotchTune isn't allowed to read.
    var unreadable: [UsageAgent] = []
    /// Agents whose log folder is a link, which is never followed.
    var linked: [UsageAgent] = []
    /// Limits read from extra Codex folders, by folder.
    var codexLimits: [String: UsageCodexReading] = [:]

    func summary(_ period: UsagePeriod) -> UsagePeriodSummary { periods[period] ?? UsagePeriodSummary() }
}

/// FNV-1a: the same across launches, unlike `Hasher`.
enum UsageHash {
    static let basis: UInt64 = 0xCBF2_9CE4_8422_2325

    static func mix(_ bytes: UnsafeRawBufferPointer, into value: UInt64) -> UInt64 {
        var value = value
        for byte in bytes { value = (value ^ UInt64(byte)) &* 0x100_0000_01B3 }
        return value
    }

    static func of(_ text: String) -> UInt64 {
        var text = text
        return text.withUTF8 { mix(UnsafeRawBufferPointer($0), into: basis) }
    }
}
