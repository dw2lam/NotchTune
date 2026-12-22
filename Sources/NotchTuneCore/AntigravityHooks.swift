import Foundation

public enum AntigravityHookEventName: OpenHookValue {
    case sessionStart
    case sessionEnd
    case beforeAgent
    case afterAgent
    case notification
    case unknown(String)

    public static let knownCases: [Self] = [
        .sessionStart, .sessionEnd, .beforeAgent, .afterAgent, .notification,
    ]

    public var rawValue: String {
        switch self {
        case .sessionStart: "SessionStart"
        case .sessionEnd: "SessionEnd"
        case .beforeAgent: "BeforeAgent"
        case .afterAgent: "AfterAgent"
        case .notification: "Notification"
        case let .unknown(rawValue): rawValue
        }
    }
}

public struct AntigravityHookPayload: Equatable, Codable, Sendable {
    public var cwd: String
    public var hookEventName: AntigravityHookEventName
    public var sessionID: String
    public var transcriptPath: String?
    public var timestamp: String?
    public var prompt: String?
    public var promptResponse: String?
    public var source: String?
    public var reason: String?
    public var notificationType: String?
    public var message: String?
    public var usage: CodexHookJSONValue?
    public var details: CodexHookJSONValue?
    public var stopHookActive: Bool?
    public var terminalApp: String?
    public var terminalSessionID: String?
    public var terminalTTY: String?
    public var terminalTitle: String?

    private enum CodingKeys: String, CodingKey {
        case cwd
        case hookEventName = "hook_event_name"
        case sessionID = "session_id"
        case transcriptPath = "transcript_path"
        case timestamp
        case prompt
        case promptResponse = "prompt_response"
        case source
        case reason
        case notificationType = "notification_type"
        case message
        case usage
        case details
        case stopHookActive = "stop_hook_active"
        case terminalApp = "terminal_app"
        case terminalSessionID = "terminal_session_id"
        case terminalTTY = "terminal_tty"
        case terminalTitle = "terminal_title"
    }

    private enum AntigravityCLIKeys: String, CodingKey {
        case conversationId
        case workspacePaths
        case transcriptPath
        case toolCall
    }

    private enum ToolCallKeys: String, CodingKey {
        case args
    }

    private enum ToolCallArgsKeys: String, CodingKey {
        case cwd = "Cwd"
    }

    public init(
        cwd: String,
        hookEventName: AntigravityHookEventName,
        sessionID: String,
        transcriptPath: String? = nil,
        timestamp: String? = nil,
        prompt: String? = nil,
        promptResponse: String? = nil,
        source: String? = nil,
        reason: String? = nil,
        notificationType: String? = nil,
        message: String? = nil,
        usage: CodexHookJSONValue? = nil,
        details: CodexHookJSONValue? = nil,
        stopHookActive: Bool? = nil,
        terminalApp: String? = nil,
        terminalSessionID: String? = nil,
        terminalTTY: String? = nil,
        terminalTitle: String? = nil
    ) {
        self.cwd = cwd
        self.hookEventName = hookEventName
        self.sessionID = sessionID
        self.transcriptPath = transcriptPath
        self.timestamp = timestamp
        self.prompt = prompt
        self.promptResponse = promptResponse
        self.source = source
        self.reason = reason
        self.notificationType = notificationType
        self.message = message
        self.usage = usage
        self.details = details
        self.stopHookActive = stopHookActive
        self.terminalApp = terminalApp
        self.terminalSessionID = terminalSessionID
        self.terminalTTY = terminalTTY
        self.terminalTitle = terminalTitle
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        let standardCwd = try? container.decode(String.self, forKey: .cwd)
        let standardSessionID = try? container.decode(String.self, forKey: .sessionID)
        let standardHookEventName = try? container.decode(AntigravityHookEventName.self, forKey: .hookEventName)

        self.transcriptPath = try? container.decode(String.self, forKey: .transcriptPath)
        self.timestamp = try? container.decode(String.self, forKey: .timestamp)
        self.prompt = try? container.decode(String.self, forKey: .prompt)
        self.promptResponse = try? container.decode(String.self, forKey: .promptResponse)
        self.source = try? container.decode(String.self, forKey: .source)
        self.reason = try? container.decode(String.self, forKey: .reason)
        self.notificationType = try? container.decode(String.self, forKey: .notificationType)
        self.message = try? container.decode(String.self, forKey: .message)
        self.usage = try? container.decode(CodexHookJSONValue.self, forKey: .usage)
        self.details = try? container.decode(CodexHookJSONValue.self, forKey: .details)
        self.stopHookActive = try? container.decode(Bool.self, forKey: .stopHookActive)
        self.terminalApp = try? container.decode(String.self, forKey: .terminalApp)
        self.terminalSessionID = try? container.decode(String.self, forKey: .terminalSessionID)
        self.terminalTTY = try? container.decode(String.self, forKey: .terminalTTY)
        self.terminalTitle = try? container.decode(String.self, forKey: .terminalTitle)

        // Resolve hookEventName
        if let eventName = standardHookEventName {
            self.hookEventName = eventName
        } else if let cliEvent = Self.parseEventName() {
            self.hookEventName = cliEvent
        } else {
            self.hookEventName = .sessionStart
        }

        // Resolve sessionID
        if let session = standardSessionID {
            self.sessionID = session
        } else {
            let cliContainer = try decoder.container(keyedBy: AntigravityCLIKeys.self)
            if let conversationId = try? cliContainer.decode(String.self, forKey: .conversationId) {
                self.sessionID = conversationId
            } else {
                throw DecodingError.keyNotFound(CodingKeys.sessionID, DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "session_id / conversationId not found"))
            }
        }

        // Resolve cwd
        if let cwdVal = standardCwd {
            self.cwd = cwdVal
        } else {
            let cliContainer = try decoder.container(keyedBy: AntigravityCLIKeys.self)
            var resolvedCwd: String? = nil

            if let toolCallContainer = try? cliContainer.nestedContainer(keyedBy: ToolCallKeys.self, forKey: .toolCall),
               let argsContainer = try? toolCallContainer.nestedContainer(keyedBy: ToolCallArgsKeys.self, forKey: .args) {
                resolvedCwd = try? argsContainer.decode(String.self, forKey: .cwd)
            }

            if resolvedCwd == nil,
               let paths = try? cliContainer.decode([String].self, forKey: .workspacePaths),
               let firstPath = paths.first {
                resolvedCwd = firstPath
            }

            self.cwd = resolvedCwd ?? FileManager.default.currentDirectoryPath
        }

        // Additional CLI metadata mapping:
        if self.transcriptPath == nil {
            let cliContainer = try decoder.container(keyedBy: AntigravityCLIKeys.self)
            self.transcriptPath = try? cliContainer.decode(String.self, forKey: .transcriptPath)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(cwd, forKey: .cwd)
        try container.encode(hookEventName, forKey: .hookEventName)
        try container.encode(sessionID, forKey: .sessionID)
        try container.encodeIfPresent(transcriptPath, forKey: .transcriptPath)
        try container.encodeIfPresent(timestamp, forKey: .timestamp)
        try container.encodeIfPresent(prompt, forKey: .prompt)
        try container.encodeIfPresent(promptResponse, forKey: .promptResponse)
        try container.encodeIfPresent(source, forKey: .source)
        try container.encodeIfPresent(reason, forKey: .reason)
        try container.encodeIfPresent(notificationType, forKey: .notificationType)
        try container.encodeIfPresent(message, forKey: .message)
        try container.encodeIfPresent(usage, forKey: .usage)
        try container.encodeIfPresent(details, forKey: .details)
        try container.encodeIfPresent(stopHookActive, forKey: .stopHookActive)
        try container.encodeIfPresent(terminalApp, forKey: .terminalApp)
        try container.encodeIfPresent(terminalSessionID, forKey: .terminalSessionID)
        try container.encodeIfPresent(terminalTTY, forKey: .terminalTTY)
        try container.encodeIfPresent(terminalTitle, forKey: .terminalTitle)
    }

    private static func parseEventName() -> AntigravityHookEventName? {
        let args = CommandLine.arguments
        if let index = args.firstIndex(of: "--event"), index + 1 < args.count {
            return AntigravityHookEventName(rawValue: args[index + 1])
        }
        return nil
    }
}

public struct AntigravitySessionMetadata: Equatable, Codable, Sendable {
    public var transcriptPath: String?
    public var initialUserPrompt: String?
    public var lastUserPrompt: String?
    public var lastAssistantMessage: String?
    public var lastAssistantMessageBody: String?
    public var currentTool: String?

    public init(
        transcriptPath: String? = nil,
        initialUserPrompt: String? = nil,
        lastUserPrompt: String? = nil,
        lastAssistantMessage: String? = nil,
        lastAssistantMessageBody: String? = nil,
        currentTool: String? = nil
    ) {
        self.transcriptPath = transcriptPath
        self.initialUserPrompt = initialUserPrompt
        self.lastUserPrompt = lastUserPrompt
        self.lastAssistantMessage = lastAssistantMessage
        self.lastAssistantMessageBody = lastAssistantMessageBody
        self.currentTool = currentTool
    }

    public var isEmpty: Bool {
        transcriptPath == nil
            && initialUserPrompt == nil
            && lastUserPrompt == nil
            && lastAssistantMessage == nil
            && lastAssistantMessageBody == nil
            && currentTool == nil
    }
}

public extension AntigravityHookPayload {
    var workspaceName: String {
        WorkspaceNameResolver.workspaceName(for: cwd)
    }

    var sessionTitle: String {
        "Antigravity · \(workspaceName)"
    }

    var defaultJumpTarget: JumpTarget {
        JumpTarget(
            terminalApp: terminalApp ?? "Terminal",
            workspaceName: workspaceName,
            paneTitle: terminalTitle ?? "Antigravity \(sessionID.prefix(8))",
            workingDirectory: cwd,
            terminalSessionID: terminalSessionID,
            terminalTTY: terminalTTY
        )
    }

    var defaultAntigravityMetadata: AntigravitySessionMetadata {
        AntigravitySessionMetadata(
            transcriptPath: transcriptPath,
            initialUserPrompt: prompt ?? promptPreview,
            lastUserPrompt: prompt ?? promptPreview,
            lastAssistantMessage: promptResponsePreview ?? promptResponse,
            lastAssistantMessageBody: preserveNewlinesClipped(promptResponse, limit: 8000),
            currentTool: hookEventName == .beforeAgent ? promptPreview : nil
        )
    }

    private func preserveNewlinesClipped(_ value: String?, limit: Int) -> String? {
        guard let value = value, !value.isEmpty else {
            return nil
        }

        if value.count <= limit {
            return value
        }

        // For transcripts, the newest content is at the end.
        return String(value.suffix(limit))
    }

    var implicitSummary: String {
        switch hookEventName {
        case .sessionStart:
            switch source?.lowercased() {
            case "resume":
                return "Resumed Antigravity session in \(workspaceName)."
            case "clear":
                return "Cleared Antigravity session in \(workspaceName)."
            default:
                return "Started Antigravity session in \(workspaceName)."
            }
        case .sessionEnd:
            return "Antigravity session ended in \(workspaceName)."
        case .beforeAgent:
            return promptPreview.map { "Prompt: \($0)" } ?? "Antigravity started a new turn in \(workspaceName)."
        case .afterAgent:
            return promptResponsePreview ?? "Antigravity completed a turn in \(workspaceName)."
        case .notification:
            return notificationSummary
        case .unknown:
            return "Antigravity is active in \(workspaceName)."
        }
    }

    var promptPreview: String? {
        clipped(prompt)
    }

    var promptResponsePreview: String? {
        clipped(promptResponse)
    }

    var notificationSummary: String {
        clipped(message) ?? "Antigravity sent a notification."
    }

    var renderedDetails: String? {
        guard let details else {
            return nil
        }

        return clipped(details.rendered, limit: 160)
    }

    func withRuntimeContext(environment: [String: String]) -> AntigravityHookPayload {
        withRuntimeContext(
            environment: environment,
            currentTTYProvider: HookTerminalProbe.currentTTY,
            terminalLocatorProvider: TerminalInference.location
        )
    }
}

extension AntigravityHookPayload: HookTerminalContext {
    func withRuntimeContext(
        environment: [String: String],
        currentTTYProvider: () -> String?,
        terminalLocatorProvider: (String) -> TerminalLocation
    ) -> AntigravityHookPayload {
        var payload = self
        payload.addTerminalContext(
            environment: environment,
            isUserHere: hookEventName == .sessionStart || hookEventName == .beforeAgent,
            currentTTY: currentTTYProvider,
            locate: terminalLocatorProvider
        )
        return payload
    }
}
