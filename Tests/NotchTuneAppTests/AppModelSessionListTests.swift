import Foundation
import SwiftUI
import Testing
@testable import NotchTuneApp
import NotchTuneCore

@MainActor
@Suite(.serialized)
struct AppModelSessionListTests {
    init() {
        [
            "appearance.island.v8.stateIndicator",
            "appearance.island.v8.sessionGroup",
            "appearance.island.v8.sessionSort",
            "appearance.island.v8.completedStaleThreshold",
            "appearance.island.v8.notch.rightSlot",
            "appearance.island.v8.notch.centerLabel",
            "appearance.island.v8.notch.stateIndicator",
            "appearance.island.v8.notch.sessionGroup",
            "appearance.island.v8.notch.sessionSort",
            "appearance.island.v8.notch.completedStaleThreshold",
            "appearance.island.v8.notch.autoHideWhenInactive",
            "appearance.island.v8.notch.keepVisibleWhenIdle",
            "appearance.island.v8.topBar.rightSlot",
            "appearance.island.v8.topBar.centerLabel",
            "appearance.island.v8.topBar.stateIndicator",
            "appearance.island.v8.topBar.sessionGroup",
            "appearance.island.v8.topBar.sessionSort",
            "appearance.island.v8.topBar.completedStaleThreshold",
            "appearance.island.v8.topBar.autoHideWhenInactive",
            "appearance.island.v8.topBar.keepVisibleWhenIdle",
            "app.suppressFrontmostNotifications",
            "feature.completionReply.enabled",
            "overlay.sound.muted",
        ].forEach(UserDefaults.standard.removeObject(forKey:))
    }

    @Test
    func islandListSessionsOnlyIncludeLiveAttachedSessions() {
        let now = Date(timeIntervalSince1970: 2_000)
        let model = AppModel()

        var liveSession = AgentSession(
            id: "live-session",
            title: "Claude · active",
            tool: .claudeCode,
            origin: .live,
            attachmentState: .attached,
            phase: .running,
            summary: "Running",
            updatedAt: now,
            jumpTarget: JumpTarget(
                terminalApp: "Ghostty",
                workspaceName: "active",
                paneTitle: "claude ~/active",
                workingDirectory: "/tmp/active",
                terminalSessionID: "ghostty-1"
            ),
            claudeMetadata: ClaudeSessionMetadata(
                transcriptPath: "/tmp/live.jsonl",
                currentTool: "Task"
            )
        )
        liveSession.isProcessAlive = true

        model.state = SessionState(
            sessions: [
                liveSession,
                AgentSession(
                    id: "recent-session",
                    title: "Claude · recent",
                    tool: .claudeCode,
                    origin: .live,
                    attachmentState: .stale,
                    phase: .completed,
                    summary: "Finished",
                    updatedAt: now.addingTimeInterval(-300),
                    jumpTarget: JumpTarget(
                        terminalApp: "Ghostty",
                        workspaceName: "recent",
                        paneTitle: "claude ~/recent",
                        workingDirectory: "/tmp/recent",
                        terminalSessionID: "ghostty-2"
                    ),
                    claudeMetadata: ClaudeSessionMetadata(
                        transcriptPath: "/tmp/recent.jsonl",
                        lastAssistantMessage: "Finished"
                    )
                ),
            ]
        )

        #expect(model.surfacedSessions.map(\.id) == ["live-session"])
        #expect(model.recentSessions.map(\.id) == ["recent-session"])
        #expect(model.islandListSessions.map(\.id) == ["live-session"])
    }

    @Test
    func islandListDeduplicatesSessionsSharingTheSameLiveGhosttyTerminal() {
        let now = Date(timeIntervalSince1970: 2_000)
        let model = AppModel()

        var runningLive = AgentSession(
            id: "running-live",
            title: "Codex · open-island",
            tool: .codex,
            origin: .live,
            attachmentState: .attached,
            phase: .running,
            summary: "Current live turn",
            updatedAt: now,
            jumpTarget: JumpTarget(
                terminalApp: "Ghostty",
                workspaceName: "open-island",
                paneTitle: "codex ~/p/open-island",
                workingDirectory: "/tmp/open-island",
                terminalSessionID: "ghostty-split-1"
            )
        )
        runningLive.isProcessAlive = true

        var oldTurnSameSplit = AgentSession(
            id: "old-turn-same-split",
            title: "Codex · open-island",
            tool: .codex,
            origin: .live,
            attachmentState: .attached,
            phase: .completed,
            summary: "Historical turn on the same split",
            updatedAt: now.addingTimeInterval(-90),
            jumpTarget: JumpTarget(
                terminalApp: "Ghostty",
                workspaceName: "open-island",
                paneTitle: "codex ~/p/open-island",
                workingDirectory: "/tmp/open-island",
                terminalSessionID: "ghostty-split-1"
            )
        )
        oldTurnSameSplit.isProcessAlive = true

        var otherLive = AgentSession(
            id: "other-live",
            title: "Codex · open-island",
            tool: .codex,
            origin: .live,
            attachmentState: .attached,
            phase: .completed,
            summary: "Another live split",
            updatedAt: now.addingTimeInterval(-30),
            jumpTarget: JumpTarget(
                terminalApp: "Ghostty",
                workspaceName: "open-island",
                paneTitle: "codex ~/p/open-island",
                workingDirectory: "/tmp/open-island",
                terminalSessionID: "ghostty-split-2"
            )
        )
        otherLive.isProcessAlive = true

        model.state = SessionState(
            sessions: [runningLive, oldTurnSameSplit, otherLive]
        )

        #expect(model.surfacedSessions.map(\.id) == ["running-live", "other-live"])
        #expect(model.recentSessions.map(\.id).contains("old-turn-same-split"))
        #expect(model.liveSessionCount == 2)
        #expect(model.liveRunningCount == 1)
        #expect(model.liveAttentionCount == 0)
    }

    @Test
    func sessionBootstrapPlaceholderAppearsWhileStartupResolutionIsPending() {
        let now = Date(timeIntervalSince1970: 2_000)
        let model = AppModel()
        model.isResolvingInitialLiveSessions = true
        model.state = SessionState(
            sessions: [
                AgentSession(
                    id: "recovered-session",
                    title: "Codex · open-island",
                    tool: .codex,
                    origin: .live,
                    attachmentState: .stale,
                    phase: .running,
                    summary: "Recovered from cache",
                    updatedAt: now
                ),
            ]
        )

        #expect(model.liveSessionCount == 0)
        #expect(model.shouldShowSessionBootstrapPlaceholder)
    }

    @Test
    func sessionBootstrapPlaceholderClearsOnceALiveSessionIsConfirmed() {
        let now = Date(timeIntervalSince1970: 2_000)
        let model = AppModel()
        model.isResolvingInitialLiveSessions = true

        var liveSession = AgentSession(
            id: "live-session",
            title: "Codex · open-island",
            tool: .codex,
            origin: .live,
            attachmentState: .attached,
            phase: .running,
            summary: "Working",
            updatedAt: now
        )
        liveSession.isProcessAlive = true

        model.state = SessionState(sessions: [liveSession])

        #expect(model.liveSessionCount == 1)
        #expect(!model.shouldShowSessionBootstrapPlaceholder)
    }

    @Test
    func freshCompletedSessionsSortAheadOfV8StaleCompletedSessions() {
        let now = Date()
        let model = AppModel()

        var staleCompleted = AgentSession(
            id: "stale-completed",
            title: "Codex · stale",
            tool: .codex,
            origin: .live,
            attachmentState: .attached,
            phase: .completed,
            summary: "Finished earlier",
            updatedAt: now.addingTimeInterval(-301),
            jumpTarget: JumpTarget(
                terminalApp: "Ghostty",
                workspaceName: "stale",
                paneTitle: "codex ~/stale",
                workingDirectory: "/tmp/stale",
                terminalSessionID: "ghostty-stale"
            )
        )
        staleCompleted.isProcessAlive = true

        var freshCompleted = AgentSession(
            id: "fresh-completed",
            title: "Codex · fresh",
            tool: .codex,
            origin: .live,
            attachmentState: .attached,
            phase: .completed,
            summary: "Finished just now",
            updatedAt: now.addingTimeInterval(-299),
            jumpTarget: JumpTarget(
                terminalApp: "Ghostty",
                workspaceName: "fresh",
                paneTitle: "codex ~/fresh",
                workingDirectory: "/tmp/fresh",
                terminalSessionID: "ghostty-fresh"
            )
        )
        freshCompleted.isProcessAlive = true

        model.state = SessionState(sessions: [staleCompleted, freshCompleted])

        #expect(model.islandListSessions.map(\.id) == ["fresh-completed", "stale-completed"])
    }

    @Test
    func islandSessionSectionsGroupStaleCompletedIntoIdle() {
        let now = Date()
        let model = AppModel()
        model.islandSessionGroup = .state
        model.completedStaleThreshold = .fiveMinutes

        var approval = listSession(id: "approval", phase: .waitingForApproval, updatedAt: now)
        approval.permissionRequest = PermissionRequest(
            title: "Approve",
            summary: "Run tool",
            affectedPath: "/tmp"
        )

        var done = listSession(id: "done", phase: .completed, updatedAt: now.addingTimeInterval(-60))
        var stale = listSession(id: "stale", phase: .completed, updatedAt: now.addingTimeInterval(-360))
        approval.isProcessAlive = true
        done.isProcessAlive = true
        stale.isProcessAlive = true

        model.state = SessionState(sessions: [stale, done, approval])

        #expect(model.islandSessionSections.map(\.id) == ["state-approval", "state-done", "state-idle"])
        #expect(model.islandSessionSections.map(\.sessions.first?.id) == ["approval", "done", "stale"])
    }

    @Test
    func foldedIdleStackFitsOneCardWithoutRenderingRows() throws {
        let sessions = ["website", "api", "notes", "docs"].map {
            listSession(id: $0, phase: .completed, updatedAt: .now.addingTimeInterval(-600))
        }
        let stack = IdleSessionStack(model: AppModel(), sessions: sessions, inset: 8) {
            Color.red.frame(height: 400)
        }
        let size = try renderToolView(stack, name: "idle-stack", width: 340)
        #expect(size.height > 50 && size.height < 120)
    }

    @Test
    func idleStackRespectsTimeoutAndClearsOnlyDisplayedCompletions() {
        let model = AppModel()
        model.completedStaleThreshold = .fiveMinutes
        let now = Date.now
        func session(_ id: String, _ phase: SessionPhase, age: Double = 600) -> AgentSession {
            var row = listSession(id: id, phase: phase, updatedAt: now.addingTimeInterval(-age))
            row.isProcessAlive = true
            return row
        }
        let a = session("a", .completed)
        let b = session("b", .completed, age: 300)
        let fresh = session("fresh", .completed, age: 60)
        let running = session("busy", .running)
        let waiting = session("waiting", .waitingForAnswer)
        model.state = SessionState(sessions: [a, b, running, waiting, fresh])
        for grouping in IslandSessionGroup.allCases {
            model.islandSessionGroup = grouping
            let sections = model.sessionSections(at: now)
            #expect(sections.last?.id == "state-idle")
            #expect(sections.last?.sessions.map(\.id) == ["b", "a"])
            #expect(Set(sections.dropLast().flatMap(\.sessions).map(\.id)) == ["busy", "waiting", "fresh"])
        }
        model.state = SessionState(sessions: [a, session("b", .running), fresh])
        model.clearIdleSessions([a, b])
        #expect(Set(model.islandListSessions.map(\.id)) == ["b", "fresh"])
        #expect(model.state.sessions.count == 3)
        model.state = SessionState(sessions: [session("a", .running), b])
        #expect(model.islandListSessions.count == 2)
        model.state = SessionState(sessions: [a, b])
        #expect(model.islandListSessions.count == 2)
        // Cleared to the last one, the list says so and can bring them back.
        model.clearIdleSessions([a, b])
        #expect(model.islandListSessions.isEmpty && model.hasOnlyClearedSessions)
        model.showClearedSessions()
        #expect(model.islandListSessions.count == 2 && !model.hasOnlyClearedSessions)
        // While a message is typed, a finished agent waits; one that asks doesn't.
        model.state = SessionState(sessions: [a, waiting])
        model.overlay.notchStatus = .opened
        model.overlay.hasChatDraft = true
        #expect(model.overlay.shouldPreserveCurrentNotificationSurface(against: .sessionList(actionableSessionID: "a")))
        #expect(!model.overlay.shouldPreserveCurrentNotificationSurface(against: .sessionList(actionableSessionID: "waiting")))
        model.overlay.hasChatDraft = false
        model.state = SessionState(sessions: [a, b])
        model.completedStaleThreshold = .never
        #expect(!model.islandSessionSections.contains { $0.id == "state-idle" })
    }

    @Test
    func islandSessionSectionsKeepCompletedInDoneWhenStaleThresholdIsNever() {
        let now = Date()
        let model = AppModel()
        model.islandSessionGroup = .state
        model.completedStaleThreshold = .never

        var oldDone = listSession(id: "old-done", phase: .completed, updatedAt: now.addingTimeInterval(-86_400))
        oldDone.isProcessAlive = true
        model.state = SessionState(sessions: [oldDone])

        #expect(model.islandSessionSections.map(\.id) == ["state-done"])
        #expect(model.islandSessionSections.first?.sessions.first?.id == "old-done")
    }

    @Test
    func islandSessionListCanSortByLastUpdate() {
        let now = Date()
        let model = AppModel()
        model.islandSessionSort = .lastUpdate

        var olderRunning = listSession(id: "older-running", phase: .running, updatedAt: now.addingTimeInterval(-120))
        var newerCompleted = listSession(id: "newer-completed", phase: .completed, updatedAt: now.addingTimeInterval(-10))
        olderRunning.isProcessAlive = true
        newerCompleted.isProcessAlive = true

        model.state = SessionState(sessions: [olderRunning, newerCompleted])

        #expect(model.islandListSessions.map(\.id) == ["newer-completed", "older-running"])
    }

    @Test
    func islandAppearancePreferencesPersistPerDisplayProfile() {
        let model = AppModel()
        model.updateAppearancePreferences(for: .notch) {
            $0.usageDisplay = .hidden
            $0.sessionGroup = .state
            $0.sessionStateIndicator = .bar
            $0.completedStaleThreshold = .twoMinutes
        }
        model.updateAppearancePreferences(for: .topBar) {
            $0.usageDisplay = .compact
            $0.sessionGroup = .project
            $0.sessionStateIndicator = .tint
            $0.completedStaleThreshold = .never
        }

        model.overlayPlacementDiagnostics = placementDiagnostics(mode: .notch)
        #expect(model.islandUsageDisplay == .hidden)
        #expect(model.islandSessionGroup == .state)
        #expect(model.islandSessionStateIndicator == .bar)
        #expect(model.completedStaleThreshold == .twoMinutes)

        model.overlayPlacementDiagnostics = placementDiagnostics(mode: .topBar)
        #expect(model.islandUsageDisplay == .compact)
        #expect(model.islandSessionGroup == .project)
        #expect(model.islandSessionStateIndicator == .tint)
        #expect(model.completedStaleThreshold == .never)

        let reloaded = AppModel()
        reloaded.overlayPlacementDiagnostics = placementDiagnostics(mode: .notch)
        #expect(reloaded.islandUsageDisplay == .hidden)
        #expect(reloaded.islandSessionGroup == .state)
        #expect(reloaded.islandSessionStateIndicator == .bar)
        reloaded.overlayPlacementDiagnostics = placementDiagnostics(mode: .topBar)
        #expect(reloaded.islandUsageDisplay == .compact)
        #expect(reloaded.islandSessionGroup == .project)
        #expect(reloaded.islandSessionStateIndicator == .tint)
        #expect(reloaded.completedStaleThreshold == .never)
    }

    @Test
    func jumpToSessionClosesOverlayBeforeTerminalJumpFinishes() async throws {
        let now = Date(timeIntervalSince1970: 2_000)
        let model = AppModel { _ in
            Thread.sleep(forTimeInterval: 0.25)
            return TerminalJumpResult(message: "Focused the matching Ghostty terminal.")
        }
        model.notchStatus = .opened
        model.notchOpenReason = .click
        model.islandSurface = .sessionList()

        let session = AgentSession(
            id: "live-session",
            title: "Codex · open-island",
            tool: .codex,
            origin: .live,
            attachmentState: .attached,
            phase: .running,
            summary: "Running",
            updatedAt: now,
            jumpTarget: JumpTarget(
                terminalApp: "Ghostty",
                workspaceName: "open-island",
                paneTitle: "codex ~/p/open-island",
                workingDirectory: "/tmp/open-island",
                terminalSessionID: "ghostty-1"
            )
        )

        model.jumpToSession(session)

        #expect(model.notchStatus == .closed)
        #expect(model.notchOpenReason == nil)
        #expect(model.islandSurface == .sessionList())

        let expected = "Focused the matching Ghostty terminal."
        for _ in 0..<20 {
            if model.lastActionMessage == expected { break }
            try await Task.sleep(for: .milliseconds(100))
        }

        #expect(model.lastActionMessage == expected)
    }

    @Test
    func rolloutEventsDoNotPromoteRecoveredSessionsToAttachedDuringColdStart() {
        let now = Date(timeIntervalSince1970: 2_000)
        let model = AppModel()
        model.isResolvingInitialLiveSessions = true
        model.state = SessionState(
            sessions: [
                AgentSession(
                    id: "recovered-session",
                    title: "Codex · open-island",
                    tool: .codex,
                    origin: .live,
                    attachmentState: .stale,
                    phase: .running,
                    summary: "Recovered from cache",
                    updatedAt: now
                ),
            ]
        )

        model.applyTrackedEvent(
            .activityUpdated(
                SessionActivityUpdated(
                    sessionID: "recovered-session",
                    summary: "Reading recent rollout lines.",
                    phase: .running,
                    timestamp: now.addingTimeInterval(1)
                )
            ),
            updateLastActionMessage: false,
            ingress: .rollout
        )

        #expect(model.liveSessionCount == 0)
        #expect(model.state.session(id: "recovered-session")?.attachmentState == .stale)
        #expect(model.shouldShowSessionBootstrapPlaceholder)
    }

    @Test
    func bridgeEventsStillPromoteSessionsToAttached() {
        let now = Date(timeIntervalSince1970: 2_000)
        let model = AppModel()
        model.state = SessionState(
            sessions: [
                AgentSession(
                    id: "live-session",
                    title: "Codex · open-island",
                    tool: .codex,
                    origin: .live,
                    attachmentState: .stale,
                    phase: .running,
                    summary: "Recovered from cache",
                    updatedAt: now
                ),
            ]
        )

        model.applyTrackedEvent(
            .activityUpdated(
                SessionActivityUpdated(
                    sessionID: "live-session",
                    summary: "Bridge says the agent is running.",
                    phase: .running,
                    timestamp: now.addingTimeInterval(1)
                )
            ),
            updateLastActionMessage: false,
            ingress: .bridge
        )

        #expect(model.liveSessionCount == 1)
        #expect(model.state.session(id: "live-session")?.attachmentState == .attached)
    }

    @Test
    func rolloutCompletionDoesNotPresentNotificationDuringColdStart() {
        let now = Date(timeIntervalSince1970: 2_000)
        let model = AppModel()
        model.isResolvingInitialLiveSessions = true
        model.notchStatus = .closed
        model.notchOpenReason = nil
        model.state = SessionState(
            sessions: [
                AgentSession(
                    id: "recovered-session",
                    title: "Codex · open-island",
                    tool: .codex,
                    origin: .live,
                    attachmentState: .stale,
                    phase: .running,
                    summary: "Recovered from cache",
                    updatedAt: now
                ),
            ]
        )

        model.applyTrackedEvent(
            .sessionCompleted(
                SessionCompleted(
                    sessionID: "recovered-session",
                    summary: "Recovered rollout finished.",
                    timestamp: now.addingTimeInterval(1)
                )
            ),
            updateLastActionMessage: false,
            ingress: .rollout
        )

        #expect(model.notchStatus == .closed)
        #expect(model.notchOpenReason == nil)
        #expect(model.islandSurface == .sessionList())
    }

    @Test
    func bridgeNotificationIsSuppressedWhenSessionIsAlreadyFrontmost() async throws {
        let now = Date(timeIntervalSince1970: 2_000)
        let model = AppModel(
            isNotificationSessionAlreadyFrontmost: { session in
                session.id == "frontmost-session"
            }
        )
        model.notchStatus = .closed
        model.notchOpenReason = nil
        model.state = SessionState(
            sessions: [
                AgentSession(
                    id: "frontmost-session",
                    title: "Codex · open-island",
                    tool: .codex,
                    origin: .live,
                    attachmentState: .attached,
                    phase: .running,
                    summary: "Already focused in the front terminal.",
                    updatedAt: now
                ),
            ]
        )

        model.applyTrackedEvent(
            .permissionRequested(
                PermissionRequested(
                    sessionID: "frontmost-session",
                    request: PermissionRequest(
                        title: "Edit",
                        summary: "main.swift",
                        affectedPath: "/tmp/main.swift"
                    ),
                    timestamp: now.addingTimeInterval(1)
                )
            ),
            updateLastActionMessage: false,
            ingress: .bridge
        )

        for _ in 0..<20 {
            await Task.yield()
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(model.notchStatus == .closed)
        #expect(model.notchOpenReason == nil)
        #expect(model.islandSurface == .sessionList())
    }

    @Test
    func bridgeNotificationStillPresentsWhenSessionIsNotFrontmost() async throws {
        let now = Date(timeIntervalSince1970: 2_000)
        let model = AppModel(
            isNotificationSessionAlreadyFrontmost: { _ in false }
        )
        model.notchStatus = .closed
        model.notchOpenReason = nil
        model.state = SessionState(
            sessions: [
                AgentSession(
                    id: "background-session",
                    title: "Codex · open-island",
                    tool: .codex,
                    origin: .live,
                    attachmentState: .attached,
                    phase: .running,
                    summary: "Needs approval.",
                    updatedAt: now
                ),
            ]
        )

        model.applyTrackedEvent(
            .permissionRequested(
                PermissionRequested(
                    sessionID: "background-session",
                    request: PermissionRequest(
                        title: "Edit",
                        summary: "main.swift",
                        affectedPath: "/tmp/main.swift"
                    ),
                    timestamp: now.addingTimeInterval(1)
                )
            ),
            updateLastActionMessage: false,
            ingress: .bridge
        )

        #expect(await becomesTrue { model.notchStatus == .opened })
        #expect(model.notchOpenReason == .notification)
        #expect(model.islandSurface == .sessionList(actionableSessionID: "background-session"))
    }

    @Test
    func hoverOpenedSessionListAutoCollapsesOnPointerExit() async throws {
        let model = AppModel()
        model.notchStatus = .opened
        model.notchOpenReason = .hover
        model.islandSurface = .sessionList()

        #expect(model.shouldAutoCollapseOnMouseLeave)

        model.handlePointerExitedIslandSurface()
        #expect(await becomesTrue { model.notchStatus == .closed })
        #expect(model.notchOpenReason == nil)
        #expect(model.islandSurface == .sessionList())
    }

    @Test
    func continuousMotionOutsideDoesNotPostponeClosing() async throws {
        let model = AppModel()
        model.notchStatus = .opened
        model.notchOpenReason = .hover
        model.notePointerInsideIslandSurface()
        for _ in 0..<20 {
            model.handlePointerExitedIslandSurface()
            try await Task.sleep(for: .milliseconds(40))
            if model.notchStatus == .closed { break }
        }
        #expect(model.notchStatus == .closed)
    }

    @Test
    func previewStartingDuringExitGraceKeepsTheNotchOpen() async throws {
        let model = AppModel()
        model.notchStatus = .opened
        model.notchOpenReason = .hover
        model.handlePointerExitedIslandSurface()
        model.overlay.keepsIslandOpenForPreview = true
        try await Task.sleep(for: .milliseconds(240))
        #expect(model.notchStatus == .opened)
        model.overlay.keepsIslandOpenForPreview = false
        model.handlePointerExitedIslandSurface()
        #expect(await becomesTrue { model.notchStatus == .closed })
    }

    @Test
    func pointerReentryDuringExitGraceKeepsHoverOpenedPanelOpen() async throws {
        let model = AppModel()
        model.notchStatus = .opened
        model.notchOpenReason = .hover
        model.islandSurface = .sessionList()

        model.notePointerInsideIslandSurface()
        model.handlePointerExitedIslandSurface()
        model.notePointerInsideIslandSurface()
        try await Task.sleep(for: .milliseconds(240))

        #expect(model.notchStatus == .opened)
        #expect(model.notchOpenReason == .hover)
        #expect(model.islandSurface == .sessionList())
    }

    @Test
    func closeTransitionSetsStateImmediatelyAndClearsPending() {
        let model = AppModel()
        model.notchStatus = .opened
        model.notchOpenReason = .hover
        model.islandSurface = .sessionList()

        model.notchClose()

        // State changes immediately; pending clears synchronously in tests
        // (no panel → fadeOutAndClose calls completion inline).
        #expect(model.notchStatus == .closed)
        #expect(model.notchOpenReason == nil)
        #expect(!model.isOverlayCloseTransitionPending)
    }

    @Test
    func clickedSessionListDoesNotAutoCollapseOnPointerExit() {
        let model = AppModel()
        model.notchStatus = .opened
        model.notchOpenReason = .click
        model.islandSurface = .sessionList()

        #expect(!model.shouldAutoCollapseOnMouseLeave)

        model.notePointerInsideIslandSurface()
        model.handlePointerExitedIslandSurface()

        #expect(model.notchStatus == .opened)
        #expect(model.notchOpenReason == .click)
        #expect(model.islandSurface == .sessionList())
    }

    @Test
    func completionNotificationRequiresSurfaceEntryBeforePointerExitCollapse() {
        let model = AppModel()
        // Add a completed session so autoDismissesWhenPresentedAsNotification can check phase
        model.applyTrackedEvent(
            .sessionStarted(SessionStarted(
                sessionID: "session-1",
                title: "Test",
                tool: .codex,
                summary: "Done",
                timestamp: .now
            )),
            updateLastActionMessage: false
        )
        model.applyTrackedEvent(
            .sessionCompleted(SessionCompleted(
                sessionID: "session-1",
                summary: "Done",
                timestamp: .now
            )),
            updateLastActionMessage: false
        )
        model.notchStatus = .opened
        model.notchOpenReason = .notification
        model.islandSurface = .sessionList(actionableSessionID: "session-1")

        #expect(model.shouldAutoCollapseOnMouseLeave)

        model.handlePointerExitedIslandSurface()

        #expect(model.notchStatus == .opened)
        #expect(model.notchOpenReason == .notification)

        model.notePointerInsideIslandSurface()
        model.handlePointerExitedIslandSurface()

        #expect(model.notchStatus == .closed)
        #expect(model.notchOpenReason == nil)
    }

    @Test
    func completionNotificationDefersTimedCollapseWhilePointerIsInside() {
        let model = AppModel()
        model.applyTrackedEvent(
            .sessionStarted(SessionStarted(
                sessionID: "session-1",
                title: "Test",
                tool: .codex,
                summary: "Done",
                timestamp: .now
            )),
            updateLastActionMessage: false
        )
        model.applyTrackedEvent(
            .sessionCompleted(SessionCompleted(
                sessionID: "session-1",
                summary: "Done",
                timestamp: .now
            )),
            updateLastActionMessage: false
        )
        model.notchStatus = .opened
        model.notchOpenReason = .notification
        model.islandSurface = .sessionList(actionableSessionID: "session-1")

        #expect(model.shouldAutoCollapseOnMouseLeave)
        #expect(!model.shouldDeferTimedNotificationAutoCollapse)

        model.notePointerInsideIslandSurface()

        #expect(model.shouldDeferTimedNotificationAutoCollapse)

        model.handlePointerExitedIslandSurface()

        #expect(model.notchStatus == .closed)
        #expect(model.notchOpenReason == nil)
    }

    @Test
    func actionableNotificationDoesNotCollapseOnMouseLeaveEvenIfIslandIsInactive() {
        let model = AppModel()
        let originalAutoHide = model.appearancePreferences(for: model.activeAppearanceProfile).autoHideWhenInactive
        defer {
            model.updateAppearancePreferences(for: model.activeAppearanceProfile) {
                $0.autoHideWhenInactive = originalAutoHide
            }
        }
        // Configure appearance preference to auto-hide when inactive (to make shouldAutoHideIsland true when empty/idle)
        model.updateAppearancePreferences(for: model.activeAppearanceProfile) {
            $0.autoHideWhenInactive = true
        }

        // Add a session that is waiting for approval
        model.applyTrackedEvent(
            .sessionStarted(SessionStarted(
                sessionID: "session-1",
                title: "Test",
                tool: .codex,
                summary: "Waiting",
                timestamp: .now
            )),
            updateLastActionMessage: false
        )
        model.applyTrackedEvent(
            .permissionRequested(PermissionRequested(
                sessionID: "session-1",
                request: PermissionRequest(
                    title: "Allow access?",
                    summary: "Allow access?",
                    affectedPath: "/some/path"
                ),
                timestamp: .now
            )),
            updateLastActionMessage: false
        )

        model.notchStatus = .opened
        model.notchOpenReason = .notification
        model.islandSurface = .sessionList(actionableSessionID: "session-1")

        // Actionable notification must never auto-collapse on mouse leave, even if the island is inactive.
        #expect(!model.shouldAutoCollapseOnMouseLeave)

        // Simulating pointer entry and exit
        model.notePointerInsideIslandSurface()
        model.handlePointerExitedIslandSurface()

        // It should NOT collapse (notchStatus remains .opened)
        #expect(model.notchStatus == .opened)
        #expect(model.notchOpenReason == .notification)
    }

    @Test
    func completionNotificationHoverCancelsPendingTimedCollapse() {
        let model = AppModel()
        model.state = SessionState(
            sessions: [
                AgentSession(
                    id: "session-1",
                    title: "Test",
                    tool: .codex,
                    attachmentState: .attached,
                    phase: .completed,
                    summary: "Done",
                    updatedAt: .now
                )
            ]
        )

        model.notchOpen(reason: .notification, surface: .sessionList(actionableSessionID: "session-1"))

        #expect(model.hasPendingNotificationAutoCollapse)

        model.notePointerInsideIslandSurface()

        #expect(!model.hasPendingNotificationAutoCollapse)
        #expect(model.shouldDeferTimedNotificationAutoCollapse)
        #expect(model.notchStatus == .opened)
        #expect(model.notchOpenReason == .notification)
    }

    @Test
    func busyAgentActivityDoesNotKeepPostponingTheCompletionToastCollapse() async throws {
        let model = AppModel()
        model.overlay.notificationSurfaceAutoCollapseDelay = 0.2
        model.state = SessionState(sessions: [
            listSession(id: "done", phase: .completed, updatedAt: .now),
            listSession(id: "busy", phase: .running, updatedAt: .now),
        ])
        model.notchStatus = .opened
        model.notchOpenReason = .notification
        model.islandSurface = .sessionList(actionableSessionID: "done")

        // Another agent keeps working (a tool event every 50ms) for well
        // past the toast's lifetime: the toast must still collapse on time.
        for tick in 0..<14 {
            model.applyTrackedEvent(
                .activityUpdated(SessionActivityUpdated(
                    sessionID: "busy",
                    summary: "Running tool \(tick)",
                    phase: .running,
                    timestamp: .now
                )),
                updateLastActionMessage: false
            )
            try await Task.sleep(for: .milliseconds(50))
        }

        #expect(model.notchStatus == .closed)
        #expect(model.notchOpenReason == nil)
    }

    @Test
    func mergeDiscoveredClaudeSessionsPreservesRegistryJumpTargetAndAddsTranscriptMetadata() {
        let now = Date(timeIntervalSince1970: 2_000)
        let model = AppModel()
        model.state = SessionState(
            sessions: [
                AgentSession(
                    id: "claude-session",
                    title: "Claude · open-island",
                    tool: .claudeCode,
                    origin: .live,
                    attachmentState: .stale,
                    phase: .completed,
                    summary: "Recovered from registry",
                    updatedAt: now.addingTimeInterval(-60),
                    jumpTarget: JumpTarget(
                        terminalApp: "Ghostty",
                        workspaceName: "open-island",
                        paneTitle: "claude ~/open-island",
                        workingDirectory: "/tmp/open-island",
                        terminalSessionID: "ghostty-claude",
                        terminalTTY: "/dev/ttys002"
                    )
                ),
            ]
        )

        let merged = model.discovery.mergeDiscoveredSessions([
            AgentSession(
                id: "claude-session",
                title: "Claude · open-island",
                tool: .claudeCode,
                origin: .live,
                attachmentState: .stale,
                phase: .running,
                summary: "Recovered from transcript",
                updatedAt: now,
                jumpTarget: JumpTarget(
                    terminalApp: "Unknown",
                    workspaceName: "open-island",
                    paneTitle: "Claude deadbeef",
                    workingDirectory: "/tmp/open-island"
                ),
                claudeMetadata: ClaudeSessionMetadata(
                    transcriptPath: "/tmp/claude.jsonl",
                    lastUserPrompt: "Check the Claude session registry.",
                    currentTool: "Task"
                )
            ),
        ])

        #expect(merged.count == 1)
        #expect(merged.first?.jumpTarget?.terminalApp == "Ghostty")
        #expect(merged.first?.jumpTarget?.terminalSessionID == "ghostty-claude")
        #expect(merged.first?.claudeMetadata?.transcriptPath == "/tmp/claude.jsonl")
        #expect(merged.first?.claudeMetadata?.lastUserPrompt == "Check the Claude session registry.")
        #expect(merged.first?.phase == .running)
    }

    /// Open for days, or before NotchTune: listed until OpenCode speaks up.
    @Test
    func anOpenCodeWindowNobodyKnowsIsListed() {
        let monitoring = AppModel().monitoring, now = Date(timeIntervalSince1970: 1_000)
        func window(_ tty: String) -> ActiveAgentProcessDiscovery.ProcessSnapshot {
            .init(tool: .openCode, sessionID: nil, workingDirectory: "/tmp/android", terminalTTY: tty, terminalApp: "Rex")
        }
        func merge(_ sessions: [AgentSession], _ windows: [ActiveAgentProcessDiscovery.ProcessSnapshot], at date: Date = now) -> [AgentSession] {
            monitoring.mergedWithSyntheticClaudeSessions(existingSessions: sessions, activeProcesses: windows, now: date)
        }
        let first = merge([], [window("/dev/ttys001")])
        #expect(first.map(\.title) == ["OpenCode · android"] && first[0].jumpTarget?.terminalApp == "Rex" && first[0].isVisibleInIsland)
        #expect(merge(first, [window("/dev/ttys001")], at: now.addingTimeInterval(60)) == first, "nothing changed")
        #expect(merge(first, []).isEmpty, "closed")
        // Its plugin's own session takes the place.
        var real = AgentSession(
            id: "real", title: "OpenCode", tool: .openCode, origin: .live, attachmentState: .attached, phase: .running, summary: "", updatedAt: now,
            jumpTarget: JumpTarget(terminalApp: "Rex", workspaceName: "android", paneTitle: "", workingDirectory: "/tmp/android", terminalTTY: "/dev/ttys001")
        )
        #expect(merge(first + [real], [window("/dev/ttys001")]).map(\.id) == ["real"])
        #expect(merge([real], [window("/dev/ttys001"), window("/dev/ttys002")]).count == 2)
        real.jumpTarget = nil
        #expect(merge([real], [window("/dev/ttys001")]).map(\.id) == ["real"], "it may be that one")
    }

    /// The same in every terminal: a session found by its log is where the
    /// process that has it open is.
    @Test
    func sessionsGetTheirTerminalFromTheirProcess() throws {
        let monitoring = AppModel().monitoring
        func process(_ app: String, tty: String = "/dev/ttys004", names: Bool = true) -> ActiveAgentProcessDiscovery.ProcessSnapshot {
            var process = ActiveAgentProcessDiscovery.ProcessSnapshot(
                tool: .codex, sessionID: "log", workingDirectory: "/tmp/app", terminalTTY: tty, terminalApp: app
            )
            process.terminalSessionID = "pane"
            process.namesItsSession = names
            return process
        }
        func adopt(_ target: JumpTarget?, _ process: ActiveAgentProcessDiscovery.ProcessSnapshot) -> JumpTarget? {
            var state = SessionState(sessions: [AgentSession(
                id: "log", title: "Codex", tool: .codex, origin: .live, attachmentState: .attached, phase: .completed,
                summary: "", updatedAt: .now, jumpTarget: target
            )])
            monitoring.adoptTerminals(activeProcesses: [process], sessions: &state)
            return state.session(id: "log")?.jumpTarget
        }
        for app in ["Rex", "Ghostty", "cmux", "iTerm", "Terminal", "Warp", "WezTerm", "Kaku", "Zellij", "VS Code", "Cursor", "WebStorm", "kitty"] {
            let target = try #require(adopt(nil, process(app)))
            #expect(target.terminalApp == app && target.terminalTTY == "/dev/ttys004" && target.terminalSessionID == "pane")
            #expect(adopt(target, process(app)) == target, "nothing changed")
        }
        let unknown = JumpTarget(terminalApp: "Unknown", workspaceName: "app", paneTitle: "mine", workingDirectory: "/tmp/app")
        let placed = try #require(adopt(unknown, process("cmux")))
        #expect(placed.terminalApp == "cmux" && placed.terminalTTY == "/dev/ttys004" && placed.paneTitle == "mine")
        // Resumed in another window; a guess doesn't move it.
        #expect(adopt(placed, process("Ghostty", tty: "/dev/ttys009"))?.terminalApp == "Ghostty")
        #expect(adopt(placed, process("Ghostty", tty: "/dev/ttys009", names: false)) == placed)
    }

    @Test
    func everyAgentsWindowIsListedOnce() {
        let monitoring = AppModel().monitoring
        func process(_ tool: AgentTool, _ tty: String, id: String? = nil) -> ActiveAgentProcessDiscovery.ProcessSnapshot {
            .init(tool: tool, sessionID: id, workingDirectory: "/tmp/app", terminalTTY: tty, terminalApp: "Ghostty", transcriptPath: id.map { "/logs/\($0).jsonl" })
        }
        let processes = [
            process(.codex, "/dev/ttys001"), process(.codex, "/dev/ttys001", id: "started-later"), process(.codex, "/dev/ttys002"),
            process(.geminiCLI, "/dev/ttys003"), process(.geminiCLI, "/dev/ttys003"), process(.kimiCLI, "/dev/ttys004"),
            process(.claudeCode, "/dev/ttys005"), process(.codex, "/dev/ttys005"),
        ]
        let listed = monitoring.mergedWithSyntheticClaudeSessions(existingSessions: [], activeProcesses: processes)
        #expect(listed.map(\.tool.rawValue).sorted() == [AgentTool.claudeCode, .codex, .codex, .geminiCLI, .kimiCLI].map(\.rawValue).sorted())
        #expect(Set(listed.map(\.id)).count == 5)
        #expect(listed.first { $0.id == "started-later" }?.codexMetadata?.transcriptPath == "/logs/started-later.jsonl")
        let again = monitoring.mergedWithSyntheticClaudeSessions(existingSessions: listed, activeProcesses: processes)
        #expect(Set(again.map(\.id)) == Set(listed.map(\.id)) && again.count == 5)
    }

    /// With the window's session known, another one from the same folder and
    /// terminal isn't taken for it.
    @Test
    func aWindowThatNamesItsSessionIsNoOther() {
        let model = AppModel()
        var old = listSession(id: "old", phase: .completed, updatedAt: .now)
        old.tool = .claudeCode
        old.jumpTarget = JumpTarget(terminalApp: "Rex", workspaceName: "app", paneTitle: "", workingDirectory: "/tmp/app", terminalTTY: "/dev/ttys001")
        model.state = SessionState(sessions: [old])
        var process = ActiveAgentProcessDiscovery.ProcessSnapshot(
            tool: old.tool, sessionID: "resumed", workingDirectory: "/tmp/app", terminalTTY: "/dev/ttys001", terminalApp: "Rex"
        )
        #expect(model.monitoring.sessionIDsWithAliveProcesses(activeProcesses: [process]) == ["old"])
        process.namesItsSession = true
        #expect(model.monitoring.sessionIDsWithAliveProcesses(activeProcesses: [process]).isEmpty)
        #expect(model.monitoring.mergedWithSyntheticClaudeSessions(existingSessions: [old], activeProcesses: [process]).count == 2)
    }

    @Test
    func mergedWithSyntheticClaudeSessionsAddsGhosttyClaudeProcessWhenNoTrackedSessionExists() {
        let now = Date(timeIntervalSince1970: 2_000)
        let model = AppModel()

        let merged = model.monitoring.mergedWithSyntheticClaudeSessions(
            existingSessions: [],
            activeProcesses: [
                .init(
                    tool: .claudeCode,
                    sessionID: nil,
                    workingDirectory: "/tmp/open-island",
                    terminalTTY: "/dev/ttys002",
                    terminalApp: "Ghostty"
                ),
            ],
            now: now
        )

        #expect(merged.count == 1)
        #expect(merged.first?.id.hasPrefix("claude-process:") == true)
        #expect(merged.first?.attachmentState == .attached)
        #expect(merged.first?.jumpTarget?.terminalApp == "Ghostty")
        #expect(merged.first?.jumpTarget?.terminalTTY == "/dev/ttys002")
    }

    @Test
    func sanitizeCrossToolGhosttyJumpTargetsClearsClaudeMisbinding() {
        let now = Date(timeIntervalSince1970: 2_000)
        let model = AppModel()
        let misboundClaudeSession = AgentSession(
            id: "e45d5e87-66d0-4f67-8399-6ebc02f3d453",
            title: "Claude · open-island",
            tool: .claudeCode,
            origin: .live,
            attachmentState: .stale,
            phase: .running,
            summary: "Running",
            updatedAt: now,
            jumpTarget: JumpTarget(
                terminalApp: "Ghostty",
                workspaceName: "open-island",
                paneTitle: "codex ~/p/open-island",
                workingDirectory: "/tmp/open-island",
                terminalSessionID: "ghostty-codex"
            )
        )

        let sanitized = model.monitoring.sanitizeCrossToolGhosttyJumpTargets(in: [misboundClaudeSession])

        #expect(sanitized.first?.jumpTarget?.terminalSessionID == nil)
        #expect(sanitized.first?.jumpTarget?.paneTitle == "Claude e45d5e87")
    }

    @Test
    func mergedWithSyntheticClaudeSessionsSkipsSyntheticWhenAttachedClaudeAlreadyRepresentsGroup() {
        let now = Date(timeIntervalSince1970: 2_000)
        let model = AppModel()
        let existing = AgentSession(
            id: "e45d5e87-66d0-4f67-8399-6ebc02f3d453",
            title: "Claude · open-island",
            tool: .claudeCode,
            origin: .live,
            attachmentState: .attached,
            phase: .running,
            summary: "Running",
            updatedAt: now,
            jumpTarget: JumpTarget(
                terminalApp: "Ghostty",
                workspaceName: "open-island",
                paneTitle: "open-island · hi · e45d5e87",
                workingDirectory: "/tmp/open-island",
                terminalSessionID: "ghostty-claude"
            )
        )

        let merged = model.monitoring.mergedWithSyntheticClaudeSessions(
            existingSessions: [existing],
            activeProcesses: [
                .init(
                    tool: .claudeCode,
                    sessionID: nil,
                    workingDirectory: "/tmp/open-island",
                    terminalTTY: "/dev/ttys002",
                    terminalApp: "Ghostty"
                ),
            ],
            now: now
        )

        #expect(merged.map(\.id) == [existing.id])
    }

    @Test
    func mergedWithSyntheticClaudeSessionsSkipsSyntheticWhenStaleClaudeSessionMatchesActiveProcess() {
        let now = Date(timeIntervalSince1970: 2_000)
        let model = AppModel()
        let existing = AgentSession(
            id: "e45d5e87-66d0-4f67-8399-6ebc02f3d453",
            title: "Claude · open-island-readme",
            tool: .claudeCode,
            origin: .live,
            attachmentState: .stale,
            phase: .completed,
            summary: "Recovered transcript",
            updatedAt: now.addingTimeInterval(-120),
            jumpTarget: JumpTarget(
                terminalApp: "Ghostty",
                workspaceName: "open-island-readme",
                paneTitle: "Claude e45d5e87",
                workingDirectory: "/tmp/open-island-readme"
            ),
            claudeMetadata: ClaudeSessionMetadata(
                transcriptPath: "/tmp/claude-session.jsonl",
                lastUserPrompt: "Tidy up the readme."
            )
        )

        let merged = model.monitoring.mergedWithSyntheticClaudeSessions(
            existingSessions: [existing],
            activeProcesses: [
                .init(
                    tool: .claudeCode,
                    sessionID: existing.id,
                    workingDirectory: "/tmp/open-island-readme",
                    terminalTTY: "/dev/ttys008",
                    terminalApp: "Ghostty"
                ),
            ],
            now: now
        )

        #expect(merged.map(\.id) == [existing.id])
    }


    /// Regression test: `measuredNotificationContentHeight` MUST be cleared when the
    /// surface changes to a different session, to avoid sizing the new card with stale
    /// measurements from the previous one.
    @Test
    @MainActor
    func approvalCardMeasuredHeightClearedWhenSurfaceSessionChanges() {
        let model = AppModel()

        var sessionA = AgentSession(
            id: "approval-session-A",
            title: "Claude · proj-A",
            tool: .claudeCode,
            attachmentState: .attached,
            phase: .waitingForApproval,
            summary: "Approve edit A",
            updatedAt: .now,
            permissionRequest: PermissionRequest(
                title: "Edit",
                summary: "file_a.swift",
                affectedPath: "/tmp/file_a.swift"
            )
        )
        sessionA.isProcessAlive = true

        var sessionB = AgentSession(
            id: "approval-session-B",
            title: "Claude · proj-B",
            tool: .claudeCode,
            attachmentState: .attached,
            phase: .waitingForApproval,
            summary: "Approve edit B",
            updatedAt: .now,
            permissionRequest: PermissionRequest(
                title: "Edit",
                summary: "file_b.swift",
                affectedPath: "/tmp/file_b.swift"
            )
        )
        sessionB.isProcessAlive = true

        model.state = SessionState(sessions: [sessionA, sessionB])

        let surfaceA = IslandSurface.sessionList(actionableSessionID: "approval-session-A")
        model.notchStatus = .opened
        model.notchOpenReason = .notification
        model.islandSurface = surfaceA
        model.measuredNotificationContentHeight = 320

        model.notchClose()

        let surfaceB = IslandSurface.sessionList(actionableSessionID: "approval-session-B")
        model.notchOpen(reason: .notification, surface: surfaceB)

        // The new card may already have been laid out and measured.
        #expect(
            model.measuredNotificationContentHeight != 320,
            "Switching to a different session's card must clear the stale measurement from the previous session to prevent wrong initial panel sizing."
        )
    }

    @Test
    @MainActor
    func notificationMeasuredHeightClearedWhenSameSessionCardContentChanges() {
        let model = AppModel()
        model.isSoundMuted = true

        var session = AgentSession(
            id: "same-session",
            title: "Codex · proj",
            tool: .codex,
            attachmentState: .attached,
            phase: .waitingForApproval,
            summary: "Approve edit",
            updatedAt: .now,
            permissionRequest: PermissionRequest(
                title: "Edit",
                summary: "A longer approval card",
                affectedPath: "/tmp/long-file-name.swift"
            )
        )
        session.isProcessAlive = true
        session.phase = .completed
        session.permissionRequest = nil
        session.summary = "Done"
        model.state = SessionState(sessions: [session])

        let surface = IslandSurface.sessionList(actionableSessionID: "same-session")
        model.notchStatus = .opened
        model.notchOpenReason = .notification
        model.islandSurface = surface
        model.measuredNotificationContentHeight = 360

        model.overlay.presentNotificationSurface(surface)

        #expect(model.notchStatus == .opened)
        #expect(model.notchOpenReason == .notification)
        #expect(model.islandSurface == surface)
        #expect(model.activeIslandCardSession?.phase == .completed)
        #expect(
            model.measuredNotificationContentHeight == 0,
            "Replacing a notification with different content for the same session must discard the previous card's measured height."
        )
    }

    @Test
    @MainActor
    func hoveredNotificationCardIsNotReplacedByAnotherNotification() {
        let model = AppModel()
        model.isSoundMuted = true

        var currentSession = AgentSession(
            id: "current-session",
            title: "Claude · current",
            tool: .claudeCode,
            attachmentState: .attached,
            phase: .waitingForApproval,
            summary: "Approve current edit",
            updatedAt: .now,
            permissionRequest: PermissionRequest(
                title: "Edit",
                summary: "current.swift",
                affectedPath: "/tmp/current.swift"
            )
        )
        currentSession.isProcessAlive = true

        var incomingSession = AgentSession(
            id: "incoming-session",
            title: "Codex · incoming",
            tool: .codex,
            attachmentState: .attached,
            phase: .running,
            summary: "Working",
            updatedAt: .now
        )
        incomingSession.isProcessAlive = true

        let currentSurface = IslandSurface.sessionList(actionableSessionID: "current-session")
        model.state = SessionState(sessions: [currentSession, incomingSession])
        model.notchStatus = .opened
        model.notchOpenReason = .notification
        model.islandSurface = currentSurface
        model.measuredNotificationContentHeight = 280

        model.notePointerInsideIslandSurface()

        model.applyTrackedEvent(
            .permissionRequested(PermissionRequested(
                sessionID: "incoming-session",
                request: PermissionRequest(
                    title: "Edit",
                    summary: "incoming.swift",
                    affectedPath: "/tmp/incoming.swift"
                ),
                timestamp: .now
            )),
            updateLastActionMessage: false,
            ingress: .bridge
        )

        #expect(model.state.session(id: "incoming-session")?.phase == .waitingForApproval)
        #expect(model.notchStatus == .opened)
        #expect(model.notchOpenReason == .notification)
        #expect(model.islandSurface == currentSurface)
        #expect(model.activeIslandCardSession?.id == "current-session")
        #expect(model.measuredNotificationContentHeight == 280)
    }

    @Test
    func recoveredSessionMatchesLiveGhosttyProcessByCWDWhenMultipleCandidatesExist() {
        let now = Date(timeIntervalSince1970: 2_000)
        let model = AppModel()
        let recoveredSessions = [
            AgentSession(
                id: "e45d5e87-66d0-4f67-8399-6ebc02f3d453",
                title: "Claude · open-island",
                tool: .claudeCode,
                origin: .live,
                attachmentState: .stale,
                phase: .completed,
                summary: "Recovered transcript",
                updatedAt: now.addingTimeInterval(-10_800),
                jumpTarget: JumpTarget(
                    terminalApp: "Unknown",
                    workspaceName: "open-island",
                    paneTitle: "Claude e45d5e87",
                    workingDirectory: "/tmp/open-island"
                )
            ),
            AgentSession(
                id: "c9a48d05-c1f9-4e39-ab66-19edef0c2bc9",
                title: "Claude · open-island",
                tool: .claudeCode,
                origin: .live,
                attachmentState: .stale,
                phase: .completed,
                summary: "Recovered transcript",
                updatedAt: now.addingTimeInterval(-64_800),
                jumpTarget: JumpTarget(
                    terminalApp: "Unknown",
                    workspaceName: "open-island",
                    paneTitle: "Claude c9a48d05",
                    workingDirectory: "/tmp/open-island"
                )
            ),
        ]
        let activeProcesses: [ActiveProcessSnapshot] = [
            .init(
                tool: .claudeCode,
                sessionID: nil,
                workingDirectory: "/tmp/open-island",
                terminalTTY: "/dev/ttys002",
                terminalApp: "Ghostty"
            ),
        ]

        let merged = model.monitoring.mergedWithSyntheticClaudeSessions(
            existingSessions: recoveredSessions,
            activeProcesses: activeProcesses,
            now: now
        )

        // With relaxed CWD matching, recovered session matches the process
        // so no synthetic session is created.
        #expect(merged.count == 2)
        #expect(merged.allSatisfy { !$0.id.hasPrefix("claude-process:") })

        let probe = TerminalSessionAttachmentProbe()
        let resolutions = probe.sessionResolutions(
            for: merged,
            ghosttyAvailability: .unavailable(appIsRunning: true),
            terminalAvailability: .available([] as [TerminalSessionAttachmentProbe.TerminalTabSnapshot], appIsRunning: false),
            activeProcesses: activeProcesses,
            now: now
        )

        model.state = SessionState(sessions: merged)
        _ = model.state.reconcileAttachmentStates(resolutions.mapValues(\.attachmentState))
        _ = model.state.reconcileJumpTargets(
            resolutions.reduce(into: [String: JumpTarget]()) { partialResult, entry in
                if let correctedJumpTarget = entry.value.correctedJumpTarget {
                    partialResult[entry.key] = correctedJumpTarget
                }
            }
        )

        let claudeSessions = model.state.sessions.filter { $0.tool == .claudeCode }
        #expect(claudeSessions.count == 2)
    }

    @Test
    func completionToastRingOrdersFreshCompletionsNewestFirstAndSkipsStale() {
        let now = Date()
        let model = AppModel()
        model.completedStaleThreshold = .fiveMinutes

        model.state = SessionState(sessions: [
            listSession(id: "older", phase: .completed, updatedAt: now.addingTimeInterval(-90)),
            listSession(id: "running", phase: .running, updatedAt: now),
            listSession(id: "newest", phase: .completed, updatedAt: now.addingTimeInterval(-5)),
            listSession(id: "stale", phase: .completed, updatedAt: now.addingTimeInterval(-600)),
        ])

        #expect(model.completionToastRing.map(\.id) == ["newest", "older"])
    }

    @Test
    func nextUnseenCompletionSkipsShownSessionsUntilTheyCompleteAgain() {
        let now = Date()
        let model = toastRotationModel()
        model.state = SessionState(sessions: [
            listSession(id: "a", phase: .running, updatedAt: now.addingTimeInterval(-30)),
            listSession(id: "b", phase: .running, updatedAt: now.addingTimeInterval(-30)),
        ])
        completeForToast(model, id: "b", at: now.addingTimeInterval(-20))
        completeForToast(model, id: "a", at: now.addingTimeInterval(-10))

        #expect(model.nextUnseenCompletedSessionID == "a")
        model.markCompletionToastShown(for: "a")
        #expect(model.nextUnseenCompletedSessionID == "b")
        model.markCompletionToastShown(for: "b")
        #expect(model.nextUnseenCompletedSessionID == nil)

        // "a" finishes another turn: it becomes unseen again.
        model.applyTrackedEvent(
            .activityUpdated(SessionActivityUpdated(
                sessionID: "a", summary: "Prompt: more", phase: .running, timestamp: now.addingTimeInterval(-5)
            )),
            updateLastActionMessage: false
        )
        completeForToast(model, id: "a", at: now)
        #expect(model.nextUnseenCompletedSessionID == "a")
    }

    @Test
    func laterEventsOnAShownCompletionDoNotMakeItUnseenAgain() {
        let now = Date()
        let model = toastRotationModel()
        model.state = SessionState(sessions: [
            listSession(id: "a", phase: .running, updatedAt: now.addingTimeInterval(-30)),
        ])
        completeForToast(model, id: "a", at: now.addingTimeInterval(-20))
        model.markCompletionToastShown(for: "a")
        #expect(model.nextUnseenCompletedSessionID == nil)

        // Claude's 60s idle prompt and a metadata refresh land on the
        // already-finished session; neither is a new completion.
        model.applyTrackedEvent(
            .activityUpdated(SessionActivityUpdated(
                sessionID: "a", summary: "Claude is waiting for your input", phase: .completed, timestamp: now.addingTimeInterval(-5)
            )),
            updateLastActionMessage: false
        )
        model.applyTrackedEvent(
            .jumpTargetUpdated(JumpTargetUpdated(
                sessionID: "a",
                jumpTarget: JumpTarget(terminalApp: "Ghostty", workspaceName: "a", paneTitle: "codex ~/a", workingDirectory: "/tmp/a"),
                timestamp: now
            )),
            updateLastActionMessage: false
        )

        #expect(model.nextUnseenCompletedSessionID == nil)
    }

    @Test
    func interruptedAndEndedSessionsAreNotRotatedIntoTheToast() {
        let now = Date()
        let model = toastRotationModel()
        model.state = SessionState(sessions: [
            listSession(id: "stopped", phase: .running, updatedAt: now.addingTimeInterval(-30)),
            listSession(id: "quit", phase: .running, updatedAt: now.addingTimeInterval(-30)),
        ])
        // The user stopped one agent and quit the other: neither bumped the
        // notch, so the toast must not resurface them either.
        completeForToast(model, id: "stopped", at: now.addingTimeInterval(-10), isInterrupt: true)
        completeForToast(model, id: "quit", at: now.addingTimeInterval(-5), isSessionEnd: true)

        #expect(model.completionToastRing.map(\.id) == ["quit", "stopped"])
        #expect(model.nextUnseenCompletedSessionID == nil)
    }

    /// A model whose coalescer never settles during a test, so completions
    /// stay off screen.
    private func toastRotationModel() -> AppModel {
        let model = AppModel()
        model.completedStaleThreshold = .fiveMinutes
        model.notificationCoalescingPolicy = NotificationCoalescingPolicy(completionSettleSeconds: 3_600)
        return model
    }

    private func completeForToast(
        _ model: AppModel,
        id: String,
        at timestamp: Date,
        isInterrupt: Bool? = nil,
        isSessionEnd: Bool? = nil
    ) {
        model.applyTrackedEvent(
            .sessionCompleted(SessionCompleted(
                sessionID: id,
                summary: "Done",
                timestamp: timestamp,
                isInterrupt: isInterrupt,
                isSessionEnd: isSessionEnd
            )),
            updateLastActionMessage: false
        )
    }

    @Test
    func markingARunningSessionShownIsIgnored() {
        let model = AppModel()
        model.state = SessionState(sessions: [
            listSession(id: "busy", phase: .running, updatedAt: Date()),
        ])

        model.markCompletionToastShown(for: "busy")

        #expect(model.completionToastShownAt["busy"] == nil)
    }

    private func listSession(id: String, phase: SessionPhase, updatedAt: Date) -> AgentSession {
        AgentSession(
            id: id,
            title: "Codex · \(id)",
            tool: .codex,
            origin: .live,
            attachmentState: .attached,
            phase: phase,
            summary: phase.displayName,
            updatedAt: updatedAt,
            jumpTarget: JumpTarget(
                terminalApp: "Ghostty",
                workspaceName: id,
                paneTitle: "codex ~/\(id)",
                workingDirectory: "/tmp/\(id)",
                terminalSessionID: "ghostty-\(id)"
            )
        )
    }

    private func placementDiagnostics(mode: OverlayPlacementMode) -> OverlayPlacementDiagnostics {
        OverlayPlacementDiagnostics(
            targetScreenID: mode == .notch ? "display-notch" : "display-topbar",
            targetScreenName: mode == .notch ? "Built-in Display" : "External Display",
            selectionSummary: "test",
            mode: mode,
            screenFrame: NSRect(x: 0, y: 0, width: 1512, height: 982),
            visibleFrame: NSRect(x: 0, y: 0, width: 1512, height: 944),
            safeAreaInsets: NSEdgeInsets(top: mode == .notch ? 37 : 0, left: 0, bottom: 0, right: 0),
            overlayFrame: NSRect(x: 400, y: 820, width: 700, height: 160)
        )
    }
}
