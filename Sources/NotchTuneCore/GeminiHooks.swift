import Foundation

public enum GeminiHookEventName: OpenHookValue {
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

public struct GeminiHookPayload: Equatable, Codable, Sendable {
    public var cwd: String
    public var hookEventName: GeminiHookEventName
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

    public init(
        cwd: String,
        hookEventName: GeminiHookEventName,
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

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        cwd = container.lenient(String.self, forKey: .cwd) ?? ""
        hookEventName = try container.decode(GeminiHookEventName.self, forKey: .hookEventName)
        sessionID = try container.decode(String.self, forKey: .sessionID)
        transcriptPath = container.lenient(String.self, forKey: .transcriptPath)
        timestamp = container.lenient(String.self, forKey: .timestamp)
        prompt = container.lenient(String.self, forKey: .prompt)
        promptResponse = container.lenient(String.self, forKey: .promptResponse)
        source = container.lenient(String.self, forKey: .source)
        reason = container.lenient(String.self, forKey: .reason)
        notificationType = container.lenient(String.self, forKey: .notificationType)
        message = container.lenient(String.self, forKey: .message)
        usage = container.lenient(CodexHookJSONValue.self, forKey: .usage)
        details = container.lenient(CodexHookJSONValue.self, forKey: .details)
        stopHookActive = container.lenient(Bool.self, forKey: .stopHookActive)
        terminalApp = container.lenient(String.self, forKey: .terminalApp)
        terminalSessionID = container.lenient(String.self, forKey: .terminalSessionID)
        terminalTTY = container.lenient(String.self, forKey: .terminalTTY)
        terminalTitle = container.lenient(String.self, forKey: .terminalTitle)
    }
}

public struct GeminiSessionMetadata: Equatable, Codable, Sendable {
    public var transcriptPath: String?
    public var initialUserPrompt: String?
    public var lastUserPrompt: String?
    public var lastAssistantMessage: String?
    public var lastAssistantMessageBody: String?

    public init(
        transcriptPath: String? = nil,
        initialUserPrompt: String? = nil,
        lastUserPrompt: String? = nil,
        lastAssistantMessage: String? = nil,
        lastAssistantMessageBody: String? = nil
    ) {
        self.transcriptPath = transcriptPath
        self.initialUserPrompt = initialUserPrompt
        self.lastUserPrompt = lastUserPrompt
        self.lastAssistantMessage = lastAssistantMessage
        self.lastAssistantMessageBody = lastAssistantMessageBody
    }

    public var isEmpty: Bool {
        transcriptPath == nil
            && initialUserPrompt == nil
            && lastUserPrompt == nil
            && lastAssistantMessage == nil
            && lastAssistantMessageBody == nil
    }
}

public extension GeminiHookPayload {
    var workspaceName: String {
        WorkspaceNameResolver.workspaceName(for: cwd)
    }

    var sessionTitle: String {
        "Gemini CLI · \(workspaceName)"
    }

    var defaultJumpTarget: JumpTarget {
        JumpTarget(
            terminalApp: terminalApp ?? "Terminal",
            workspaceName: workspaceName,
            paneTitle: terminalTitle ?? "Gemini \(sessionID.prefix(8))",
            workingDirectory: cwd,
            terminalSessionID: terminalSessionID,
            terminalTTY: terminalTTY
        )
    }

    var defaultGeminiMetadata: GeminiSessionMetadata {
        GeminiSessionMetadata(
            transcriptPath: transcriptPath,
            initialUserPrompt: prompt ?? promptPreview,
            lastUserPrompt: prompt ?? promptPreview,
            lastAssistantMessage: promptResponsePreview ?? promptResponse,
            lastAssistantMessageBody: preserveNewlinesClipped(promptResponse, limit: 8000)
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
                return "Resumed Gemini CLI session in \(workspaceName)."
            case "clear":
                return "Cleared Gemini CLI session in \(workspaceName)."
            default:
                return "Started Gemini CLI session in \(workspaceName)."
            }
        case .sessionEnd:
            return "Gemini CLI session ended in \(workspaceName)."
        case .beforeAgent:
            return promptPreview.map { "Prompt: \($0)" } ?? "Gemini CLI started a new turn in \(workspaceName)."
        case .afterAgent:
            return promptResponsePreview ?? "Gemini CLI completed a turn in \(workspaceName)."
        case .notification:
            return notificationSummary
        case .unknown:
            return "Gemini CLI is active in \(workspaceName)."
        }
    }

    var promptPreview: String? {
        clipped(prompt)
    }

    var promptResponsePreview: String? {
        clipped(promptResponse)
    }

    var notificationSummary: String {
        clipped(message) ?? "Gemini CLI sent a notification."
    }

    var renderedDetails: String? {
        guard let details else {
            return nil
        }

        return clipped(details.rendered, limit: 160)
    }

    func withRuntimeContext(environment: [String: String]) -> GeminiHookPayload {
        withRuntimeContext(
            environment: environment,
            currentTTYProvider: HookTerminalProbe.currentTTY,
            terminalLocatorProvider: TerminalInference.location
        )
    }
}

extension GeminiHookPayload: HookTerminalContext {
    func withRuntimeContext(
        environment: [String: String],
        currentTTYProvider: () -> String?,
        terminalLocatorProvider: (String) -> TerminalLocation
    ) -> GeminiHookPayload {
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
