import Foundation
import NotchTuneCore
import Observation
import Testing
@testable import NotchTuneApp

@MainActor
struct AgentUsageModelTests {
    /// Readings a test can change, observed like the app's.
    @Observable final class Readings {
        var value = UsageLimitReadings()
        var isAgentRunning = false
    }
    final class Notices { var messages: [String] = [] }

    private let now = Date()

    private func withDefaults(_ body: @MainActor (UserDefaults) async throws -> Void) async throws {
        let name = "usage-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: scratchSuite(name)))
        defer { defaults.removePersistentDomain(forName: scratchSuite(name)) }
        try await body(defaults)
    }

    private func claude(_ fiveHour: Double, resets: TimeInterval = 3600) -> ClaudeUsageSnapshot {
        ClaudeUsageSnapshot(fiveHour: ClaudeUsageWindow(usedPercentage: fiveHour, resetsAt: now.addingTimeInterval(resets)),
                            sevenDay: ClaudeUsageWindow(usedPercentage: 20, resetsAt: now.addingTimeInterval(200_000)), cachedAt: now)
    }

    @Test func optionsAreSavedAndBadOnesFallBack() async throws {
        try await withDefaults { defaults in
            var options = UsageOptions(defaults: defaults)
            #expect(options == UsageOptions())
            options.agents = [.codex, .cursor]
            options.period = .month
            options.content = .limits
            options.showsValue = false
            options.showsRemaining = true
            options.showsModelLimits = false
            options.warnAt = 95
            options.notifiesLimits = true
            options.valueAlert = 50
            options.codexHomes = ["/a", "/b"]
            options.save(defaults)
            #expect(UsageOptions(defaults: defaults) == options)
            for key in ["agents", "period", "content", "showsValue", "warnAt", "valueAlert", "codexHomes"] {
                defaults.set(["x": 1], forKey: "tools.agentUsage.\(key)")
            }
            defaults.set(81, forKey: "tools.agentUsage.warnAt")
            let fallback = UsageOptions(defaults: defaults)
            #expect(fallback.agents == Set(UsageAgent.allCases))
            #expect(fallback.period == .today)
            #expect(fallback.warnAt == 80)
            #expect(fallback.valueAlert == 0)
            #expect(fallback.codexHomes.isEmpty)
            defaults.set(["relative", "/a", "/a"] + (0..<20).map { "/h\($0)" }, forKey: "tools.agentUsage.codexHomes")
            #expect(UsageOptions(defaults: defaults).codexHomes.count == 8)
        }
    }

    @Test func limitsComeFromTheReadingsTheAppKeeps() {
        var claude = claude(42)
        claude.modelWeekly = [ClaudeModelUsageWindow(model: "fable", window: ClaudeUsageWindow(usedPercentage: 81, resetsAt: nil))]
        let codex = CodexUsageSnapshot(sourceFilePath: "", capturedAt: now, planType: "plus", windows: [
            CodexUsageWindow(key: "primary", label: "5h", usedPercentage: 97, leftPercentage: 3, windowMinutes: 300, resetsAt: now.addingTimeInterval(-5)),
        ])
        let gemini = GeminiUsageSnapshot(windows: [GeminiUsageWindow(label: "Pro", usedPercentage: 130, resetsAt: nil)], cachedAt: now)
        let readings = UsageLimitReadings(claude: claude, codex: codex, gemini: gemini)
        var options = UsageOptions()
        let groups = UsageLimits.groups(readings, extraCodex: [:], options: options, now: now)
        #expect(groups.map(\.agent) == [.claude, .codex, .gemini])
        #expect(groups[0].limits.map(\.label) == ["5h", "7d", "Fable"])
        // That window has started over since the reading.
        #expect(groups[1].limits.first?.used == 0)
        #expect(groups[1].limits.first?.resetsAt == nil)
        #expect(groups[1].plan == "Plus")
        #expect(groups[2].limits.first?.used == 100)

        options.showsModelLimits = false
        options.agents = [.claude]
        #expect(UsageLimits.groups(readings, extraCodex: [:], options: options, now: now).map { $0.limits.count } == [2])
        options.agents = [.codex]
        options.codexHomes = ["/Users/x/.codex-work"]
        let extra = ["/Users/x/.codex-work": UsageCodexReading(windows: [.init(minutes: 10080, usedPercent: 5, resetsAt: nil)], observedAt: now)]
        let homes = UsageLimits.groups(UsageLimitReadings(), extraCodex: extra, options: options, now: now)
        #expect(homes.map(\.title) == ["Codex, work"])
        #expect(homes.first?.limits.map(\.label) == ["7d"])
    }

    @Test func levels() {
        func level(_ used: Double, _ warnAt: Int) -> UsageLimit.Level { UsageLimit(id: "", label: "", used: used, resetsAt: nil).level(warnAt: warnAt) }
        #expect(level(79, 80) == .normal)
        #expect(level(80, 80) == .warning)
        #expect(level(95, 80) == .critical)
        #expect(level(100, 0) == .normal)
    }

    @Test func numbers() {
        #expect(UsageFormat.tokens(0) == "0")
        #expect(UsageFormat.tokens(999) == "999")
        #expect(UsageFormat.tokens(12_345) == "12K")
        #expect(UsageFormat.tokens(999_700) == String(format: "%.1f", locale: .current, 1.0) + "M")
        #expect(UsageFormat.tokens(148_200_000) == "148M")
        #expect(UsageFormat.value(0.001) == "<$0.01")
        #expect(UsageFormat.value(3.5, isPartial: true) == "$" + String(format: "%.2f", locale: .current, 3.5) + "+")
        #expect(UsageFormat.remaining(until: now.addingTimeInterval(4 * 3600 + 43 * 60), from: now) == "4h 43m")
        #expect(UsageFormat.remaining(until: now.addingTimeInterval(29 * 3600), from: now) == "1d 5h")
        #expect(UsageFormat.remaining(until: now.addingTimeInterval(20), from: now) == "1m")
        #expect(UsageFormat.remaining(until: now, from: now) == nil)
    }

    /// Any of these ended the app when the card opened.
    @Test func numbersThatFitNowhereAreNotShown() throws {
        for reset in ["\"resets_in_seconds\":1e30", "\"resets_at\":1e300"] {
            let limits = #"{"limit_id":"codex","primary":{"used_percent":50,"window_minutes":300,\#(reset)}}"#
            let line = Lines.codexTotal(0, cached: 0, output: 0, limits: limits, at: now)
            guard case .codexLimits(let reading)? = parseAll([line], .codex).events.first else { Issue.record("\(reset)"); continue }
            var options = UsageOptions()
            options.codexHomes = ["/x"]
            let limit = try #require(UsageLimits.groups(UsageLimitReadings(), extraCodex: ["/x": reading], options: options, now: now).first?.limits.first)
            #expect(limit.used == 50 && limit.resetsAt == nil, "\(reset)")
        }
        #expect(UsageFormat.remaining(until: Date(timeIntervalSince1970: 1e30), from: now) == nil)
        #expect(UsageFormat.value(2000) == "$" + 2000.formatted(.number))
        for cost in [1e300, .infinity, .nan] { #expect(UsageFormat.value(cost).hasPrefix("$")) }
    }

    @Test func aLimitIsAnnouncedOnceAsItPasses() async throws {
        let home = try ScratchHome()
        defer { home.remove() }
        try await withDefaults { defaults in
            defaults.set(true, forKey: "tools.agentUsage.notifiesLimits")
            let readings = Readings(), notices = Notices()
            readings.value.claude = claude(70)
            let usage = AgentUsageModel(defaults: defaults, home: home.url, cacheURL: nil, readings: { readings.value },
                                        notify: { notices.messages.append($0) })
            usage.start()
            defer { usage.stop() }
            readings.value.claude = claude(82)
            try await eventually { notices.messages.count == 1 }
            #expect(notices.messages.first?.hasPrefix("Claude 5h limit is 82% used. It resets in") == true)
            readings.value.claude = claude(90)
            try await Task.sleep(for: .milliseconds(80))
            #expect(notices.messages.count == 1)
            // Started over, then passed again.
            readings.value.claude = claude(3)
            try await Task.sleep(for: .milliseconds(80))
            readings.value.claude = claude(85)
            try await eventually { notices.messages.count == 2 }
            // Off means silent.
            usage.options.notifiesLimits = false
            readings.value.claude = claude(3)
            readings.value.claude = claude(99)
            try await Task.sleep(for: .milliseconds(80))
            #expect(notices.messages.count == 2)
        }
    }

    @Test func aDaysValueIsAnnouncedOnce() async throws {
        let home = try ScratchHome()
        defer { home.remove() }
        try home.write(".claude/projects/p/s.jsonl", [Lines.claude("a", at: now, output: 400_000)])
        try await withDefaults { defaults in
            defaults.set(5, forKey: "tools.agentUsage.valueAlert")
            let notices = Notices()
            for _ in 0..<2 {
                let usage = AgentUsageModel(defaults: defaults, home: home.url, cacheURL: nil, notify: { notices.messages.append($0) })
                usage.start()
                usage.refresh()
                await usage.finishRefresh()
                #expect(usage.snapshot?.summary(.today).total.replies == 1)
                usage.stop()
            }
            #expect(notices.messages == ["Today's agent use passed $5 at API prices."])
        }
    }

    /// With the notch closed there is no timer and nothing is read, even with
    /// the value alert on, until an agent runs.
    @Test func itDoesNothingWhileTheNotchIsClosedAndNoAgentRuns() async throws {
        let home = try ScratchHome()
        defer { home.remove() }
        try home.write(".claude/projects/p/s.jsonl", [Lines.claude("a", at: now)])
        try await withDefaults { defaults in
            let readings = Readings()
            let usage = AgentUsageModel(defaults: defaults, home: home.url, cacheURL: nil, isAgentRunning: { readings.isAgentRunning })
            usage.start()
            defer { usage.stop() }
            readings.isAgentRunning = true
            try await Task.sleep(for: .milliseconds(50))
            #expect(!usage.isWatchingValue)
            readings.isAgentRunning = false
            usage.options.valueAlert = 250
            #expect(!usage.isWatchingValue)
            #expect(usage.snapshot == nil)
            #expect(usage.scanner.bytesRead == 0)

            readings.isAgentRunning = true
            try await eventually { usage.isWatchingValue }
            #expect(usage.scanner.bytesRead == 0)
            // One last look as it ends, then nothing again.
            readings.isAgentRunning = false
            try await eventually { !usage.isWatchingValue && usage.snapshot != nil }
            readings.isAgentRunning = true
            try await eventually { usage.isWatchingValue }
            usage.options.valueAlert = 0
            #expect(!usage.isWatchingValue)
        }
    }

    @Test func nothingRunsUntilStartedNorAfterStopping() async throws {
        let home = try ScratchHome()
        defer { home.remove() }
        try home.write(".claude/projects/p/s.jsonl", [Lines.claude("a", at: now)])
        let cache = home.url.appendingPathComponent("support/usage.cache")
        try await withDefaults { defaults in
            let usage = AgentUsageModel(defaults: defaults, home: home.url, cacheURL: cache)
            usage.refresh()
            await usage.follow()
            #expect(usage.snapshot == nil)
            #expect(usage.scanner.bytesRead == 0)
            #expect(!FileManager.default.fileExists(atPath: cache.path))
            #expect(defaults.dictionaryRepresentation().keys.allSatisfy { !$0.hasPrefix("tools.agentUsage") })

            usage.start()
            usage.start()
            usage.refresh()
            await usage.finishRefresh()
            #expect(usage.snapshot?.agents == [.claude])
            usage.stop()
            usage.stop()
            usage.scanner.settle()
            #expect(usage.snapshot == nil)
            #expect(!usage.isRunning)
            #expect(FileManager.default.fileExists(atPath: cache.path))

            // Turned on again, it goes on from the cache.
            usage.start()
            usage.refresh()
            await usage.finishRefresh()
            #expect(usage.snapshot?.summary(.today).total.replies == 1)
            #expect(usage.scanner.bytesRead == 0)
            usage.stop()
        }
    }

    @Test func aRefreshCutShortBySwitchingOffShowsNothing() async throws {
        let home = try ScratchHome()
        defer { home.remove() }
        try home.write(".claude/projects/p/s.jsonl", (0..<2000).map { Lines.claude("\($0)", at: now) })
        try await withDefaults { defaults in
            let usage = AgentUsageModel(defaults: defaults, home: home.url, cacheURL: nil)
            usage.start()
            usage.refresh()
            usage.stop()
            usage.scanner.settle()
            try await Task.sleep(for: .milliseconds(50))
            #expect(usage.snapshot == nil)
            #expect(usage.progress == nil)
        }
    }

    @Test func extraCodexFoldersAreChecked() async throws {
        let home = try ScratchHome()
        defer { home.remove() }
        for path in [".codex/sessions/a.jsonl", ".codex-work/sessions/a.jsonl", "empty/readme"] { try home.write(path, ["{}"]) }
        try await withDefaults { defaults in
            let usage = AgentUsageModel(defaults: defaults, home: home.url, cacheURL: nil)
            func folder(_ name: String) -> URL { home.url.appendingPathComponent(name) }
            #expect(throws: AgentUsageModel.FolderProblem.known) { try usage.addCodexHome(folder(".codex")) }
            #expect(throws: AgentUsageModel.FolderProblem.notCodex) { try usage.addCodexHome(folder("empty")) }
            try usage.addCodexHome(folder(".codex-work"))
            #expect(throws: AgentUsageModel.FolderProblem.known) { try usage.addCodexHome(folder(".codex-work")) }
            #expect(UsageOptions(defaults: defaults).codexHomes == [folder(".codex-work").path])
            usage.removeCodexHome(folder(".codex-work").path)
            #expect(UsageOptions(defaults: defaults).codexHomes.isEmpty)
        }
    }

    /// ~/.codex as a link isn't read, so the folder it leads to is the one to
    /// add. Refusing that as "already read" left no way in.
    @Test func theFolderCodexLinksToCanBeAdded() async throws {
        let home = try ScratchHome()
        defer { home.remove() }
        try home.write("dotfiles/codex/sessions/a.jsonl", ["{}"])
        let real = home.url.appendingPathComponent("dotfiles/codex")
        let link = home.url.appendingPathComponent(".codex")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        try await withDefaults { defaults in
            let usage = AgentUsageModel(defaults: defaults, home: home.url, cacheURL: nil)
            try usage.addCodexHome(real)
            #expect(UsageOptions(defaults: defaults).codexHomes.count == 1)
            #expect(throws: AgentUsageModel.FolderProblem.known) { try usage.addCodexHome(link) }
        }
    }

    private func eventually(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(condition())
    }
}
