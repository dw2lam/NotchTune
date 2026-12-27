import AppKit
import NotchTuneCore
import SwiftUI

/// Usage & Limits: plan limits, tokens and their value at API prices.
enum AgentUsageTools {
    @MainActor
    static func modules(_ context: ToolContext) -> [any ToolModule] {
        [AgentUsageModule(context: context)]
    }
}

@MainActor
final class AgentUsageModule: ToolModule {
    let id = ToolFeatureID.agentUsage
    let usage: AgentUsageModel

    init(context: ToolContext, home: URL = FileManager.default.homeDirectoryForCurrentUser, cacheURL: URL? = AgentUsageModule.cacheURL) {
        usage = AgentUsageModel(
            defaults: context.defaults, home: home, cacheURL: cacheURL,
            // The user's own choice of folder only goes with their own home.
            claudeFolder: { home == FileManager.default.homeDirectoryForCurrentUser ? ClaudeConfigDirectory.resolved() : nil },
            readings: { [weak context] in
                guard let model = context?.model else { return UsageLimitReadings() }
                return UsageLimitReadings(claude: model.claudeUsageSnapshot,
                                          codex: model.showCodexUsage ? model.codexUsageSnapshot : nil,
                                          gemini: model.geminiUsageSnapshot)
            },
            isAgentRunning: { [weak context] in (context?.model?.liveRunningCount ?? 0) > 0 },
            notify: { [weak context] in context?.notice($0) },
            openPermissions: { [weak context] in context?.openPermissions() }
        )
        usage.claudeSetup = { [weak context] in context?.model?.hooks.claudeUsageSetup }
        usage.setUpClaude = { [weak context] in context?.model?.installClaudeUsageBridge() }
    }

    /// Around one that has read its logs (previews, tests).
    init(usage: AgentUsageModel) { self.usage = usage }

    nonisolated static var cacheURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("NotchTune/AgentUsage/usage.cache")
    }

    func start() { usage.start() }
    func stop() { usage.stop() }
    /// Nothing outside the app was changed. What was read since the last
    /// save is read again next time, so quitting needn't wait for a write.
    func prepareForQuit() {}

    var settingsView: AnyView? { AnyView(AgentUsageSettings(usage: usage)) }
}
