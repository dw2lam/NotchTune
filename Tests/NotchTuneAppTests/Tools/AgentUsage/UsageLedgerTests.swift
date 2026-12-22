import Foundation
import Testing
@testable import NotchTuneApp

struct UsageLedgerTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Toronto")!
        return calendar
    }()
    /// 3 PM in Toronto on December 15, 2026.
    private let now = Date(timeIntervalSince1970: 1_797_364_800)

    private func entry(_ key: UInt64, agent: UsageAgent = .claude, at date: Date, model: String = "claude-opus-5-6",
                       project: String = "alpha", input: Int = 1000, output: Int = 0) -> UsageEntry {
        UsageEntry(key: key, agent: agent, date: date, model: model, project: project,
                   billable: UsageBillable(tokens: UsageTokens(input: input, output: output)))
    }

    @Test func aStreamedReplyIsCountedOnceAtItsLargest() {
        var ledger = UsageLedger()
        ledger.add(entry(1, at: now, output: 5), now: now)
        ledger.add(entry(1, at: now, output: 80), now: now)
        ledger.add(entry(1, at: now, output: 20), now: now)
        let total = ledger.summaries(now: now, calendar: calendar).periods[.today]!.total
        #expect(total.replies == 1)
        #expect(total.tokens == UsageTokens(input: 1000, output: 80))
        #expect(abs(total.cost - (0.004 + 0.0016)) < 1e-9)
    }

    @Test func aSettledReplyIsNeverCountedAgain() {
        var ledger = UsageLedger()
        let old = now.addingTimeInterval(-3 * 86_400)
        ledger.add(entry(1, at: old), now: now)
        ledger.settle(now: now)
        #expect(ledger.recent.isEmpty)
        ledger.add(entry(1, at: old, output: 999), now: now)
        #expect(ledger.summaries(now: now, calendar: calendar).periods[.week]!.total.tokens == UsageTokens(input: 1000))
    }

    @Test func periodsFollowTheLocalDay() {
        var ledger = UsageLedger()
        let midnight = calendar.startOfDay(for: now)
        ledger.add(entry(1, at: midnight), now: now)
        ledger.add(entry(2, at: midnight.addingTimeInterval(-1)), now: now)
        ledger.add(entry(3, at: calendar.date(byAdding: .day, value: -6, to: midnight)!), now: now)
        ledger.add(entry(4, at: calendar.date(byAdding: .day, value: -7, to: midnight)!), now: now)
        ledger.add(entry(5, at: calendar.date(byAdding: .day, value: -29, to: midnight)!), now: now)
        ledger.add(entry(6, at: calendar.date(byAdding: .day, value: -30, to: midnight)!), now: now)
        ledger.add(entry(7, at: calendar.date(byAdding: .day, value: -50, to: midnight)!), now: now)
        let periods = ledger.summaries(now: now, calendar: calendar).periods
        #expect(periods[.today]!.total.replies == 1)
        #expect(periods[.week]!.total.replies == 3)
        #expect(periods[.month]!.total.replies == 5)
        #expect(periods[.today]!.bars.count == 24)
        #expect(periods[.week]!.bars.map(\.totals.replies) == [1, 0, 0, 0, 0, 1, 1])
        #expect(periods[.month]!.bars.count == 30)
        #expect(periods[.month]!.bars.reduce(0) { $0 + $1.totals.replies } == 5)
    }

    @Test func breakdownsAddUpAndRankByValue() {
        var ledger = UsageLedger()
        ledger.add(entry(1, at: now, model: "claude-opus-5-6", project: "alpha", input: 1000), now: now)
        ledger.add(entry(2, at: now, model: "claude-opus-5-6-20261101", project: "beta", input: 1000), now: now)
        ledger.add(entry(3, agent: .codex, at: now, model: "gpt-6.2-sol", project: "alpha", input: 1500), now: now)
        let today = ledger.summaries(now: now, calendar: calendar).periods[.today]!
        #expect(today.models.map(\.name) == ["Opus 5.6", "GPT-6.2 Sol"])
        #expect(today.models.map(\.totals.replies) == [2, 1])
        #expect(today.agents.map(\.agent) == [.claude, .codex])
        #expect(today.projects.map(\.name) == ["alpha", "beta"])
        // Two agents worked there.
        #expect(today.projects.map(\.agent) == [nil, .claude])
        let claudeOnly = ledger.summaries(now: now, agents: [.claude], calendar: calendar)
        #expect(claudeOnly.periods[.today]!.total.replies == 2)
        #expect(claudeOnly.agents == [.claude])
    }

    @Test func modelsWithoutAPriceRankByTokensAndSaySo() {
        var ledger = UsageLedger()
        ledger.add(entry(1, at: now, input: 10), now: now)
        ledger.add(entry(2, agent: .opencode, at: now, model: "llama-local", input: 5000), now: now)
        var recorded = entry(3, agent: .opencode, at: now, model: "other-model", input: 1)
        recorded.reportedCost = 0.25
        ledger.add(recorded, now: now)
        let today = ledger.summaries(now: now, calendar: calendar).periods[.today]!
        #expect(today.total.unpriced == 1)
        #expect(today.total.isPartial)
        #expect(today.models.first?.name == "llama-local")
        #expect(abs(today.total.cost - 0.25004) < 1e-9)
    }

    @Test func aLaterModelNameMovesTheReply() {
        var ledger = UsageLedger()
        ledger.add(entry(1, agent: .copilot, at: now, model: ""), now: now)
        ledger.setModel("gpt-6.2-sol", of: 1)
        let models = ledger.summaries(now: now, calendar: calendar).periods[.today]!.models
        #expect(models.map(\.name) == ["GPT-6.2 Sol"])
        #expect(models.first?.totals.unpriced == 0)
    }

    @Test func pruningForgetsWhatNoPeriodReaches() {
        var ledger = UsageLedger()
        ledger.add(entry(1, at: now), now: now)
        ledger.settle(now: now.addingTimeInterval(3 * 86_400))
        #expect(ledger.seen.values.reduce(0) { $0 + $1.count } == 1)
        ledger.prune(now: now.addingTimeInterval(40 * 86_400))
        #expect(ledger.cells.isEmpty)
        #expect(ledger.seen.values.allSatisfy { $0.isEmpty })
    }

    @Test func aClockRunningAheadStaysInToday() {
        var ledger = UsageLedger()
        ledger.add(entry(1, at: now.addingTimeInterval(9 * 86_400)), now: now)
        #expect(ledger.summaries(now: now, calendar: calendar).periods[.today]!.total.replies == 1)
    }

    // MARK: Saving

    @Test func theCacheComesBackAsItWas() throws {
        let home = try ScratchHome()
        defer { home.remove() }
        var cache = UsageCache()
        cache.ledger.add(entry(.max, at: now, output: 7), now: now)
        cache.ledger.add(entry(2, agent: .codex, at: now.addingTimeInterval(-5 * 86_400), model: "gpt-6.2-sol", project: ""), now: now)
        cache.ledger.settle(now: now)
        var cursor = UsageLogCursor(path: "/x", agent: .copilot, offset: 12, identity: .max, fingerprint: .max - 1)
        cursor.state.calls = [.max: "m", 1: ""]
        cursor.state.totals = ["m": UsageTokens(input: 3)]
        cursor.modified = Date(timeIntervalSince1970: 1_797_364_800.123456)
        cache.cursors["/x"] = cursor
        cache.openCode = UsageOpenCodeCursor(path: "/db", identity: 9, rowid: 4, open: ["a": now], tail: [.init(rowid: 4, id: "a")])
        cache.codexLimits["/home"] = UsageCodexReading(windows: [.init(minutes: 300, usedPercent: 12.5, resetsAt: now)], observedAt: now)
        let file = home.url.appendingPathComponent("deep/usage.cache")
        try cache.save(file)
        let loaded = try #require(UsageCache.load(file))
        #expect(loaded.ledger == cache.ledger)
        #expect(loaded.cursors == cache.cursors)
        #expect(loaded.openCode == cache.openCode)
        #expect(loaded.codexLimits == cache.codexLimits)
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        // Names already known keep their places.
        var again = loaded.ledger
        again.add(entry(3, at: now), now: now)
        #expect(again.models == loaded.ledger.models)
    }

    @Test func aDamagedOrOlderCacheIsIgnored() throws {
        let home = try ScratchHome()
        defer { home.remove() }
        let file = home.url.appendingPathComponent("usage.cache")
        #expect(UsageCache.load(file) == nil)
        try Data("nonsense".utf8).write(to: file)
        #expect(UsageCache.load(file) == nil)
        var old = UsageCache()
        old.prices = 1
        try old.save(file)
        #expect(UsageCache.load(file) == nil)
        try UsageCache().save(file)
        #expect(UsageCache.load(file) != nil)
        let whole = try Data(contentsOf: file)
        try whole.prefix(whole.count / 2).write(to: file)
        #expect(UsageCache.load(file) == nil)
    }
}
