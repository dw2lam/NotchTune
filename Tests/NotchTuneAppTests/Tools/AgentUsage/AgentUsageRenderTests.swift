import Foundation
import NotchTuneCore
import SwiftUI
import Testing
@testable import NotchTuneApp

/// Offscreen renders of the card and its options, from made-up logs.
@MainActor
struct AgentUsageRenderTests {
    private let now = Date()

    private func usage(_ home: ScratchHome, _ defaults: UserDefaults, readings: UsageLimitReadings = UsageLimitReadings()) -> AgentUsageModel {
        AgentUsageModel(defaults: defaults, home: home.url, cacheURL: nil, readings: { readings })
    }

    private var readings: UsageLimitReadings {
        var claude = ClaudeUsageSnapshot(
            fiveHour: ClaudeUsageWindow(usedPercentage: 42, resetsAt: now.addingTimeInterval(2 * 3600 + 14 * 60)),
            sevenDay: ClaudeUsageWindow(usedPercentage: 83, resetsAt: now.addingTimeInterval(3 * 86_400 + 4 * 3600)), cachedAt: now
        )
        claude.modelWeekly = [ClaudeModelUsageWindow(model: "fable", window: ClaudeUsageWindow(usedPercentage: 97, resetsAt: now.addingTimeInterval(3 * 86_400 + 4 * 3600)))]
        let codex = CodexUsageSnapshot(sourceFilePath: "", capturedAt: now, planType: "plus", windows: [
            CodexUsageWindow(key: "primary", label: "5h", usedPercentage: 12, leftPercentage: 88, windowMinutes: 300, resetsAt: now.addingTimeInterval(4 * 3600)),
            CodexUsageWindow(key: "secondary", label: "7d", usedPercentage: 31, leftPercentage: 69, windowMinutes: 10080, resetsAt: now.addingTimeInterval(5 * 86_400)),
        ])
        return UsageLimitReadings(claude: claude, codex: codex)
    }

    private func fill(_ home: ScratchHome) throws {
        var lines: [String] = [], codex = [Lines.codexMeta("t", folder: "/w/website", at: now)]
        let projects = ["NotchTune", "website", "a-project-with-a-rather-long-folder-name-in-it", "figOS", "notes", "GoWest", "Atelier", "scripts"]
        let models = ["claude-opus-5-6", "claude-opus-5-6", "claude-sonnet-5-6", "claude-fable-5-2", "claude-haiku-5-5"]
        for index in 0..<900 {
            // Uneven, and the same every time.
            let hours = Double((index * index * 7 + index * 13) % 700)
            let date = index < 120 ? max(Calendar.current.startOfDay(for: now), now.addingTimeInterval(-Double(index % 11) * 3000)) : now.addingTimeInterval(-hours * 3600)
            let project = projects[(index * index) % projects.count]
            lines.append(Lines.claude("m\(index)", at: date, model: models[index % models.count], input: 900, output: 800 + index * 3,
                                      cacheRead: 90_000 + index * 60, cacheWrite: 4000, folder: "/w/\(project)"))
            if index % 5 == 0 { codex.append(Lines.codexRecord("r\(index)", model: "gpt-6.2-sol", input: 60_000, cached: 50_000, output: 900, at: date)) }
        }
        for project in projects {
            try home.write(".claude/projects/\(project)/s.jsonl", lines.filter { $0.contains("\"/w/\(project)\"") })
        }
        try home.write(".codex/sessions/a.jsonl", codex)
        try home.write(".cursor/projects/w/agent-transcripts/a.jsonl", Array(repeating: #"{"role":"assistant","message":{"content":[]}}"#, count: 12))
    }

    private func withUsage(_ readings: UsageLimitReadings, filled: Bool = true, _ body: @MainActor (AgentUsageModel) async throws -> Void) async throws {
        let home = try ScratchHome()
        defer { home.remove() }
        if filled { try fill(home) }
        let name = "usage-render-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: scratchSuite(name)))
        defer { defaults.removePersistentDomain(forName: scratchSuite(name)) }
        let usage = usage(home, defaults, readings: readings)
        usage.start()
        usage.refresh()
        await usage.finishRefresh()
        defer { usage.stop() }
        try await body(usage)
    }

    private func page(_ usage: AgentUsageModel) -> some View {
        VStack(spacing: 14) {
            AgentUsagePageBar(usage: usage) {}
            AgentUsagePage(usage: usage, isLive: false)
        }
    }

    @Test func thePageShowsLimitsThenTokens() async throws {
        try await withUsage(readings) { usage in
            let page = page(usage)
            let whole = try renderToolView(page, name: "agent-usage-today")
            #expect(whole.height < 460, "it fits the notch without scrolling")
            usage.options.showsRemaining = true
            usage.options.content = .limits
            #expect(try renderToolView(page, name: "agent-usage-limits-left").height < whole.height - 100)
            usage.options.content = .totals
            #expect(try renderToolView(page, name: "agent-usage-tokens").height < whole.height)
            usage.options = UsageOptions()
            usage.period = .week
            usage.breakdown = .projects
            try renderToolView(page, name: "agent-usage-week-projects")
            usage.period = .month
            usage.breakdown = .agents
            try renderToolView(page, name: "agent-usage-month-agents")
            usage.options.showsValue = false
            usage.breakdown = .models
            try renderToolView(page, name: "agent-usage-no-value")
        }
    }

    @Test func thePageHasSomethingToSayWhenEmpty() async throws {
        try await withUsage(UsageLimitReadings(), filled: false) { usage in
            #expect(try renderToolView(page(usage), name: "agent-usage-empty").height > 60)
            usage.options.content = .limits
            try renderToolView(page(usage), name: "agent-usage-empty-limits")
            for setup in [HookInstallationCoordinator.ClaudeUsageSetup.missing, .waiting] {
                usage.claudeSetup = { setup }
                try renderToolView(page(usage), name: "agent-usage-claude-\(setup)")
                let offer = try renderToolView(ClaudeUsageOffer(setup: setup, onSetUp: {}, onClose: {}), name: "claude-usage-offer-\(setup)")
                #expect(offer.height <= 32 + 32, "one line, in the padding around it")
            }
        }
    }

    @Test func aClosedFolderGetsOneLine() async throws {
        let home = try ScratchHome()
        defer { home.remove() }
        try home.write(".claude/projects/p/s.jsonl", [Lines.claude("a", at: now, output: 90_000, cacheRead: 1_200_000)])
        try home.write(".codex/sessions/a.jsonl", ["{}"])
        let folder = home.url.appendingPathComponent(".codex/sessions").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }
        let name = "usage-render-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: scratchSuite(name)))
        defer { defaults.removePersistentDomain(forName: scratchSuite(name)) }
        let usage = usage(home, defaults, readings: readings)
        usage.start()
        defer { usage.stop() }
        usage.refresh()
        await usage.finishRefresh()
        #expect(usage.snapshot?.unreadable == [.codex])
        try renderToolView(page(usage), name: "agent-usage-closed-folder")
    }

    @Test func aLinkedFolderGetsOneLine() async throws {
        let home = try ScratchHome()
        defer { home.remove() }
        for (agent, folder) in [("claude", "projects/p"), ("codex", "sessions")] {
            try home.write("dotfiles/\(agent)/\(folder)/s.jsonl", ["{}"])
            try FileManager.default.createSymbolicLink(at: home.url.appendingPathComponent(".\(agent)"),
                                                       withDestinationURL: home.url.appendingPathComponent("dotfiles/\(agent)"))
        }
        let name = "usage-render-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: scratchSuite(name)))
        defer { defaults.removePersistentDomain(forName: scratchSuite(name)) }
        let usage = usage(home, defaults, readings: readings)
        usage.start()
        defer { usage.stop() }
        usage.refresh()
        await usage.finishRefresh()
        #expect(usage.snapshot?.linked == [.claude, .codex])
        try renderToolView(page(usage), name: "agent-usage-linked-folder")
    }

    @Test func theOptionsFit() async throws {
        try await withUsage(readings) { usage in
            usage.options.codexHomes = ["/Users/someone/.codex-work"]
            try renderToolView(AgentUsageSettings(usage: usage), name: "agent-usage-settings", width: 560)
        }
    }
}
