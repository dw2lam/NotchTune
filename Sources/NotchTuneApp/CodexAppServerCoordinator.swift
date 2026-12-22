import AppKit
import Foundation
import NotchTuneCore

/// Manages the lifecycle of the Codex app-server connection.
///
/// Automatically starts the app-server subprocess when Codex.app is
/// detected, and tears it down when the app quits.  Converts incoming
/// app-server notifications into `AgentEvent`s that flow through the
/// standard `SessionState` reducer.
@Observable
@MainActor
final class CodexAppServerCoordinator {
    @ObservationIgnored
    private var client: CodexAppServerClient?

    @ObservationIgnored
    private var connectTask: Task<Void, Never>?

    /// Callback to emit AgentEvents into AppModel.
    @ObservationIgnored
    var onEvent: ((AgentEvent) -> Void)?

    /// Callback to log status messages.
    @ObservationIgnored
    var onStatusMessage: ((String) -> Void)?

    /// Returns `true` if a session with the given id is already tracked.
    /// Used to avoid re-emitting `sessionStarted` (which rebuilds the
    /// session and wipes richer state from hooks/rediscovery).
    @ObservationIgnored
    var isSessionTracked: ((String) -> Bool)?

    /// The request a session is waiting on, if any.
    @ObservationIgnored
    var pendingRequestID: ((String) -> UUID?)?

    private(set) var isConnected = false

    private static let maxRetries = 6
    @ObservationIgnored
    var retryDelay: Duration = .seconds(5)
    @ObservationIgnored
    private var retries = 0
    @ObservationIgnored
    private var retryTask: Task<Void, Never>?
    @ObservationIgnored
    private var connectedAt: ContinuousClock.Instant?

    /// The `codex` tool inside Codex.app (injectable for tests).
    @ObservationIgnored
    var codexToolPath: () -> String? = {
        // Users may have Codex outside `/Applications` (e.g. ~/Applications).
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex")?
            .appendingPathComponent("Contents/Resources/codex").path
    }

    /// Last attention phase emitted per thread. The app-server re-sends
    /// `thread/status/changed` with the same `waitingOnApproval` /
    /// `waitingOnUserInput` flag on every status tick, and each re-emit would
    /// otherwise bump the notch again for a request the user already saw.
    private var lastEmittedWaitingPhaseByThread: [String: SessionPhase] = [:]
    /// The request that went with it.
    private var emittedRequestIDByThread: [String: UUID] = [:]

    // MARK: - Public API

    /// Ensure a connection exists.  Called from the monitoring loop when
    /// Codex.app is detected as running.  Idempotent — does nothing if
    /// already connected or a connection attempt is in progress.
    func ensureConnected() {
        guard !isConnected, connectTask == nil else { return }

        guard let codexPath = codexToolPath(), FileManager.default.isExecutableFile(atPath: codexPath) else {
            return
        }

        connectTask = Task { [weak self] in
            guard let self else { return }
            let newClient = CodexAppServerClient(codexPath: codexPath)
            do {
                newClient.onNotification = { [weak self] notification in
                    Task { @MainActor [weak self] in
                        self?.handleNotification(notification)
                    }
                }
                newClient.onClose = { [weak self, weak newClient] in
                    Task { @MainActor [weak self, weak newClient] in
                        guard let self, let newClient, self.client === newClient else { return }
                        self.serverDidClose()
                    }
                }
                try await newClient.start()
                // Codex quit meanwhile: `disconnect()` had no client to stop.
                try Task.checkCancellation()
                // It can end before there's a client here for `onClose` to match.
                guard !newClient.isClosed else { throw CodexAppServerError.disconnected }

                self.client = newClient
                self.isConnected = true
                self.connectTask = nil
                self.connectedAt = .now

                self.onStatusMessage?("Connected to Codex app-server.")

                // Fetch currently loaded threads and create sessions.
                await self.syncLoadedThreads()
            } catch {
                if newClient.isRunning { newClient.stop() }
                guard !Task.isCancelled else { return }
                self.connectTask = nil
                self.onStatusMessage?("Failed to connect to Codex app-server: \(error.localizedDescription)")
                self.scheduleRetry()
            }
        }
    }

    /// The server crashed or was replaced by an update while Codex.app runs on.
    private func serverDidClose() {
        client?.stop()
        client = nil
        isConnected = false
        lastEmittedWaitingPhaseByThread.removeAll()
        if let connectedAt, ContinuousClock.now - connectedAt > .seconds(60) { retries = 0 }
        connectedAt = nil
        scheduleRetry()
    }

    /// Waits twice as long each time, and gives up on a server that never
    /// stays up. `disconnect()`, when Codex.app quits, starts the count over.
    private func scheduleRetry() {
        guard retries < Self.maxRetries else { return }
        let delay = retryDelay * (1 << retries)
        retries += 1
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.ensureConnected()
        }
    }

    /// Disconnect and clean up.  Called when Codex.app is no longer running.
    func disconnect() {
        retryTask?.cancel()
        retryTask = nil
        retries = 0
        connectedAt = nil
        connectTask?.cancel()
        connectTask = nil
        client?.stop()
        client = nil
        isConnected = false
        lastEmittedWaitingPhaseByThread.removeAll()
        emittedRequestIDByThread.removeAll()
    }

    // MARK: - Thread sync

    private func syncLoadedThreads() async {
        guard let client else { return }
        do {
            let threads = try await client.listLoadedThreads()
            var created = 0
            for thread in threads where !thread.ephemeral {
                // Skip threads already tracked — re-emitting sessionStarted
                // rebuilds the AgentSession and would wipe richer state
                // already accumulated from hooks or rediscovery.
                if isSessionTracked?(thread.id) == true { continue }
                emitSessionStarted(from: thread)
                created += 1
            }
            if created > 0 {
                onStatusMessage?("Synced \(created) new Codex thread(s) from app-server.")
            }
        } catch {
            onStatusMessage?("Failed to list loaded Codex threads: \(error.localizedDescription)")
        }
    }

    // MARK: - Notification handling

    /// Internal (not private) so the status-change dedupe can be unit-tested
    /// without a live app-server.
    func handleNotification(_ notification: CodexAppServerNotification) {
        switch notification {
        case .threadStarted(let thread):
            guard !thread.ephemeral else { return }
            guard isSessionTracked?(thread.id) != true else { return }
            emitSessionStarted(from: thread)

        case .threadStatusChanged(let threadId, let status):
            switch status.type {
            case .active:
                if status.isWaitingOnApproval {
                    // Dedupe: still waiting on the same approval → no re-emit.
                    guard lastEmittedWaitingPhaseByThread[threadId] != .waitingForApproval else { return }
                    lastEmittedWaitingPhaseByThread[threadId] = .waitingForApproval
                    let request = PermissionRequest(
                        title: "Approval Required",
                        summary: "Codex is waiting for approval.",
                        affectedPath: ""
                    )
                    emittedRequestIDByThread[threadId] = request.id
                    onEvent?(.permissionRequested(
                        PermissionRequested(sessionID: threadId, request: request, timestamp: .now)
                    ))
                } else if status.isWaitingOnUserInput {
                    guard lastEmittedWaitingPhaseByThread[threadId] != .waitingForAnswer else { return }
                    lastEmittedWaitingPhaseByThread[threadId] = .waitingForAnswer
                    let prompt = QuestionPrompt(title: "Codex is waiting for input.", options: [])
                    emittedRequestIDByThread[threadId] = prompt.id
                    onEvent?(.questionAsked(
                        QuestionAsked(sessionID: threadId, prompt: prompt, timestamp: .now)
                    ))
                } else {
                    emitWorking(threadId)
                }
            case .idle:
                // Idle means "between turns" in the same thread — the thread
                // is still open.  Only `thread/closed` truly ends a session.
                lastEmittedWaitingPhaseByThread[threadId] = nil
                onEvent?(.activityUpdated(
                    SessionActivityUpdated(
                        sessionID: threadId,
                        summary: "Idle.",
                        phase: .completed,
                        timestamp: .now
                    )
                ))
            case .notLoaded, .systemError:
                break
            }

        case .threadClosed(let threadId):
            lastEmittedWaitingPhaseByThread[threadId] = nil
            emittedRequestIDByThread[threadId] = nil
            onEvent?(.sessionCompleted(
                SessionCompleted(
                    sessionID: threadId,
                    summary: "Codex thread closed.",
                    timestamp: .now,
                    isSessionEnd: true
                )
            ))

        case .threadNameUpdated:
            // Title updates don't have a dedicated AgentEvent and we can't
            // safely overwrite phase/summary here (would clobber running or
            // waiting-for-approval state).  Skip for now — the title is
            // populated at sessionStarted time which is usually enough.
            break

        case .turnStarted(let threadId, _):
            emitWorking(threadId)

        case .turnCompleted(let threadId, let turn):
            lastEmittedWaitingPhaseByThread[threadId] = nil
            // A turn completing doesn't end the thread — the user can send
            // another message.  Use activityUpdated(phase: .completed) so the
            // session stays visible as "Completed" rather than being torn
            // down.  `thread/closed` is the authoritative end signal.
            let summary: String
            switch turn.status {
            case .completed: summary = "Turn completed."
            case .interrupted: summary = "Turn interrupted."
            case .failed: summary = "Turn failed."
            case .inProgress: summary = "Turn in progress."
            }
            onEvent?(.activityUpdated(
                SessionActivityUpdated(
                    sessionID: threadId,
                    summary: summary,
                    phase: .completed,
                    timestamp: .now
                )
            ))

        case .unknown:
            break
        }
    }

    // MARK: - Helpers

    /// Work going on doesn't end a request by itself (a hook may still hold
    /// one), so the one we made has to be ended first.
    private func emitWorking(_ threadId: String) {
        let summary = "Codex is working…"
        lastEmittedWaitingPhaseByThread[threadId] = nil
        if let requestID = emittedRequestIDByThread.removeValue(forKey: threadId),
           pendingRequestID?(threadId) == requestID {
            onEvent?(.actionableStateResolved(
                ActionableStateResolved(sessionID: threadId, summary: summary, timestamp: .now)
            ))
        }
        onEvent?(.activityUpdated(
            SessionActivityUpdated(sessionID: threadId, summary: summary, phase: .running, timestamp: .now)
        ))
    }

    private func emitSessionStarted(from thread: CodexThread) {
        let workspaceName = URL(fileURLWithPath: thread.cwd).lastPathComponent
        let title = thread.name ?? workspaceName
        let summary = thread.preview.isEmpty ? "Codex session." : String(thread.preview.prefix(120))

        let phase: SessionPhase
        switch thread.status.type {
        case .active: phase = .running
        case .idle: phase = .completed
        case .notLoaded, .systemError: phase = .completed
        }

        onEvent?(.sessionStarted(
            SessionStarted(
                sessionID: thread.id,
                title: title,
                tool: .codex,
                origin: .live,
                initialPhase: phase,
                summary: summary,
                timestamp: .now,
                jumpTarget: JumpTarget(
                    terminalApp: "Codex.app",
                    workspaceName: workspaceName,
                    paneTitle: title,
                    workingDirectory: thread.cwd,
                    codexThreadID: thread.id
                ),
                codexMetadata: CodexSessionMetadata(
                    transcriptPath: thread.path,
                    initialUserPrompt: thread.preview.isEmpty ? nil : thread.preview
                )
            )
        ))
    }
}
