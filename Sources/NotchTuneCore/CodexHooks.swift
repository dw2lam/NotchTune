import Foundation

public enum CodexHookEventName: OpenHookValue {
    case sessionStart
    case preToolUse
    case permissionRequest
    case postToolUse
    case userPromptSubmit
    case stop
    case unknown(String)

    public static let knownCases: [Self] = [
        .sessionStart, .preToolUse, .permissionRequest, .postToolUse, .userPromptSubmit, .stop,
    ]

    public var rawValue: String {
        switch self {
        case .sessionStart: "SessionStart"
        case .preToolUse: "PreToolUse"
        case .permissionRequest: "PermissionRequest"
        case .postToolUse: "PostToolUse"
        case .userPromptSubmit: "UserPromptSubmit"
        case .stop: "Stop"
        case let .unknown(rawValue): rawValue
        }
    }
}

public enum CodexPermissionMode: OpenHookValue {
    case `default`
    case acceptEdits
    case plan
    case dontAsk
    case bypassPermissions
    case unknown(String)

    public static let knownCases: [Self] = [
        .default, .acceptEdits, .plan, .dontAsk, .bypassPermissions,
    ]

    public var rawValue: String {
        switch self {
        case .default: "default"
        case .acceptEdits: "acceptEdits"
        case .plan: "plan"
        case .dontAsk: "dontAsk"
        case .bypassPermissions: "bypassPermissions"
        case let .unknown(rawValue): rawValue
        }
    }
}



public enum CodexHookJSONValue: Equatable, Codable, Sendable {
    case string(String)
    case number(Double)
    case boolean(Bool)
    case object([String: CodexHookJSONValue])
    case array([CodexHookJSONValue])
    case null

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()

        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .boolean(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([String: CodexHookJSONValue].self) {
            self = .object(value)
        } else if let value = try? container.decode([CodexHookJSONValue].self) {
            self = .array(value)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value.")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()

        switch self {
        case let .string(value):
            try container.encode(value)
        case let .number(value):
            try container.encode(value)
        case let .boolean(value):
            try container.encode(value)
        case let .object(value):
            try container.encode(value)
        case let .array(value):
            try container.encode(value)
        case .null:
            try container.encodeNil()
        }
    }
}

public struct CodexHookToolInput: Equatable, Codable, Sendable {
    public var command: String?
    public var description: String?
    public var rawValue: CodexHookJSONValue?

    private enum CodingKeys: String, CodingKey {
        case command
        case description
    }

    public init(command: String? = nil, description: String? = nil) {
        self.command = command
        self.description = description
        rawValue = nil
    }

    public init(from decoder: any Decoder) throws {
        let rawValue = try CodexHookJSONValue(from: decoder)
        self.rawValue = rawValue

        guard case let .object(object) = rawValue else {
            command = nil
            description = nil
            return
        }

        command = object["command"]?.stringValue
        description = object["description"]?.stringValue
    }

    public func encode(to encoder: any Encoder) throws {
        if let rawValue {
            try rawValue.encode(to: encoder)
            return
        }

        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(command, forKey: .command)
        try container.encodeIfPresent(description, forKey: .description)
    }
}

public struct CodexHookPayload: Equatable, Codable, Sendable {
    public var cwd: String
    public var hookEventName: CodexHookEventName
    public var model: String?
    public var permissionMode: CodexPermissionMode?
    public var sessionID: String
    public var terminalApp: String?
    public var terminalSessionID: String?
    public var terminalTTY: String?
    public var terminalTitle: String?
    /// Warp-specific per-pane identifier discovered via Warp's SQLite state
    /// at hook runtime. Not sent over the wire by the hook script — populated
    /// in `withRuntimeContext` and serialized through the bridge.
    public var warpPaneUUID: String?
    public var transcriptPath: String?
    public var source: String?
    public var turnID: String?
    public var toolName: String?
    public var toolUseID: String?
    public var toolInput: CodexHookToolInput?
    public var toolResponse: CodexHookJSONValue?
    public var prompt: String?
    public var stopHookActive: Bool?
    public var lastAssistantMessage: String?

    private enum CodingKeys: String, CodingKey {
        case cwd
        case hookEventName = "hook_event_name"
        case model
        case permissionMode = "permission_mode"
        case sessionID = "session_id"
        case terminalApp = "terminal_app"
        case terminalSessionID = "terminal_session_id"
        case terminalTTY = "terminal_tty"
        case terminalTitle = "terminal_title"
        case warpPaneUUID = "warp_pane_uuid"
        case transcriptPath = "transcript_path"
        case source
        case turnID = "turn_id"
        case toolName = "tool_name"
        case toolUseID = "tool_use_id"
        case toolInput = "tool_input"
        case toolResponse = "tool_response"
        case prompt
        case stopHookActive = "stop_hook_active"
        case lastAssistantMessage = "last_assistant_message"
    }

    public init(
        cwd: String,
        hookEventName: CodexHookEventName,
        model: String? = nil,
        permissionMode: CodexPermissionMode? = nil,
        sessionID: String,
        terminalApp: String? = nil,
        terminalSessionID: String? = nil,
        terminalTTY: String? = nil,
        terminalTitle: String? = nil,
        warpPaneUUID: String? = nil,
        transcriptPath: String?,
        source: String? = nil,
        turnID: String? = nil,
        toolName: String? = nil,
        toolUseID: String? = nil,
        toolInput: CodexHookToolInput? = nil,
        toolResponse: CodexHookJSONValue? = nil,
        prompt: String? = nil,
        stopHookActive: Bool? = nil,
        lastAssistantMessage: String? = nil
    ) {
        self.cwd = cwd
        self.hookEventName = hookEventName
        self.model = model
        self.permissionMode = permissionMode
        self.sessionID = sessionID
        self.terminalApp = terminalApp
        self.terminalSessionID = terminalSessionID
        self.terminalTTY = terminalTTY
        self.terminalTitle = terminalTitle
        self.warpPaneUUID = warpPaneUUID
        self.transcriptPath = transcriptPath
        self.source = source
        self.turnID = turnID
        self.toolName = toolName
        self.toolUseID = toolUseID
        self.toolInput = toolInput
        self.toolResponse = toolResponse
        self.prompt = prompt
        self.stopHookActive = stopHookActive
        self.lastAssistantMessage = lastAssistantMessage
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        cwd = container.lenient(String.self, forKey: .cwd) ?? ""
        hookEventName = try container.decode(CodexHookEventName.self, forKey: .hookEventName)
        model = container.lenient(String.self, forKey: .model)
        permissionMode = container.lenient(CodexPermissionMode.self, forKey: .permissionMode)
        sessionID = try container.decode(String.self, forKey: .sessionID)
        terminalApp = container.lenient(String.self, forKey: .terminalApp)
        terminalSessionID = container.lenient(String.self, forKey: .terminalSessionID)
        terminalTTY = container.lenient(String.self, forKey: .terminalTTY)
        terminalTitle = container.lenient(String.self, forKey: .terminalTitle)
        warpPaneUUID = container.lenient(String.self, forKey: .warpPaneUUID)
        transcriptPath = container.lenient(String.self, forKey: .transcriptPath)
        source = container.lenient(String.self, forKey: .source)
        turnID = container.lenient(String.self, forKey: .turnID)
        toolName = container.lenient(String.self, forKey: .toolName)
        toolUseID = container.lenient(String.self, forKey: .toolUseID)
        toolInput = container.lenient(CodexHookToolInput.self, forKey: .toolInput)
        toolResponse = container.lenient(CodexHookJSONValue.self, forKey: .toolResponse)
        prompt = container.lenient(String.self, forKey: .prompt)
        stopHookActive = container.lenient(Bool.self, forKey: .stopHookActive)
        lastAssistantMessage = container.lenient(String.self, forKey: .lastAssistantMessage)
    }
}

public enum CodexPermissionRequestDecision: Equatable, Codable, Sendable {
    case allow
    case deny(message: String? = nil)

    private enum CodingKeys: String, CodingKey {
        case behavior
        case message
    }

    private enum Behavior: String, Codable {
        case allow
        case deny
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let behavior = try container.decode(Behavior.self, forKey: .behavior)

        switch behavior {
        case .allow:
            self = .allow
        case .deny:
            self = .deny(message: try container.decodeIfPresent(String.self, forKey: .message))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)

        switch self {
        case .allow:
            try container.encode(Behavior.allow, forKey: .behavior)
        case let .deny(message):
            try container.encode(Behavior.deny, forKey: .behavior)
            try container.encodeIfPresent(message, forKey: .message)
        }
    }
}

public enum CodexHookDirective: Equatable, Codable, Sendable {
    case deny(reason: String)
    case permissionRequest(CodexPermissionRequestDecision)

    private enum CodingKeys: String, CodingKey {
        case type
        case reason
        case decision
    }

    private enum DirectiveType: String, Codable {
        case deny
        case permissionRequest
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(DirectiveType.self, forKey: .type)

        switch type {
        case .deny:
            self = .deny(reason: try container.decode(String.self, forKey: .reason))
        case .permissionRequest:
            self = .permissionRequest(try container.decode(CodexPermissionRequestDecision.self, forKey: .decision))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)

        switch self {
        case let .deny(reason):
            try container.encode(DirectiveType.deny, forKey: .type)
            try container.encode(reason, forKey: .reason)
        case let .permissionRequest(decision):
            try container.encode(DirectiveType.permissionRequest, forKey: .type)
            try container.encode(decision, forKey: .decision)
        }
    }
}

public enum CodexHookOutputEncoder {
    private struct LegacyBlockOutput: Codable {
        var decision = "block"
        var reason: String
    }

    private struct PermissionRequestOutput: Codable {
        var continueProcessing = true
        var hookSpecificOutput: HookSpecificOutput

        private enum CodingKeys: String, CodingKey {
            case continueProcessing = "continue"
            case hookSpecificOutput
        }

        struct HookSpecificOutput: Codable {
            var hookEventName = CodexHookEventName.permissionRequest
            var decision: CodexPermissionRequestDecision
        }
    }

    public static func standardOutput(for response: BridgeResponse) throws -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]

        switch response {
        case .acknowledged, .doctorPong:
            return nil
        case let .codexHookDirective(directive):
            let data: Data

            switch directive {
            case let .deny(reason):
                data = try encoder.encode(LegacyBlockOutput(reason: reason))
            case let .permissionRequest(decision):
                data = try encoder.encode(
                    PermissionRequestOutput(
                        hookSpecificOutput: PermissionRequestOutput.HookSpecificOutput(decision: decision)
                    )
                )
            }

            var line = data
            line.append(UInt8(ascii: "\n"))
            return line
        case .claudeHookDirective:
            return nil
        case .openCodeHookDirective:
            return nil
        case .cursorHookDirective:
            return nil
        }
    }
}

public extension CodexHookPayload {
    var workspaceName: String {
        WorkspaceNameResolver.workspaceName(for: cwd)
    }

    var worktreeBranch: String? {
        WorkspaceNameResolver.worktreeBranch(for: cwd)
    }

    var sessionTitle: String {
        "Codex · \(workspaceName)"
    }

    var defaultJumpTarget: JumpTarget {
        JumpTarget(
            terminalApp: terminalApp ?? "Unknown",
            workspaceName: workspaceName,
            paneTitle: terminalTitle ?? "Codex \(sessionID.prefix(8))",
            workingDirectory: cwd,
            terminalSessionID: terminalSessionID,
            terminalTTY: terminalTTY,
            warpPaneUUID: warpPaneUUID,
            // For Codex.app sessions, session ID is the thread ID — used
            // for `codex://threads/<id>` deep-link jumps.
            codexThreadID: terminalApp == "Codex.app" ? sessionID : nil
        )
    }

    var defaultCodexMetadata: CodexSessionMetadata {
        CodexSessionMetadata(
            transcriptPath: transcriptPath,
            initialUserPrompt: prompt ?? promptPreview,
            lastUserPrompt: prompt ?? promptPreview,
            lastAssistantMessage: lastAssistantMessage,
            currentTool: toolName,
            currentCommandPreview: commandPreview
        )
    }

    var implicitStartSummary: String {
        switch hookEventName {
        case .sessionStart:
            if source == "resume" {
                return "Resumed Codex session in \(workspaceName)."
            }

            return "Started Codex session in \(workspaceName)."
        case .preToolUse:
            return "Codex is preparing a Bash command in \(workspaceName)."
        case .permissionRequest:
            return "Codex is waiting for permission approval in \(workspaceName)."
        case .postToolUse:
            return "Codex reported a Bash result in \(workspaceName)."
        case .userPromptSubmit:
            return "Codex received a new prompt in \(workspaceName)."
        case .stop:
            return "Codex completed a turn in \(workspaceName)."
        case .unknown:
            return "Codex is active in \(workspaceName)."
        }
    }

    var commandText: String? {
        toolInput?.command
    }

    var commandPreview: String? {
        clipped(commandText)
    }

    var permissionRequestTitle: String {
        guard let toolName, !toolName.isEmpty else {
            return "Approve Codex action"
        }

        if isBashToolName(toolName) {
            return "Run Bash command"
        }

        if toolName == "apply_patch" {
            return "Apply code patch"
        }

        return "Approve \(toolName)"
    }

    var permissionRequestSummary: String {
        if let description = clipped(toolInput?.description), !description.isEmpty {
            return description
        }

        if let commandPreview {
            return "Codex wants to run: \(commandPreview)"
        }

        if let toolName, !toolName.isEmpty {
            return "Codex wants to use \(toolName)."
        }

        return "Codex is requesting permission."
    }

    var permissionRequestAffectedPath: String {
        commandText ?? toolInput?.description ?? toolName ?? "Permission request"
    }

    var promptPreview: String? {
        clipped(prompt)
    }

    var assistantMessagePreview: String? {
        clipped(lastAssistantMessage)
    }

    var toolResponsePreview: String? {
        guard let toolResponse else {
            return nil
        }

        return clipped(toolResponse.rendered)
    }

    private func isBashToolName(_ toolName: String) -> Bool {
        let normalized = toolName.lowercased()
        return normalized == "bash" || normalized == "shell"
    }
}

public extension CodexHookPayload {
    func withRuntimeContext(environment: [String: String]) -> CodexHookPayload {
        withRuntimeContext(
            environment: environment,
            currentTTYProvider: HookTerminalProbe.currentTTY,
            terminalLocatorProvider: TerminalInference.location
        )
    }
}

extension CodexHookPayload: HookTerminalContext {
    func withRuntimeContext(
        environment: [String: String],
        currentTTYProvider: () -> String?,
        terminalLocatorProvider: (String) -> TerminalLocation,
        warpPaneResolver: (String) -> String? = TerminalInference.warpPane
    ) -> CodexHookPayload {
        var payload = self
        payload.addTerminalContext(
            environment: environment,
            isUserHere: hookEventName == .sessionStart || hookEventName == .userPromptSubmit,
            desktopApp: Self.desktopApp,
            currentTTY: currentTTYProvider,
            locate: terminalLocatorProvider
        )
        if payload.terminalApp == "Warp", payload.warpPaneUUID == nil {
            payload.warpPaneUUID = warpPaneResolver(payload.cwd)
        }

        return payload
    }

    /// Codex.app runs its hooks with its own bundle ID. A real terminal
    /// session has that terminal's instead (e.g. com.mitchellh.ghostty).
    private static func desktopApp(_ environment: [String: String]) -> String? {
        guard let bundleID = environment["__CFBundleIdentifier"]?.lowercased(),
              bundleID.contains("openai"), bundleID.contains("codex") else {
            return nil
        }
        return "Codex.app"
    }
}
