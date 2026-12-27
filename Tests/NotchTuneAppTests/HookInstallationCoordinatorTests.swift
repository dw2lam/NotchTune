import Foundation
import os
import Testing
@testable import NotchTuneApp
import NotchTuneCore

/// Only paths that fail before touching a config: these must never write to
/// the real ~/.claude and friends.
@MainActor
struct HookInstallationCoordinatorTests {
    private func makeCoordinator() -> HookInstallationCoordinator {
        let suite = "notchtune-coordinator-\(UUID().uuidString)"
        return HookInstallationCoordinator(intentStore: AgentIntentStore(defaults: UserDefaults(suiteName: scratchSuite(suite))!))
    }

    @Test
    func aFailedInstallReachesTheUserAndTheAgentsRow() {
        let coordinator = makeCoordinator()
        var notices: [String] = []
        coordinator.onFailure = { notices.append($0) }

        coordinator.installClaudeHooks()

        #expect(notices.count == 1)
        #expect(coordinator.setupFailures[.claudeCode] == notices.first)
        #expect(coordinator.intentStore.intent(for: .claudeCode) == .untouched)
    }

    /// The switch only counted at the next launch: turned on, no usage came;
    /// turned off, the logs were still read every two minutes.
    @Test
    func showingCodexUsageStartsAndStopsReadingIt() async throws {
        let key = "app.showCodexUsage"
        let saved = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(saved, forKey: key) }

        let model = AppModel()
        let reads = OSAllocatedUnfairLock(initialState: 0)
        model.hooks.codexUsageLoader = {
            reads.withLock { $0 += 1 }
            return nil
        }
        func settle(_ count: Int) async throws {
            for _ in 0..<500 where reads.withLock({ $0 }) < count {
                try await Task.sleep(for: .milliseconds(10))
            }
        }

        // A harness or a test shows samples: nothing real is read.
        model.showCodexUsage = false
        model.showCodexUsage = true
        try await Task.sleep(for: .milliseconds(50))
        #expect(reads.withLock { $0 } == 0)

        model.showCodexUsage = false
        model.watchesUsage = true
        model.showCodexUsage = true
        try await settle(1)
        #expect(reads.withLock { $0 } == 1)

        // Only a reading that was stopped starts again.
        model.showCodexUsage = false
        model.showCodexUsage = true
        try await settle(2)
        #expect(reads.withLock { $0 } == 2)
        model.showCodexUsage = false
    }

    @Test
    func everyHookAgentReportsAMissingHelper() {
        let coordinator = makeCoordinator()
        var notices = 0
        coordinator.onFailure = { _ in notices += 1 }

        let binaryAgents = AgentIdentifier.hookAgents.filter { $0 != .openCode }
        for agent in binaryAgents {
            coordinator.installHooks(for: agent)
        }

        #expect(notices == binaryAgents.count)
        #expect(binaryAgents.allSatisfy { coordinator.setupFailures[$0] != nil })
    }

    @Test
    func aNoticeOffersAWayToSetup() {
        let model = AppModel()
        model.hooks.installCodexHooks()

        #expect(model.notice?.action == .openSetup)
        #expect(model.notice?.message.isEmpty == false)
    }

    @Test
    func sampleReportsSurviveARefresh() async throws {
        let coordinator = makeCoordinator()
        coordinator.loadSampleDoctorReports()
        let reports = coordinator.doctorReports

        coordinator.runHealthChecks()
        try await Task.sleep(for: .milliseconds(50))

        #expect(coordinator.doctorReports == reports)
    }

    @Test
    func installAllNeverOffersTheUsageBridgeWithoutClaude() {
        let coordinator = makeCoordinator()
        let agents = coordinator.installAllAgents
        #expect(!agents.contains(.claudeUsageBridge) || agents.contains(.claudeCode))
    }

    private func status(installed: Bool) -> ClaudeStatusLineInstallationStatus {
        let url = URL(fileURLWithPath: "/nonexistent")
        return ClaudeStatusLineInstallationStatus(
            claudeDirectory: url, settingsURL: url, scriptDirectoryURL: url, scriptURL: url, cacheURL: url, statusLineCommand: nil,
            hasStatusLine: installed, managedStatusLineConfigured: installed, managedStatusLineInstalled: installed,
            managedStatusLineNeedsRepair: false, hasConflictingStatusLine: false
        )
    }

    private static let claudeHooks = ClaudeHookInstallationStatus(
        claudeDirectory: URL(fileURLWithPath: "/nonexistent"), settingsURL: URL(fileURLWithPath: "/nonexistent"),
        manifestURL: URL(fileURLWithPath: "/nonexistent"), hooksBinaryURL: nil, managedHooksPresent: true, hasClaudeIslandHooks: false, manifest: nil
    )

    /// Claude Code set up without its limits said nothing about them (issue #35).
    @Test
    func missingClaudeLimitsAreOfferedUntilTurnedDown() {
        let coordinator = makeCoordinator()
        coordinator.claudeStatusLineStatus = status(installed: false)
        #expect(coordinator.claudeUsageSetup == nil, "no Claude Code to have limits")
        coordinator.claudeHookStatus = Self.claudeHooks
        coordinator.claudeStatusLineStatus = nil
        #expect(coordinator.claudeUsageSetup == nil, "not read yet")

        coordinator.claudeStatusLineStatus = status(installed: false)
        #expect(coordinator.claudeUsageSetup == .missing && coordinator.offeredClaudeUsageSetup == .missing)
        #expect(!coordinator.shouldAutoInstall(.claudeUsageBridge), "only the user puts it in")

        coordinator.claudeStatusLineStatus = status(installed: true)
        #expect(coordinator.claudeUsageSetup == .waiting)
        #expect(coordinator.offeredClaudeUsageSetup == nil, "no news to someone who's had it all along")
        coordinator.claudeUsageSnapshot = ClaudeUsageSnapshot(fiveHour: ClaudeUsageWindow(usedPercentage: 20, resetsAt: nil), sevenDay: nil)
        #expect(coordinator.claudeUsageSetup == nil)

        coordinator.claudeUsageSnapshot = nil
        coordinator.claudeStatusLineStatus = status(installed: false)
        coordinator.closeClaudeUsageOffer()
        #expect(coordinator.offeredClaudeUsageSetup == nil && coordinator.intentStore.intent(for: .claudeUsageBridge) == .uninstalled)
        #expect(coordinator.claudeUsageSetup == .missing, "Usage & Limits still says why")
    }

    /// Taken out in Settings, it isn't pushed again.
    @Test
    func removedClaudeLimitsAreNotOffered() {
        let coordinator = makeCoordinator()
        coordinator.claudeHookStatus = Self.claudeHooks
        coordinator.claudeStatusLineStatus = status(installed: false)
        coordinator.intentStore.setIntent(.uninstalled, for: .claudeUsageBridge)
        #expect(coordinator.offeredClaudeUsageSetup == nil)
    }

}
