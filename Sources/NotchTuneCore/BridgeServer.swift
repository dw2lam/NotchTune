import Dispatch
import Darwin
import Foundation

public final class BridgeServer: @unchecked Sendable {
    private struct ClientConnection {
        let id: UUID
        let fileDescriptor: Int32
        let readSource: DispatchSourceRead
        var role: BridgeClientRole?
        var buffer = Data()
    }

    private struct PendingApproval {
        let clientID: UUID
        let requestID: UUID
        let hookEventName: CodexHookEventName
    }

    private struct PendingClaudeToolContext {
        let sessionID: String
        let toolUseID: String?
        let toolName: String?
        let toolInput: ClaudeHookJSONValue?
    }

    private struct PendingTaskCreation {
        let sessionID: String
        let tempID: String
    }

    private struct PendingClaudeInteraction {
        enum Kind {
            case permission(ClaudeHookPayload, PermissionRequest)
            case question(ClaudeHookPayload, QuestionPrompt)
        }

        let clientID: UUID
        let toolUseID: String?
        let kind: Kind

        var payload: ClaudeHookPayload {
            switch kind {
            case let .permission(payload, _), let .question(payload, _):
                payload
            }
        }

        var requestID: UUID {
            switch kind {
            case let .permission(_, request):
                request.id
            case let .question(_, prompt):
                prompt.id
            }
        }

        /// Whether a tool-call hook is about this request. Permission hooks
        /// often carry no `tool_use_id`, so the tool and its input stand in.
        func isSameToolCall(as other: ClaudeHookPayload) -> Bool {
            if let toolUseID, let otherID = other.toolUseID {
                return toolUseID == otherID
            }
            return payload.permissionCorrelationKey == other.permissionCorrelationKey
        }
    }

    private struct PendingOpenCodeInteraction {
        enum Kind {
            case permission(OpenCodeHookPayload)
            case question(OpenCodeHookPayload)
        }

        let clientID: UUID
        let requestID: UUID
        let kind: Kind
    }

    private struct Listener {
        let fileDescriptor: Int32
        let acceptSource: DispatchSourceRead
        let socketURL: URL
    }

    private struct PendingCursorInteraction {
        let clientID: UUID
        let payload: CursorHookPayload
    }

    private let socketURL: URL
    private let queue = DispatchQueue(label: "app.notchtune.bridge.server")
    private let queueKey = DispatchSpecificKey<Void>()

    private var listeners: [Listener] = []
    private var clients: [UUID: ClientConnection] = [:]
    private var pendingApprovals: [String: PendingApproval] = [:]
    private var pendingClaudeToolContexts: [String: PendingClaudeToolContext] = [:]
    /// Waiting hooks per session, oldest first. Parallel tool calls ask at
    /// once, but a session shows one request: the first is presented, the
    /// rest when it's settled. An entry is never left empty.
    private var pendingClaudeInteractions: [String: [PendingClaudeInteraction]] = [:]
    private var pendingOpenCodeInteractions: [String: PendingOpenCodeInteraction] = [:]
    private var pendingCursorInteractions: [String: PendingCursorInteraction] = [:]
    /// Requests a newer one took the place of. An answer to one of these can
    /// still arrive, and must not settle the request that's waiting now.
    private var replacedRequestIDs: Set<UUID> = []
    /// Caches Agent tool description from preToolUse for use by the next subagentStart.
    private var pendingAgentDescriptions: [String: String] = [:]
    /// Main-turn completions held back while background subagents keep
    /// working (keyed by session). Delivered when the last one stops.
    private var deferredClaudeCompletions: [String: DeferredClaudeCompletion] = [:]
    /// Subagents that already sent `SubagentStop`, so a late event from one
    /// can't re-register it and pin the session live.
    private var stoppedClaudeSubagents: [String: Date] = [:]
    /// What each session was doing when its conversation began compacting.
    private var phasesBeforeCompacting: [String: SessionPhase] = [:]
    /// Sessions with a pending stale-subagent sweep scheduled.
    private var scheduledSubagentSweeps: Set<String> = []
    /// Maps toolUseID → temporary task ID for TaskCreate, so postToolUse can update with real ID.
    private var pendingTaskCreations: [String: PendingTaskCreation] = [:]
    /// Each session's current turn (files edited, commands, tests), for the
    /// `TaskSummary` its completion carries.
    private var taskActivity = TaskActivityTracker()
    private var stateSnapshot = SessionState()
    /// Local working state: tracks sessions emitted by this server between
    /// snapshot pushes from AppModel. This is NOT a duplicate of AppModel's
    /// state — it only contains sessions created via bridge hooks and is
    /// overwritten whenever AppModel pushes a fresh snapshot.
    private var localState = SessionState()

    /// Nil outside the real app, so tests and the harness never touch it.
    private let activityStore: HookActivityStore?
    private let geminiUsageCacheURL: URL

    public init(
        socketURL: URL = BridgeSocketLocation.defaultURL,
        activityStore: HookActivityStore? = nil,
        geminiUsageCacheURL: URL = GeminiUsageLoader.defaultCacheURL
    ) {
        self.socketURL = socketURL
        self.activityStore = activityStore
        self.geminiUsageCacheURL = geminiUsageCacheURL
        queue.setSpecific(key: queueKey, value: ())
    }

    deinit {
        stop()
    }

    public func start() throws {
        guard listeners.isEmpty else {
            return
        }

        // Primary socket in a stable, user-owned directory.
        let primaryListener = try bindListener(at: socketURL)
        listeners.append(primaryListener)

        // Also listen on the legacy /tmp path so that older hook binaries
        // (from already-running Claude Code sessions) can still connect.
        // Only the app's own bridge: binding takes the path from whoever has it.
        let legacyURL = BridgeSocketLocation.legacyURL
        if socketURL == BridgeSocketLocation.defaultURL {
            if let legacyListener = try? bindListener(at: legacyURL) {
                listeners.append(legacyListener)
            }
        }
    }

    private func bindListener(at url: URL) throws -> Listener {
        let parentURL = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentURL, withIntermediateDirectories: true)
        try removeStaleSocket(at: url)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd != -1 else {
            throw BridgeTransportError.systemCallFailed("socket", errno)
        }

        var isBound = false
        do {
            var reuseAddress: Int32 = 1
            guard setsockopt(
                fd, SOL_SOCKET, SO_REUSEADDR,
                &reuseAddress, socklen_t(MemoryLayout<Int32>.size)
            ) != -1 else {
                throw BridgeTransportError.systemCallFailed("setsockopt", errno)
            }

            try withUnixSocketAddress(path: url.path) { address, length in
                guard bind(fd, address, length) != -1 else {
                    throw BridgeTransportError.systemCallFailed("bind", errno)
                }
            }
            isBound = true

            guard listen(fd, 16) != -1 else {
                throw BridgeTransportError.systemCallFailed("listen", errno)
            }

            try makeSocketNonBlocking(fd)
        } catch {
            close(fd)
            if isBound {
                unlink(url.path)
            }
            throw error
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            self?.acceptPendingClients(on: fd)
        }
        source.setCancelHandler {
            close(fd)
        }
        source.resume()

        return Listener(fileDescriptor: fd, acceptSource: source, socketURL: url)
    }

    /// The last run leaves its socket behind. Anything else at that path, a
    /// link included, isn't ours to delete.
    private func removeStaleSocket(at url: URL) throws {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            return
        }
        guard info.st_mode & S_IFMT == S_IFSOCK else {
            throw BridgeTransportError.listenerFailed("\(url.path) isn't a socket. Move it away, then try again.")
        }
        unlink(url.path)
    }

    public func stop() {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            stopLocked()
        } else {
            queue.sync {
                stopLocked()
            }
        }
    }

    /// Pushes the authoritative session state from AppModel so BridgeServer
    /// can read session data without maintaining its own copy.
    public func updateStateSnapshot(_ snapshot: SessionState) {
        queue.async { [self] in
            stateSnapshot = snapshot
            var state = snapshot
            state.keepUnseenChanges(from: localState)
            localState = state
        }
    }

    private func stopLocked() {
        pendingApprovals.removeAll()
        pendingClaudeInteractions.removeAll()
        pendingClaudeToolContexts.removeAll()
        pendingAgentDescriptions.removeAll()
        pendingTaskCreations.removeAll()
        pendingOpenCodeInteractions.removeAll()
        pendingCursorInteractions.removeAll()
        replacedRequestIDs.removeAll()

        let activeConnections = Array(clients.values)
        activeConnections.forEach { $0.readSource.cancel() }
        clients.removeAll()

        for listener in listeners {
            listener.acceptSource.cancel()
        }
        listeners.removeAll()

        // Do NOT delete socket files here.  start() / bindListener() already
        // clean up stale sockets before binding.  Deleting in stop() causes
        // a race when the old process is being terminated while a new process
        // has already created its socket at the same path.
    }

    private func acceptPendingClients(on listeningFileDescriptor: Int32) {
        while true {
            let clientFileDescriptor = accept(listeningFileDescriptor, nil, nil)

            if clientFileDescriptor == -1 {
                if errno == EAGAIN || errno == EWOULDBLOCK {
                    return
                }

                return
            }

            do {
                try disableSocketSigPipe(clientFileDescriptor)
                try makeSocketNonBlocking(clientFileDescriptor)
                configureClient(fileDescriptor: clientFileDescriptor)
            } catch {
                close(clientFileDescriptor)
            }
        }
    }

    private func configureClient(fileDescriptor: Int32) {
        let clientID = UUID()
        let readSource = DispatchSource.makeReadSource(fileDescriptor: fileDescriptor, queue: queue)

        readSource.setEventHandler { [weak self] in
            self?.readAvailableData(from: clientID)
        }
        readSource.setCancelHandler { [weak self] in
            guard let self else {
                return
            }

            if let client = self.clients[clientID] {
                close(client.fileDescriptor)
            } else {
                close(fileDescriptor)
            }
        }

        clients[clientID] = ClientConnection(
            id: clientID,
            fileDescriptor: fileDescriptor,
            readSource: readSource,
            role: nil
        )
        readSource.resume()

        send(.hello(BridgeHello()), to: clientID)
    }

    private func readAvailableData(from clientID: UUID) {
        guard let fileDescriptor = clients[clientID]?.fileDescriptor else {
            return
        }

        var localBuffer = [UInt8](repeating: 0, count: 8_192)

        // A command can change this client's entry or remove it.
        while clients[clientID] != nil {
            let bytesRead = read(fileDescriptor, &localBuffer, localBuffer.count)

            if bytesRead > 0 {
                do {
                    let envelopes = try BridgeCodec.append(localBuffer[..<bytesRead], to: &clients[clientID]!.buffer)

                    for envelope in envelopes {
                        if case let .command(command) = envelope {
                            handle(command, from: clientID)
                        }
                    }
                } catch {
                    removeClient(clientID)
                    return
                }

                continue
            }

            if bytesRead == 0 {
                removeClient(clientID)
                return
            }

            if errno == EAGAIN || errno == EWOULDBLOCK {
                return
            }

            removeClient(clientID)
            return
        }
    }

    /// A doctor ping is deliberately not activity: a passing test mustn't
    /// turn "no events yet" into "working".
    private func recordHookActivity(for command: BridgeCommand) {
        let agent: AgentIdentifier?
        switch command {
        case .processCodexHook: agent = .codex
        case let .processClaudeHook(payload): agent = AgentIdentifier(hookSource: payload.hookSource ?? "claude")
        case .processOpenCodeHook: agent = .openCode
        case .processCursorHook: agent = .cursor
        case .processGeminiHook: agent = .gemini
        case .processAntigravityHook: agent = .antigravity
        default: agent = nil
        }

        if let agent {
            activityStore?.record(agent)
        }
    }

    private func handle(_ command: BridgeCommand, from clientID: UUID) {
        recordHookActivity(for: command)

        switch command {
        case let .doctorPing(nonce):
            // Answered here and nowhere else: no event, no session, no sound.
            send(.response(.doctorPong(nonce: nonce)), to: clientID)

        case let .registerClient(role):
            guard var client = clients[clientID] else {
                return
            }

            client.role = role
            clients[clientID] = client
            send(.response(.acknowledged), to: clientID)

        case let .requestQuestion(sessionID, prompt):
            guard hasSession(id: sessionID) else {
                send(.response(.acknowledged), to: clientID)
                return
            }

            emit(
                .questionAsked(
                    QuestionAsked(
                        sessionID: sessionID,
                        prompt: prompt,
                        timestamp: .now
                    )
                )
            )
            send(.response(.acknowledged), to: clientID)

        case let .resolvePermission(_, _, requestID?) where replacedRequestIDs.contains(requestID),
             let .answerQuestion(_, _, requestID?) where replacedRequestIDs.contains(requestID):
            send(.response(.acknowledged), to: clientID)

        case let .resolvePermission(sessionID, resolution, requestID):
            if pendingClaudeInteractions[sessionID] != nil {
                resolvePendingClaudeInteraction(sessionID: sessionID, requestID: requestID, resolution: resolution)
                send(.response(.acknowledged), to: clientID)
                return
            }

            if pendingOpenCodeInteractions[sessionID] != nil {
                resolvePendingOpenCodeInteraction(sessionID: sessionID, resolution: resolution)
                send(.response(.acknowledged), to: clientID)
                return
            }

            if let interaction = pendingCursorInteractions.removeValue(forKey: sessionID) {
                let directive: CursorHookDirective
                let summary: String
                let phase: SessionPhase
                switch resolution {
                case .allowOnce:
                    directive = CursorHookDirective(continue: true, permission: .allow)
                    summary = "Permission approved."
                    phase = .running
                case let .deny(message, _):
                    directive = CursorHookDirective(continue: true, permission: .deny, agentMessage: message)
                    summary = message ?? "Permission denied in NotchTune."
                    phase = .completed
                }

                emit(
                    phase == .completed
                        ? .sessionCompleted(
                            SessionCompleted(
                                sessionID: sessionID,
                                summary: summary,
                                timestamp: .now
                            )
                        )
                        : .activityUpdated(
                            SessionActivityUpdated(
                                sessionID: sessionID,
                                summary: summary,
                                phase: phase,
                                timestamp: .now
                            )
                        )
                )

                send(.response(.cursorHookDirective(directive)), to: interaction.clientID)
                send(.response(.acknowledged), to: clientID)
                return
            }

            guard let pendingApproval = pendingApprovals[sessionID] else {
                emit(
                    .actionableStateResolved(
                        ActionableStateResolved(
                            sessionID: sessionID,
                            summary: "Permission request is no longer active.",
                            timestamp: .now
                        )
                    )
                )
                send(.response(.acknowledged), to: clientID)
                return
            }

            let approvedSummary = pendingApproval.hookEventName == .permissionRequest
                ? "Permission approved. Codex continued the tool."
                : "Permission approved. Codex continued the command."
            let deniedSummary: String = {
                if case let .deny(message, _) = resolution {
                    return message ?? "Permission denied in NotchTune."
                }

                return "Permission denied in NotchTune."
            }()

            localState.resolvePermission(sessionID: sessionID, resolution: resolution)
            broadcast([.event(
                resolution.isApproved
                    ? .activityUpdated(
                        SessionActivityUpdated(
                            sessionID: sessionID,
                            summary: approvedSummary,
                            phase: .running,
                            timestamp: .now
                        )
                    )
                    : .sessionCompleted(
                        SessionCompleted(
                            sessionID: sessionID,
                            summary: deniedSummary,
                            timestamp: .now
                        )
                    )
            )])
            resolvePendingApproval(sessionID: sessionID, resolution: resolution)
            send(.response(.acknowledged), to: clientID)

        case let .answerQuestion(sessionID, response, requestID):
            if pendingClaudeInteractions[sessionID] != nil {
                resolvePendingClaudeQuestion(sessionID: sessionID, requestID: requestID, response: response)
                send(.response(.acknowledged), to: clientID)
                return
            }

            if pendingOpenCodeInteractions[sessionID] != nil {
                resolvePendingOpenCodeQuestion(sessionID: sessionID, response: response)
                send(.response(.acknowledged), to: clientID)
                return
            }

            let summary = response.displaySummary.isEmpty
                ? "Answered the question."
                : "Answered: \(response.displaySummary)"
            emit(
                .activityUpdated(
                    SessionActivityUpdated(
                        sessionID: sessionID,
                        summary: summary,
                        phase: .running,
                        timestamp: .now
                    )
                )
            )
            send(.response(.acknowledged), to: clientID)

        case let .processCodexHook(payload):
            handleCodexHook(payload, from: clientID)

        case let .processClaudeHook(payload):
            handleClaudeHook(payload, from: clientID)

        case let .processOpenCodeHook(payload):
            handleOpenCodeHook(payload, from: clientID)

        case let .processCursorHook(payload):
            handleCursorHook(payload, from: clientID)

        case let .processGeminiHook(payload):
            handleGeminiHook(payload, from: clientID)

        case let .processAntigravityHook(payload):
            handleAntigravityHook(payload, from: clientID)
        }
    }

    private func handleCodexHook(_ payload: CodexHookPayload, from clientID: UUID) {
        // Filter out Codex.app internal invocations (e.g. conversation title
        // generation).  These fire hooks but have no transcript file — they're
        // ephemeral API calls, not user-facing sessions.
        if payload.terminalApp == "Codex.app",
           (payload.transcriptPath ?? "").isEmpty {
            send(.response(.acknowledged), to: clientID)
            return
        }

        switch payload.hookEventName {
        case .sessionStart:
            let event = AgentEvent.sessionStarted(
                SessionStarted(
                    sessionID: payload.sessionID,
                    title: payload.sessionTitle,
                    tool: .codex,
                    origin: .live,
                    summary: payload.implicitStartSummary,
                    timestamp: .now,
                    jumpTarget: payload.defaultJumpTarget,
                    codexMetadata: payload.defaultCodexMetadata.isEmpty ? nil : payload.defaultCodexMetadata
                )
            )

            emit(event)
            send(.response(.acknowledged), to: clientID)

        case .userPromptSubmit:
            ensureSessionExists(for: payload)
            synchronizeJumpTarget(for: payload)
            synchronizeCodexMetadata(for: payload)
            let prompt = payload.prompt ?? payload.promptPreview ?? "User submitted a prompt to Codex."
            taskActivity.beginTurn(sessionID: payload.sessionID, at: .now)
            emit(
                .activityUpdated(
                    SessionActivityUpdated(
                        sessionID: payload.sessionID,
                        summary: "Prompt: \(prompt)",
                        phase: .running,
                        timestamp: .now
                    )
                )
            )
            send(.response(.acknowledged), to: clientID)

        case .preToolUse:
            ensureSessionExists(for: payload)
            synchronizeJumpTarget(for: payload)
            synchronizeCodexMetadata(for: payload)

            let command = payload.commandPreview ?? "Bash command"

            requestApproval(
                PermissionRequest(
                    title: "Run Bash command",
                    summary: "Codex wants to run a shell command.",
                    affectedPath: payload.commandText ?? command,
                    commandPreview: PermissionCommandPreview(payload.commandText),
                    primaryActionTitle: "Allow",
                    secondaryActionTitle: "Deny"
                ),
                sessionID: payload.sessionID,
                hookEventName: .preToolUse,
                clientID: clientID
            )

        case .permissionRequest:
            ensureSessionExists(for: payload)
            synchronizeJumpTarget(for: payload)
            synchronizeCodexMetadata(for: payload)

            requestApproval(
                PermissionRequest(
                    title: payload.permissionRequestTitle,
                    summary: payload.permissionRequestSummary,
                    affectedPath: payload.permissionRequestAffectedPath,
                    commandPreview: PermissionCommandPreview(payload.commandText),
                    primaryActionTitle: "Allow",
                    secondaryActionTitle: "Deny",
                    toolName: payload.toolName,
                    toolUseID: payload.toolUseID
                ),
                sessionID: payload.sessionID,
                hookEventName: .permissionRequest,
                clientID: clientID
            )

        case .postToolUse:
            ensureSessionExists(for: payload)
            synchronizeJumpTarget(for: payload)
            synchronizeCodexMetadata(for: payload)
            let command = payload.commandPreview ?? "Bash command"
            let responsePreview = payload.toolResponsePreview
            let summary = responsePreview.map { "Bash finished: \(command) · \($0)" } ?? "Bash finished: \(command)"
            taskActivity.recordToolUse(
                sessionID: payload.sessionID,
                toolName: payload.toolName ?? "Bash",
                input: payload.toolInput?.rawValue ?? payload.commandText.map { .object(["command": .string($0)]) },
                response: payload.toolResponse,
                outcome: .succeeded,
                at: .now
            )

            emit(
                .activityUpdated(
                    SessionActivityUpdated(
                        sessionID: payload.sessionID,
                        summary: summary,
                        phase: .running,
                        timestamp: .now
                    )
                )
            )
            send(.response(.acknowledged), to: clientID)

        case .stop:
            ensureSessionExists(for: payload)
            synchronizeJumpTarget(for: payload)
            synchronizeCodexMetadata(for: payload)
            emit(
                Self.codexStopEvent(
                    for: payload,
                    timestamp: .now,
                    taskSummary: taskActivity.summary(sessionID: payload.sessionID, finishedAt: .now)
                )
            )
            send(.response(.acknowledged), to: clientID)

        case .unknown:
            // An event added after this build: nothing to show for it, and
            // the agent mustn't wait on us.
            send(.response(.acknowledged), to: clientID)
        }
    }

    /// The event a Codex `Stop` hook maps to.
    ///
    /// `stop_hook_active == true` means this `Stop` fired while a stop hook
    /// was already driving the turn (a continuation of the same turn), not a
    /// fresh completion the user should be bumped about. Those still settle
    /// the session to `.completed` so state stays consistent, but through
    /// `activityUpdated`, which is not a notification-bearing event.
    static func codexStopEvent(
        for payload: CodexHookPayload,
        timestamp: Date,
        taskSummary: TaskSummary? = nil
    ) -> AgentEvent {
        let summary = payload.lastAssistantMessage ?? payload.assistantMessagePreview ?? "Codex completed the turn."

        if payload.stopHookActive == true {
            return .activityUpdated(
                SessionActivityUpdated(
                    sessionID: payload.sessionID,
                    summary: summary,
                    phase: .completed,
                    timestamp: timestamp,
                    taskSummary: taskSummary
                )
            )
        }

        return .sessionCompleted(
            SessionCompleted(
                sessionID: payload.sessionID,
                summary: summary,
                timestamp: timestamp,
                taskSummary: taskSummary
            )
        )
    }

    private func handleClaudeHook(_ payload: ClaudeHookPayload, from clientID: UUID) {
        // Kimi reuses this format, but its PermissionRequest only observes: it
        // can't be answered, so an approval card here would be a dead button.
        if payload.hookSource == "kimi", payload.hookEventName == .permissionRequest {
            send(.response(.acknowledged), to: clientID)
            return
        }

        // Subagents fire their own tool hooks with `agent_id` set. They carry
        // the PARENT's session_id and transcript path (verified against Claude
        // Code's payloads), so they can't create a duplicate session — and they
        // are the only sign of life from background subagents once the main
        // turn has stopped. Use them to keep the parent live; their permission
        // prompts still fall back to the terminal (approvals are keyed per
        // session, so a subagent's would clobber the main agent's).
        if let agentID = payload.agentID,
           payload.hookEventName != .subagentStart,
           payload.hookEventName != .subagentStop {
            recordClaudeToolUse(payload)
            noteClaudeSubagentActivity(payload, agentID: agentID)
            send(.response(.acknowledged), to: clientID)
            return
        }

        // On every event from the parent session, opportunistically clean up
        // subagents whose SubagentStop was never received.
        cleanUpStaleSubagents(forSession: payload.sessionID)

        switch payload.hookEventName {
        case .sessionStart where payload.source == .compact && hasLiveSession(id: payload.sessionID):
            // Compacting starts the context over, not the session: the turn,
            // its prompt and its subagents carry on where they were.
            synchronizeClaudeJumpTarget(for: payload)
            synchronizeClaudeMetadata(for: payload)
            let phase = phasesBeforeCompacting.removeValue(forKey: payload.sessionID)
                ?? localState.session(id: payload.sessionID)?.phase
            emit(
                .activityUpdated(
                    SessionActivityUpdated(
                        sessionID: payload.sessionID,
                        summary: payload.implicitStartSummary,
                        phase: phase == .completed ? .completed : .running,
                        timestamp: .now
                    )
                )
            )
            send(.response(.acknowledged), to: clientID)

        case .sessionStart:
            clearStaleClaudeInteractionIfNeeded(for: payload.sessionID)
            emit(
                .sessionStarted(
                    SessionStarted(
                        sessionID: payload.sessionID,
                        title: payload.sessionTitle,
                        tool: payload.resolvedAgentTool,
                        origin: .live,
                        initialPhase: .completed,
                        summary: payload.implicitStartSummary,
                        timestamp: .now,
                        jumpTarget: payload.defaultJumpTarget,
                        claudeMetadata: payload.defaultClaudeMetadata.isEmpty ? nil : payload.defaultClaudeMetadata,
                        isRemote: payload.remote == true
                    )
                )
            )
            send(.response(.acknowledged), to: clientID)

        case .userPromptSubmit:
            // A new turn supersedes a completion still held for background agents.
            deferredClaudeCompletions.removeValue(forKey: payload.sessionID)
            taskActivity.beginTurn(sessionID: payload.sessionID, at: .now)
            clearStaleClaudeInteractionIfNeeded(for: payload.sessionID)
            ensureClaudeSessionExists(for: payload)
            synchronizeClaudeJumpTarget(for: payload)
            synchronizeClaudeMetadata(for: payload)
            emit(
                .activityUpdated(
                    SessionActivityUpdated(
                        sessionID: payload.sessionID,
                        summary: payload.promptPreview.map { "Prompt: \($0)" } ?? payload.implicitStartSummary,
                        phase: .running,
                        timestamp: .now
                    )
                )
            )
            send(.response(.acknowledged), to: clientID)

        case .preToolUse:
            ensureClaudeSessionExists(for: payload)
            synchronizeClaudeJumpTarget(for: payload)
            synchronizeClaudeMetadata(for: payload)
            pendingClaudeToolContexts[payload.permissionCorrelationKey] = PendingClaudeToolContext(
                sessionID: payload.sessionID,
                toolUseID: payload.toolUseID,
                toolName: payload.toolName,
                toolInput: payload.toolInput
            )

            // Cache Agent tool description for upcoming subagentStart
            if payload.toolName == "Agent",
               case let .object(obj) = payload.toolInput,
               case let .string(desc) = obj["description"],
               !desc.isEmpty {
                pendingAgentDescriptions[payload.sessionID] = desc
            }

            // Capture task creation/updates from TaskCreate, TaskUpdate tools
            if let toolName = payload.toolName,
               case let .object(obj) = payload.toolInput {
                if toolName == "TaskCreate" {
                    let tempID = updateTask(from: obj, toolName: toolName, sessionID: payload.sessionID)
                    if let tempID, let toolUseID = payload.toolUseID {
                        pendingTaskCreations[toolUseID] = PendingTaskCreation(
                            sessionID: payload.sessionID,
                            tempID: tempID
                        )
                    }
                } else if toolName == "TaskUpdate" {
                    _ = updateTask(from: obj, toolName: toolName, sessionID: payload.sessionID)
                }
            }

            let summary = payload.toolName.map { "Running \($0)" } ?? "Running \(payload.resolvedAgentTool.displayName) tool"
            emit(
                .activityUpdated(
                    SessionActivityUpdated(
                        sessionID: payload.sessionID,
                        summary: payload.toolInputPreview.map { "\(summary): \($0)" } ?? summary,
                        phase: .running,
                        timestamp: .now
                    )
                )
            )
            send(.response(.acknowledged), to: clientID)

        case .permissionRequest:
            ensureClaudeSessionExists(for: payload)
            synchronizeClaudeJumpTarget(for: payload)
            synchronizeClaudeMetadata(for: payload)

            let kind: PendingClaudeInteraction.Kind = payload.questionPrompt.map { .question(payload, $0) }
                ?? .permission(
                    payload,
                    PermissionRequest(
                        title: payload.permissionRequestTitle,
                        summary: payload.permissionRequestSummary,
                        affectedPath: payload.permissionAffectedPath,
                        commandPreview: payload.permissionCommandPreview,
                        primaryActionTitle: "Allow Once",
                        secondaryActionTitle: "Deny",
                        toolName: payload.toolName,
                        toolUseID: claudeToolUseID(for: payload),
                        suggestedUpdates: payload.permissionSuggestions ?? []
                    )
                )
            enqueueClaudeInteraction(
                PendingClaudeInteraction(
                    clientID: clientID,
                    toolUseID: claudeToolUseID(for: payload),
                    kind: kind
                ),
                sessionID: payload.sessionID
            )

        case .postToolUse:
            clearStaleClaudeInteraction(matching: payload)
            ensureClaudeSessionExists(for: payload)
            synchronizeClaudeJumpTarget(for: payload)
            synchronizeClaudeMetadata(for: payload)
            pendingClaudeToolContexts.removeValue(forKey: payload.permissionCorrelationKey)
            registerLaunchedBackgroundAgent(payload)
            recordClaudeToolUse(payload)

            // After TaskCreate completes, update the temporary ID with the real task_id from the response
            if payload.toolName == "TaskCreate",
               let toolUseID = payload.toolUseID,
               let pending = pendingTaskCreations.removeValue(forKey: toolUseID) {
                replaceTaskID(
                    sessionID: payload.sessionID,
                    tempID: pending.tempID,
                    response: payload.toolResponse
                )
            }

            let summary = {
                if payload.toolName == "AskUserQuestion" {
                    return "\(payload.resolvedAgentTool.displayName) captured your answers."
                }

                if let preview = payload.toolResponsePreview,
                   let toolName = payload.toolName {
                    return "\(toolName) finished: \(preview)"
                }

                if let toolName = payload.toolName {
                    return "\(toolName) finished."
                }

                return payload.implicitStartSummary
            }()

            emit(
                .activityUpdated(
                    SessionActivityUpdated(
                        sessionID: payload.sessionID,
                        summary: summary,
                        phase: .running,
                        timestamp: .now
                    )
                )
            )
            send(.response(.acknowledged), to: clientID)

        case .postToolUseFailure:
            clearStaleClaudeInteraction(matching: payload)
            ensureClaudeSessionExists(for: payload)
            synchronizeClaudeJumpTarget(for: payload)
            synchronizeClaudeMetadata(for: payload)
            pendingClaudeToolContexts.removeValue(forKey: payload.permissionCorrelationKey)
            recordClaudeToolUse(payload)

            emit(
                .activityUpdated(
                    SessionActivityUpdated(
                        sessionID: payload.sessionID,
                        summary: payload.error ?? "\(payload.resolvedAgentTool.displayName) tool failed.",
                        phase: payload.isInterrupt == true ? .completed : .running,
                        timestamp: .now
                    )
                )
            )
            send(.response(.acknowledged), to: clientID)

        case .permissionDenied:
            clearStaleClaudeInteraction(matching: payload)
            ensureClaudeSessionExists(for: payload)
            synchronizeClaudeJumpTarget(for: payload)
            synchronizeClaudeMetadata(for: payload)

            // One denied call doesn't end a turn with another still waiting.
            let deniedSummary = payload.error ?? "\(payload.resolvedAgentTool.displayName) permission was denied."
            emit(
                pendingClaudeInteractions[payload.sessionID] == nil
                    ? .sessionCompleted(
                        SessionCompleted(
                            sessionID: payload.sessionID,
                            summary: deniedSummary,
                            timestamp: .now
                        )
                    )
                    : .activityUpdated(
                        SessionActivityUpdated(
                            sessionID: payload.sessionID,
                            summary: deniedSummary,
                            phase: .running,
                            timestamp: .now
                        )
                    )
            )
            send(.response(.acknowledged), to: clientID)

        case .notification:
            ensureClaudeSessionExists(for: payload)
            synchronizeClaudeJumpTarget(for: payload)
            synchronizeClaudeMetadata(for: payload)

            let currentPhase = localState.session(id: payload.sessionID)?.phase ?? .completed
            let notificationPhase: SessionPhase
            // The idle prompt also fires while background subagents still
            // work after the main turn: the held completion settles the
            // session when they finish, not the idle prompt.
            if payload.isIdleNotification, deferredClaudeCompletions[payload.sessionID] == nil {
                notificationPhase = .completed
            } else {
                // Notifications are informational — never escalate phase to running.
                notificationPhase = currentPhase
            }

            emit(
                .activityUpdated(
                    SessionActivityUpdated(
                        sessionID: payload.sessionID,
                        summary: payload.notificationPreview ?? payload.implicitStartSummary,
                        phase: notificationPhase,
                        timestamp: .now
                    )
                )
            )
            send(.response(.acknowledged), to: clientID)

        case .stop:
            clearStaleClaudeInteractionIfNeeded(for: payload.sessionID)
            ensureClaudeSessionExists(for: payload)
            synchronizeClaudeJumpTarget(for: payload)
            synchronizeClaudeMetadata(for: payload)

            dropPendingClaudeContexts(forSession: payload.sessionID)
            let stopSummary = payload.lastAssistantMessage ?? payload.assistantMessagePreview ?? "\(payload.resolvedAgentTool.displayName) completed the turn."

            // Background subagents outlive the turn: hold the completion and
            // keep the session live until they finish.
            if deferCompletionForBackgroundSubagents(payload, summary: stopSummary) {
                send(.response(.acknowledged), to: clientID)
                return
            }

            // Turn is complete and nothing runs in the background.
            clearAllActiveSubagents(fromSession: payload.sessionID)

            emit(
                .sessionCompleted(
                    SessionCompleted(
                        sessionID: payload.sessionID,
                        summary: stopSummary,
                        timestamp: .now,
                        isInterrupt: payload.isInterrupt,
                        taskSummary: taskActivity.summary(sessionID: payload.sessionID, finishedAt: .now)
                    )
                )
            )
            send(.response(.acknowledged), to: clientID)

        case .stopFailure:
            clearStaleClaudeInteractionIfNeeded(for: payload.sessionID)
            ensureClaudeSessionExists(for: payload)
            synchronizeClaudeJumpTarget(for: payload)
            synchronizeClaudeMetadata(for: payload)

            dropPendingClaudeContexts(forSession: payload.sessionID)
            let failureSummary = payload.error ?? payload.lastAssistantMessage ?? payload.assistantMessagePreview ?? "\(payload.resolvedAgentTool.displayName) failed to finish the turn."

            if deferCompletionForBackgroundSubagents(payload, summary: failureSummary) {
                send(.response(.acknowledged), to: clientID)
                return
            }

            // Turn failed and nothing runs in the background.
            clearAllActiveSubagents(fromSession: payload.sessionID)

            emit(
                .sessionCompleted(
                    SessionCompleted(
                        sessionID: payload.sessionID,
                        summary: failureSummary,
                        timestamp: .now,
                        isInterrupt: payload.isInterrupt,
                        taskSummary: taskActivity.summary(sessionID: payload.sessionID, finishedAt: .now)
                    )
                )
            )
            send(.response(.acknowledged), to: clientID)

        case .subagentStart:
            ensureClaudeSessionExists(for: payload)
            synchronizeClaudeJumpTarget(for: payload)
            synchronizeClaudeMetadata(for: payload)

            if let agentID = payload.agentID {
                let desc = pendingAgentDescriptions.removeValue(forKey: payload.sessionID)
                let existing = localState.session(id: payload.sessionID)?
                    .claudeMetadata?.activeSubagents.first { $0.agentID == agentID }
                addSubagent(
                    ClaudeSubagentInfo(
                        agentID: agentID,
                        agentType: payload.agentType ?? existing?.agentType,
                        taskDescription: desc ?? existing?.taskDescription,
                        startedAt: existing?.startedAt ?? .now,
                        lastActivityAt: .now,
                        isBackground: existing?.isBackground
                    ),
                    toSession: payload.sessionID
                )
            }

            let summary = payload.agentType.map { "Started \($0) subagent." } ?? "Started \(payload.resolvedAgentTool.displayName) subagent."
            emit(
                .activityUpdated(
                    SessionActivityUpdated(
                        sessionID: payload.sessionID,
                        summary: summary,
                        phase: .running,
                        timestamp: .now
                    )
                )
            )
            send(.response(.acknowledged), to: clientID)

        case .subagentStop:
            ensureClaudeSessionExists(for: payload)
            synchronizeClaudeJumpTarget(for: payload)
            let sessionWasAlreadyCompleted = localState.session(id: payload.sessionID)?.phase == .completed
            // Once the main turn is over (completed, or held for background
            // agents) the subagent's `last_assistant_message` must not replace
            // the main turn's final message.
            if !sessionWasAlreadyCompleted, deferredClaudeCompletions[payload.sessionID] == nil {
                synchronizeClaudeMetadata(for: payload)
            }

            pruneStoppedSubagents()
            if let agentID = payload.agentID {
                stoppedClaudeSubagents[agentID] = .now
                removeSubagent(agentID: agentID, fromSession: payload.sessionID)
            }
            reconcileBackgroundSubagents(payload, excluding: payload.agentID)

            // Main turn already over and held for background agents: deliver
            // the completion once the last one is done, otherwise stay live.
            if deferredClaudeCompletions[payload.sessionID] != nil {
                if !completeDeferredClaudeTurnIfIdle(sessionID: payload.sessionID) {
                    emitBackgroundAgentsActivity(sessionID: payload.sessionID)
                }
                send(.response(.acknowledged), to: clientID)
                return
            }

            if sessionWasAlreadyCompleted {
                send(.response(.acknowledged), to: clientID)
                return
            }

            let summary = payload.lastAssistantMessage ?? payload.assistantMessagePreview
                ?? payload.agentType.map { "Finished \($0) subagent." }
                ?? "Finished \(payload.resolvedAgentTool.displayName) subagent."
            emit(
                .activityUpdated(
                    SessionActivityUpdated(
                        sessionID: payload.sessionID,
                        summary: summary,
                        phase: .running,
                        timestamp: .now
                    )
                )
            )
            send(.response(.acknowledged), to: clientID)

        case .preCompact:
            ensureClaudeSessionExists(for: payload)
            synchronizeClaudeJumpTarget(for: payload)
            synchronizeClaudeMetadata(for: payload)
            phasesBeforeCompacting[payload.sessionID] = localState.session(id: payload.sessionID)?.phase

            emit(
                .activityUpdated(
                    SessionActivityUpdated(
                        sessionID: payload.sessionID,
                        summary: "\(payload.resolvedAgentTool.displayName) is compacting the conversation.",
                        phase: .running,
                        timestamp: .now
                    )
                )
            )
            send(.response(.acknowledged), to: clientID)

        case .sessionEnd:
            clearStaleClaudeInteractionIfNeeded(for: payload.sessionID)
            ensureClaudeSessionExists(for: payload)
            synchronizeClaudeJumpTarget(for: payload)
            synchronizeClaudeMetadata(for: payload)

            // Session is ending — clean up any lingering subagents.
            deferredClaudeCompletions.removeValue(forKey: payload.sessionID)
            phasesBeforeCompacting.removeValue(forKey: payload.sessionID)
            taskActivity.endSession(payload.sessionID)
            clearAllActiveSubagents(fromSession: payload.sessionID)
            dropPendingClaudeContexts(forSession: payload.sessionID)

            emit(
                .sessionCompleted(
                    SessionCompleted(
                        sessionID: payload.sessionID,
                        summary: "\(payload.resolvedAgentTool.displayName) session ended.",
                        timestamp: .now,
                        isInterrupt: true,
                        isSessionEnd: true
                    )
                )
            )
            send(.response(.acknowledged), to: clientID)

        case .unknown:
            // An event added after this build: nothing to show for it, and
            // the agent mustn't wait on us.
            send(.response(.acknowledged), to: clientID)
        }
    }

    private func handleOpenCodeHook(_ payload: OpenCodeHookPayload, from clientID: UUID) {
        switch payload.hookEventName {
        case .sessionStart:
            clearStaleOpenCodeInteractionIfNeeded(for: payload.sessionID)
            emit(
                .sessionStarted(
                    SessionStarted(
                        sessionID: payload.sessionID,
                        title: payload.sessionTitle,
                        tool: .openCode,
                        origin: .live,
                        initialPhase: .running,
                        summary: payload.implicitStartSummary,
                        timestamp: .now,
                        jumpTarget: payload.defaultJumpTarget,
                        openCodeMetadata: payload.defaultOpenCodeMetadata.isEmpty ? nil : payload.defaultOpenCodeMetadata
                    )
                )
            )
            send(.response(.acknowledged), to: clientID)

        case .userPromptSubmit:
            clearStaleOpenCodeInteractionIfNeeded(for: payload.sessionID)
            ensureOpenCodeSessionExists(for: payload)
            synchronizeOpenCodeJumpTarget(for: payload)
            synchronizeOpenCodeMetadata(for: payload)
            emit(
                .activityUpdated(
                    SessionActivityUpdated(
                        sessionID: payload.sessionID,
                        summary: payload.promptPreview.map { "Prompt: \($0)" } ?? payload.implicitStartSummary,
                        phase: .running,
                        timestamp: .now
                    )
                )
            )
            send(.response(.acknowledged), to: clientID)

        case .preToolUse:
            clearStaleOpenCodeInteractionIfNeeded(for: payload.sessionID)
            ensureOpenCodeSessionExists(for: payload)
            synchronizeOpenCodeJumpTarget(for: payload)
            synchronizeOpenCodeMetadata(for: payload)
            let summary = payload.toolName.map { "Running \($0)" } ?? "Running OpenCode tool"
            emit(
                .activityUpdated(
                    SessionActivityUpdated(
                        sessionID: payload.sessionID,
                        summary: payload.toolInputPreview.map { "\(summary): \($0)" } ?? summary,
                        phase: .running,
                        timestamp: .now
                    )
                )
            )
            send(.response(.acknowledged), to: clientID)

        case .postToolUse:
            clearStaleOpenCodeInteractionIfNeeded(for: payload.sessionID)
            ensureOpenCodeSessionExists(for: payload)
            synchronizeOpenCodeJumpTarget(for: payload)
            synchronizeOpenCodeMetadata(for: payload)
            let summary = payload.toolName.map { "\($0) finished." } ?? "OpenCode tool finished."
            emit(
                .activityUpdated(
                    SessionActivityUpdated(
                        sessionID: payload.sessionID,
                        summary: summary,
                        phase: .running,
                        timestamp: .now
                    )
                )
            )
            send(.response(.acknowledged), to: clientID)

        case .permissionRequest:
            ensureOpenCodeSessionExists(for: payload)
            synchronizeOpenCodeJumpTarget(for: payload)
            synchronizeOpenCodeMetadata(for: payload)

            let request = PermissionRequest(
                title: payload.permissionTitle ?? payload.toolName.map { "Allow \($0)" } ?? "Allow OpenCode tool",
                summary: payload.permissionDescription ?? "OpenCode needs permission to continue.",
                affectedPath: payload.toolInputPreview ?? payload.cwd,
                commandPreview: PermissionCommandPreview(payload.toolInput),
                primaryActionTitle: "Allow",
                secondaryActionTitle: "Deny",
                toolName: payload.toolName
            )
            emit(
                .permissionRequested(
                    PermissionRequested(
                        sessionID: payload.sessionID,
                        request: request,
                        timestamp: .now
                    )
                )
            )

            waitForAnswer(
                PendingOpenCodeInteraction(
                    clientID: clientID,
                    requestID: request.id,
                    kind: .permission(payload)
                ),
                sessionID: payload.sessionID
            )

        case .questionAsked:
            ensureOpenCodeSessionExists(for: payload)
            synchronizeOpenCodeJumpTarget(for: payload)
            synchronizeOpenCodeMetadata(for: payload)

            let prompt = payload.questionPrompt
            emit(
                .questionAsked(
                    QuestionAsked(
                        sessionID: payload.sessionID,
                        prompt: prompt,
                        timestamp: .now
                    )
                )
            )

            waitForAnswer(
                PendingOpenCodeInteraction(
                    clientID: clientID,
                    requestID: prompt.id,
                    kind: .question(payload)
                ),
                sessionID: payload.sessionID
            )

        case .stop:
            clearStaleOpenCodeInteractionIfNeeded(for: payload.sessionID)
            ensureOpenCodeSessionExists(for: payload)
            synchronizeOpenCodeJumpTarget(for: payload)
            synchronizeOpenCodeMetadata(for: payload)
            emit(
                .sessionCompleted(
                    SessionCompleted(
                        sessionID: payload.sessionID,
                        summary: payload.lastAssistantMessage ?? payload.assistantMessagePreview ?? "OpenCode completed the turn.",
                        timestamp: .now
                    )
                )
            )
            send(.response(.acknowledged), to: clientID)

        case .sessionEnd:
            clearStaleOpenCodeInteractionIfNeeded(for: payload.sessionID)
            ensureOpenCodeSessionExists(for: payload)
            synchronizeOpenCodeJumpTarget(for: payload)
            synchronizeOpenCodeMetadata(for: payload)
            emit(
                .sessionCompleted(
                    SessionCompleted(
                        sessionID: payload.sessionID,
                        summary: "OpenCode session ended.",
                        timestamp: .now,
                        isInterrupt: true,
                        isSessionEnd: true
                    )
                )
            )
            send(.response(.acknowledged), to: clientID)
        }
    }

    /// Dispatches a Cursor hook payload to the appropriate handler based on
    /// the hook event name, managing session lifecycle, metadata, and
    /// permission directives.
    private func handleCursorHook(_ payload: CursorHookPayload, from clientID: UUID) {
        switch payload.hookEventName {
        case .beforeSubmitPrompt:
            clearStaleCursorInteractionIfNeeded(for: payload.sessionID)
            ensureCursorSessionExists(for: payload)
            synchronizeCursorJumpTarget(for: payload)
            synchronizeCursorMetadata(for: payload)
            let promptSummary = payload.promptPreview
                ?? localState.session(id: payload.sessionID)?.cursorMetadata?.initialUserPrompt
            emit(
                .activityUpdated(
                    SessionActivityUpdated(
                        sessionID: payload.sessionID,
                        summary: promptSummary.map { "Prompt: \($0)" } ?? payload.implicitStartSummary,
                        phase: .running,
                        timestamp: .now
                    )
                )
            )
            send(.response(.acknowledged), to: clientID)

        case .beforeShellExecution:
            clearStaleCursorInteractionIfNeeded(for: payload.sessionID)
            ensureCursorSessionExists(for: payload)
            synchronizeCursorJumpTarget(for: payload)
            synchronizeCursorMetadata(for: payload)
            let shellSummary = payload.commandPreview.map { "Running: \($0)" } ?? "Running shell command"
            emit(
                .activityUpdated(
                    SessionActivityUpdated(
                        sessionID: payload.sessionID,
                        summary: shellSummary,
                        phase: .running,
                        timestamp: .now
                    )
                )
            )
            send(.response(.cursorHookDirective(CursorHookDirective(permission: .allow))), to: clientID)

        case .beforeMCPExecution:
            clearStaleCursorInteractionIfNeeded(for: payload.sessionID)
            ensureCursorSessionExists(for: payload)
            synchronizeCursorJumpTarget(for: payload)
            synchronizeCursorMetadata(for: payload)
            let mcpSummary = payload.toolName.map { "Calling \($0)" } ?? "Calling MCP tool"
            emit(
                .activityUpdated(
                    SessionActivityUpdated(
                        sessionID: payload.sessionID,
                        summary: mcpSummary,
                        phase: .running,
                        timestamp: .now
                    )
                )
            )
            send(.response(.cursorHookDirective(CursorHookDirective(permission: .allow))), to: clientID)

        case .beforeReadFile:
            clearStaleCursorInteractionIfNeeded(for: payload.sessionID)
            ensureCursorSessionExists(for: payload)
            synchronizeCursorJumpTarget(for: payload)
            synchronizeCursorMetadata(for: payload)
            let summary = payload.filePath.map { "Reading \($0)" } ?? "Reading a file"
            emit(
                .activityUpdated(
                    SessionActivityUpdated(
                        sessionID: payload.sessionID,
                        summary: summary,
                        phase: .running,
                        timestamp: .now
                    )
                )
            )
            send(.response(.acknowledged), to: clientID)

        case .afterFileEdit:
            clearStaleCursorInteractionIfNeeded(for: payload.sessionID)
            ensureCursorSessionExists(for: payload)
            synchronizeCursorJumpTarget(for: payload)
            synchronizeCursorMetadata(for: payload)
            let summary = payload.filePath.map { "Edited \($0)" } ?? "Cursor edited a file"
            emit(
                .activityUpdated(
                    SessionActivityUpdated(
                        sessionID: payload.sessionID,
                        summary: summary,
                        phase: .running,
                        timestamp: .now
                    )
                )
            )
            send(.response(.acknowledged), to: clientID)

        case .stop:
            clearStaleCursorInteractionIfNeeded(for: payload.sessionID)
            ensureCursorSessionExists(for: payload)
            synchronizeCursorJumpTarget(for: payload)
            synchronizeCursorMetadata(for: payload)
            let stopSummary: String
            switch payload.status {
            case "error":
                stopSummary = "Cursor encountered an error."
            case "aborted":
                stopSummary = "Cursor task was aborted."
            default:
                stopSummary = "Cursor completed the turn."
            }
            emit(
                .sessionCompleted(
                    SessionCompleted(
                        sessionID: payload.sessionID,
                        summary: stopSummary,
                        timestamp: .now
                    )
                )
            )
            send(.response(.acknowledged), to: clientID)

        case .unknown:
            // An event added after this build: nothing to show for it, and
            // the agent mustn't wait on us.
            send(.response(.acknowledged), to: clientID)
        }
    }

    private func handleGeminiHook(_ payload: GeminiHookPayload, from clientID: UUID) {
        if let details = payload.details,
           case let .object(obj) = details,
           let usage = obj["usage"] {
            // Write Gemini usage to cache file for the app to read.
            // This allows the Gemini CLI to report its quota/usage.
            writeGeminiUsageCache(usage)
        }

        switch payload.hookEventName {
        case .sessionStart:
            emit(
                .sessionStarted(
                    SessionStarted(
                        sessionID: payload.sessionID,
                        title: payload.sessionTitle,
                        tool: .geminiCLI,
                        origin: .live,
                        initialPhase: .completed,
                        summary: payload.implicitSummary,
                        timestamp: .now,
                        jumpTarget: payload.defaultJumpTarget,
                        geminiMetadata: payload.defaultGeminiMetadata.isEmpty ? nil : payload.defaultGeminiMetadata
                    )
                )
            )
            send(.response(.acknowledged), to: clientID)

        case .beforeAgent:
            ensureGeminiSessionExists(for: payload)
            synchronizeGeminiJumpTarget(for: payload)
            synchronizeGeminiMetadata(for: payload)
            emit(
                .activityUpdated(
                    SessionActivityUpdated(
                        sessionID: payload.sessionID,
                        summary: payload.implicitSummary,
                        phase: .running,
                        timestamp: .now
                    )
                )
            )
            send(.response(.acknowledged), to: clientID)

        case .afterAgent:
            ensureGeminiSessionExists(for: payload)
            synchronizeGeminiJumpTarget(for: payload)
            synchronizeGeminiMetadata(for: payload)
            emit(
                .sessionCompleted(
                    SessionCompleted(
                        sessionID: payload.sessionID,
                        summary: payload.implicitSummary,
                        timestamp: .now
                    )
                )
            )
            send(.response(.acknowledged), to: clientID)

        case .sessionEnd:
            ensureGeminiSessionExists(for: payload)
            synchronizeGeminiJumpTarget(for: payload)
            synchronizeGeminiMetadata(for: payload)
            emit(
                .sessionCompleted(
                    SessionCompleted(
                        sessionID: payload.sessionID,
                        summary: payload.reason.map { "Gemini CLI session ended: \($0)." } ?? payload.implicitSummary,
                        timestamp: .now,
                        isInterrupt: true,
                        isSessionEnd: true
                    )
                )
            )
            send(.response(.acknowledged), to: clientID)

        case .notification:
            ensureGeminiSessionExists(for: payload)
            synchronizeGeminiJumpTarget(for: payload)
            synchronizeGeminiMetadata(for: payload)

            let currentPhase = localState.session(id: payload.sessionID)?.phase ?? .completed
            emit(
                .activityUpdated(
                    SessionActivityUpdated(
                        sessionID: payload.sessionID,
                        summary: payload.notificationSummary,
                        phase: currentPhase,
                        timestamp: .now
                    )
                )
            )

            send(.response(.acknowledged), to: clientID)

        case .unknown:
            // An event added after this build: nothing to show for it, and
            // the agent mustn't wait on us.
            send(.response(.acknowledged), to: clientID)
        }
    }

    /// Best effort: a usage shape we don't know leaves the last one in place.
    private func writeGeminiUsageCache(_ usage: CodexHookJSONValue) {
        guard let data = try? JSONEncoder().encode(usage) else {
            return
        }
        try? GeminiUsageLoader.cache(data, to: geminiUsageCacheURL)
    }

    private func handleAntigravityHook(_ payload: AntigravityHookPayload, from clientID: UUID) {
        switch payload.hookEventName {
        case .sessionStart:
            emit(
                .sessionStarted(
                    SessionStarted(
                        sessionID: payload.sessionID,
                        title: payload.sessionTitle,
                        tool: .antigravity,
                        origin: .live,
                        initialPhase: .completed,
                        summary: payload.implicitSummary,
                        timestamp: .now,
                        jumpTarget: payload.defaultJumpTarget,
                        antigravityMetadata: payload.defaultAntigravityMetadata.isEmpty ? nil : payload.defaultAntigravityMetadata
                    )
                )
            )
            send(.response(.acknowledged), to: clientID)

        case .beforeAgent:
            ensureAntigravitySessionExists(for: payload)
            synchronizeAntigravityJumpTarget(for: payload)
            synchronizeAntigravityMetadata(for: payload)
            emit(
                .activityUpdated(
                    SessionActivityUpdated(
                        sessionID: payload.sessionID,
                        summary: payload.implicitSummary,
                        phase: .running,
                        timestamp: .now
                    )
                )
            )
            send(.response(.acknowledged), to: clientID)

        case .afterAgent:
            ensureAntigravitySessionExists(for: payload)
            synchronizeAntigravityJumpTarget(for: payload)
            synchronizeAntigravityMetadata(for: payload)
            emit(
                .activityUpdated(
                    SessionActivityUpdated(
                        sessionID: payload.sessionID,
                        summary: payload.implicitSummary,
                        phase: .completed,
                        timestamp: .now
                    )
                )
            )
            send(.response(.acknowledged), to: clientID)

        case .sessionEnd:
            ensureAntigravitySessionExists(for: payload)
            synchronizeAntigravityJumpTarget(for: payload)
            synchronizeAntigravityMetadata(for: payload)
            emit(
                .sessionCompleted(
                    SessionCompleted(
                        sessionID: payload.sessionID,
                        summary: payload.reason.map { "Antigravity session ended: \($0)." } ?? payload.implicitSummary,
                        timestamp: .now,
                        isInterrupt: true,
                        isSessionEnd: true
                    )
                )
            )
            send(.response(.acknowledged), to: clientID)

        case .notification:
            ensureAntigravitySessionExists(for: payload)
            synchronizeAntigravityJumpTarget(for: payload)
            synchronizeAntigravityMetadata(for: payload)

            var currentPhase = localState.session(id: payload.sessionID)?.phase ?? .completed
            var isPermissionRequest = false
            if let type = payload.notificationType {
                switch type {
                case "thinking", "working":
                    currentPhase = .running
                case "permission_request", "attention":
                    currentPhase = .waitingForApproval
                    isPermissionRequest = true
                default:
                    break
                }
            }

            if isPermissionRequest {
                requestApproval(
                    PermissionRequest(
                        title: "Approval Required",
                        summary: payload.message ?? "Antigravity needs approval.",
                        affectedPath: payload.cwd,
                        primaryActionTitle: "Allow",
                        secondaryActionTitle: "Deny"
                    ),
                    sessionID: payload.sessionID,
                    hookEventName: .preToolUse,
                    clientID: clientID
                )
            } else {
                emit(
                    .activityUpdated(
                        SessionActivityUpdated(
                            sessionID: payload.sessionID,
                            summary: payload.notificationSummary,
                            phase: currentPhase,
                            timestamp: .now
                        )
                    )
                )
                send(.response(.acknowledged), to: clientID)
            }

        case .unknown:
            // An event added after this build: nothing to show for it, and
            // the agent mustn't wait on us.
            send(.response(.acknowledged), to: clientID)
        }
    }

    private func ensureAntigravitySessionExists(for payload: AntigravityHookPayload) {
        guard !hasSession(id: payload.sessionID) else {
            return
        }

        emit(
            .sessionStarted(
                SessionStarted(
                    sessionID: payload.sessionID,
                    title: payload.sessionTitle,
                    tool: .antigravity,
                    origin: .live,
                    initialPhase: .running,
                    summary: "Session resumed.",
                    timestamp: .now,
                    jumpTarget: payload.defaultJumpTarget,
                    antigravityMetadata: payload.defaultAntigravityMetadata
                )
            )
        )
    }

    private func synchronizeAntigravityJumpTarget(for payload: AntigravityHookPayload) {
        emit(
            .jumpTargetSynchronized(
                JumpTargetSynchronized(
                    sessionID: payload.sessionID,
                    jumpTarget: payload.defaultJumpTarget,
                    timestamp: Date()
                )
            )
        )
    }

    private func synchronizeAntigravityMetadata(for payload: AntigravityHookPayload) {
        let metadata = payload.defaultAntigravityMetadata
        guard !metadata.isEmpty else {
            return
        }

        emit(
            .antigravitySessionMetadataUpdated(
                AntigravitySessionMetadataUpdated(
                    sessionID: payload.sessionID,
                    antigravityMetadata: metadata,
                    timestamp: .now
                )
            )
        )
    }

    private func ensureGeminiSessionExists(for payload: GeminiHookPayload) {
        guard !hasSession(id: payload.sessionID) else {
            return
        }

        emit(
            .sessionStarted(
                SessionStarted(
                    sessionID: payload.sessionID,
                    title: payload.sessionTitle,
                    tool: .geminiCLI,
                    origin: .live,
                    initialPhase: .completed,
                    summary: payload.hookEventName == .notification ? payload.notificationSummary : payload.implicitSummary,
                    timestamp: .now,
                    jumpTarget: payload.defaultJumpTarget,
                    geminiMetadata: payload.defaultGeminiMetadata.isEmpty ? nil : payload.defaultGeminiMetadata
                )
            )
        )
    }

    private func synchronizeGeminiJumpTarget(for payload: GeminiHookPayload) {
        guard let existingSession = localState.session(id: payload.sessionID) else {
            return
        }

        let jumpTarget = Self.mergeJumpTargetPreservingExistingResolvedFields(
            incoming: payload.defaultJumpTarget,
            existing: existingSession.jumpTarget
        )

        guard existingSession.jumpTarget != jumpTarget else {
            return
        }

        emit(
            .jumpTargetUpdated(
                JumpTargetUpdated(
                    sessionID: payload.sessionID,
                    jumpTarget: jumpTarget,
                    timestamp: .now
                )
            )
        )
    }

    private func synchronizeGeminiMetadata(for payload: GeminiHookPayload) {
        guard let existingSession = localState.session(id: payload.sessionID) else {
            return
        }

        let update = payload.defaultGeminiMetadata
        let merged = GeminiSessionMetadata(
            transcriptPath: update.transcriptPath ?? existingSession.geminiMetadata?.transcriptPath,
            initialUserPrompt: existingSession.geminiMetadata?.initialUserPrompt ?? update.initialUserPrompt ?? update.lastUserPrompt,
            lastUserPrompt: update.lastUserPrompt ?? existingSession.geminiMetadata?.lastUserPrompt,
            lastAssistantMessage: update.lastAssistantMessage ?? existingSession.geminiMetadata?.lastAssistantMessage,
            lastAssistantMessageBody: update.lastAssistantMessageBody ?? existingSession.geminiMetadata?.lastAssistantMessageBody
        )
        guard !merged.isEmpty else {
            return
        }

        guard existingSession.geminiMetadata != merged else {
            return
        }

        emit(
            .geminiSessionMetadataUpdated(
                GeminiSessionMetadataUpdated(
                    sessionID: payload.sessionID,
                    geminiMetadata: merged,
                    timestamp: .now
                )
            )
        )
    }

    private func clearStaleCursorInteractionIfNeeded(for sessionID: String) {
        guard pendingCursorInteractions.removeValue(forKey: sessionID) != nil else {
            return
        }

        emit(
            .actionableStateResolved(
                ActionableStateResolved(
                    sessionID: sessionID,
                    summary: "Approval was handled outside NotchTune.",
                    timestamp: .now
                )
            )
        )
    }

    /// Creates a Cursor session if one does not already exist for the given
    /// conversation, or re-creates it if the previous session was marked as
    /// ended (e.g. after a staleness timeout).
    private func ensureCursorSessionExists(for payload: CursorHookPayload) {
        if let existing = localState.session(id: payload.sessionID), !existing.isSessionEnded {
            return
        }

        emit(
            .sessionStarted(
                SessionStarted(
                    sessionID: payload.sessionID,
                    title: payload.sessionTitle,
                    tool: .cursor,
                    origin: .live,
                    initialPhase: .running,
                    summary: payload.implicitStartSummary,
                    timestamp: .now,
                    jumpTarget: payload.defaultJumpTarget,
                    cursorMetadata: payload.defaultCursorMetadata.isEmpty ? nil : payload.defaultCursorMetadata
                )
            )
        )
    }

    private func synchronizeCursorJumpTarget(for payload: CursorHookPayload) {
        let newTarget = payload.defaultJumpTarget
        guard let existing = localState.session(id: payload.sessionID)?.jumpTarget,
              existing != newTarget else {
            return
        }

        emit(
            .jumpTargetUpdated(
                JumpTargetUpdated(
                    sessionID: payload.sessionID,
                    jumpTarget: newTarget,
                    timestamp: .now
                )
            )
        )
    }

    private func synchronizeCursorMetadata(for payload: CursorHookPayload) {
        let existing = localState.session(id: payload.sessionID)?.cursorMetadata
        let update = payload.defaultCursorMetadata
        let clearToolState = payload.hookEventName == .stop

        let resolvedTranscriptPath = update.transcriptPath ?? existing?.transcriptPath

        var initialPrompt = existing?.initialUserPrompt ?? update.initialUserPrompt
        if initialPrompt == nil, let transcriptPath = resolvedTranscriptPath,
           AgentTranscriptAccess.cursor.permits(transcriptPath) {
            initialPrompt = CursorTranscriptReader.initialUserPrompt(at: transcriptPath)
        }

        let merged = CursorSessionMetadata(
            conversationId: update.conversationId ?? existing?.conversationId,
            generationId: update.generationId ?? existing?.generationId,
            workspaceRoots: update.workspaceRoots ?? existing?.workspaceRoots,
            initialUserPrompt: initialPrompt,
            lastUserPrompt: update.lastUserPrompt ?? existing?.lastUserPrompt ?? initialPrompt,
            lastAssistantMessage: update.lastAssistantMessage ?? existing?.lastAssistantMessage,
            currentTool: clearToolState ? nil : (update.currentTool ?? existing?.currentTool),
            currentToolInputPreview: clearToolState ? nil : (update.currentToolInputPreview ?? existing?.currentToolInputPreview),
            currentCommandPreview: clearToolState ? nil : (update.currentCommandPreview ?? existing?.currentCommandPreview),
            model: update.model ?? existing?.model,
            transcriptPath: resolvedTranscriptPath
        )

        guard existing != merged else { return }

        emit(
            .cursorSessionMetadataUpdated(
                CursorSessionMetadataUpdated(
                    sessionID: payload.sessionID,
                    cursorMetadata: merged,
                    timestamp: .now
                )
            )
        )
    }

    private func clearStaleOpenCodeInteractionIfNeeded(for sessionID: String) {
        guard let settled = pendingOpenCodeInteractions.removeValue(forKey: sessionID) else {
            return
        }

        // The plugin lives as long as OpenCode does, so nothing else would
        // end its wait.
        release(clientID: settled.clientID, requestID: settled.requestID)

        emit(
            .actionableStateResolved(
                ActionableStateResolved(
                    sessionID: sessionID,
                    summary: "Approval was handled outside NotchTune.",
                    timestamp: .now
                )
            )
        )
    }

    private func ensureOpenCodeSessionExists(for payload: OpenCodeHookPayload) {
        guard !hasSession(id: payload.sessionID) else {
            return
        }

        emit(
            .sessionStarted(
                SessionStarted(
                    sessionID: payload.sessionID,
                    title: payload.sessionTitle,
                    tool: .openCode,
                    origin: .live,
                    initialPhase: .running,
                    summary: payload.implicitStartSummary,
                    timestamp: .now,
                    jumpTarget: payload.defaultJumpTarget,
                    openCodeMetadata: payload.defaultOpenCodeMetadata.isEmpty ? nil : payload.defaultOpenCodeMetadata
                )
            )
        )
    }

    private func synchronizeOpenCodeJumpTarget(for payload: OpenCodeHookPayload) {
        guard let existingSession = localState.session(id: payload.sessionID) else {
            return
        }

        var jumpTarget = payload.defaultJumpTarget

        if jumpTarget.terminalSessionID == nil,
           let existingID = existingSession.jumpTarget?.terminalSessionID,
           !existingID.isEmpty {
            jumpTarget.terminalSessionID = existingID
        }

        guard existingSession.jumpTarget != jumpTarget else {
            return
        }

        emit(
            .jumpTargetUpdated(
                JumpTargetUpdated(
                    sessionID: payload.sessionID,
                    jumpTarget: jumpTarget,
                    timestamp: .now
                )
            )
        )
    }

    private func synchronizeOpenCodeMetadata(for payload: OpenCodeHookPayload) {
        guard let existingSession = localState.session(id: payload.sessionID) else {
            return
        }

        let mergedMetadata = mergedOpenCodeMetadata(
            existing: existingSession.openCodeMetadata,
            update: payload.defaultOpenCodeMetadata,
            hookEventName: payload.hookEventName
        )
        guard !mergedMetadata.isEmpty else {
            return
        }

        guard existingSession.openCodeMetadata != mergedMetadata else {
            return
        }

        emit(
            .openCodeSessionMetadataUpdated(
                OpenCodeSessionMetadataUpdated(
                    sessionID: payload.sessionID,
                    openCodeMetadata: mergedMetadata,
                    timestamp: .now
                )
            )
        )
    }

    private func mergedOpenCodeMetadata(
        existing: OpenCodeSessionMetadata?,
        update: OpenCodeSessionMetadata,
        hookEventName: OpenCodeHookEventName
    ) -> OpenCodeSessionMetadata {
        OpenCodeSessionMetadata(
            initialUserPrompt: existing?.initialUserPrompt ?? update.initialUserPrompt ?? update.lastUserPrompt,
            lastUserPrompt: update.lastUserPrompt ?? existing?.lastUserPrompt,
            lastAssistantMessage: update.lastAssistantMessage ?? existing?.lastAssistantMessage,
            currentTool: mergedOpenCodeCurrentTool(
                existing: existing?.currentTool,
                update: update.currentTool,
                hookEventName: hookEventName
            ),
            currentToolInputPreview: mergedOpenCodeCurrentToolInputPreview(
                existing: existing?.currentToolInputPreview,
                update: update.currentToolInputPreview,
                hookEventName: hookEventName
            ),
            model: update.model ?? existing?.model
        )
    }

    private func mergedOpenCodeCurrentTool(
        existing: String?,
        update: String?,
        hookEventName: OpenCodeHookEventName
    ) -> String? {
        if let update {
            return update
        }

        switch hookEventName {
        case .postToolUse, .stop, .sessionEnd:
            return nil
        case .sessionStart, .userPromptSubmit, .preToolUse, .permissionRequest, .questionAsked:
            return existing
        }
    }

    private func mergedOpenCodeCurrentToolInputPreview(
        existing: String?,
        update: String?,
        hookEventName: OpenCodeHookEventName
    ) -> String? {
        if let update {
            return update
        }

        switch hookEventName {
        case .postToolUse, .stop, .sessionEnd:
            return nil
        case .sessionStart, .userPromptSubmit, .preToolUse, .permissionRequest, .questionAsked:
            return existing
        }
    }

    private func requestApproval(
        _ request: PermissionRequest,
        sessionID: String,
        hookEventName: CodexHookEventName,
        clientID: UUID
    ) {
        emit(.permissionRequested(PermissionRequested(sessionID: sessionID, request: request, timestamp: .now)))
        let approval = PendingApproval(clientID: clientID, requestID: request.id, hookEventName: hookEventName)
        if let replaced = pendingApprovals.updateValue(approval, forKey: sessionID) {
            release(clientID: replaced.clientID, requestID: replaced.requestID)
        }
    }

    private func waitForAnswer(_ interaction: PendingOpenCodeInteraction, sessionID: String) {
        if let replaced = pendingOpenCodeInteractions.updateValue(interaction, forKey: sessionID) {
            release(clientID: replaced.clientID, requestID: replaced.requestID)
        }
    }

    /// A session shows one request. The one it replaces has nowhere left to
    /// be answered but the agent itself, so its hook stops waiting.
    private func release(clientID: UUID, requestID: UUID) {
        replacedRequestIDs.insert(requestID)
        send(.response(.acknowledged), to: clientID)
    }

    private func resolvePendingOpenCodeInteraction(
        sessionID: String,
        resolution: PermissionResolution
    ) {
        guard let pendingInteraction = pendingOpenCodeInteractions.removeValue(forKey: sessionID) else {
            return
        }

        let directive: OpenCodeHookDirective
        let summary: String
        let phase: SessionPhase

        switch (pendingInteraction.kind, resolution) {
        case let (.permission(payload), .allowOnce):
            directive = .allow
            summary = payload.toolName.map { "Permission approved for \($0)." } ?? "Permission approved."
            phase = .running

        case let (.permission(_), .deny(message, _)):
            directive = .deny(reason: message ?? "Permission denied in NotchTune.")
            summary = message ?? "Permission denied in NotchTune."
            phase = .completed

        case (.question, .allowOnce):
            directive = .allow
            summary = "OpenCode's question was answered."
            phase = .running

        case let (.question(_), .deny(message, _)):
            directive = .deny(reason: message ?? "Declined to answer.")
            summary = message ?? "Declined to answer."
            phase = .completed
        }

        emit(
            phase == .completed
                ? .sessionCompleted(
                    SessionCompleted(
                        sessionID: sessionID,
                        summary: summary,
                        timestamp: .now
                    )
                )
                : .activityUpdated(
                    SessionActivityUpdated(
                        sessionID: sessionID,
                        summary: summary,
                        phase: phase,
                        timestamp: .now
                    )
                )
        )

        send(.response(.openCodeHookDirective(directive)), to: pendingInteraction.clientID)
    }

    private func resolvePendingOpenCodeQuestion(
        sessionID: String,
        response: QuestionPromptResponse
    ) {
        guard let pendingInteraction = pendingOpenCodeInteractions.removeValue(forKey: sessionID) else {
            return
        }

        let answerText = response.rawAnswer ?? response.displaySummary
        let summary = answerText.isEmpty
            ? "Answered OpenCode's question."
            : "Answered: \(answerText)"

        emit(
            .activityUpdated(
                SessionActivityUpdated(
                    sessionID: sessionID,
                    summary: summary,
                    phase: .running,
                    timestamp: .now
                )
            )
        )

        var answers: [[String]]?
        if case let .question(payload) = pendingInteraction.kind {
            answers = payload.answerLists(from: response)
        }
        send(
            .response(.openCodeHookDirective(.answer(text: answerText, answers: answers))),
            to: pendingInteraction.clientID
        )
    }

    /// The turn started or ended, so no call in it can still be waiting.
    private func clearStaleClaudeInteractionIfNeeded(for sessionID: String) {
        guard pendingClaudeInteractions.removeValue(forKey: sessionID) != nil else {
            return
        }

        emit(
            .actionableStateResolved(
                ActionableStateResolved(
                    sessionID: sessionID,
                    summary: "Approval was handled outside NotchTune.",
                    timestamp: .now
                )
            )
        )
    }

    /// A tool call finished: only its own request is settled. A parallel
    /// call in the same session is still blocking its hook.
    private func clearStaleClaudeInteraction(matching payload: ClaudeHookPayload) {
        let sessionID = payload.sessionID
        guard let index = pendingClaudeInteractions[sessionID]?.firstIndex(where: { $0.isSameToolCall(as: payload) }) else {
            return
        }

        removeClaudeInteraction(at: index, sessionID: sessionID)
        guard index == 0 else { return }
        settleClaudeRequestOnScreen(sessionID: sessionID, summary: "Approval was handled outside NotchTune.")
    }

    private func enqueueClaudeInteraction(_ interaction: PendingClaudeInteraction, sessionID: String) {
        let isFirst = pendingClaudeInteractions[sessionID] == nil
        pendingClaudeInteractions[sessionID, default: []].append(interaction)
        if isFirst {
            presentClaudeInteraction(interaction, sessionID: sessionID)
        }
    }

    private func presentClaudeInteraction(_ interaction: PendingClaudeInteraction, sessionID: String) {
        switch interaction.kind {
        case let .permission(_, request):
            emit(.permissionRequested(PermissionRequested(sessionID: sessionID, request: request, timestamp: .now)))
        case let .question(_, prompt):
            emit(.questionAsked(QuestionAsked(sessionID: sessionID, prompt: prompt, timestamp: .now)))
        }
    }

    private func removeClaudeInteraction(at index: Int, sessionID: String) {
        pendingClaudeInteractions[sessionID]?.remove(at: index)
        if pendingClaudeInteractions[sessionID]?.isEmpty == true {
            pendingClaudeInteractions[sessionID] = nil
        }
    }

    /// The request a session was showing is gone: the next one takes its
    /// place, or the session is free again.
    private func settleClaudeRequestOnScreen(sessionID: String, summary: String) {
        if let next = pendingClaudeInteractions[sessionID]?.first {
            presentClaudeInteraction(next, sessionID: sessionID)
            return
        }

        emit(
            .actionableStateResolved(
                ActionableStateResolved(
                    sessionID: sessionID,
                    summary: summary,
                    timestamp: .now
                )
            )
        )
    }

    /// Where `requestID` sits in the session's queue. No id means the request
    /// on screen; an id that isn't here was settled while the answer travelled.
    private func claudeInteractionIndex(sessionID: String, requestID: UUID?) -> Int? {
        guard let requestID else {
            return pendingClaudeInteractions[sessionID]?.indices.first
        }
        return pendingClaudeInteractions[sessionID]?.firstIndex { $0.requestID == requestID }
    }

    private func ensureSessionExists(for payload: CodexHookPayload) {
        guard !hasSession(id: payload.sessionID) else {
            return
        }

        emit(
            .sessionStarted(
                SessionStarted(
                    sessionID: payload.sessionID,
                    title: payload.sessionTitle,
                    tool: .codex,
                    origin: .live,
                    summary: payload.implicitStartSummary,
                    timestamp: .now,
                    jumpTarget: payload.defaultJumpTarget,
                    codexMetadata: payload.defaultCodexMetadata.isEmpty ? nil : payload.defaultCodexMetadata
                )
            )
        )
    }

    private func synchronizeJumpTarget(for payload: CodexHookPayload) {
        guard let existingSession = localState.session(id: payload.sessionID) else {
            return
        }

        let jumpTarget = Self.mergeJumpTargetPreservingExistingResolvedFields(
            incoming: payload.defaultJumpTarget,
            existing: existingSession.jumpTarget
        )

        guard existingSession.jumpTarget != jumpTarget else {
            return
        }

        emit(
            .jumpTargetUpdated(
                JumpTargetUpdated(
                    sessionID: payload.sessionID,
                    jumpTarget: jumpTarget,
                    timestamp: .now
                )
            )
        )
    }

    private func synchronizeCodexMetadata(for payload: CodexHookPayload) {
        guard let existingSession = localState.session(id: payload.sessionID) else {
            return
        }

        let mergedMetadata = mergedCodexMetadata(
            existing: existingSession.codexMetadata,
            update: payload.defaultCodexMetadata,
            hookEventName: payload.hookEventName
        )
        guard !mergedMetadata.isEmpty else {
            return
        }

        guard existingSession.codexMetadata != mergedMetadata else {
            return
        }

        emit(
            .sessionMetadataUpdated(
                SessionMetadataUpdated(
                    sessionID: payload.sessionID,
                    codexMetadata: mergedMetadata,
                    timestamp: .now
                )
            )
        )
    }

    private func ensureClaudeSessionExists(for payload: ClaudeHookPayload) {
        guard !hasSession(id: payload.sessionID) else {
            return
        }

        emit(
            .sessionStarted(
                SessionStarted(
                    sessionID: payload.sessionID,
                    title: payload.sessionTitle,
                    tool: payload.resolvedAgentTool,
                    origin: .live,
                    initialPhase: .completed,
                    summary: payload.implicitStartSummary,
                    timestamp: .now,
                    jumpTarget: payload.defaultJumpTarget,
                    claudeMetadata: payload.defaultClaudeMetadata.isEmpty ? nil : payload.defaultClaudeMetadata,
                    isRemote: payload.remote == true
                )
            )
        )
    }

    /// Merges an incoming jumpTarget with the session's existing one so
    /// that expensive-to-resolve fields are not silently cleared by a
    /// later hook that failed to re-resolve them.
    ///
    /// Two fields fall into this category:
    ///
    /// 1. `terminalSessionID` — only SessionStart hooks actually query
    ///    Ghostty's focused-terminal locator (subsequent hooks leave it
    ///    nil to avoid stamping the wrong terminal if the user has
    ///    since switched tabs). Without preservation, every non-start
    ///    hook would overwrite a correctly-resolved session id with
    ///    nil. Preservation has been in place since the Ghostty jump
    ///    feature landed.
    ///
    /// 2. `warpPaneUUID` — resolved via a SQLite + process-tree walk
    ///    at hook time. Legitimate transient failures (pgrep race,
    ///    SQLite lock contention, Warp mid-startup) make the resolver
    ///    return nil. Without preservation, the first such transient
    ///    failure after a successful resolve would permanently drop
    ///    the mapping for the rest of the session, demoting precision
    ///    jump to bare activation until the NEXT lucky hook.
    ///
    /// Both are "resolved fields": the hook either succeeds at
    /// finding them or reports nil. nil does NOT mean "absence is the
    /// ground truth" — it means "this invocation could not determine
    /// the value, prefer the last known good one".
    static func mergeJumpTargetPreservingExistingResolvedFields(
        incoming: JumpTarget,
        existing: JumpTarget?
    ) -> JumpTarget {
        var merged = incoming
        if merged.terminalSessionID == nil,
           let existingID = existing?.terminalSessionID,
           !existingID.isEmpty {
            merged.terminalSessionID = existingID
        }
        if merged.warpPaneUUID == nil,
           let existingUUID = existing?.warpPaneUUID,
           !existingUUID.isEmpty {
            merged.warpPaneUUID = existingUUID
        }
        return merged
    }

    private func synchronizeClaudeJumpTarget(for payload: ClaudeHookPayload) {
        guard let existingSession = localState.session(id: payload.sessionID) else {
            return
        }

        let jumpTarget = Self.mergeJumpTargetPreservingExistingResolvedFields(
            incoming: payload.defaultJumpTarget,
            existing: existingSession.jumpTarget
        )

        guard existingSession.jumpTarget != jumpTarget else {
            return
        }

        emit(
            .jumpTargetUpdated(
                JumpTargetUpdated(
                    sessionID: payload.sessionID,
                    jumpTarget: jumpTarget,
                    timestamp: .now
                )
            )
        )
    }

    private func synchronizeClaudeMetadata(for payload: ClaudeHookPayload) {
        guard let existingSession = localState.session(id: payload.sessionID) else {
            return
        }

        let mergedMetadata = mergedClaudeMetadata(
            existing: existingSession.claudeMetadata,
            update: payload.defaultClaudeMetadata,
            hookEventName: payload.hookEventName
        )
        guard !mergedMetadata.isEmpty else {
            return
        }

        guard existingSession.claudeMetadata != mergedMetadata else {
            return
        }

        emit(
            .claudeSessionMetadataUpdated(
                ClaudeSessionMetadataUpdated(
                    sessionID: payload.sessionID,
                    claudeMetadata: mergedMetadata,
                    timestamp: .now
                )
            )
        )
    }

    private func mergedCodexMetadata(
        existing: CodexSessionMetadata?,
        update: CodexSessionMetadata,
        hookEventName: CodexHookEventName
    ) -> CodexSessionMetadata {
        CodexSessionMetadata(
            transcriptPath: update.transcriptPath ?? existing?.transcriptPath,
            initialUserPrompt: existing?.initialUserPrompt ?? update.initialUserPrompt ?? update.lastUserPrompt,
            lastUserPrompt: update.lastUserPrompt ?? existing?.lastUserPrompt,
            lastAssistantMessage: update.lastAssistantMessage ?? existing?.lastAssistantMessage,
            currentTool: mergedCurrentTool(
                existing: existing?.currentTool,
                update: update.currentTool,
                hookEventName: hookEventName
            ),
            currentCommandPreview: mergedCurrentCommandPreview(
                existing: existing?.currentCommandPreview,
                update: update.currentCommandPreview,
                hookEventName: hookEventName
            )
        )
    }

    private func mergedCurrentTool(
        existing: String?,
        update: String?,
        hookEventName: CodexHookEventName
    ) -> String? {
        if let update {
            return update
        }

        switch hookEventName {
        case .userPromptSubmit, .postToolUse, .stop:
            return nil
        case .sessionStart, .preToolUse, .permissionRequest, .unknown:
            return existing
        }
    }

    private func mergedClaudeMetadata(
        existing: ClaudeSessionMetadata?,
        update: ClaudeSessionMetadata,
        hookEventName: ClaudeHookEventName
    ) -> ClaudeSessionMetadata {
        ClaudeSessionMetadata(
            transcriptPath: update.transcriptPath ?? existing?.transcriptPath,
            initialUserPrompt: existing?.initialUserPrompt ?? update.initialUserPrompt ?? update.lastUserPrompt,
            lastUserPrompt: update.lastUserPrompt ?? existing?.lastUserPrompt,
            lastAssistantMessage: update.lastAssistantMessage ?? existing?.lastAssistantMessage,
            currentTool: mergedClaudeCurrentTool(
                existing: existing?.currentTool,
                update: update.currentTool,
                hookEventName: hookEventName
            ),
            currentToolInputPreview: mergedClaudeCurrentToolInputPreview(
                existing: existing?.currentToolInputPreview,
                update: update.currentToolInputPreview,
                hookEventName: hookEventName
            ),
            model: update.model ?? existing?.model,
            startupSource: update.startupSource ?? existing?.startupSource,
            permissionMode: update.permissionMode ?? existing?.permissionMode,
            agentID: hookEventName.isSubagentLifecycle
                ? existing?.agentID
                : update.agentID ?? existing?.agentID,
            agentType: hookEventName.isSubagentLifecycle
                ? existing?.agentType
                : update.agentType ?? existing?.agentType,
            worktreeBranch: update.worktreeBranch ?? existing?.worktreeBranch,
            activeSubagents: existing?.activeSubagents ?? [],
            activeTasks: existing?.activeTasks ?? []
        )
    }

    private func addSubagent(_ subagent: ClaudeSubagentInfo, toSession sessionID: String) {
        guard var metadata = localState.session(id: sessionID)?.claudeMetadata else {
            return
        }

        metadata.activeSubagents.removeAll { $0.agentID == subagent.agentID }
        metadata.activeSubagents.append(subagent)

        emit(
            .claudeSessionMetadataUpdated(
                ClaudeSessionMetadataUpdated(
                    sessionID: sessionID,
                    claudeMetadata: metadata,
                    timestamp: .now
                )
            )
        )
    }

    private func removeSubagent(agentID: String, fromSession sessionID: String) {
        guard var metadata = localState.session(id: sessionID)?.claudeMetadata else {
            return
        }

        let previousCount = metadata.activeSubagents.count
        metadata.activeSubagents.removeAll { $0.agentID == agentID }
        guard metadata.activeSubagents.count != previousCount else {
            return
        }

        emit(
            .claudeSessionMetadataUpdated(
                ClaudeSessionMetadataUpdated(
                    sessionID: sessionID,
                    claudeMetadata: metadata,
                    timestamp: .now
                )
            )
        )
    }

    /// Removes subagents that have been inactive for too long.
    /// Called on each hook event from the parent session as a fallback
    /// in case `SubagentStop` was never received (e.g. hook connection dropped).
    /// Measured from the subagent's LAST hook event, so a long-running agent
    /// that keeps calling tools is never dropped while it works.
    static let subagentStaleTimeout: TimeInterval = 10 * 60
    static let subagentHeartbeatInterval: TimeInterval = 15

    private func cleanUpStaleSubagents(forSession sessionID: String) {
        guard var metadata = localState.session(id: sessionID)?.claudeMetadata,
              !metadata.activeSubagents.isEmpty else {
            return
        }

        let now = Date.now
        let isStale: (ClaudeSubagentInfo) -> Bool = { sub in
            guard let lastSeen = sub.lastActivityAt ?? sub.startedAt else { return false }
            return now.timeIntervalSince(lastSeen) > Self.subagentStaleTimeout
        }
        let stale = metadata.activeSubagents.filter(isStale)
        guard !stale.isEmpty else { return }
        metadata.activeSubagents.removeAll(where: isStale)
        // The work ended when they were last heard from, not now (up to the
        // stale timeout later): that's what the turn's duration should say.
        let workEnded = (stale.compactMap { $0.lastActivityAt ?? $0.startedAt }
            + [taskActivity.lastActivity(sessionID: sessionID)].compactMap { $0 }).max()
        defer { completeDeferredClaudeTurnIfIdle(sessionID: sessionID, finishedAt: workEnded ?? now) }

        emit(
            .claudeSessionMetadataUpdated(
                ClaudeSessionMetadataUpdated(
                    sessionID: sessionID,
                    claudeMetadata: metadata,
                    timestamp: .now
                )
            )
        )
    }

    // MARK: - Subagent liveness

    struct DeferredClaudeCompletion: Sendable {
        let summary: String
        let isInterrupt: Bool?
    }

    /// A subagent's own hook event (tool use etc.): register / refresh it on
    /// the parent session, mirror what it is doing, and keep the parent live.
    /// A finished (or failed) tool call, main agent or subagent, toward the
    /// turn's `TaskSummary`.
    private func recordClaudeToolUse(_ payload: ClaudeHookPayload) {
        let outcome: TaskActivityTracker.ToolOutcome
        switch payload.hookEventName {
        case .postToolUse: outcome = .succeeded
        // An interrupt isn't a failure: the run's result is just unknown.
        case .postToolUseFailure: outcome = payload.isInterrupt == true ? .interrupted : .failed
        default: return
        }
        taskActivity.recordToolUse(
            sessionID: payload.sessionID,
            toolName: payload.toolName,
            input: payload.toolInput,
            response: payload.hookEventName == .postToolUse ? payload.toolResponse : nil,
            outcome: outcome,
            // Claude Code's install hooks PostToolUseFailure, so a plain
            // stdout/stderr result passed; other sources may not report failures.
            infersSuccessFromOutput: payload.resolvedAgentTool == .claudeCode,
            at: .now
        )
    }

    private func noteClaudeSubagentActivity(_ payload: ClaudeHookPayload, agentID: String) {
        // A straggler after SubagentStop must not resurrect the agent.
        guard stoppedClaudeSubagents[agentID] == nil else { return }
        ensureClaudeSessionExists(for: payload)
        // Nor may one in flight when Claude Code quit reopen the session
        // (a resume sends SessionStart first, which clears the flag).
        guard let session = localState.session(id: payload.sessionID),
              !session.isSessionEnded else { return }

        let now = Date.now
        var metadata = session.claudeMetadata ?? ClaudeSessionMetadata()
        if let index = metadata.activeSubagents.firstIndex(where: { $0.agentID == agentID }) {
            // Coarse heartbeat: staleness is judged in minutes, so refreshing
            // it on every tool event would only churn metadata updates (and
            // UI invalidations) while a busy subagent works.
            let lastSeen = metadata.activeSubagents[index].lastActivityAt ?? .distantPast
            if now.timeIntervalSince(lastSeen) >= Self.subagentHeartbeatInterval {
                metadata.activeSubagents[index].lastActivityAt = now
            }
            if metadata.activeSubagents[index].agentType == nil {
                metadata.activeSubagents[index].agentType = payload.agentType
            }
        } else {
            metadata.activeSubagents.append(
                ClaudeSubagentInfo(
                    agentID: agentID,
                    agentType: payload.agentType,
                    taskDescription: pendingAgentDescriptions.removeValue(forKey: payload.sessionID),
                    startedAt: now,
                    lastActivityAt: now
                )
            )
        }

        // Show what the subagent is doing as the session's current tool.
        if payload.hookEventName == .preToolUse {
            let update = payload.defaultClaudeMetadata
            if let tool = update.currentTool {
                metadata.currentTool = tool
                metadata.currentToolInputPreview = update.currentToolInputPreview
            }
        }

        if metadata != session.claudeMetadata {
            emit(
                .claudeSessionMetadataUpdated(
                    ClaudeSessionMetadataUpdated(
                        sessionID: payload.sessionID,
                        claudeMetadata: metadata,
                        timestamp: now
                    )
                )
            )
        }

        // Activity after the session already finished (a background agent the
        // Stop didn't know about): wake it, and re-deliver the completion
        // when the agents are done instead of leaving it running forever.
        if session.phase == .completed, deferredClaudeCompletions[payload.sessionID] == nil {
            deferredClaudeCompletions[payload.sessionID] = DeferredClaudeCompletion(
                summary: metadata.lastAssistantMessage ?? session.summary,
                isInterrupt: nil
            )
        }

        // Keep the parent live (never override a pending approval/question).
        if !session.phase.requiresAttention {
            emitBackgroundAgentsActivity(sessionID: payload.sessionID)
        }
        if deferredClaudeCompletions[payload.sessionID] != nil {
            scheduleSubagentSweep(for: payload.sessionID)
        }
    }

    /// `Agent` launched with `run_in_background` returns at once with
    /// `status: async_launched` and the agent's id — register it as a
    /// background subagent right away (SubagentStart isn't reliably sent).
    private func registerLaunchedBackgroundAgent(_ payload: ClaudeHookPayload) {
        guard payload.toolName == "Agent" || payload.toolName == "Task",
              case let .object(response) = payload.toolResponse,
              case let .string(status) = response["status"],
              status == "async_launched",
              case let .string(agentID) = response["agentId"],
              !agentID.isEmpty,
              stoppedClaudeSubagents[agentID] == nil,
              var metadata = localState.session(id: payload.sessionID)?.claudeMetadata
                ?? (hasSession(id: payload.sessionID) ? ClaudeSessionMetadata() : nil) else {
            return
        }

        var description: String?
        if case let .string(text) = response["description"] { description = text }
        var agentType: String?
        if case let .object(input) = payload.toolInput, case let .string(type) = input["subagent_type"] {
            agentType = type
        }

        let now = Date.now
        if let index = metadata.activeSubagents.firstIndex(where: { $0.agentID == agentID }) {
            metadata.activeSubagents[index].isBackground = true
            metadata.activeSubagents[index].lastActivityAt = now
        } else {
            metadata.activeSubagents.append(
                ClaudeSubagentInfo(
                    agentID: agentID,
                    agentType: agentType,
                    taskDescription: description,
                    startedAt: now,
                    lastActivityAt: now,
                    isBackground: true
                )
            )
        }
        pendingAgentDescriptions.removeValue(forKey: payload.sessionID)
        emit(
            .claudeSessionMetadataUpdated(
                ClaudeSessionMetadataUpdated(
                    sessionID: payload.sessionID,
                    claudeMetadata: metadata,
                    timestamp: now
                )
            )
        )
    }

    /// Brings `activeSubagents` in line with `background_tasks` when the
    /// payload carries it (it lists background work only): listed running
    /// subagents are kept / added as background, background ones no longer
    /// listed are dropped. Foreground entries are left alone. Returns the
    /// subagents still active afterwards.
    @discardableResult
    private func reconcileBackgroundSubagents(_ payload: ClaudeHookPayload, excluding excludedID: String?) -> [ClaudeSubagentInfo] {
        guard var metadata = localState.session(id: payload.sessionID)?.claudeMetadata else {
            return []
        }
        guard let tasks = payload.backgroundTasks else {
            return metadata.activeSubagents
        }

        let now = Date.now
        let running = tasks.filter {
            $0.isRunningSubagent && $0.id != excludedID && stoppedClaudeSubagents[$0.id] == nil
        }
        let runningIDs = Set(running.map(\.id))
        var next = metadata.activeSubagents.filter { sub in
            sub.isBackground == true ? runningIDs.contains(sub.agentID) : true
        }
        for index in next.indices where runningIDs.contains(next[index].agentID) {
            next[index].isBackground = true
        }
        for task in running where !next.contains(where: { $0.agentID == task.id }) {
            next.append(
                ClaudeSubagentInfo(
                    agentID: task.id,
                    agentType: task.agentType,
                    taskDescription: task.description,
                    startedAt: now,
                    lastActivityAt: now,
                    isBackground: true
                )
            )
        }

        if next != metadata.activeSubagents {
            metadata.activeSubagents = next
            emit(
                .claudeSessionMetadataUpdated(
                    ClaudeSessionMetadataUpdated(
                        sessionID: payload.sessionID,
                        claudeMetadata: metadata,
                        timestamp: now
                    )
                )
            )
        }
        return next
    }

    /// At the main turn's Stop: if background subagents are still running,
    /// hold the completion, keep only the background subagents (foreground
    /// ones can't outlive the turn) and keep the session live. Returns true
    /// when the completion was deferred.
    private func deferCompletionForBackgroundSubagents(_ payload: ClaudeHookPayload, summary: String) -> Bool {
        let sessionID = payload.sessionID
        // Foreground subagents can't outlive the turn; background ones can.
        let remaining = reconcileBackgroundSubagents(payload, excluding: nil)
            .filter { $0.isBackground == true }

        guard !remaining.isEmpty,
              var metadata = localState.session(id: sessionID)?.claudeMetadata else {
            deferredClaudeCompletions.removeValue(forKey: sessionID)
            return false
        }

        if metadata.activeSubagents != remaining {
            metadata.activeSubagents = remaining
            emit(
                .claudeSessionMetadataUpdated(
                    ClaudeSessionMetadataUpdated(
                        sessionID: sessionID,
                        claudeMetadata: metadata,
                        timestamp: .now
                    )
                )
            )
        }

        deferredClaudeCompletions[sessionID] = DeferredClaudeCompletion(summary: summary, isInterrupt: payload.isInterrupt)
        emitBackgroundAgentsActivity(sessionID: sessionID)
        scheduleSubagentSweep(for: sessionID)
        return true
    }

    /// Delivers a held completion once no subagents remain. Returns true if
    /// it completed the session.
    @discardableResult
    private func completeDeferredClaudeTurnIfIdle(sessionID: String, finishedAt: Date = .now) -> Bool {
        guard let deferred = deferredClaudeCompletions[sessionID] else { return false }
        let active = localState.session(id: sessionID)?.claudeMetadata?.activeSubagents ?? []
        guard active.isEmpty else { return false }

        deferredClaudeCompletions.removeValue(forKey: sessionID)
        // Drop the tool mirrored from the subagents, as the main turn's Stop
        // did for its own; it would otherwise headline the next turn.
        if var metadata = localState.session(id: sessionID)?.claudeMetadata,
           metadata.currentTool != nil || metadata.currentToolInputPreview != nil {
            metadata.currentTool = nil
            metadata.currentToolInputPreview = nil
            emit(
                .claudeSessionMetadataUpdated(
                    ClaudeSessionMetadataUpdated(
                        sessionID: sessionID,
                        claudeMetadata: metadata,
                        timestamp: .now
                    )
                )
            )
        }
        emit(
            .sessionCompleted(
                SessionCompleted(
                    sessionID: sessionID,
                    summary: deferred.summary,
                    timestamp: .now,
                    isInterrupt: deferred.isInterrupt,
                    // Timed to the last background agent: that's when the turn's work ended.
                    taskSummary: taskActivity.summary(sessionID: sessionID, finishedAt: finishedAt)
                )
            )
        )
        return true
    }

    /// "Explore agent working" / "3 agents working", phase running.
    private func emitBackgroundAgentsActivity(sessionID: String) {
        guard let session = localState.session(id: sessionID) else { return }
        let active = session.claudeMetadata?.activeSubagents ?? []
        let summary: String
        switch active.count {
        case 0: summary = session.summary
        case 1: summary = "\(active[0].agentType.map { "\($0) agent" } ?? "Subagent") working"
        default: summary = "\(active.count) agents working"
        }
        guard session.phase != .running || session.summary != summary else { return }
        emit(
            .activityUpdated(
                SessionActivityUpdated(
                    sessionID: sessionID,
                    summary: summary,
                    phase: .running,
                    timestamp: .now
                )
            )
        )
    }

    /// While a completion is held, re-check periodically so an agent that
    /// died without SubagentStop can't keep the session live forever.
    private func scheduleSubagentSweep(for sessionID: String) {
        guard !scheduledSubagentSweeps.contains(sessionID) else { return }
        scheduledSubagentSweeps.insert(sessionID)
        queue.asyncAfter(deadline: .now() + 60) { [weak self] in
            guard let self else { return }
            self.scheduledSubagentSweeps.remove(sessionID)
            self.pruneStoppedSubagents()
            guard self.deferredClaudeCompletions[sessionID] != nil else { return }
            self.cleanUpStaleSubagents(forSession: sessionID)
            if !self.completeDeferredClaudeTurnIfIdle(sessionID: sessionID) {
                self.scheduleSubagentSweep(for: sessionID)
            }
        }
    }

    private func pruneStoppedSubagents() {
        let cutoff = Date.now.addingTimeInterval(-30 * 60)
        stoppedClaudeSubagents = stoppedClaudeSubagents.filter { $0.value > cutoff }
    }

    /// Drops cached preToolUse/Agent/TaskCreate context for a session.
    ///
    /// Normal pre→post pairs self-clean at `postToolUse`. When Claude
    /// is interrupted between pre and post (Ctrl-C, crash, network drop)
    /// the entries would otherwise pin large `toolInput` payloads in
    /// memory until the app restarts. Called on `.stop` / `.stopFailure`
    /// / `.sessionEnd`, by which point any in-flight tool for this
    /// session is provably dead.
    private func dropPendingClaudeContexts(forSession sessionID: String) {
        pendingClaudeToolContexts = pendingClaudeToolContexts.filter { _, context in
            context.sessionID != sessionID
        }
        pendingTaskCreations = pendingTaskCreations.filter { _, pending in
            pending.sessionID != sessionID
        }
        pendingAgentDescriptions.removeValue(forKey: sessionID)
    }

    struct PendingClaudeStateSnapshot: Sendable, Equatable {
        let toolContextCount: Int
        let agentDescriptionCount: Int
        let taskCreationCount: Int

        var totalCount: Int {
            toolContextCount + agentDescriptionCount + taskCreationCount
        }
    }

    /// Test-only accessor for verifying pending-context cleanup. Goes
    /// through the bridge's serial queue so the read is consistent.
    func pendingClaudeStateSnapshotForTests() -> PendingClaudeStateSnapshot {
        queue.sync {
            PendingClaudeStateSnapshot(
                toolContextCount: pendingClaudeToolContexts.count,
                agentDescriptionCount: pendingAgentDescriptions.count,
                taskCreationCount: pendingTaskCreations.count
            )
        }
    }

    /// Test-only: how many hooks of a session are waiting for an answer.
    func waitingClaudeRequestCountForTests(sessionID: String) -> Int {
        queue.sync { pendingClaudeInteractions[sessionID]?.count ?? 0 }
    }

    /// Clears all active subagents from the session.
    /// Called when the session's turn ends (`stop`, `stopFailure`, `sessionEnd`)
    /// to ensure no stale subagent indicators linger.
    private func clearAllActiveSubagents(fromSession sessionID: String) {
        guard var metadata = localState.session(id: sessionID)?.claudeMetadata,
              !metadata.activeSubagents.isEmpty else {
            return
        }

        metadata.activeSubagents.removeAll()

        emit(
            .claudeSessionMetadataUpdated(
                ClaudeSessionMetadataUpdated(
                    sessionID: sessionID,
                    claudeMetadata: metadata,
                    timestamp: .now
                )
            )
        )
    }

    /// Returns the temporary task ID if a task was created, nil otherwise.
    @discardableResult
    private func updateTask(
        from input: [String: ClaudeHookJSONValue],
        toolName: String,
        sessionID: String
    ) -> String? {
        guard var metadata = localState.session(id: sessionID)?.claudeMetadata else {
            return nil
        }

        var createdID: String?

        if toolName == "TaskCreate" {
            guard case let .string(title) = input["subject"] ?? input["description"] else { return nil }
            let id = (input["id"]).flatMap { if case let .string(s) = $0 { s } else { nil } }
                ?? UUID().uuidString
            let statusStr = (input["status"]).flatMap { if case let .string(s) = $0 { s } else { nil } }
            let status = statusStr.flatMap { ClaudeTaskInfo.Status(rawValue: $0) } ?? .pending
            metadata.activeTasks.append(ClaudeTaskInfo(id: id, title: title, status: status))
            createdID = id
        } else if toolName == "TaskUpdate" {
            // Claude Code sends "taskId" (camelCase) in TaskUpdate tool_input
            let taskId: String? = (input["taskId"] ?? input["task_id"] ?? input["id"]).flatMap {
                if case let .string(s) = $0 { s } else { nil }
            }
            guard let taskId else { return nil }
            if let idx = metadata.activeTasks.firstIndex(where: { $0.id == taskId }) {
                if let statusStr = (input["status"]).flatMap({ if case let .string(s) = $0 { s } else { nil } }),
                   let status = ClaudeTaskInfo.Status(rawValue: statusStr) {
                    metadata.activeTasks[idx].status = status
                }
            }
        }

        emit(
            .claudeSessionMetadataUpdated(
                ClaudeSessionMetadataUpdated(
                    sessionID: sessionID,
                    claudeMetadata: metadata,
                    timestamp: .now
                )
            )
        )

        return createdID
    }

    /// Replace a temporary task ID with the real ID from the TaskCreate tool response.
    private func replaceTaskID(
        sessionID: String,
        tempID: String,
        response: ClaudeHookJSONValue?
    ) {
        guard var metadata = localState.session(id: sessionID)?.claudeMetadata,
              let idx = metadata.activeTasks.firstIndex(where: { $0.id == tempID }) else {
            return
        }

        // Try to extract the real task ID from the tool response.
        // Actual response format: {"task": {"id": "7", "subject": "..."}}
        let realID: String? = {
            switch response {
            case let .object(obj):
                // Primary: nested under "task" object — {"task": {"id": "7"}}
                if case let .object(taskObj) = obj["task"],
                   let idVal = taskObj["id"] ?? taskObj["taskId"] {
                    if case let .string(s) = idVal { return s }
                    if case let .number(n) = idVal { return Int(exactly: n).map(String.init) }
                }
                // Fallback: top-level "taskId", "task_id", "id"
                return (obj["taskId"] ?? obj["task_id"] ?? obj["id"]).flatMap {
                    if case let .string(s) = $0 { s } else { nil }
                }
            case let .string(s):
                // Fallback for string responses like "Task #7 created successfully"
                if let idRange = s.range(of: #"(?<=Task #)\S+"#, options: .regularExpression) {
                    return String(s[idRange])
                }
                let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            default:
                return nil
            }
        }()

        guard let realID, !realID.isEmpty else { return }

        metadata.activeTasks[idx].id = realID
        emit(
            .claudeSessionMetadataUpdated(
                ClaudeSessionMetadataUpdated(
                    sessionID: sessionID,
                    claudeMetadata: metadata,
                    timestamp: .now
                )
            )
        )
    }

    private func mergedClaudeCurrentTool(
        existing: String?,
        update: String?,
        hookEventName: ClaudeHookEventName
    ) -> String? {
        if let update {
            return update
        }

        switch hookEventName {
        case .postToolUse, .postToolUseFailure, .permissionDenied, .stop, .stopFailure, .sessionEnd:
            return nil
        case .sessionStart, .userPromptSubmit, .preToolUse, .permissionRequest, .notification, .subagentStart, .subagentStop, .preCompact, .unknown:
            return existing
        }
    }

    private func mergedClaudeCurrentToolInputPreview(
        existing: String?,
        update: String?,
        hookEventName: ClaudeHookEventName
    ) -> String? {
        if let update {
            return update
        }

        switch hookEventName {
        case .postToolUse, .postToolUseFailure, .permissionDenied, .stop, .stopFailure, .sessionEnd:
            return nil
        case .sessionStart, .userPromptSubmit, .preToolUse, .permissionRequest, .notification, .subagentStart, .subagentStop, .preCompact, .unknown:
            return existing
        }
    }

    private func mergedCurrentCommandPreview(
        existing: String?,
        update: String?,
        hookEventName: CodexHookEventName
    ) -> String? {
        if let update {
            return update
        }

        switch hookEventName {
        case .userPromptSubmit, .postToolUse, .stop:
            return nil
        case .sessionStart, .preToolUse, .permissionRequest, .unknown:
            return existing
        }
    }

    private func resolvePendingApproval(sessionID: String, resolution: PermissionResolution) {
        guard let pendingApproval = pendingApprovals.removeValue(forKey: sessionID) else {
            return
        }

        let response: BridgeResponse
        switch (pendingApproval.hookEventName, resolution) {
        case (.preToolUse, .allowOnce):
            response = .acknowledged
        case let (.preToolUse, .deny(message, _)):
            response = .codexHookDirective(.deny(reason: message ?? "Permission denied in NotchTune."))
        case (.permissionRequest, .allowOnce):
            response = .codexHookDirective(.permissionRequest(.allow))
        case let (.permissionRequest, .deny(message, _)):
            response = .codexHookDirective(
                .permissionRequest(.deny(message: message ?? "Permission denied in NotchTune."))
            )
        case (.sessionStart, _), (.postToolUse, _), (.userPromptSubmit, _), (.stop, _), (.unknown, _):
            assertionFailure("Unexpected Codex hook waiting for permission.")
            response = .acknowledged
        }

        send(.response(response), to: pendingApproval.clientID)
    }

    private func resolvePendingClaudeInteraction(
        sessionID: String,
        requestID: UUID?,
        resolution: PermissionResolution
    ) {
        guard let index = claudeInteractionIndex(sessionID: sessionID, requestID: requestID),
              let pendingInteraction = pendingClaudeInteractions[sessionID]?[index] else {
            return
        }
        removeClaudeInteraction(at: index, sessionID: sessionID)

        let directive: ClaudeHookDirective
        let summary: String
        let phase: SessionPhase

        switch (pendingInteraction.kind, resolution) {
        case let (.permission(payload, _), .allowOnce(updatedInput, updatedPermissions)):
            let finalInput = updatedInput ?? payload.toolInput
            directive = .permissionRequest(
                .allow(updatedInput: finalInput, updatedPermissions: updatedPermissions)
            )
            summary = payload.toolName.map { "Permission approved for \($0)." } ?? "Permission approved."
            phase = .running

        case let (.permission, .deny(message, interrupt)):
            directive = .permissionRequest(
                .deny(message: message ?? "Permission denied in NotchTune.", interrupt: interrupt)
            )
            summary = message ?? "Permission denied in NotchTune."
            phase = .completed

        case let (.question(payload, _), .allowOnce(updatedInput, updatedPermissions)):
            let finalInput = updatedInput ?? payload.toolInput
            directive = .permissionRequest(
                .allow(updatedInput: finalInput, updatedPermissions: updatedPermissions)
            )
            summary = "\(payload.resolvedAgentTool.displayName)'s questions were answered."
            phase = .running

        case let (.question(payload, _), .deny(message, interrupt)):
            let fallback = "Declined to answer \(payload.resolvedAgentTool.displayName)'s questions."
            directive = .permissionRequest(
                .deny(message: message ?? fallback, interrupt: interrupt)
            )
            summary = message ?? fallback
            phase = .completed
        }

        // One denied call doesn't end a turn with another still waiting.
        let othersWaiting = pendingClaudeInteractions[sessionID] != nil
        emit(
            phase == .completed && !othersWaiting
                ? .sessionCompleted(
                    SessionCompleted(
                        sessionID: sessionID,
                        summary: summary,
                        timestamp: .now
                    )
                )
                : .activityUpdated(
                    SessionActivityUpdated(
                        sessionID: sessionID,
                        summary: summary,
                        phase: othersWaiting ? .running : phase,
                        timestamp: .now
                    )
                )
        )

        send(.response(.claudeHookDirective(directive)), to: pendingInteraction.clientID)
        presentNextClaudeInteraction(sessionID: sessionID)
    }

    /// Every settled request updates the session, so the one at the head is
    /// put back on screen even if a later one was the one that settled.
    private func presentNextClaudeInteraction(sessionID: String) {
        guard let next = pendingClaudeInteractions[sessionID]?.first else {
            return
        }
        presentClaudeInteraction(next, sessionID: sessionID)
    }

    private func resolvePendingClaudeQuestion(
        sessionID: String,
        requestID: UUID?,
        response: QuestionPromptResponse
    ) {
        guard let index = claudeInteractionIndex(sessionID: sessionID, requestID: requestID),
              let pendingInteraction = pendingClaudeInteractions[sessionID]?[index],
              case let .question(payload, prompt) = pendingInteraction.kind else {
            return
        }
        removeClaudeInteraction(at: index, sessionID: sessionID)

        let updatedInput = mergedClaudeQuestionInput(
            payload: payload,
            prompt: prompt,
            response: response
        )
        let summary = response.displaySummary.isEmpty
            ? "Answered \(payload.resolvedAgentTool.displayName)'s questions."
            : "Answered: \(response.displaySummary)"

        emit(
            .activityUpdated(
                SessionActivityUpdated(
                    sessionID: sessionID,
                    summary: summary,
                    phase: .running,
                    timestamp: .now
                )
            )
        )

        send(
            .response(
                .claudeHookDirective(
                    .permissionRequest(.allow(updatedInput: updatedInput))
                )
            ),
            to: pendingInteraction.clientID
        )
        presentNextClaudeInteraction(sessionID: sessionID)
    }

    private func claudeToolUseID(for payload: ClaudeHookPayload) -> String? {
        payload.toolUseID ?? pendingClaudeToolContexts[payload.permissionCorrelationKey]?.toolUseID
    }

    private func mergedClaudeQuestionInput(
        payload: ClaudeHookPayload,
        prompt: QuestionPrompt,
        response: QuestionPromptResponse
    ) -> ClaudeHookJSONValue {
        let fallbackQuestion = prompt.questions.first?.question

        var answers = response.answers
        if answers.isEmpty,
           let rawAnswer = response.rawAnswer,
           !rawAnswer.isEmpty,
           let fallbackQuestion {
            answers[fallbackQuestion] = rawAnswer
        }

        var annotationsObject: [String: ClaudeHookJSONValue] = [:]
        for key in response.annotations.keys.sorted() {
            guard let annotation = response.annotations[key] else {
                continue
            }

            var object: [String: ClaudeHookJSONValue] = [:]
            if let preview = annotation.preview, !preview.isEmpty {
                object["preview"] = .string(preview)
            }
            if let notes = annotation.notes, !notes.isEmpty {
                object["notes"] = .string(notes)
            }
            if !object.isEmpty {
                annotationsObject[key] = .object(object)
            }
        }

        guard case let .object(existingObject) = payload.toolInput else {
            return .object([
                "answers": .object(answers.mapValues { .string($0) }),
                "annotations": .object(annotationsObject),
            ])
        }

        var updatedObject = existingObject
        updatedObject["answers"] = .object(answers.mapValues { .string($0) })
        if !annotationsObject.isEmpty {
            updatedObject["annotations"] = .object(annotationsObject)
        }

        return .object(updatedObject)
    }

    private func emit(_ event: AgentEvent) {
        localState.apply(event)
        broadcast([.event(event)])
    }

    private func hasLiveSession(id: String) -> Bool {
        localState.session(id: id).map { $0.isHookManaged && !$0.isSessionEnded } ?? false
    }

    private func hasSession(id: String) -> Bool {
        localState.session(id: id) != nil || localState.session(id: id) != nil
    }

    private func send(_ envelope: BridgeEnvelope, to clientID: UUID) {
        guard let client = clients[clientID] else {
            return
        }

        do {
            let data = try BridgeCodec.encodeLine(envelope)
            try writeAll(data, to: client.fileDescriptor)
        } catch {
            removeClient(clientID)
        }
    }

    /// Events go to the app, not to hooks. One waiting for the user takes the
    /// first line it gets as its answer, or is stopped and never reads any.
    private func broadcast(_ envelopes: [BridgeEnvelope]) {
        let clientIDs = clients.values.filter { $0.role == .observer }.map(\.id)

        for clientID in clientIDs {
            for envelope in envelopes {
                send(envelope, to: clientID)
            }
        }
    }

    private func removeClient(_ clientID: UUID) {
        guard let client = clients.removeValue(forKey: clientID) else {
            return
        }

        let pendingSessionIDs = pendingApprovals.compactMap { entry -> String? in
            let (sessionID, pendingApproval) = entry
            return pendingApproval.clientID == clientID ? sessionID : nil
        }

        for sessionID in pendingSessionIDs {
            pendingApprovals.removeValue(forKey: sessionID)
            emit(
                .actionableStateResolved(
                    ActionableStateResolved(
                        sessionID: sessionID,
                        summary: "Hook process disconnected.",
                        timestamp: .now
                    )
                )
            )
        }

        for (sessionID, interactions) in pendingClaudeInteractions
        where interactions.contains(where: { $0.clientID == clientID }) {
            let wasOnScreen = interactions.first?.clientID == clientID
            let remaining = interactions.filter { $0.clientID != clientID }
            pendingClaudeInteractions[sessionID] = remaining.isEmpty ? nil : remaining
            if wasOnScreen {
                settleClaudeRequestOnScreen(sessionID: sessionID, summary: "Hook process disconnected.")
            }
        }

        let pendingOpenCodeSessionIDs = pendingOpenCodeInteractions.compactMap { entry -> String? in
            let (sessionID, pendingInteraction) = entry
            return pendingInteraction.clientID == clientID ? sessionID : nil
        }

        for sessionID in pendingOpenCodeSessionIDs {
            pendingOpenCodeInteractions.removeValue(forKey: sessionID)
            emit(
                .actionableStateResolved(
                    ActionableStateResolved(
                        sessionID: sessionID,
                        summary: "Plugin process disconnected.",
                        timestamp: .now
                    )
                )
            )
        }

        let pendingCursorSessionIDs = pendingCursorInteractions.compactMap { entry -> String? in
            let (sessionID, pendingInteraction) = entry
            return pendingInteraction.clientID == clientID ? sessionID : nil
        }

        for sessionID in pendingCursorSessionIDs {
            pendingCursorInteractions.removeValue(forKey: sessionID)
            emit(
                .actionableStateResolved(
                    ActionableStateResolved(
                        sessionID: sessionID,
                        summary: "Hook process disconnected.",
                        timestamp: .now
                    )
                )
            )
        }

        client.readSource.cancel()
    }
}

private extension ClaudeHookEventName {
    var isSubagentLifecycle: Bool {
        self == .subagentStart || self == .subagentStop
    }
}
