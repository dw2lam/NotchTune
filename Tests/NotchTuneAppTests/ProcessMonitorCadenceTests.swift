import Foundation
import os
import Testing
@testable import NotchTuneApp
import NotchTuneCore

// MARK: - Terminal snapshot round

struct TerminalSnapshotRoundTests {
    private typealias Ghostty = TerminalSessionAttachmentProbe.GhosttyTerminalSnapshot

    private let snapshot = Ghostty(sessionID: "g-1", workingDirectory: "/tmp/project", title: "claude · project")

    @Test
    func probeAndResolverSeeTheSameAnswerWithTheirOwnBudgets() {
        // Answered within the probe's 1 s budget: both consumers get the data.
        let fast = TerminalSnapshotRound(ghostty: .fetched([snapshot], elapsed: 0.2), terminal: .notRunning)
        #expect(fast.ghosttyAvailability.snapshots?.count == 1)
        #expect(fast.ghosttyAvailability.appIsRunning)
        #expect(fast.terminalAvailability.snapshots?.isEmpty == true)
        #expect(fast.terminalAvailability.appIsRunning == false)
        #expect(fast.isReusable)

        let sources = fast.resolverSources(live: Self.failingLiveSources(), isTmuxRunning: false)
        #expect(sources.ghostty()?.map(\.sessionID) == ["g-1"])
        #expect(sources.terminal()?.isEmpty == true)

        // Slower than the probe's own 1 s timeout, within the resolver's 3 s:
        // the probe treats it as unavailable (as its own query would have
        // timed out), the resolver still uses it.
        let slow = TerminalSnapshotRound(ghostty: .fetched([snapshot], elapsed: 1.6), terminal: .notRunning)
        #expect(slow.ghosttyAvailability.isAuthoritative == false)
        #expect(slow.ghosttyAvailability.appIsRunning)
        #expect(slow.resolverSources(live: Self.failingLiveSources(), isTmuxRunning: false).ghostty()?.count == 1)
        #expect(slow.isReusable == false)

        let failed = TerminalSnapshotRound(ghostty: .failed, terminal: .notRunning)
        #expect(failed.ghosttyAvailability.isAuthoritative == false)
        #expect(failed.resolverSources(live: Self.failingLiveSources(), isTmuxRunning: false).ghostty() == nil)
        #expect(failed.isReusable == false)

        // Held back after repeated failures: no answer for either consumer,
        // but it no longer keeps a healthy terminal re-queried on every tick.
        let held = TerminalSnapshotRound(ghostty: .backingOff, terminal: .fetched([], elapsed: 0.1))
        #expect(held.ghosttyAvailability.isAuthoritative == false)
        #expect(held.ghosttyAvailability.appIsRunning)
        #expect(held.resolverSources(live: Self.failingLiveSources(), isTmuxRunning: false).ghostty() == nil)
        #expect(held.isReusable)
        #expect(held.hasSameTerminalState(as: failed) == false)
        #expect(
            TerminalSnapshotRound(ghostty: .backingOff, terminal: .notRunning)
                .hasSameTerminalState(as: failed)
        )
    }

    @Test
    func aTerminalThatKeepsFailingIsAskedLessAndLessUntilItAnswers() {
        #expect(TerminalQueryBackoff.delay(afterFailures: 2) == nil)
        #expect(TerminalQueryBackoff.delay(afterFailures: 3) == .seconds(15))
        #expect(TerminalQueryBackoff.delay(afterFailures: 4) == .seconds(30))
        #expect(TerminalQueryBackoff.delay(afterFailures: 5) == .seconds(60))
        #expect(TerminalQueryBackoff.delay(afterFailures: 500) == .seconds(60))

        let start = ContinuousClock.now
        let denied = TerminalSnapshotRound(ghostty: .failed, terminal: .fetched([], elapsed: 0.1))
        var backoff = TerminalQueryBackoff()

        // A couple of bad answers are just a busy terminal.
        backoff.record(denied, at: start)
        backoff.record(denied, at: start)
        #expect(backoff.held(at: start) == .init())

        backoff.record(denied, at: start)
        #expect(backoff.held(at: start) == .init(ghostty: true, terminal: false))
        #expect(backoff.held(at: start + .seconds(14)).ghostty)
        #expect(backoff.held(at: start + .seconds(15)).ghostty == false)

        // Rounds that skipped it don't count against it, or extend the hold.
        backoff.record(
            TerminalSnapshotRound(ghostty: .backingOff, terminal: .fetched([], elapsed: 0.1)),
            at: start + .seconds(5)
        )
        #expect(backoff.held(at: start + .seconds(15)).ghostty == false)

        // Granted in System Settings: the next real answer clears it.
        backoff.record(
            TerminalSnapshotRound(ghostty: .fetched([], elapsed: 0.1), terminal: .fetched([], elapsed: 0.1)),
            at: start + .seconds(15)
        )
        #expect(backoff.held(at: start + .seconds(15)) == .init())
        backoff.record(denied, at: start + .seconds(16))
        #expect(backoff.held(at: start + .seconds(16)) == .init())
    }

    @Test
    func lazySourcesAreFetchedOncePerRoundAndTmuxIsSkippedWithoutATmuxProcess() {
        let tmuxCalls = OSAllocatedUnfairLock(initialState: 0)
        let weztermCalls = OSAllocatedUnfairLock(initialState: 0)
        let live = TerminalJumpTargetResolver.SnapshotSources(
            ghostty: { Issue.record("live Ghostty must not be queried"); return nil },
            terminal: { Issue.record("live Terminal must not be queried"); return nil },
            tmux: {
                tmuxCalls.withLock { $0 += 1 }
                return [TerminalJumpTargetResolver.TmuxPaneSnapshot(paneID: "main:1.0", tty: "/dev/ttys004", title: "zsh")]
            },
            weztermFamily: { _ in
                weztermCalls.withLock { $0 += 1 }
                return []
            }
        )

        let round = TerminalSnapshotRound(ghostty: .notRunning, terminal: .notRunning)

        let withoutTmux = round.resolverSources(live: live, isTmuxRunning: false)
        #expect(withoutTmux.tmux() == nil)
        #expect(tmuxCalls.withLock { $0 } == 0)

        for _ in 0..<3 {
            let sources = round.resolverSources(live: live, isTmuxRunning: true)
            #expect(sources.tmux()?.first?.paneID == "main:1.0")
            #expect(sources.weztermFamily("com.github.wez.wezterm")?.isEmpty == true)
        }
        #expect(tmuxCalls.withLock { $0 } == 1)
        #expect(weztermCalls.withLock { $0 } == 1)
    }

    @Test
    func resolverOnlyAsksForTheTerminalsItsSessionsNeed() {
        let calls = OSAllocatedUnfairLock(initialState: [String]())
        let sources = TerminalJumpTargetResolver.SnapshotSources(
            ghostty: { calls.withLock { $0.append("ghostty") }; return [] },
            terminal: { calls.withLock { $0.append("terminal") }; return [] },
            tmux: { calls.withLock { $0.append("tmux") }; return nil },
            weztermFamily: { _ in calls.withLock { $0.append("wezterm") }; return [] }
        )

        let session = AgentSession(
            id: "terminal-session",
            title: "Claude · project",
            tool: .claudeCode,
            origin: .live,
            attachmentState: .attached,
            phase: .running,
            summary: "",
            updatedAt: .now,
            jumpTarget: JumpTarget(
                terminalApp: "Terminal",
                workspaceName: "project",
                paneTitle: "claude",
                workingDirectory: "/tmp/project",
                terminalTTY: "/dev/ttys009"
            )
        )

        _ = TerminalJumpTargetResolver().resolveJumpTargets(
            for: [session],
            activeProcesses: [],
            sources: sources
        )
        #expect(calls.withLock { $0 } == ["tmux", "terminal"])
    }

    private static func failingLiveSources() -> TerminalJumpTargetResolver.SnapshotSources {
        TerminalJumpTargetResolver.SnapshotSources(
            ghostty: { nil },
            terminal: { nil },
            tmux: { nil },
            weztermFamily: { _ in nil }
        )
    }
}

// MARK: - Monitor cadence

@MainActor
@Suite(.serialized)
struct ProcessMonitorCadenceTests {
    private final class StateBox {
        var state = SessionState()
    }

    /// Fake `ps`/`lsof` output the discovery reads through its command runner.
    private final class FakeProcesses: Sendable {
        private let table = OSAllocatedUnfairLock(initialState: "")
        private let psCalls = OSAllocatedUnfairLock(initialState: 0)

        func set(_ value: String) {
            table.withLock { $0 = value }
        }

        var psCallCount: Int {
            psCalls.withLock { $0 }
        }

        func run(_ executable: String, _ arguments: [String]) -> String? {
            switch executable {
            case "/bin/ps":
                psCalls.withLock { $0 += 1 }
                return table.withLock { $0 }
            case "/usr/sbin/lsof":
                let pid = arguments.dropFirst(2).first ?? "0"
                return "fcwd\nn/tmp/project-\(pid)"
            default:
                return nil
            }
        }
    }

    private final class FetchCounter: Sendable {
        private let count = OSAllocatedUnfairLock(initialState: 0)

        var value: Int {
            count.withLock { $0 }
        }

        func fetch() -> TerminalSnapshotRound {
            count.withLock { $0 += 1 }
            // Mirror this machine's running terminals so the cheap
            // launched/quit check does not force a refresh by itself.
            let running = TerminalSnapshotRound.currentRunningApps()
            return TerminalSnapshotRound(
                ghostty: running.ghostty ? .fetched([], elapsed: 0.01) : .notRunning,
                terminal: running.terminal ? .fetched([], elapsed: 0.01) : .notRunning
            )
        }
    }

    // Agent pids are real, long-lived processes (this test process and its
    // parent): the monitor puts kqueue exit watchers on discovered agents,
    // and a watcher on a nonexistent pid fires immediately.
    private static let firstAgentPID = getpid()
    private static let secondAgentPID = getppid()

    private static let oneAgent = """
      \(firstAgentPID) 301 ttys002 claude
      301 900 ttys002 -/bin/zsh
      900 1 ?? /Applications/Ghostty.app/Contents/MacOS/ghostty
    """

    private static let twoAgents = oneAgent + """

      \(secondAgentPID) 302 ttys003 claude
      302 900 ttys003 -/bin/zsh
    """

    private static let firstAgentCWD = "/tmp/project-\(firstAgentPID)"
    private static let secondAgentCWD = "/tmp/project-\(secondAgentPID)"

    private func session(id: String, cwd: String) -> AgentSession {
        var session = AgentSession(
            id: id,
            title: "Claude · project",
            tool: .claudeCode,
            origin: .live,
            attachmentState: .attached,
            phase: .running,
            summary: "",
            updatedAt: .now,
            jumpTarget: JumpTarget(
                terminalApp: "Ghostty",
                workspaceName: "project",
                paneTitle: "claude",
                workingDirectory: cwd
            )
        )
        session.isHookManaged = true
        session.isProcessAlive = true
        return session
    }

    private func makeCoordinator(
        processes: FakeProcesses,
        counter: FetchCounter,
        codexAppLookup: @escaping @MainActor () -> Bool = { false }
    ) -> (ProcessMonitoringCoordinator, StateBox) {
        let box = StateBox()
        let coordinator = ProcessMonitoringCoordinator(
            activeAgentProcessDiscovery: ActiveAgentProcessDiscovery { executable, arguments in
                processes.run(executable, arguments)
            },
            terminalRoundFetcher: { _, _ in counter.fetch() },
            codexAppLookup: codexAppLookup
        )
        coordinator.syntheticClaudeSessionPrefix = "claude-process:"
        // Only as old as the tests make it, however long they take.
        coordinator.terminalRoundMaxAge = .seconds(3_600)
        coordinator.stateAccessor = { box.state }
        coordinator.stateUpdater = { box.state = $0 }
        return (coordinator, box)
    }

    @Test
    func terminalSnapshotsAreReusedUntilSomethingChanges() async {
        let processes = FakeProcesses()
        processes.set(Self.oneAgent)
        let counter = FetchCounter()
        let (coordinator, box) = makeCoordinator(processes: processes, counter: counter)
        defer { coordinator.stopMonitoring() }
        box.state = SessionState(sessions: [session(id: "s-1", cwd: Self.firstAgentCWD)])

        await coordinator.runMonitorTick()
        #expect(counter.value == 1)

        // Nothing changed: light ticks reuse the round.
        await coordinator.runMonitorTick()
        await coordinator.runMonitorTick()
        #expect(counter.value == 1)
        #expect(processes.psCallCount == 3)

        // A new agent process appears.
        processes.set(Self.twoAgents)
        await coordinator.runMonitorTick()
        #expect(counter.value == 2)
        await coordinator.runMonitorTick()
        #expect(counter.value == 2)

        // Tracked sessions change outside the monitor (e.g. a bridge event).
        var sessions = box.state.sessions
        sessions.append(session(id: "s-2", cwd: Self.secondAgentCWD))
        box.state = SessionState(sessions: sessions)
        await coordinator.runMonitorTick()
        #expect(counter.value == 3)
        await coordinator.runMonitorTick()
        #expect(counter.value == 3)

        // An agent exits.
        processes.set(Self.oneAgent)
        await coordinator.runMonitorTick()
        #expect(counter.value == 4)

        // Snapshots past their maximum age are refreshed.
        coordinator.invalidateTerminalSnapshots()
        await coordinator.runMonitorTick()
        #expect(counter.value == 5)
    }

    /// Every hook event names the pane its own way ("Claude 1a2b3c4d"), which
    /// sent AppleScript to every terminal every 2 s while an agent worked.
    @Test
    func aHooksOwnWordingOfTheTabTitleDoesntAskTheTerminalsAgain() async throws {
        let processes = FakeProcesses()
        processes.set(Self.oneAgent)
        let counter = FetchCounter()
        let (coordinator, box) = makeCoordinator(processes: processes, counter: counter)
        defer { coordinator.stopMonitoring() }
        box.state = SessionState(sessions: [session(id: "s-1", cwd: Self.firstAgentCWD)])
        await coordinator.runMonitorTick()
        await coordinator.runMonitorTick()
        #expect(counter.value == 1)

        var target = try #require(box.state.session(id: "s-1")?.jumpTarget)
        target.paneTitle = "Claude s-1"
        _ = box.state.reconcileJumpTargets(["s-1": target])
        await coordinator.runMonitorTick()
        #expect(counter.value == 1)

        // Another tab is another matter.
        target.terminalSessionID = "moved"
        _ = box.state.reconcileJumpTargets(["s-1": target])
        await coordinator.runMonitorTick()
        #expect(counter.value == 2)
    }

    @Test
    func aDeniedTerminalIsHeldBackInsteadOfQueriedOnEveryTick() async {
        let processes = FakeProcesses()
        processes.set(Self.oneAgent)
        let holds = OSAllocatedUnfairLock(initialState: [Bool]())
        let coordinator = ProcessMonitoringCoordinator(
            activeAgentProcessDiscovery: ActiveAgentProcessDiscovery { executable, arguments in
                processes.run(executable, arguments)
            },
            terminalRoundFetcher: { _, held in
                holds.withLock { $0.append(held.ghostty) }
                let running = TerminalSnapshotRound.currentRunningApps()
                return TerminalSnapshotRound(
                    ghostty: held.ghostty ? .backingOff : .failed,
                    terminal: running.terminal ? .fetched([], elapsed: 0.01) : .notRunning
                )
            }
        )
        let box = StateBox()
        coordinator.stateAccessor = { box.state }
        coordinator.stateUpdater = { box.state = $0 }

        for _ in 0..<5 {
            await coordinator.runMonitorTick()
        }

        // Asked on the first three ticks; held from then on, and a held
        // round is then reused rather than rebuilt.
        #expect(holds.withLock { $0 }.prefix(3) == [false, false, false])
        #expect(holds.withLock { $0 }.dropFirst(3).allSatisfy { $0 })
    }

    @Test
    func noTerminalQueriesWithoutSessionsOrAgents() async {
        let processes = FakeProcesses()
        processes.set("  900 1 ?? /Applications/Ghostty.app/Contents/MacOS/ghostty")
        let counter = FetchCounter()
        let (coordinator, _) = makeCoordinator(processes: processes, counter: counter)
        defer { coordinator.stopMonitoring() }

        await coordinator.runMonitorTick()
        await coordinator.runMonitorTick()
        #expect(counter.value == 0)
    }

    @Test
    func cadenceBacksOffWhenStableAndStaysFastWhileAttentionIsNeeded() async {
        let processes = FakeProcesses()
        processes.set(Self.oneAgent)
        let counter = FetchCounter()
        let (coordinator, box) = makeCoordinator(processes: processes, counter: counter)
        defer { coordinator.stopMonitoring() }
        box.state = SessionState(sessions: [session(id: "s-1", cwd: Self.firstAgentCWD)])

        // With no fast window left, a stable monitor backs off…
        coordinator.fastCadenceWindow = .zero
        await coordinator.runMonitorTick()
        #expect(await coordinator.runMonitorTick() == coordinator.idleTickInterval)

        // …but not while a session waits for the user,
        var waiting = box.state.sessions[0]
        waiting.phase = .waitingForApproval
        box.state = SessionState(sessions: [waiting])
        #expect(await coordinator.runMonitorTick() == ProcessMonitoringCoordinator.activeTickInterval)
        #expect(await coordinator.runMonitorTick() == ProcessMonitoringCoordinator.activeTickInterval)

        // nor while initial sessions are still resolving.
        waiting.phase = .running
        box.state = SessionState(sessions: [waiting])
        #expect(await coordinator.runMonitorTick() == coordinator.idleTickInterval)
        coordinator.isResolvingInitialLiveSessions = true
        #expect(await coordinator.runMonitorTick() == ProcessMonitoringCoordinator.activeTickInterval)
    }

    /// A `claude` no hook reported gets a stand-in session. It used to be
    /// rebuilt with the current time on every tick, which counted as a change.
    @Test
    func anUntrackedAgentDoesntKeepTheMonitorBusy() async throws {
        let processes = FakeProcesses()
        processes.set(Self.oneAgent)
        let counter = FetchCounter()
        let (coordinator, box) = makeCoordinator(processes: processes, counter: counter)
        defer { coordinator.stopMonitoring() }
        coordinator.fastCadenceWindow = .zero

        await coordinator.runMonitorTick()
        await coordinator.runMonitorTick()
        let settled = try #require(box.state.sessions.first)
        #expect(settled.id.hasPrefix("claude-process:"))

        var writes = 0
        coordinator.stateUpdater = { box.state = $0; writes += 1 }
        for _ in 0..<3 {
            #expect(await coordinator.runMonitorTick() == coordinator.idleTickInterval)
        }
        #expect(writes == 0)
        #expect(box.state.sessions == [settled])

        processes.set("  900 1 ?? /Applications/Ghostty.app/Contents/MacOS/ghostty")
        await coordinator.runMonitorTick()
        #expect(box.state.sessions.isEmpty)
    }

    @Test
    func codexAppIsLookedForWhenAnAppComesOrGoesNotOnEveryTick() async {
        let processes = FakeProcesses()
        processes.set(Self.oneAgent)
        var lookups = 0
        var isRunning = false
        let (coordinator, box) = makeCoordinator(processes: processes, counter: FetchCounter()) {
            lookups += 1
            return isRunning
        }
        defer { coordinator.stopMonitoring() }
        box.state = SessionState(sessions: [session(id: "s-1", cwd: Self.firstAgentCWD)])
        var reported: [Bool] = []
        coordinator.onCodexAppRunningChanged = { reported.append($0) }

        // Nobody would say it changed, so every tick has to look.
        await coordinator.runMonitorTick()
        await coordinator.runMonitorTick()
        #expect(lookups == 2)

        coordinator.observeRelevantAppLaunches()
        for _ in 0..<5 { await coordinator.runMonitorTick() }
        #expect(lookups == 3)
        #expect(reported.isEmpty)

        // Launched: true at once, even if the list of apps is a moment behind.
        coordinator.appCameOrWent(bundleIdentifier: "com.openai.codex", isRunning: true)
        await coordinator.runMonitorTick()
        #expect(reported == [true])

        // One copy quit; another may still be open, so it looks again.
        isRunning = true
        coordinator.appCameOrWent(bundleIdentifier: "com.openai.codex", isRunning: false)
        await coordinator.runMonitorTick()
        #expect(reported == [true])
        isRunning = false
        coordinator.appCameOrWent(bundleIdentifier: "com.openai.codex", isRunning: false)
        await coordinator.runMonitorTick()
        #expect(reported == [true, false])

        // A missed notification is caught by a look now and then.
        isRunning = true
        coordinator.codexAppAnswerMaxAge = .zero
        await coordinator.runMonitorTick()
        #expect(reported == [true, false, true])
    }

    @Test
    func anEventForASessionAlreadyAttachedAndAliveRewritesNothing() {
        let (coordinator, box) = makeCoordinator(processes: FakeProcesses(), counter: FetchCounter())
        var stale = session(id: "s-1", cwd: Self.firstAgentCWD)
        stale.attachmentState = .stale
        stale.processNotSeenCount = 1
        box.state = SessionState(sessions: [stale])
        var writes = 0
        coordinator.stateUpdater = { box.state = $0; writes += 1 }
        let event = AgentEvent.activityUpdated(SessionActivityUpdated(
            sessionID: "s-1", summary: "Working", phase: .running, timestamp: .now
        ))

        coordinator.markSessionAttached(for: event)
        coordinator.markSessionProcessAlive(for: event)
        #expect(writes == 2)
        #expect(box.state.session(id: "s-1")?.attachmentState == .attached)
        #expect(box.state.session(id: "s-1")?.processNotSeenCount == 0)

        coordinator.markSessionAttached(for: event)
        coordinator.markSessionProcessAlive(for: event)
        #expect(writes == 2)
    }

    @Test
    func cadenceStaysFastForAWhileAfterAChange() async {
        let processes = FakeProcesses()
        processes.set(Self.oneAgent)
        let counter = FetchCounter()
        let (coordinator, box) = makeCoordinator(processes: processes, counter: counter)
        defer { coordinator.stopMonitoring() }
        box.state = SessionState(sessions: [session(id: "s-1", cwd: Self.firstAgentCWD)])
        coordinator.fastCadenceWindow = .seconds(60)

        // The first tick sees everything as new; later stable ticks stay at
        // the original cadence until the window has passed.
        #expect(await coordinator.runMonitorTick() == ProcessMonitoringCoordinator.activeTickInterval)
        #expect(await coordinator.runMonitorTick() == ProcessMonitoringCoordinator.activeTickInterval)
        #expect(await coordinator.runMonitorTick() == ProcessMonitoringCoordinator.activeTickInterval)
    }

    @Test
    func promptTickRequestCutsTheIdleWaitShort() async throws {
        let processes = FakeProcesses()
        processes.set(Self.oneAgent)
        let counter = FetchCounter()
        let (coordinator, box) = makeCoordinator(processes: processes, counter: counter)
        defer { coordinator.stopMonitoring() }
        box.state = SessionState(sessions: [session(id: "s-1", cwd: Self.firstAgentCWD)])
        coordinator.fastCadenceWindow = .zero

        // Settle so the loop's next wait is the idle interval, here longer
        // than the test waits: only the request can end it.
        coordinator.idleTickInterval = .seconds(600)
        await coordinator.runMonitorTick()
        await coordinator.runMonitorTick()
        let ticksBefore = processes.psCallCount

        coordinator.startMonitoringIfNeeded()
        try await waitUntil(timeout: .seconds(60)) { processes.psCallCount == ticksBefore + 1 }

        coordinator.requestPromptTick()
        let woken = try await waitUntil(timeout: .seconds(60)) { processes.psCallCount == ticksBefore + 2 }
        #expect(woken)
    }

    @Test
    func agentProcessExitCutsTheIdleWaitShort() async throws {
        let agent = Process()
        agent.executableURL = URL(fileURLWithPath: "/bin/sleep")
        agent.arguments = ["30"]
        try agent.run()
        defer {
            if agent.isRunning {
                agent.terminate()
            }
            agent.waitUntilExit()
        }

        let agentPID = agent.processIdentifier
        let processes = FakeProcesses()
        processes.set("""
          \(agentPID) 301 ttys002 claude
          301 900 ttys002 -/bin/zsh
          900 1 ?? /Applications/Ghostty.app/Contents/MacOS/ghostty
        """)
        let counter = FetchCounter()
        let (coordinator, box) = makeCoordinator(processes: processes, counter: counter)
        defer { coordinator.stopMonitoring() }
        box.state = SessionState(sessions: [session(id: "s-1", cwd: "/tmp/project-\(agentPID)")])
        coordinator.fastCadenceWindow = .zero
        // Longer than the test waits, so only the exit can end it.
        coordinator.idleTickInterval = .seconds(600)

        await coordinator.runMonitorTick()
        await coordinator.runMonitorTick()
        let ticksBefore = processes.psCallCount

        coordinator.startMonitoringIfNeeded()
        try await waitUntil(timeout: .seconds(60)) { processes.psCallCount == ticksBefore + 1 }

        // The agent exits during the idle wait: its exit watcher wakes the
        // monitor at the original 2 s cadence.
        agent.terminate()
        let woken = try await waitUntil(timeout: .seconds(60)) { processes.psCallCount == ticksBefore + 2 }
        #expect(woken)
    }

    @discardableResult
    private func waitUntil(timeout: Duration, _ condition: () -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline {
            if condition() {
                return true
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        return condition()
    }
}
