import Foundation
import Observation
import SwiftUI
import Testing
@testable import NotchTuneApp
import NotchTuneCore

/// On the main actor: the first use of a font on another thread, while the main
/// one sets up AppKit, can leave the two waiting for each other.
@MainActor
struct IslandLiveActivityTests {
    @Test
    func workingPillSaysAgentsAreWorkingWhenOnlySubagentsRun() {
        var session = AgentSession(
            id: "bg", title: "Claude Code · api", tool: .claudeCode, origin: .live,
            attachmentState: .attached, phase: .running, summary: "2 agents working", updatedAt: .now
        )
        session.claudeMetadata = ClaudeSessionMetadata(
            activeSubagents: [
                ClaudeSubagentInfo(agentID: "a", agentType: "Explore", isBackground: true),
                ClaudeSubagentInfo(agentID: "b", agentType: "general-purpose", isBackground: true),
            ]
        )
        let activity = IslandLiveActivity.resolve(
            mode: .active, sessions: [session], finishedPeekSessionID: nil,
            runningSince: [:], attentionSince: [:]
        )
        #expect(activity?.kind == .working)
        #expect(activity?.subtitle == "2 agents working")

        session.claudeMetadata?.activeSubagents.removeLast()
        #expect(IslandLiveActivity.subagentsPhrase(session) == "Explore agent working")
    }

    private let now = Date(timeIntervalSince1970: 10_000)

    private func session(
        _ id: String,
        phase: SessionPhase,
        tool: AgentTool = .codex,
        currentTool: String? = nil,
        command: String? = nil,
        reply: String? = nil
    ) -> AgentSession {
        AgentSession(
            id: id,
            title: "Codex · \(id)",
            tool: tool,
            origin: .live,
            attachmentState: .attached,
            phase: phase,
            summary: phase.displayName,
            updatedAt: now.addingTimeInterval(-30),
            jumpTarget: JumpTarget(
                terminalApp: "Ghostty",
                workspaceName: id,
                paneTitle: "codex ~/\(id)",
                workingDirectory: "/tmp/\(id)",
                terminalSessionID: "ghostty-\(id)"
            ),
            codexMetadata: CodexSessionMetadata(
                lastAssistantMessage: reply,
                currentTool: currentTool,
                currentCommandPreview: command
            )
        )
    }

    @Test
    func offModeNeverWidens() {
        let result = IslandLiveActivity.resolve(
            mode: .off,
            sessions: [session("a", phase: .waitingForApproval)],
            finishedPeekSessionID: nil,
            runningSince: [:],
            attentionSince: [:]
        )
        #expect(result == nil)
    }

    @Test
    func eventsModeIgnoresWorkingSessions() {
        let result = IslandLiveActivity.resolve(
            mode: .events,
            sessions: [session("a", phase: .running)],
            finishedPeekSessionID: nil,
            runningSince: [:],
            attentionSince: [:]
        )
        #expect(result == nil)
    }

    @Test
    func activeModeShowsTheWorkingSessionWithItsTimer() {
        let start = now.addingTimeInterval(-125)
        let result = IslandLiveActivity.resolve(
            mode: .active,
            sessions: [session("notch", phase: .running, currentTool: "apply_patch", command: "Sources/App/AppModel.swift")],
            finishedPeekSessionID: nil,
            runningSince: ["notch": start],
            attentionSince: [:]
        )
        #expect(result?.kind == .working)
        #expect(result?.title == "Codex · notch")
        #expect(result?.subtitle == "Editing AppModel.swift")
        #expect(result?.since == start)
        #expect(IslandLiveActivity.elapsedText(since: start, now: now) == "2:05")
    }

    @Test
    func waitingBeatsFinishedBeatsWorking() {
        let sessions = [
            session("run", phase: .running),
            session("done", phase: .completed, reply: "**All** tests pass"),
            session("ask", phase: .waitingForAnswer),
        ]
        let waiting = IslandLiveActivity.resolve(
            mode: .active, sessions: sessions, finishedPeekSessionID: "done",
            runningSince: [:], attentionSince: [:]
        )
        #expect(waiting?.kind == .needsAnswer)
        #expect(waiting?.otherCount == 1)

        let finished = IslandLiveActivity.resolve(
            mode: .active, sessions: Array(sessions.prefix(2)), finishedPeekSessionID: "done",
            runningSince: [:], attentionSince: [:]
        )
        #expect(finished?.kind == .finished)
        #expect(finished?.subtitle == "All tests pass")
        #expect(finished?.otherCount == 1)
    }

    @Test
    func finishedPeekRequiresTheSessionToStillBeCompleted() {
        let result = IslandLiveActivity.resolve(
            mode: .events,
            sessions: [session("a", phase: .running)],
            finishedPeekSessionID: "a",
            runningSince: [:],
            attentionSince: [:]
        )
        #expect(result == nil)
    }

    @Test
    func activityPhrasesReadNaturally() {
        let bash = session("x", phase: .running, command: "$ swift test --filter Foo")
        #expect(IslandLiveActivity.activityPhrase(tool: "exec_command", session: bash) == "Running swift test --filter Foo")
        #expect(IslandLiveActivity.activityPhrase(tool: "image_generation", session: bash) == "Generating an image")
        #expect(IslandLiveActivity.activityPhrase(tool: "Grep", session: bash) == "Searching the codebase")
    }

    @Test
    func wingWidthGrowsWithTextButStaysClamped() {
        let metrics = IslandChromeMetrics.regular
        var activity = IslandLiveActivity(
            kind: .working, sessionID: "a", tool: .codex,
            title: "Codex · a", subtitle: nil, since: now, otherCount: 0
        )
        let short = activity.wingWidth(metrics: metrics, maxWingWidth: 400)
        activity.subtitle = "Running a very long command that keeps going and going and going"
        let long = activity.wingWidth(metrics: metrics, maxWingWidth: 400)
        let clamped = activity.wingWidth(metrics: metrics, maxWingWidth: 120)

        #expect(short >= metrics.notchedClosedMinimumWingReserve)
        #expect(long > short)
        #expect(long <= IslandLiveActivity.maxWingWidth)
        #expect(clamped == 120)
    }
}

@MainActor
@Suite(.serialized)
struct IslandLiveActivityModelTests {
    init() {
        ["appearance.island.v8.notch.liveActivity", "appearance.island.v8.topBar.liveActivity"]
            .forEach(UserDefaults.standard.removeObject(forKey:))
    }

    @Test
    func colorByAgentTintsTheCharacterWithTheSessionsBrandColor() {
        let keys = ["appearance.island.v8.notch.colorByAgent", "appearance.island.v8.topBar.colorByAgent"]
        keys.forEach(UserDefaults.standard.removeObject(forKey:))
        defer { keys.forEach(UserDefaults.standard.removeObject(forKey:)) }

        let model = AppModel()
        var session = AgentSession(
            id: "s", title: "Codex · s", tool: .codex, origin: .live,
            attachmentState: .attached, phase: .running, summary: "Running", updatedAt: .now
        )
        session.isProcessAlive = true
        model.state = SessionState(sessions: [session])
        #expect(model.islandClosedGlyphTint == nil)

        for profile in IslandAppearanceDisplayProfile.allCases {
            model.updateAppearancePreferences(for: profile) { $0.colorByAgent = true }
        }
        #expect(model.islandClosedGlyphTint == Color(hex: AgentTool.codex.brandColorHex))
        #expect(AppModel().appearancePreferences(for: .notch).colorByAgent)
    }

    @Test
    func liveActivityModeDefaultsToActiveAndPersistsPerProfile() {
        let model = AppModel()
        #expect(model.appearancePreferences(for: .notch).liveActivity == .active)

        model.updateAppearancePreferences(for: .notch) { $0.liveActivity = .events }
        #expect(AppModel().appearancePreferences(for: .notch).liveActivity == .events)
        #expect(AppModel().appearancePreferences(for: .topBar).liveActivity == .active)
    }

    @Test
    func runningTimerRestartsOnlyWhenATurnStarts() {
        let model = AppModel()
        let t0 = Date(timeIntervalSince1970: 1_000)
        var session = AgentSession(
            id: "s", title: "Codex · s", tool: .codex, origin: .live,
            attachmentState: .attached, phase: .running, summary: "Running", updatedAt: t0
        )
        model.state = SessionState(sessions: [session])

        model.noteRunningTransition(sessionID: "s", from: .completed, at: t0)
        #expect(model.runningSince["s"] == t0)

        // Still running: a later tool event must not reset the turn timer.
        model.noteRunningTransition(sessionID: "s", from: .running, at: t0.addingTimeInterval(30))
        #expect(model.runningSince["s"] == t0)

        session.phase = .completed
        model.state = SessionState(sessions: [session])
        model.noteRunningTransition(sessionID: "s", from: .running, at: t0.addingTimeInterval(60))
        #expect(model.runningSince["s"] == nil)
    }

    @Test
    func liveActivityIsResolvedOnceUntilAnInputChanges() {
        let model = AppModel()
        var session = AgentSession(
            id: "s", title: "Codex · s", tool: .codex, origin: .live,
            attachmentState: .attached, phase: .running, summary: "Running", updatedAt: .now,
            codexMetadata: CodexSessionMetadata(currentTool: "Read", currentCommandPreview: "Sources/AppModel.swift")
        )
        session.isProcessAlive = true
        model.state = SessionState(sessions: [session])

        // The closed pill reads it ~15 times per render pass.
        for _ in 0..<15 { _ = model.islandLiveActivity }
        #expect(model.islandLiveActivity?.subtitle == "Reading AppModel.swift")
        #expect(model.islandLiveActivityResolveCountForTests == 1)

        session.codexMetadata?.currentTool = "Bash"
        session.codexMetadata?.currentCommandPreview = "swift test"
        model.state = SessionState(sessions: [session])
        #expect(model.islandLiveActivity?.subtitle == "Running swift test")
        #expect(model.islandLiveActivityResolveCountForTests == 2)

        model.islandLiveActivityMode = .events
        #expect(model.islandLiveActivity == nil)
        #expect(model.islandLiveActivityResolveCountForTests == 3)
    }

    @Test
    func memoizedLiveActivityStillInvalidatesItsObservers() {
        let model = AppModel()
        var session = AgentSession(
            id: "s", title: "Codex · s", tool: .codex, origin: .live,
            attachmentState: .attached, phase: .running, summary: "Running", updatedAt: .now
        )
        session.isProcessAlive = true
        model.state = SessionState(sessions: [session])
        _ = model.islandLiveActivity // warm every cache

        let changes = ObservationFlag()
        withObservationTracking { _ = model.islandLiveActivity } onChange: { changes.fire() }
        session.phase = .waitingForApproval
        model.state = SessionState(sessions: [session])
        #expect(changes.fired)
        #expect(model.islandLiveActivity?.kind == .needsApproval)
    }

    @Test
    func finishedPeekIsSkippedWhenLiveActivityIsOff() {
        let model = AppModel()
        model.islandLiveActivityMode = .off
        model.beginFinishedPeek(for: "s")
        #expect(model.finishedPeekSessionID == nil)
        model.islandLiveActivityMode = .active
        model.beginFinishedPeek(for: "s")
        #expect(model.finishedPeekSessionID == "s")
    }

    @Test
    func aSmallDisplayKeepsTheClosedNotchOutOfTheMenuBar() {
        let model = AppModel()
        let profile = model.activeAppearanceProfile
        let original = model.appearancePreferences(for: profile).keepVisibleWhenIdle
        let originalHide = model.hideOnSmallDisplays
        defer {
            model.updateAppearancePreferences(for: profile) { $0.keepVisibleWhenIdle = original }
            model.hideOnSmallDisplays = originalHide
        }
        model.notchStatus = .closed
        // Something would otherwise keep it out.
        model.updateAppearancePreferences(for: profile) { $0.keepVisibleWhenIdle = true }
        #expect(!model.shouldCollapseClosedNotch)

        model.isOverlayDisplaySmall = true
        model.hideOnSmallDisplays = true
        #expect(model.shouldCollapseClosedNotch)
        // Pointing at it still peeks it out.
        model.notePointerInsideClosedArea()
        #expect(model.isPeeking)
        model.notePointerExitedClosedArea()

        model.hideOnSmallDisplays = false
        #expect(!model.shouldCollapseClosedNotch)
    }

    @Test
    func smallMeansNarrowerThanFourteenHundredPoints() {
        #expect(AppModel.isSmallDisplay(CGSize(width: 1280, height: 800)))
        #expect(AppModel.isSmallDisplay(CGSize(width: 1366, height: 768)))
        #expect(!AppModel.isSmallDisplay(CGSize(width: 1440, height: 900)))
        #expect(!AppModel.isSmallDisplay(CGSize(width: 1512, height: 982)))
        #expect(!AppModel.isSmallDisplay(.zero))
    }

    @Test
    func keepVisibleWhenIdleStopsTheIdleNotchTuckingAway() {
        let model = AppModel()
        let profile = model.activeAppearanceProfile
        let original = model.appearancePreferences(for: profile).keepVisibleWhenIdle
        defer { model.updateAppearancePreferences(for: profile) { $0.keepVisibleWhenIdle = original } }
        model.notchStatus = .closed

        model.updateAppearancePreferences(for: profile) { $0.keepVisibleWhenIdle = false }
        #expect(model.shouldHideClosedNotch)
        #expect(model.shouldCollapseClosedNotch)

        model.updateAppearancePreferences(for: profile) { $0.keepVisibleWhenIdle = true }
        #expect(!model.shouldHideClosedNotch)
        #expect(!model.shouldCollapseClosedNotch)
        // A fullscreen app still hides it.
        model.isOverlayDisplayFullscreen = true
        #expect(model.shouldCollapseClosedNotch)
    }

    @Test
    func theLastAgentFinishingStillShowsItsPeek() {
        // Nothing running, no music: the closed notch would normally tuck
        // away, which hid the "finished" peek of the agent that just ended.
        let model = AppModel()
        model.islandLiveActivityMode = .active
        model.notchStatus = .closed
        #expect(model.shouldHideClosedNotch)
        model.beginFinishedPeek(for: "s")
        #expect(!model.shouldHideClosedNotch)
        #expect(!model.isIslandInactive)
    }
}

private final class ObservationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var _fired = false
    var fired: Bool { lock.withLock { _fired } }
    func fire() { lock.withLock { _fired = true } }
}
