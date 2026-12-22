import Foundation
import Observation
import Testing
@testable import NotchTuneApp
import NotchTuneCore

/// Wiring tests: `AppModel.applyTrackedEvent` → `NotificationCoalescer` →
/// the single notification presentation path. Uses a shrunken settle window
/// so the trailing debounce can be observed without long sleeps, and keeps
/// the sound muted so no test plays audio.
@MainActor
@Suite(.serialized)
struct AppModelNotificationCoalescingTests {
    private static let settleSeconds: TimeInterval = 0.08
    private let now = Date(timeIntervalSince1970: 5_000)

    init() {
        UserDefaults.standard.set(true, forKey: "overlay.sound.muted")
        UserDefaults.standard.removeObject(forKey: "app.suppressFrontmostNotifications")
    }

    private func makeModel(
        frontmostApp: String? = nil,
        frontmost: @escaping @Sendable (AgentSession) async -> Bool = { _ in false }
    ) -> AppModel {
        let model = AppModel(
            isNotificationSessionAlreadyFrontmost: frontmost,
            frontmostBundleIdentifierProvider: { frontmostApp }
        )
        model.isSoundMuted = true
        model.notchStatus = .closed
        model.notchOpenReason = nil
        model.notificationCoalescingPolicy = NotificationCoalescingPolicy(
            completionSettleSeconds: Self.settleSeconds,
            groupCooldownSeconds: 20,
            globalMinimumIntervalSeconds: 3
        )
        return model
    }

    private func start(_ model: AppModel, id: String, cwd: String = "/tmp/repo") {
        model.applyTrackedEvent(
            .sessionStarted(SessionStarted(
                sessionID: id,
                title: "Codex · \(id)",
                tool: .codex,
                origin: .live,
                summary: "Started",
                timestamp: now,
                jumpTarget: JumpTarget(
                    terminalApp: "Ghostty",
                    workspaceName: "repo",
                    paneTitle: id,
                    workingDirectory: cwd
                )
            )),
            updateLastActionMessage: false,
            ingress: .bridge
        )
    }

    private func complete(_ model: AppModel, id: String) {
        model.applyTrackedEvent(
            .sessionCompleted(SessionCompleted(sessionID: id, summary: "Done", timestamp: now.addingTimeInterval(1))),
            updateLastActionMessage: false,
            ingress: .bridge
        )
    }

    private func run(_ model: AppModel, id: String) {
        model.applyTrackedEvent(
            .activityUpdated(SessionActivityUpdated(
                sessionID: id,
                summary: "Prompt: keep going",
                phase: .running,
                timestamp: now.addingTimeInterval(2)
            )),
            updateLastActionMessage: false,
            ingress: .bridge
        )
    }

    private func approve(_ model: AppModel, id: String) {
        model.applyTrackedEvent(
            .permissionRequested(PermissionRequested(
                sessionID: id,
                request: PermissionRequest(title: "Edit", summary: "main.swift", affectedPath: "/tmp/main.swift"),
                timestamp: now.addingTimeInterval(1)
            )),
            updateLastActionMessage: false,
            ingress: .bridge
        )
    }

    /// Wait until the notch opens or the settle window (plus slack) elapses.
    /// Expecting it to open, wait up to a generous ceiling and return the
    /// moment it does: on a loaded machine the bump can land well after
    /// 4 × settle. Expecting it to stay closed, the full window must pass.
    private func waitForSettle(_ model: AppModel, opened: Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: opened ? .seconds(60) : .seconds(Self.settleSeconds * 4))
        while clock.now < deadline {
            if opened, model.notchStatus == .opened { return }
            await Task.yield()
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test
    func completionIsHeldThenPresentedThroughNotificationPath() async throws {
        let model = makeModel()
        start(model, id: "s1")
        complete(model, id: "s1")

        // Held: the flash fires immediately, the notch does not open yet.
        #expect(model.completionFlashSessionID == "s1")
        #expect(model.notchStatus == .closed)
        #expect(model.pendingCompletionSessionIDsForTests() == ["s1"])

        try await waitForSettle(model, opened: true)

        #expect(model.notchStatus == .opened)
        #expect(model.notchOpenReason == .notification)
        #expect(model.islandSurface == .sessionList(actionableSessionID: "s1"))
        #expect(model.pendingCompletionSessionIDsForTests().isEmpty)
    }

    @Test
    func runningSignalInsideSettleWindowCancelsTheBump() async throws {
        let model = makeModel()
        start(model, id: "s1")
        complete(model, id: "s1")
        run(model, id: "s1")

        #expect(model.pendingCompletionSessionIDsForTests().isEmpty)
        try await waitForSettle(model, opened: false)

        #expect(model.notchStatus == .closed)
        #expect(model.notchOpenReason == nil)
    }

    @Test
    func siblingThreadGoingBackToRunningCancelsPendingSiblingCompletion() async throws {
        let model = makeModel()
        start(model, id: "thread-1")
        start(model, id: "thread-2")
        complete(model, id: "thread-1")
        run(model, id: "thread-2")   // same tool + cwd → same group

        #expect(model.pendingCompletionSessionIDsForTests().isEmpty)
        try await waitForSettle(model, opened: false)
        #expect(model.notchStatus == .closed)
    }

    @Test
    func burstOfSiblingCompletionsYieldsOneBumpThenSubtleRepeats() async throws {
        let model = makeModel()
        start(model, id: "thread-1")
        start(model, id: "thread-2")
        start(model, id: "thread-3")

        complete(model, id: "thread-1")
        complete(model, id: "thread-2")
        #expect(model.pendingCompletionSessionIDsForTests() == ["thread-2"])

        try await waitForSettle(model, opened: true)
        #expect(model.notchStatus == .opened)
        #expect(model.islandSurface == .sessionList(actionableSessionID: "thread-2"))

        // User closed the card; a further completion in the group inside
        // the cooldown only flashes.
        model.notchClose()
        model.completionFlashSessionID = nil
        complete(model, id: "thread-3")
        // Checked before the settle wait: the flash clears itself after 2s,
        // which a loaded full-suite run can outlast.
        #expect(model.completionFlashSessionID == "thread-3")
        try await waitForSettle(model, opened: false)

        #expect(model.notchStatus == .closed)
        #expect(model.notchOpenReason == nil)
    }

    @Test
    func frontmostCompletionBouncesThePillInsteadOfOpeningTheToast() async throws {
        let model = makeModel(frontmost: { $0.id == "s1" })
        model.suppressFrontmostNotifications = true
        start(model, id: "s1")
        complete(model, id: "s1")
        model.completionFlashSessionID = nil   // isolate the settled cue

        // Settle + async frontmost check → `.subtle` with a bounce. Both are
        // over in moments, too short to be sure of catching by looking.
        let bounced = ChangeWatch { model.notchStatus }
        let flashed = ChangeWatch { model.completionFlashSessionID }
        let deadline = ContinuousClock.now.advanced(by: .seconds(60))
        while !(bounced.values.contains(.popping) && flashed.values.contains("s1")), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(bounced.values.contains(.popping))
        #expect(!bounced.values.contains(.opened))
        #expect(flashed.values.contains("s1"))
        #expect(model.notchOpenReason == nil)
        #expect(model.islandSurface == .sessionList())
    }

    @Test
    func frontmostApprovalStaysSuppressed() async throws {
        let model = makeModel(frontmost: { $0.id == "s1" })
        model.suppressFrontmostNotifications = true
        start(model, id: "s1")
        approve(model, id: "s1")

        for _ in 0..<20 {
            #expect(model.notchStatus == .closed)
            await Task.yield()
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.notchOpenReason == nil)
    }

    /// One check of what's in front ran at a time: an agent asking in the
    /// window in front dropped the approval that was still being checked.
    @Test
    func anApprovalStillOpensWhenTheAgentInFrontAsksMeanwhile() async throws {
        let answer = FocusFlag(false)
        let model = makeModel(frontmost: { session in
            guard session.id == "s1" else { return true }
            while !answer.value, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
            return false
        })
        model.suppressFrontmostNotifications = true
        start(model, id: "s1", cwd: "/tmp/one")
        start(model, id: "s2", cwd: "/tmp/two")

        approve(model, id: "s1")
        try await Task.sleep(for: .milliseconds(50))
        approve(model, id: "s2")
        try await waitForSettle(model, opened: false)
        answer.value = true
        try await waitForSettle(model, opened: true)

        #expect(model.notchStatus == .opened)
        #expect(model.islandSurface == .sessionList(actionableSessionID: "s1"))
    }

    @Test
    func heldApprovalOpensOnceTheUserSwitchesAway() async throws {
        let inFront = FocusFlag(true)
        let model = makeModel(frontmost: { $0.id == "s1" && inFront.value })
        model.suppressFrontmostNotifications = true
        start(model, id: "s1")
        approve(model, id: "s1")
        try await waitForSettle(model, opened: false)
        #expect(model.notchStatus == .closed)

        // Still in front: switching between other windows of it changes nothing.
        model.focusedAppDidChange()
        try await waitForSettle(model, opened: false)
        #expect(model.notchStatus == .closed)

        inFront.value = false
        model.focusedAppDidChange()
        try await waitForSettle(model, opened: true)
        #expect(model.notchStatus == .opened)
        #expect(model.notchOpenReason == .notification)
    }

    @Test
    func heldApprovalAnsweredInTheAgentNeverOpens() async throws {
        let inFront = FocusFlag(true)
        let model = makeModel(frontmost: { $0.id == "s1" && inFront.value })
        model.suppressFrontmostNotifications = true
        start(model, id: "s1")
        approve(model, id: "s1")
        try await waitForSettle(model, opened: false)

        // Answered in the agent's own window: the request resolves there.
        model.applyTrackedEvent(
            .actionableStateResolved(ActionableStateResolved(
                sessionID: "s1", summary: "Editing", timestamp: now.addingTimeInterval(2)
            )),
            updateLastActionMessage: false,
            ingress: .bridge
        )
        inFront.value = false
        model.focusedAppDidChange()
        try await waitForSettle(model, opened: false)
        #expect(model.notchStatus == .closed)
    }

    /// The held card was only told by its session: once the agent had been
    /// answered and had finished, it came up as a completion.
    @Test
    func heldApprovalAnsweredInTheAgentDoesNotComeBackAsACompletion() async throws {
        let inFront = FocusFlag(true)
        let model = makeModel(frontmost: { $0.id == "s1" && inFront.value })
        model.suppressFrontmostNotifications = true
        start(model, id: "s1")
        approve(model, id: "s1")
        try await waitForSettle(model, opened: false)

        model.applyTrackedEvent(
            .actionableStateResolved(ActionableStateResolved(
                sessionID: "s1", summary: "Editing", timestamp: now.addingTimeInterval(2)
            )),
            updateLastActionMessage: false,
            ingress: .bridge
        )
        complete(model, id: "s1")
        try await waitForSettle(model, opened: false)
        inFront.value = false
        model.focusedAppDidChange()
        try await waitForSettle(model, opened: false)
        #expect(model.notchStatus == .closed)
        #expect(model.notchOpenReason == nil)
    }

    /// Another tab of the same terminal is no switch of apps: the approval
    /// stayed held until the user left the terminal.
    @Test
    func heldApprovalOpensOnceTheUserSwitchesTabs() async throws {
        let inFront = FocusFlag(true)
        let looks = Counter()
        let model = makeModel(frontmostApp: "com.mitchellh.ghostty") {
            looks.add()
            return $0.id == "s1" && inFront.value
        }
        model.suppressFrontmostNotifications = true
        start(model, id: "s1")
        // Nothing held: a tick asks the terminal nothing.
        model.monitoring.onTick?()
        try await waitForSettle(model, opened: false)
        #expect(looks.value == 0)

        approve(model, id: "s1")
        try await waitForSettle(model, opened: false)
        #expect(looks.value == 1)
        model.monitoring.onTick?()
        try await waitForSettle(model, opened: false)
        #expect(looks.value == 2)
        // The next tick is too soon to ask again.
        inFront.value = false
        model.monitoring.onTick?()
        try await waitForSettle(model, opened: false)
        #expect(looks.value == 2)
        #expect(model.notchStatus == .closed)

        model.focusHeldTabCheckInterval = .zero
        model.monitoring.onTick?()
        try await waitForSettle(model, opened: true)
        #expect(model.notchStatus == .opened)
        #expect(model.islandSurface == .sessionList(actionableSessionID: "s1"))

        let asked = looks.value
        model.monitoring.onTick?()
        try await Task.sleep(for: .milliseconds(50))
        #expect(looks.value == asked)
    }

    /// The bounce for a new track is neither closed nor open, and the card
    /// that came during it was dropped.
    @Test
    func anApprovalDuringThePillsBounceStillOpens() async throws {
        let model = makeModel()
        start(model, id: "s1")
        model.overlay.notchPop()
        #expect(model.notchStatus == .popping)
        approve(model, id: "s1")
        try await waitForSettle(model, opened: true)
        #expect(model.notchStatus == .opened)
        #expect(model.islandSurface == .sessionList(actionableSessionID: "s1"))

        // And the bounce ending doesn't close it.
        try await Task.sleep(for: .milliseconds(400))
        #expect(model.notchStatus == .opened)
    }

    /// A completion kept quiet because its terminal is in front came up by
    /// itself after another agent's toast.
    @Test
    func aCompletionKeptQuietIsNotTheNextToast() async throws {
        let model = makeModel(frontmost: { $0.id == "quiet" })
        model.suppressFrontmostNotifications = true
        model.completedStaleThreshold = .fiveMinutes
        start(model, id: "quiet", cwd: "/tmp/one")
        start(model, id: "other", cwd: "/tmp/two")
        func finish(_ id: String) {
            model.applyTrackedEvent(
                .sessionCompleted(SessionCompleted(sessionID: id, summary: "Done", timestamp: Date())),
                updateLastActionMessage: false,
                ingress: .bridge
            )
        }
        finish("quiet")
        #expect(model.nextUnseenCompletedSessionID == "quiet")
        for _ in 0..<500 where model.nextUnseenCompletedSessionID != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.nextUnseenCompletedSessionID == nil)
        // Still there for the user to go to.
        #expect(model.completionToastRing.map(\.id) == ["quiet"])

        // One held back only for coming too soon after another still comes up.
        model.notificationCoalescingPolicy = NotificationCoalescingPolicy(
            completionSettleSeconds: Self.settleSeconds, groupCooldownSeconds: 3_600, globalMinimumIntervalSeconds: 3_600
        )
        start(model, id: "third", cwd: "/tmp/three")
        finish("other")
        try await waitForSettle(model, opened: true)
        finish("third")
        try await waitForSettle(model, opened: false)
        #expect(model.nextUnseenCompletedSessionID == "third")

        // Not when its terminal is in front.
        finish("quiet")
        try await waitForSettle(model, opened: false)
        #expect(model.nextUnseenCompletedSessionID == "third")
        model.notchClose()
    }

    /// Only an agent's event looked at which logs to watch, so a removed
    /// session's was read on and on while nothing else happened.
    @Test
    func aRemovedCodexSessionsLogIsNoLongerWatched() {
        let model = makeModel()
        model.monitoring.onPersistenceNeeded = nil
        var gone = AgentSession(
            id: "s1", title: "s1", tool: .codex, origin: .live, attachmentState: .attached,
            phase: .completed, summary: "Done", updatedAt: Date()
        )
        gone.jumpTarget = JumpTarget(
            terminalApp: "Terminal", workspaceName: "a", paneTitle: "a", workingDirectory: "/tmp/a", terminalTTY: "/dev/ttys099"
        )
        model.state = SessionState(sessions: [gone])
        // Set by hand: a real one would have the test read ~/.codex.
        model.discovery.codexRolloutTargets = [CodexRolloutWatchTarget(sessionID: "s1", transcriptPath: "/tmp/gone.jsonl")]

        for _ in 0..<4 where model.state.session(id: "s1") != nil {
            model.monitoring.reconcileSessionAttachments(
                activeProcesses: [],
                ghosttyAvailability: .available([], appIsRunning: false),
                terminalAvailability: .available([], appIsRunning: false),
                preResolvedJumpTargets: [:]
            )
        }
        #expect(model.state.session(id: "s1") == nil)
        #expect(model.discovery.codexRolloutTargets.isEmpty)
    }

    @Test
    func aSessionsToastTimesGoWithIt() {
        let model = makeModel()
        start(model, id: "s1")
        start(model, id: "s2")
        complete(model, id: "s1")
        complete(model, id: "s2")
        model.markCompletionToastShown(for: "s1")
        model.markCompletionToastShown(for: "s2")
        model.state = SessionState(sessions: model.state.sessions.filter { $0.id == "s2" })
        model.monitoring.onSessionsReconciled?()
        #expect(Array(model.completionToastShownAt.keys) == ["s2"])
    }

    @Test
    func frontmostCompletionOpensNormallyWhenSuppressionIsOff() async throws {
        let model = makeModel(frontmost: { $0.id == "s1" })
        model.suppressFrontmostNotifications = false
        start(model, id: "s1")
        complete(model, id: "s1")

        try await waitForSettle(model, opened: true)

        #expect(model.notchStatus == .opened)
        #expect(model.notchOpenReason == .notification)
    }

    @Test
    func completionDoesNotOpenWhileCardForSameSessionIsAlreadyShowing() async throws {
        let model = makeModel()
        start(model, id: "s1")
        approve(model, id: "s1")
        try await waitForSettle(model, opened: true)
        #expect(model.notchStatus == .opened)
        #expect(model.islandSurface == .sessionList(actionableSessionID: "s1"))

        // Approval resolved → completion on the very same card: no re-open.
        complete(model, id: "s1")
        try await waitForSettle(model, opened: false)
        #expect(model.notchStatus == .opened)
        #expect(model.notchOpenReason == .notification)
        #expect(model.islandSurface == .sessionList(actionableSessionID: "s1"))
    }

    @Test
    func repeatedApprovalForSessionAlreadyWaitingIsSuppressed() async throws {
        let model = makeModel()
        start(model, id: "s1")
        approve(model, id: "s1")
        try await waitForSettle(model, opened: true)
        #expect(model.notchStatus == .opened)

        model.notchClose()
        approve(model, id: "s1")   // same session, still waitingForApproval
        try await waitForSettle(model, opened: false)

        #expect(model.notchStatus == .closed)
    }

    @Test
    func firstApprovalPresentsEvenRightAfterACompletionBump() async throws {
        let model = makeModel()
        start(model, id: "s1")
        complete(model, id: "s1")
        try await waitForSettle(model, opened: true)
        #expect(model.notchStatus == .opened)

        model.notchClose()
        run(model, id: "s1")
        approve(model, id: "s1")
        try await waitForSettle(model, opened: true)

        #expect(model.notchStatus == .opened)
        #expect(model.notchOpenReason == .notification)
        #expect(model.islandSurface == .sessionList(actionableSessionID: "s1"))
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func add() { lock.withLock { count += 1 } }
}

private final class FocusFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Bool
    init(_ value: Bool) { _value = value }
    var value: Bool {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }
}

/// Every value an observed property takes, however briefly.
@MainActor
private final class ChangeWatch<Value: Equatable & Sendable> {
    private(set) var values: [Value] = []
    private let read: @MainActor () -> Value

    init(_ read: @escaping @MainActor () -> Value) {
        self.read = read
        watch()
    }

    private func watch() {
        withObservationTracking { _ = read() } onChange: { [weak self] in
            // Called just before the change: read it, and start watching
            // again, as soon as this turn is over.
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.note() } }
        }
    }

    private func note() {
        values.append(read())
        watch()
    }
}
