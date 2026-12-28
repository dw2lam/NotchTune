import AppKit
import Foundation
import Observation
import NotchTuneCore

typealias ActiveProcessSnapshot = ActiveAgentProcessDiscovery.ProcessSnapshot

@MainActor
@Observable
final class ProcessMonitoringCoordinator {
    var isResolvingInitialLiveSessions = false

    @ObservationIgnored
    var syntheticClaudeSessionPrefix = ""

    @ObservationIgnored
    var stateAccessor: (() -> SessionState)?

    @ObservationIgnored
    var stateUpdater: ((SessionState) -> Void)?

    @ObservationIgnored
    var onSessionsReconciled: (() -> Void)?

    /// After every tick of the monitor, whether or not anything changed.
    @ObservationIgnored
    var onTick: (() -> Void)?

    @ObservationIgnored
    var onPersistenceNeeded: (() -> Void)?

    /// Fires when Codex.app is detected as running / no longer running.
    @ObservationIgnored
    var onCodexAppRunningChanged: ((_ isRunning: Bool) -> Void)?

    @ObservationIgnored
    let activeAgentProcessDiscovery: ActiveAgentProcessDiscovery

    /// Queries the terminals for a new snapshot round (injectable for tests).
    @ObservationIgnored
    private let terminalRoundFetcher: @Sendable (TerminalSessionAttachmentProbe, TerminalQueryBackoff.Held) -> TerminalSnapshotRound

    /// Looks through every running app for Codex.app (injectable for tests).
    @ObservationIgnored
    private let codexAppLookup: @MainActor () -> Bool

    @ObservationIgnored
    private let terminalSessionAttachmentProbe = TerminalSessionAttachmentProbe()

    @ObservationIgnored
    private let terminalJumpTargetResolver = TerminalJumpTargetResolver()

    @ObservationIgnored
    private var sessionAttachmentMonitorTask: Task<Void, Never>?

    @ObservationIgnored
    private var wasCodexAppRunning = false

    // MARK: Adaptive cadence state (see `runMonitorTick()`)

    /// Terminal snapshots shared by the attachment probe and the jump-target
    /// resolver. "Light" ticks reuse it while nothing that could change the
    /// terminals' answer has changed; "full" ticks query the terminals again.
    @ObservationIgnored
    private var terminalRound: TerminalSnapshotRound?
    private var terminalBackoff = TerminalQueryBackoff()

    @ObservationIgnored
    private var lastProcessSnapshots: [ActiveProcessSnapshot]?

    /// Tracked live sessions as the last tick left them; a difference at the
    /// start of the next tick means something else (a bridge event, startup
    /// discovery) changed them in between.
    @ObservationIgnored
    private var sessionFingerprintAfterLastTick: [SessionFingerprint]?

    @ObservationIgnored
    private var fastCadenceUntil: ContinuousClock.Instant?

    @ObservationIgnored
    private var lastTickStartedAt: ContinuousClock.Instant?

    @ObservationIgnored
    private var isPromptTickRequested = false

    @ObservationIgnored
    private var monitorSleepTask: Task<Void, Never>?

    /// kqueue exit watchers for the discovered agent processes, so an agent
    /// exiting is noticed immediately even during the slower idle cadence.
    @ObservationIgnored
    private var agentExitWatchers: [Int32: any DispatchSourceProcess] = [:]

    /// NSWorkspace launch/terminate observers for the apps the monitor cares
    /// about (Codex.app liveness, terminals it queries), so their launching or
    /// quitting is reconciled right away even during the idle cadence.
    @ObservationIgnored
    private var workspaceObservers: [any NSObjectProtocol] = []

    private static let wakeOnLaunchOrQuitBundleIDs: Set<String> = [
        codexAppBundleIdentifier,
        "com.mitchellh.ghostty",
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "com.github.wez.wezterm",
        "fun.tw93.kaku",
        "dev.warp.Warp-Stable",
        RexPaneJump.bundleIdentifier,
        "com.todesktop.230313mzl4w4u92",
    ]

    /// The original fixed cadence; used while anything is changing, while a
    /// session needs attention, and while initial sessions are resolving.
    static let activeTickInterval: Duration = .seconds(2)
    /// Cadence once processes, sessions and terminals have been stable for
    /// `fastCadenceWindow`.
    var idleTickInterval: Duration = .seconds(5)
    /// Light ticks reuse terminal snapshots at most this long.
    var terminalRoundMaxAge: Duration = .seconds(10)

    /// How long the fast cadence is kept after the last observed change
    /// (instance-level so tests can shorten it).
    @ObservationIgnored
    var fastCadenceWindow: Duration = .seconds(6)

    private struct SessionFingerprint: Equatable {
        var id: String
        var attachmentState: SessionAttachmentState
        var isProcessAlive: Bool
        /// Where it runs, not the tab's title or folder: each hook event puts
        /// its own wording of those back, and the next tick corrects it.
        var place: [String?]
    }

    private struct TickOutcome: Sendable {
        var discovery: ActiveAgentProcessDiscovery.DiscoveryResult
        var round: TerminalSnapshotRound?
        var isFreshRound: Bool
        var jumpTargets: [String: JumpTarget]
    }

    private static let codexAppBundleIdentifier = "com.openai.codex"

    @ObservationIgnored
    private var codexAppAnswer: (isRunning: Bool, at: ContinuousClock.Instant)?
    @ObservationIgnored
    var codexAppAnswerMaxAge: Duration = .seconds(60)

    private static let cursorStalenessTimeout: TimeInterval = 600  // 10 minutes

    private var state: SessionState {
        get { stateAccessor?() ?? SessionState() }
        set { stateUpdater?(newValue) }
    }

    init(
        activeAgentProcessDiscovery: ActiveAgentProcessDiscovery = ActiveAgentProcessDiscovery(),
        terminalRoundFetcher: @escaping @Sendable (TerminalSessionAttachmentProbe, TerminalQueryBackoff.Held) -> TerminalSnapshotRound = {
            TerminalSnapshotRound.fetch(using: $0, held: $1)
        },
        codexAppLookup: @escaping @MainActor () -> Bool = ProcessMonitoringCoordinator.isCodexDesktopAppRunning
    ) {
        self.activeAgentProcessDiscovery = activeAgentProcessDiscovery
        self.terminalRoundFetcher = terminalRoundFetcher
        self.codexAppLookup = codexAppLookup
    }

    // MARK: - Monitoring lifecycle

    func startMonitoringIfNeeded() {
        guard sessionAttachmentMonitorTask == nil else {
            return
        }

        observeRelevantAppLaunches()
        sessionAttachmentMonitorTask = Task { @MainActor [weak self] in
            guard let self else {
                return
            }

            while !Task.isCancelled {
                let interval = await self.runMonitorTick()
                await self.sleepUntilNextTick(interval)
            }
        }
    }

    func observeRelevantAppLaunches() {
        guard workspaceObservers.isEmpty else {
            return
        }

        codexAppAnswer = nil
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            let isRunning = name == NSWorkspace.didLaunchApplicationNotification
            let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard let bundleID = app?.bundleIdentifier,
                      Self.wakeOnLaunchOrQuitBundleIDs.contains(bundleID) else {
                    return
                }

                MainActor.assumeIsolated {
                    self?.appCameOrWent(bundleIdentifier: bundleID, isRunning: isRunning)
                }
            }
            workspaceObservers.append(observer)
        }
    }

    func appCameOrWent(bundleIdentifier: String, isRunning: Bool) {
        if bundleIdentifier == Self.codexAppBundleIdentifier {
            // After a quit, look again: another copy may still be open.
            codexAppAnswer = isRunning ? (true, .now) : nil
        }
        requestPromptTick()
    }

    /// Stops the background monitor loop (used by benchmarks and teardown).
    func stopMonitoring() {
        sessionAttachmentMonitorTask?.cancel()
        sessionAttachmentMonitorTask = nil
        monitorSleepTask?.cancel()
        monitorSleepTask = nil
        for watcher in agentExitWatchers.values {
            watcher.cancel()
        }
        agentExitWatchers.removeAll()
        for observer in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        workspaceObservers.removeAll()
    }

    /// Runs the next monitor tick as soon as the base cadence allows instead
    /// of waiting out the idle interval. Called for every bridge event, when
    /// a watched agent process exits, and when Codex.app or a supported
    /// terminal launches or quits.
    func requestPromptTick() {
        isPromptTickRequested = true
        monitorSleepTask?.cancel()
    }

    private func sleepUntilNextTick(_ interval: Duration) async {
        if !isPromptTickRequested {
            let sleeper = Task<Void, Never> {
                try? await Task.sleep(for: interval)
            }
            monitorSleepTask = sleeper
            await withTaskCancellationHandler {
                await sleeper.value
            } onCancel: {
                sleeper.cancel()
            }
            monitorSleepTask = nil
        }

        // Woken early: still never start ticks closer together than the
        // original cadence.
        if let lastTickStartedAt {
            let earliest = lastTickStartedAt.advanced(by: Self.activeTickInterval)
            if ContinuousClock.now < earliest {
                try? await Task.sleep(until: earliest, clock: .continuous)
            }
        }
    }

    /// One pass of the background monitor: discover agent processes (and,
    /// when needed, terminal snapshots) off the main actor, then reconcile on
    /// it. Returns how long to wait before the next tick.
    ///
    /// Process discovery runs every tick (it is in-process and cheap). The
    /// terminal AppleScript queries run only on a "full" tick: when the agent
    /// process set changed, tracked sessions changed outside the monitor, a
    /// terminal app launched or quit, initial sessions are still resolving,
    /// the previous answer was unavailable/slow, or it is older than
    /// `terminalRoundMaxAge`. Other ticks reuse the previous round.
    @discardableResult
    func runMonitorTick() async -> Duration {
        let tickStart = ContinuousClock.now
        lastTickStartedAt = tickStart
        let wasPromptTick = isPromptTickRequested
        isPromptTickRequested = false

        let discovery = self.activeAgentProcessDiscovery
        let probe = self.terminalSessionAttachmentProbe
        let resolver = self.terminalJumpTargetResolver
        let fetchTerminalRound = self.terminalRoundFetcher
        let heldTerminals = terminalBackoff.held(at: tickStart)
        let liveSessions = self.state.sessions.filter(\.isTrackedLiveSession)

        let sessionFingerprint = Self.sessionFingerprint(of: liveSessions)
        let sessionsChanged = sessionFingerprint != sessionFingerprintAfterLastTick
        let reusableRound = terminalRound.flatMap { round in
            round.isReusable && round.createdAt.duration(to: tickStart) < terminalRoundMaxAge ? round : nil
        }
        let wasResolvingInitialSessions = isResolvingInitialLiveSessions
        let mustRefreshTerminals = sessionsChanged || wasResolvingInitialSessions
        let previousProcesses = lastProcessSnapshots

        let outcome = await Task.detached(priority: .utility) { () -> TickOutcome in
            let result = discovery.discoverDetailed()
            let processes = result.snapshots
            // Idle guard: with no tracked live sessions and no agent
            // processes on the system there is nothing to attach —
            // skip the AppleScript terminal snapshots entirely (they
            // wake Ghostty/Terminal.app on every cycle otherwise).
            guard !liveSessions.isEmpty || !processes.isEmpty else {
                return TickOutcome(discovery: result, round: nil, isFreshRound: false, jumpTargets: [:])
            }

            let round: TerminalSnapshotRound
            if !mustRefreshTerminals,
               processes == previousProcesses,
               let reusableRound,
               reusableRound.runningApps == TerminalSnapshotRound.currentRunningApps() {
                round = reusableRound
            } else {
                round = fetchTerminalRound(probe, heldTerminals)
            }

            let jumpTargets = resolver.resolveJumpTargets(
                for: liveSessions,
                activeProcesses: processes,
                sources: round.resolverSources(live: resolver.liveSources, isTmuxRunning: result.isTmuxRunning)
            )
            return TickOutcome(
                discovery: result,
                round: round,
                isFreshRound: round !== reusableRound,
                jumpTargets: jumpTargets
            )
        }.value

        let processes = outcome.discovery.snapshots
        let processesChanged = processes != previousProcesses
        lastProcessSnapshots = processes
        let previousRound = terminalRound
        terminalRound = outcome.round
        if outcome.isFreshRound, let round = outcome.round {
            terminalBackoff.record(round)
        }
        updateAgentExitWatchers(for: outcome.discovery.agentProcessIDs)
        MonitorInstrumentation.recordTick(full: outcome.isFreshRound)
        defer { onTick?() }

        // Sessions can change (bridge events) while the off-main work runs;
        // then this tick worked from stale session data, so make sure the next
        // one refreshes the terminals instead of reusing this round.
        let sessionsChangedDuringTick = Self.sessionFingerprint(
            of: state.sessions.filter(\.isTrackedLiveSession)
        ) != sessionFingerprint

        let stateChanged = reconcileSessionAttachments(
            activeProcesses: processes,
            ghosttyAvailability: outcome.round?.ghosttyAvailability,
            terminalAvailability: outcome.round?.terminalAvailability,
            preResolvedJumpTargets: outcome.jumpTargets
        )
        let liveSessionsAfterTick = state.sessions.filter(\.isTrackedLiveSession)
        sessionFingerprintAfterLastTick = sessionsChangedDuringTick
            ? nil
            : Self.sessionFingerprint(of: liveSessionsAfterTick)

        // Cadence: stay at the original 2 s while anything is changing, then
        // back off. Bridge events and agent exits cut the wait short anyway.
        let terminalsChanged: Bool = {
            guard outcome.isFreshRound, let fresh = outcome.round else {
                return false
            }
            guard let previousRound else {
                return true
            }
            return !fresh.hasSameTerminalState(as: previousRound)
        }()
        let now = ContinuousClock.now
        if wasPromptTick || sessionsChanged || processesChanged || terminalsChanged || stateChanged {
            fastCadenceUntil = now.advanced(by: fastCadenceWindow)
        }

        let needsAttention = liveSessionsAfterTick.contains { $0.phase.requiresAttention }
        let isInFastWindow = fastCadenceUntil.map { now < $0 } ?? false
        if needsAttention || wasResolvingInitialSessions || isResolvingInitialLiveSessions || isInFastWindow {
            return Self.activeTickInterval
        }

        return idleTickInterval
    }

    /// Drops the cached terminal snapshots so the next tick queries the
    /// terminals again (benchmarks; also safe to call any time).
    func invalidateTerminalSnapshots() {
        terminalRound = nil
    }

    private static func sessionFingerprint(of sessions: [AgentSession]) -> [SessionFingerprint] {
        sessions
            .map {
                SessionFingerprint(
                    id: $0.id,
                    attachmentState: $0.attachmentState,
                    isProcessAlive: $0.isProcessAlive,
                    place: [
                        $0.jumpTarget?.terminalApp, $0.jumpTarget?.terminalSessionID,
                        $0.jumpTarget?.terminalTTY, $0.jumpTarget?.tmuxTarget,
                    ]
                )
            }
            .sorted { $0.id < $1.id }
    }

    private func updateAgentExitWatchers(for pids: [Int32]) {
        let wanted = Set(pids.filter { $0 > 0 })

        for (pid, watcher) in agentExitWatchers where !wanted.contains(pid) {
            watcher.cancel()
            agentExitWatchers[pid] = nil
        }

        for pid in wanted where agentExitWatchers[pid] == nil {
            let watcher = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
            watcher.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    self?.handleAgentProcessExit(pid)
                }
            }
            watcher.resume()
            agentExitWatchers[pid] = watcher
        }
    }

    private func handleAgentProcessExit(_ pid: Int32) {
        agentExitWatchers.removeValue(forKey: pid)?.cancel()
        requestPromptTick()
    }

    // MARK: - Reconciliation

    /// Returns `true` when the session state changed.
    @discardableResult
    func reconcileSessionAttachments(
        activeProcesses: [ActiveProcessSnapshot]? = nil,
        ghosttyAvailability: TerminalSessionAttachmentProbe.SnapshotAvailability<TerminalSessionAttachmentProbe.GhosttyTerminalSnapshot>? = nil,
        terminalAvailability: TerminalSessionAttachmentProbe.SnapshotAvailability<TerminalSessionAttachmentProbe.TerminalTabSnapshot>? = nil,
        preResolvedJumpTargets: [String: JumpTarget]? = nil
    ) -> Bool {
        let activeProcesses = activeProcesses ?? activeAgentProcessDiscovery.discover()

        // Work on a local copy to avoid triggering didSet (and its queue.sync +
        // view invalidation) on every intermediate mutation.
        let originalState = state
        var local = originalState

        let sanitizedSessions = sanitizeCrossToolGhosttyJumpTargets(in: local.sessions)
        if sanitizedSessions != local.sessions {
            local = SessionState(sessions: sanitizedSessions)
        }

        let mergedSessions = mergedWithSyntheticClaudeSessions(
            existingSessions: local.sessions,
            activeProcesses: activeProcesses
        )
        if mergedSessions != local.sessions {
            local = SessionState(sessions: mergedSessions)
        }

        // Adopt process TTYs inline on local copy.
        adoptProcessTTYsForClaudeSessions(activeProcesses: activeProcesses, sessions: &local)
        adoptTerminals(activeProcesses: activeProcesses, sessions: &local)

        // Detect Codex.app running state BEFORE the empty-sessions early
        // return — we need to fire the callback on a brand-new Codex.app
        // launch even when no sessions exist yet, so the app-server
        // coordinator can connect and report threads.
        let isCodexAppRunning = codexAppIsRunning()
        if isCodexAppRunning != wasCodexAppRunning {
            wasCodexAppRunning = isCodexAppRunning
            onCodexAppRunningChanged?(isCodexAppRunning)
        }
        let sessions = local.sessions.filter(\.isTrackedLiveSession)
        guard !sessions.isEmpty else {
            // Flush local changes only if something actually changed.
            let changed = local != originalState
            if changed {
                state = local
            }
            setResolvingInitialLiveSessionsFinished()
            return changed
        }

        let resolutionReport: TerminalSessionAttachmentProbe.ResolutionReport
        if let ghosttyAvailability, let terminalAvailability {
            resolutionReport = terminalSessionAttachmentProbe.sessionResolutionReport(
                for: sessions,
                ghosttyAvailability: ghosttyAvailability,
                terminalAvailability: terminalAvailability,
                activeProcesses: activeProcesses,
                allowRecentAttachmentGrace: !isResolvingInitialLiveSessions
            )
        } else {
            resolutionReport = terminalSessionAttachmentProbe.sessionResolutionReport(
                for: sessions,
                activeProcesses: activeProcesses,
                allowRecentAttachmentGrace: !isResolvingInitialLiveSessions
            )
        }
        let resolutions = resolutionReport.resolutions
        let attachmentUpdates = resolutions.mapValues { $0.attachmentState }
        let jumpTargetUpdates = resolutions.reduce(into: [String: JumpTarget]()) { partialResult, entry in
            if let correctedJumpTarget = entry.value.correctedJumpTarget {
                partialResult[entry.key] = correctedJumpTarget
            }
        }

        _ = local.reconcileAttachmentStates(attachmentUpdates)
        _ = local.reconcileJumpTargets(jumpTargetUpdates)

        // Phase 1: populate isProcessAlive in parallel with existing system.
        let aliveIDs = sessionIDsWithAliveProcesses(
            activeProcesses: activeProcesses,
            isCodexAppRunning: isCodexAppRunning
        ).union(local.sessions.filter(Self.isWindowPlaceholder).map(\.id))
        _ = local.markProcessLiveness(
            aliveSessionIDs: aliveIDs,
            isCodexAppRunning: isCodexAppRunning
        )

        // Resolve jump targets via the new focused resolver.
        // When pre-resolved targets are provided (computed off-main-actor),
        // use them directly to avoid blocking the main thread with AppleScript calls.
        let resolverJumpTargets = preResolvedJumpTargets
            ?? terminalJumpTargetResolver.resolveJumpTargets(
                for: local.sessions.filter(\.isTrackedLiveSession),
                activeProcesses: activeProcesses
            )
        if !resolverJumpTargets.isEmpty {
            _ = local.reconcileJumpTargets(resolverJumpTargets)
        }

        // Phase 4: remove sessions that are no longer visible.
        _ = local.removeInvisibleSessions()

        // Single state assignment — triggers didSet exactly once.
        // Compare against the original snapshot to catch all mutations
        // (including liveness and resolver jump targets) and skip the
        // write when nothing actually changed, avoiding unnecessary
        // SwiftUI view invalidation.
        let anyChange = local != originalState
        if anyChange {
            state = local
        }

        guard anyChange else {
            if resolutionReport.isAuthoritative {
                setResolvingInitialLiveSessionsFinished()
            }
            return false
        }

        if resolutionReport.isAuthoritative {
            setResolvingInitialLiveSessionsFinished()
        }
        onSessionsReconciled?()
        onPersistenceNeeded?()
        return true
    }

    /// Clears the startup flag without touching the observable property when
    /// it is already clear (every tick used to re-assign it).
    private func setResolvingInitialLiveSessionsFinished() {
        if isResolvingInitialLiveSessions {
            isResolvingInitialLiveSessions = false
        }
    }

    // MARK: - Event helpers

    func markSessionAttached(for event: AgentEvent) {
        // Writing `state` costs a redraw's worth of work even when it's equal.
        guard let sessionID = sessionID(for: event),
              let session = state.session(id: sessionID), session.attachmentState != .attached else {
            return
        }

        _ = state.reconcileAttachmentStates([sessionID: .attached])
    }

    func markSessionProcessAlive(for event: AgentEvent) {
        guard let sessionID = sessionID(for: event),
              let session = state.session(id: sessionID),
              !session.isProcessAlive || session.processNotSeenCount != 0 else {
            return
        }

        state.markSingleSessionAlive(sessionID: sessionID)
    }

    private func sessionID(for event: AgentEvent) -> String? {
        switch event {
        case let .sessionStarted(payload):
            payload.sessionID
        case let .activityUpdated(payload):
            payload.sessionID
        case let .permissionRequested(payload):
            payload.sessionID
        case let .questionAsked(payload):
            payload.sessionID
        case let .sessionCompleted(payload):
            payload.sessionID
        case let .jumpTargetUpdated(payload):
            payload.sessionID
        case let .sessionMetadataUpdated(payload):
            payload.sessionID
        case let .claudeSessionMetadataUpdated(payload):
            payload.sessionID
        case let .geminiSessionMetadataUpdated(payload):
            payload.sessionID
        case let .antigravitySessionMetadataUpdated(payload):
            payload.sessionID
        case let .openCodeSessionMetadataUpdated(payload):
            payload.sessionID
        case let .cursorSessionMetadataUpdated(payload):
            payload.sessionID
        case let .jumpTargetSynchronized(payload):
            payload.sessionID
        case let .actionableStateResolved(payload):
            payload.sessionID
        }
    }

    // MARK: - Process liveness

    /// Returns the set of session IDs whose backing agent process is still
    /// alive, based on ``ActiveProcessSnapshot`` matching and per-tool
    /// heuristics (e.g. bundle-ID liveness for Cursor, PID matching for
    /// Codex/Claude/Gemini).
    func sessionIDsWithAliveProcesses(
        activeProcesses: [ActiveProcessSnapshot],
        isCodexAppRunning knownCodexAppRunning: Bool? = nil
    ) -> Set<String> {
        var aliveIDs: Set<String> = []
        let sessions = state.sessions

        // Codex CLI sessions: match by session ID directly.
        let codexProcessIDs = Set(
            activeProcesses
                .filter { $0.tool == .codex }
                .compactMap(\.sessionID)
        )
        // Codex.app sessions: keep alive while the desktop app is running.
        // (The caller usually just checked; enumerating every running app
        // twice per tick is wasted work.)
        let isCodexAppRunning = knownCodexAppRunning ?? codexAppIsRunning()
        for session in sessions where session.tool == .codex && !session.isDemoSession {
            if session.isCodexAppSession {
                if isCodexAppRunning { aliveIDs.insert(session.id) }
            } else if codexProcessIDs.contains(session.id) {
                aliveIDs.insert(session.id)
            }
        }

        // Claude sessions: reuse the multi-pass matching from representedClaudeProcessKeys.
        let claudeProcesses = activeProcesses.filter { $0.tool == .claudeCode }
        let trackedClaudeSessions = sessions.filter { $0.tool == .claudeCode && !isSyntheticClaudeSession($0) }
        var claimedSessionIDs: Set<String> = []

        // Pass 1: exact session ID match.
        for process in claudeProcesses {
            guard let processSessionID = process.sessionID,
                  let matched = trackedClaudeSessions.first(where: {
                      !claimedSessionIDs.contains($0.id) && $0.id == processSessionID
                  }) else { continue }
            aliveIDs.insert(matched.id)
            claimedSessionIDs.insert(matched.id)
        }

        // Pass 2: transcript path match.
        for process in claudeProcesses {
            guard let transcriptPath = process.transcriptPath,
                  let matched = trackedClaudeSessions.first(where: {
                      !claimedSessionIDs.contains($0.id)
                          && $0.claudeMetadata?.transcriptPath == transcriptPath
                  }) else { continue }
            aliveIDs.insert(matched.id)
            claimedSessionIDs.insert(matched.id)
        }

        // Pass 3: TTY + CWD fallback match.
        for process in claudeProcesses {
            guard let matched = uniqueTrackedClaudeSession(
                for: process,
                sessions: trackedClaudeSessions,
                claimedSessionIDs: claimedSessionIDs
            ) else { continue }
            aliveIDs.insert(matched.id)
            claimedSessionIDs.insert(matched.id)
        }

        // OpenCode sessions are hook-managed, but OpenCode does not expose a stable
        // session ID through process discovery. Match each active OpenCode process
        // to at most one tracked session.
        let openCodeProcesses = activeProcesses.filter { $0.tool == .openCode }
        // Do not filter by `isHookManaged` here because restored sessions drop that flag.
        let trackedOpenCodeSessions = sessions.filter { $0.tool == .openCode && !$0.isDemoSession }
        var claimedOpenCodeSessionIDs: Set<String> = []
        var hasUnmatchedOpenCodeProcess = false

        for process in openCodeProcesses {
            let matchResult = uniqueTrackedOpenCodeSession(
                for: process,
                sessions: trackedOpenCodeSessions,
                claimedSessionIDs: claimedOpenCodeSessionIDs
            )
            switch matchResult {
            case .matched(let matched):
                aliveIDs.insert(matched.id)
                claimedOpenCodeSessionIDs.insert(matched.id)
            case .ambiguous:
                hasUnmatchedOpenCodeProcess = true
            case .rejectedConflict:
                break
            }
        }

        // Fallback: If there are active OpenCode processes that we couldn't uniquely
        // match, keep all remaining unclaimed OpenCode sessions alive to prevent
        // incorrectly marking them as ended.
        if hasUnmatchedOpenCodeProcess {
            for session in trackedOpenCodeSessions where !claimedOpenCodeSessionIDs.contains(session.id) {
                aliveIDs.insert(session.id)
            }
        }

        // Gemini sessions are hook-managed, but Gemini does not expose a stable
        // session ID through process discovery. Match each active Gemini process
        // to at most one tracked session, preferring the freshest transcript in
        // the same workspace while still keeping idle transcripts alive as long
        // as the Gemini CLI process remains running.
        let geminiProcesses = activeProcesses.filter { $0.tool == .geminiCLI }
        let trackedGeminiSessions = sessions.filter { $0.tool == .geminiCLI && !$0.isDemoSession }
        var claimedGeminiSessionIDs: Set<String> = []
        for process in geminiProcesses {
            guard let matched = uniqueTrackedGeminiSession(
                for: process,
                sessions: trackedGeminiSessions,
                claimedSessionIDs: claimedGeminiSessionIDs
            ) else {
                continue
            }
            aliveIDs.insert(matched.id)
            claimedGeminiSessionIDs.insert(matched.id)
        }

        // Kimi sessions are hook-managed and use UUIDs that NotchTune cannot
        // recover from ps/lsof. As long as any kimi process exists, keep every
        // tracked Kimi session alive so Stop/completed sessions don't get
        // evicted by the hook-managed liveness fallback in
        // SessionState.markProcessLiveness.
        let hasKimiProcess = activeProcesses.contains { $0.tool == .kimiCLI }
        if hasKimiProcess {
            for session in sessions where session.tool == .kimiCLI && !session.isDemoSession {
                aliveIDs.insert(session.id)
            }
        }

        let hasAntigravityProcess = activeProcesses.contains { $0.tool == .antigravity }
        if hasAntigravityProcess {
            for session in sessions where session.tool == .antigravity && !session.isDemoSession {
                aliveIDs.insert(session.id)
            }
        }

        // Cursor sessions: Cursor is an Electron IDE — we cannot match
        // individual session IDs from ps/lsof.  Keep Cursor sessions alive
        // while Cursor.app is running, but let completed sessions expire
        // after a staleness window so the notch clears when the user is
        // no longer interacting with the conversation.  Cursor has no
        // "tab closed" hook, so this timeout is the best available proxy.
        let hasCursorSessions = sessions.contains { $0.tool == .cursor && !$0.isDemoSession }
        let isCursorRunning = hasCursorSessions && !NSRunningApplication.runningApplications(
            withBundleIdentifier: "com.todesktop.230313mzl4w4u92"
        ).isEmpty
        if isCursorRunning {
            for session in sessions where session.tool == .cursor && !session.isDemoSession {
                if session.isSessionEnded { continue }
                let isStale = session.phase == .completed
                    && session.updatedAt.addingTimeInterval(Self.cursorStalenessTimeout) < Date.now
                if !isStale {
                    aliveIDs.insert(session.id)
                }
            }
        }

        // Synthetic sessions: always alive if the process exists.
        let syntheticSessions = sessions.filter { isSyntheticClaudeSession($0) }
        for session in syntheticSessions {
            aliveIDs.insert(session.id)
        }

        return aliveIDs
    }

    private enum OpenCodeMatchResult {
        case matched(AgentSession)
        case ambiguous
        case rejectedConflict
    }

    private func uniqueTrackedOpenCodeSession(
        for process: ActiveProcessSnapshot,
        sessions: [AgentSession],
        claimedSessionIDs: Set<String>
    ) -> OpenCodeMatchResult {
        let unclaimedSessions = sessions.filter { !claimedSessionIDs.contains($0.id) }
        guard !unclaimedSessions.isEmpty else {
            return .ambiguous
        }

        if let terminalTTY = normalizedTTYForMatching(process.terminalTTY) {
            let candidates = unclaimedSessions.filter {
                normalizedTTYForMatching($0.jumpTarget?.terminalTTY) == terminalTTY
            }
            if candidates.count == 1 {
                let candidate = candidates[0]
                if let processCWD = normalizedPathForMatching(process.workingDirectory),
                   let sessionCWD = normalizedPathForMatching(candidate.jumpTarget?.workingDirectory),
                   processCWD != sessionCWD {
                    // TTY matched, but CWD explicitly differs (e.g., terminal tab was reused in another directory).
                    return .rejectedConflict
                }
                return .matched(candidate)
            }
            if !candidates.isEmpty {
                if let processCWD = normalizedPathForMatching(process.workingDirectory) {
                    let cwdCandidates = candidates.filter {
                        normalizedPathForMatching($0.jumpTarget?.workingDirectory) == processCWD
                    }
                    if cwdCandidates.count == 1 {
                        return .matched(cwdCandidates[0])
                    }
                }
                return .ambiguous
            }
        }

        if let processCWD = normalizedPathForMatching(process.workingDirectory) {
            let workspaceMatches = unclaimedSessions.filter {
                normalizedPathForMatching($0.jumpTarget?.workingDirectory) == processCWD
            }
            if workspaceMatches.count == 1 {
                return .matched(workspaceMatches[0])
            }
        }

        // We require at least a positive match on TTY or CWD.
        // Do not blindly link the process just because only one session remains.
        return .ambiguous
    }

    private func uniqueTrackedGeminiSession(
        for process: ActiveProcessSnapshot,
        sessions: [AgentSession],
        claimedSessionIDs: Set<String>
    ) -> AgentSession? {
        let unclaimedSessions = sessions.filter { !claimedSessionIDs.contains($0.id) }
        guard !unclaimedSessions.isEmpty else {
            return nil
        }

        if let transcriptPath = process.transcriptPath,
           let transcriptMatched = unclaimedSessions.first(where: { $0.geminiMetadata?.transcriptPath == transcriptPath }) {
            return transcriptMatched
        }

        if let processWorkingDirectory = process.workingDirectory {
            let workspaceMatches = unclaimedSessions.filter {
                $0.jumpTarget?.workingDirectory == processWorkingDirectory
            }
            if !workspaceMatches.isEmpty {
                return preferredGeminiSession(from: workspaceMatches)
            }
            return nil
        }

        return unclaimedSessions.count == 1 ? unclaimedSessions[0] : nil
    }

    private func preferredGeminiSession(from sessions: [AgentSession]) -> AgentSession? {
        sessions.max { lhs, rhs in
            let lhsDate = modificationDate(atPath: lhs.geminiMetadata?.transcriptPath) ?? .distantPast
            let rhsDate = modificationDate(atPath: rhs.geminiMetadata?.transcriptPath) ?? .distantPast
            if lhsDate == rhsDate {
                return lhs.updatedAt < rhs.updatedAt
            }
            return lhsDate < rhsDate
        }
    }

    private func modificationDate(atPath path: String?) -> Date? {
        guard let path, !path.isEmpty else {
            return nil
        }

        return AgentTranscriptAccess.gemini.modificationDate(path)
    }

    // MARK: - Synthetic Claude sessions

    func mergedWithSyntheticClaudeSessions(
        existingSessions: [AgentSession],
        activeProcesses: [ActiveProcessSnapshot],
        now: Date = .now
    ) -> [AgentSession] {
        let baseSessions = existingSessions.filter { !isSyntheticClaudeSession($0) && !Self.isWindowPlaceholder($0) }
        let syntheticSessions = syntheticClaudeSessions(
            existingSessions: baseSessions,
            listed: existingSessions.filter(isSyntheticClaudeSession),
            activeProcesses: activeProcesses,
            now: now
        )

        return baseSessions + syntheticSessions
            + windowPlaceholders(existingSessions: existingSessions, activeProcesses: activeProcesses, now: now)
    }

    nonisolated private static let windowPlaceholderPrefix = "window-process:"

    nonisolated static func isWindowPlaceholder(_ session: AgentSession) -> Bool {
        session.id.hasPrefix(windowPlaceholderPrefix)
    }

    /// Every other agent's open windows that no session is known for: just
    /// started, quiet for so long that they were forgotten, or without hooks.
    /// The first event takes their place. A window is a terminal device; what
    /// an agent runs inside its own is not another one.
    private func windowPlaceholders(
        existingSessions: [AgentSession], activeProcesses: [ActiveProcessSnapshot], now: Date
    ) -> [AgentSession] {
        let known = existingSessions.filter {
            !$0.isDemoSession && !$0.isSessionEnded && !$0.isCodexAppSession && !$0.isRemote && !Self.isWindowPlaceholder($0)
        }
        let knownIDs = Set(known.map(\.id))
        var claimed: Set<String> = [], windows: Set<String> = [], added: [AgentSession] = []
        func isFirst(in process: ActiveProcessSnapshot) -> Bool {
            normalizedTTYForMatching(process.terminalTTY).map { windows.insert($0).inserted } ?? false
        }
        for process in activeProcesses where process.tool == .claudeCode || process.sessionID != nil {
            let isWindow = isFirst(in: process)
            guard let id = process.sessionID else { continue }
            claimed.insert(id)
            // With its log known it's the session itself, and followed there.
            if process.tool == .codex, isWindow, !knownIDs.contains(id), !existingSessions.contains(where: { $0.id == id }) {
                var session = windowSession(for: process, id: id, now: now)
                session.codexMetadata = process.transcriptPath.map { CodexSessionMetadata(transcriptPath: $0) }
                added.append(session)
            }
        }
        for process in activeProcesses where process.tool != .claudeCode && process.sessionID == nil && isFirst(in: process) {
            let own = known.filter { $0.tool == process.tool }
            if case let .matched(session) = uniqueTrackedOpenCodeSession(for: process, sessions: own, claimedSessionIDs: claimed) {
                claimed.insert(session.id)
                continue
            }
            // It may be this window's: without a terminal, nobody can say.
            guard !own.contains(where: { !claimed.contains($0.id) && $0.jumpTarget?.terminalTTY == nil }) else { continue }
            let id = "\(Self.windowPlaceholderPrefix)\(process.tool.rawValue)|\(processIdentityKey(process))"
            var session = existingSessions.first { $0.id == id } ?? windowSession(for: process, id: id, now: now)
            session.isProcessAlive = true
            session.processNotSeenCount = 0
            added.append(session)
        }
        return added
    }

    private func windowSession(for process: ActiveProcessSnapshot, id: String, now: Date) -> AgentSession {
        let target = jumpTarget(for: process)
        var session = AgentSession(
            id: id, title: "\(process.tool.displayName) · \(target.workspaceName)", tool: process.tool, origin: .live,
            attachmentState: .attached, phase: .completed,
            summary: "\(process.tool.displayName) session detected from \(target.terminalApp).", updatedAt: now, jumpTarget: target
        )
        session.isProcessAlive = true
        return session
    }

    private func jumpTarget(for process: ActiveProcessSnapshot) -> JumpTarget {
        let workspace = process.workingDirectory.map { WorkspaceNameResolver.workspaceName(for: $0) } ?? "Workspace"
        return JumpTarget(
            terminalApp: supportedTerminalApp(for: process.terminalApp) ?? process.terminalApp ?? "Unknown",
            workspaceName: workspace, paneTitle: "\(process.tool.displayName) \(workspace)",
            workingDirectory: process.workingDirectory, terminalSessionID: process.terminalSessionID,
            terminalTTY: process.terminalTTY, tmuxTarget: process.tmuxTarget, tmuxSocketPath: process.tmuxSocketPath
        )
    }

    /// A session known by its log has no terminal, and one resumed elsewhere
    /// has the old one. The process that has it open knows better, in every
    /// terminal.
    func adoptTerminals(activeProcesses: [ActiveProcessSnapshot], sessions local: inout SessionState) {
        var updates: [String: JumpTarget] = [:]
        for process in activeProcesses {
            guard let tty = normalizedTTYForMatching(process.terminalTTY), let id = process.sessionID,
                  let session = local.session(id: id), session.tool == process.tool,
                  !session.isRemote, !session.isCodexAppSession else { continue }
            let here = jumpTarget(for: process)
            guard var target = session.jumpTarget else {
                updates[id] = here
                continue
            }
            let isUnplaced = ["", "unknown"].contains(target.terminalApp.lowercased())
            let known = normalizedTTYForMatching(target.terminalTTY)
            if process.namesItsSession, let known, known != tty, target.tmuxTarget == nil, here.tmuxTarget == nil {
                target = here
            } else {
                if isUnplaced { target.terminalApp = here.terminalApp }
                if known == nil { target.terminalTTY = process.terminalTTY }
                if target.terminalApp == here.terminalApp, known == nil || known == tty {
                    target.terminalSessionID = target.terminalSessionID ?? here.terminalSessionID
                }
            }
            if target != session.jumpTarget { updates[id] = target }
        }
        _ = local.reconcileJumpTargets(updates)
    }

    private func syntheticClaudeSessions(
        existingSessions: [AgentSession],
        listed: [AgentSession],
        activeProcesses: [ActiveProcessSnapshot],
        now: Date
    ) -> [AgentSession] {
        let activeClaudeProcesses = activeProcesses.filter { process in
            process.tool == .claudeCode
        }
        let trackedClaudeSessions = existingSessions.filter { session in
            session.tool == .claudeCode && !isSyntheticClaudeSession(session)
        }

        let representedProcessKeys = representedClaudeProcessKeys(
            sessions: trackedClaudeSessions,
            activeProcesses: activeClaudeProcesses
        )

        return activeClaudeProcesses
            .filter { !representedProcessKeys.contains(processIdentityKey($0)) }
            .sorted { processIdentityKey($0) < processIdentityKey($1) }
            .map { process in
                // Built anew it would carry a new time, so every tick counted
                // as a change: a redraw, a save, and never the slow cadence.
                let id = syntheticClaudeSessionID(for: process)
                guard var session = listed.first(where: { $0.id == id }) else {
                    return syntheticClaudeSession(for: process, now: now)
                }
                session.isProcessAlive = true
                session.processNotSeenCount = 0
                return session
            }
    }

    private func syntheticClaudeSessionID(for process: ActiveProcessSnapshot) -> String {
        "\(syntheticClaudeSessionPrefix)\(processIdentityKey(process))"
    }

    private func syntheticClaudeSession(
        for process: ActiveProcessSnapshot,
        now: Date
    ) -> AgentSession {
        let target = jumpTarget(for: process)
        var session = AgentSession(
            id: syntheticClaudeSessionID(for: process),
            title: "Claude · \(target.workspaceName)",
            tool: .claudeCode,
            origin: .live,
            attachmentState: .attached,
            phase: .completed,
            summary: "Claude session detected from \(target.terminalApp).",
            updatedAt: now,
            jumpTarget: target
        )
        session.claudeMetadata = process.transcriptPath.map { ClaudeSessionMetadata(transcriptPath: $0) }
        session.isProcessAlive = true
        return session
    }

    func isSyntheticClaudeSession(_ session: AgentSession) -> Bool {
        session.tool == .claudeCode && session.id.hasPrefix(syntheticClaudeSessionPrefix)
    }

    // MARK: - Process matching

    private func representedClaudeProcessKeys(
        sessions: [AgentSession],
        activeProcesses: [ActiveProcessSnapshot]
    ) -> Set<String> {
        let trackedClaudeSessions = sessions.filter { session in
            session.tool == .claudeCode && !isSyntheticClaudeSession(session)
        }

        var representedProcessKeys: Set<String> = []
        var claimedSessionIDs: Set<String> = []

        for process in activeProcesses {
            guard let processSessionID = process.sessionID,
                  let matchedSession = trackedClaudeSessions.first(where: {
                      !claimedSessionIDs.contains($0.id) && $0.id == processSessionID
                  }) else {
                continue
            }

            representedProcessKeys.insert(processIdentityKey(process))
            claimedSessionIDs.insert(matchedSession.id)
        }

        for process in activeProcesses {
            let processKey = processIdentityKey(process)
            guard !representedProcessKeys.contains(processKey),
                  let transcriptPath = process.transcriptPath,
                  let matchedSession = trackedClaudeSessions.first(where: {
                      !claimedSessionIDs.contains($0.id)
                          && $0.claudeMetadata?.transcriptPath == transcriptPath
                  }) else {
                continue
            }

            representedProcessKeys.insert(processKey)
            claimedSessionIDs.insert(matchedSession.id)
        }

        for process in activeProcesses {
            let processKey = processIdentityKey(process)
            guard !representedProcessKeys.contains(processKey),
                  let matchedSession = uniqueTrackedClaudeSession(
                      for: process,
                      sessions: trackedClaudeSessions,
                      claimedSessionIDs: claimedSessionIDs
                  ) else {
                continue
            }

            representedProcessKeys.insert(processKey)
            claimedSessionIDs.insert(matchedSession.id)
        }

        return representedProcessKeys
    }

    private func uniqueTrackedClaudeSession(
        for process: ActiveProcessSnapshot,
        sessions: [AgentSession],
        claimedSessionIDs: Set<String>
    ) -> AgentSession? {
        guard !process.namesItsSession else { return nil }
        if let terminalTTY = normalizedTTYForMatching(process.terminalTTY),
           let workingDirectory = normalizedPathForMatching(process.workingDirectory) {
            let candidates = claudeTrackedSessions(
                in: sessions,
                claimedSessionIDs: claimedSessionIDs,
                terminalTTY: terminalTTY,
                workingDirectory: workingDirectory
            )
            if candidates.count == 1 {
                return candidates[0]
            }
        }

        if let terminalTTY = normalizedTTYForMatching(process.terminalTTY) {
            let candidates = claudeTrackedSessions(
                in: sessions,
                claimedSessionIDs: claimedSessionIDs,
                terminalTTY: terminalTTY,
                workingDirectory: nil
            )
            if candidates.count == 1 {
                return candidates[0]
            }
        }

        if let workingDirectory = normalizedPathForMatching(process.workingDirectory) {
            let processTTY = normalizedTTYForMatching(process.terminalTTY)
            // When matching by cwd alone, skip sessions whose TTY is known but
            // differs from the process — they belong to a different terminal and
            // should not consume this process's slot.
            let candidates = claudeTrackedSessions(
                in: sessions,
                claimedSessionIDs: claimedSessionIDs,
                terminalTTY: nil,
                workingDirectory: workingDirectory
            ).filter { session in
                guard let sessionTTY = normalizedTTYForMatching(session.jumpTarget?.terminalTTY) else {
                    return true
                }
                return processTTY == nil || sessionTTY == processTTY
            }
            if candidates.count == 1 {
                return candidates[0]
            }

            if candidates.count > 1 {
                return candidates.max(by: { $0.updatedAt < $1.updatedAt })
            }
        }

        return nil
    }

    private func claudeTrackedSessions(
        in sessions: [AgentSession],
        claimedSessionIDs: Set<String>,
        terminalTTY: String?,
        workingDirectory: String?
    ) -> [AgentSession] {
        sessions.filter { session in
            guard session.tool == .claudeCode,
                  !claimedSessionIDs.contains(session.id) else {
                return false
            }

            if let terminalTTY,
               normalizedTTYForMatching(session.jumpTarget?.terminalTTY) != terminalTTY {
                return false
            }

            if let workingDirectory,
               normalizedPathForMatching(session.jumpTarget?.workingDirectory) != workingDirectory {
                return false
            }

            return true
        }
    }

    /// When a Claude session was matched to a process by cwd but has a nil or
    /// mismatched TTY, adopt the process's TTY so that the subsequent terminal
    /// attachment resolution can find and promote the session.
    @discardableResult
    private func adoptProcessTTYsForClaudeSessions(
        activeProcesses: [ActiveProcessSnapshot],
        sessions localState: inout SessionState
    ) -> Bool {
        let claudeProcesses = activeProcesses.filter { $0.tool == .claudeCode }
        guard !claudeProcesses.isEmpty else { return false }

        var sessions = localState.sessions
        var changed = false

        for process in claudeProcesses {
            // By folder alone, so only for a window that doesn't say.
            guard !process.namesItsSession, let processTTY = process.terminalTTY, !processTTY.isEmpty else { continue }
            let processCWD = normalizedPathForMatching(process.workingDirectory)

            for index in sessions.indices {
                let session = sessions[index]
                guard session.tool == .claudeCode,
                      !isSyntheticClaudeSession(session),
                      let jumpTarget = session.jumpTarget,
                      normalizedPathForMatching(jumpTarget.workingDirectory) == processCWD,
                      normalizedTTYForMatching(jumpTarget.terminalTTY) != normalizedTTYForMatching(processTTY) else {
                    continue
                }

                // Only adopt if no other session already owns this TTY.
                let ttyAlreadyClaimed = sessions.contains { other in
                    other.id != session.id
                        && other.tool == .claudeCode
                        && normalizedTTYForMatching(other.jumpTarget?.terminalTTY) == normalizedTTYForMatching(processTTY)
                }
                guard !ttyAlreadyClaimed else { continue }

                // Only adopt if no other process has the same cwd and already
                // matches this session's TTY (would mean a different process owns it).
                let sessionOwnedByOtherProcess = claudeProcesses.contains { other in
                    normalizedTTYForMatching(other.terminalTTY) == normalizedTTYForMatching(session.jumpTarget?.terminalTTY)
                        && normalizedPathForMatching(other.workingDirectory) == processCWD
                }
                guard !sessionOwnedByOtherProcess else { continue }

                sessions[index].jumpTarget?.terminalTTY = processTTY
                sessions[index].attachmentState = .attached
                sessions[index].updatedAt = .now
                changed = true
                break
            }
        }

        if changed {
            localState = SessionState(sessions: sessions)
        }
        return changed
    }

    // MARK: - Cross-tool sanitization

    func sanitizeCrossToolGhosttyJumpTargets(in sessions: [AgentSession]) -> [AgentSession] {
        sessions.map { session in
            guard var jumpTarget = session.jumpTarget,
                  supportedTerminalApp(for: jumpTarget.terminalApp) == "Ghostty",
                  let hintedTool = toolHint(forGhosttyPaneTitle: jumpTarget.paneTitle),
                  hintedTool != session.tool else {
                return session
            }

            jumpTarget.terminalSessionID = nil
            jumpTarget.paneTitle = sanitizedGhosttyPaneTitle(for: session)

            var sanitizedSession = session
            sanitizedSession.jumpTarget = jumpTarget
            return sanitizedSession
        }
    }

    // MARK: - Display helpers

    func liveAttachmentKey(for session: AgentSession) -> String? {
        guard let jumpTarget = session.jumpTarget else {
            return nil
        }

        let terminalApp = supportedTerminalApp(for: jumpTarget.terminalApp)
            ?? jumpTarget.terminalApp.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !terminalApp.isEmpty else {
            return nil
        }

        if let terminalSessionID = jumpTarget.terminalSessionID?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !terminalSessionID.isEmpty {
            return "\(terminalApp.lowercased()):session:\(terminalSessionID.lowercased())"
        }

        if let terminalTTY = normalizedTTYForMatching(jumpTarget.terminalTTY) {
            return "\(terminalApp.lowercased()):tty:\(terminalTTY.lowercased())"
        }

        let paneTitle = jumpTarget.paneTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let workingDirectory = normalizedPathForMatching(jumpTarget.workingDirectory),
           !paneTitle.isEmpty {
            return "\(terminalApp.lowercased()):cwd:\(workingDirectory):title:\(paneTitle)"
        }

        if let workingDirectory = normalizedPathForMatching(jumpTarget.workingDirectory) {
            return "\(terminalApp.lowercased()):cwd:\(workingDirectory)"
        }

        return nil
    }

    // MARK: - Utilities

    /// Check whether Codex.app is currently running.  Uses
    /// `NSWorkspace.shared.runningApplications` directly because
    /// `NSRunningApplication.runningApplications(withBundleIdentifier:)`
    /// has been observed to intermittently return an empty array even
    /// when the app is running (likely a brief indexing window after
    /// app launch / conversation switch), which would cause NotchTune
    /// to incorrectly kill visible Codex sessions.
    static func isCodexDesktopAppRunning() -> Bool {
        NSWorkspace.shared.runningApplications.contains { app in
            app.bundleIdentifier == codexAppBundleIdentifier
        }
    }

    /// Going through every running app was most of a tick's cost, so while
    /// launches and quits are watched the answer is kept, and looked up again
    /// only now and then.
    private func codexAppIsRunning() -> Bool {
        guard !workspaceObservers.isEmpty else { return codexAppLookup() }
        let now = ContinuousClock.now
        if let known = codexAppAnswer, known.at.duration(to: now) < codexAppAnswerMaxAge {
            return known.isRunning
        }
        let isRunning = codexAppLookup()
        codexAppAnswer = (isRunning, now)
        return isRunning
    }

    private func processIdentityKey(_ process: ActiveProcessSnapshot) -> String {
        [
            process.sessionID,
            normalizedTTYForMatching(process.terminalTTY),
            normalizedPathForMatching(process.workingDirectory),
            supportedTerminalApp(for: process.terminalApp),
        ]
        .compactMap { $0 }
        .joined(separator: "|")
    }

    private func syntheticClaudeGroupKey(for process: ActiveProcessSnapshot) -> String? {
        if let workingDirectory = normalizedPathForMatching(process.workingDirectory) {
            return "cwd:\(workingDirectory)"
        }

        if let terminalTTY = normalizedTTYForMatching(process.terminalTTY) {
            return "tty:\(terminalTTY)"
        }

        return nil
    }

    private func syntheticClaudeGroupKey(for session: AgentSession) -> String? {
        if let workingDirectory = normalizedPathForMatching(session.jumpTarget?.workingDirectory) {
            return "cwd:\(workingDirectory)"
        }

        if let terminalTTY = normalizedTTYForMatching(session.jumpTarget?.terminalTTY) {
            return "tty:\(terminalTTY)"
        }

        return nil
    }

    func normalizedPathForMatching(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else {
            return nil
        }

        return URL(fileURLWithPath: value).standardizedFileURL.path.lowercased()
    }

    func normalizedTTYForMatching(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else {
            return nil
        }

        return value.hasPrefix("/dev/") ? value : "/dev/\(value)"
    }

    func supportedTerminalApp(for value: String?) -> String? {
        guard let normalized = value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
            return nil
        }

        switch normalized {
        // Standalone terminals
        case "ghostty":
            return "Ghostty"
        case "terminal", "apple_terminal":
            return "Terminal"
        case "iterm", "iterm2", "iterm.app":
            return "iTerm"
        case "cmux":
            return "cmux"
        case "warp", "warpterminal":
            return "Warp"
        case "kaku":
            return "Kaku"
        case "wezterm":
            return "WezTerm"
        case "rex":
            return "Rex"
        case "zellij":
            return "Zellij"
        // VS Code family
        case "vscode", "code", "visual studio code":
            return "VS Code"
        case "vscode-insiders", "code-insiders":
            return "VS Code Insiders"
        case "cursor":
            return "Cursor"
        case "windsurf":
            return "Windsurf"
        case "trae":
            return "Trae"
        // JetBrains family
        case "intellij", "idea":
            return "IntelliJ IDEA"
        case "webstorm":
            return "WebStorm"
        case "pycharm":
            return "PyCharm"
        case "goland":
            return "GoLand"
        case "clion":
            return "CLion"
        case "rubymine":
            return "RubyMine"
        case "phpstorm":
            return "PhpStorm"
        case "rider":
            return "Rider"
        case "rustrover":
            return "RustRover"
        default:
            return nil
        }
    }

    private func toolHint(forGhosttyPaneTitle value: String) -> AgentTool? {
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalized.contains("codex") {
            return .codex
        }

        if normalized.contains("claude") {
            return .claudeCode
        }

        return nil
    }

    private func sanitizedGhosttyPaneTitle(for session: AgentSession) -> String {
        switch session.tool {
        case .codex:
            return "Codex \(session.id.prefix(8))"
        case .claudeCode:
            return "Claude \(session.id.prefix(8))"
        case .geminiCLI:
            return "Gemini \(session.id.prefix(8))"
        case .openCode:
            return "OpenCode \(session.id.prefix(8))"
        case .qoder:
            return "Qoder \(session.id.prefix(8))"
        case .qwenCode:
            return "Qwen Code \(session.id.prefix(8))"
        case .factory:
            return "Factory \(session.id.prefix(8))"
        case .codebuddy:
            return "CodeBuddy \(session.id.prefix(8))"
        case .cursor:
            return "Cursor \(session.id.prefix(8))"
        case .kimiCLI:
            return "Kimi \(session.id.prefix(8))"
        case .antigravity:
            return "Antigravity \(session.id.prefix(8))"
        }
    }
}
