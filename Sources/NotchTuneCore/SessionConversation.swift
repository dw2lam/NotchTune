import Foundation

/// Recent visible turns only. Never read remote paths or expose tool results,
/// reasoning, environment context, or system instructions in the chat.
public struct ConversationTurn: Equatable, Sendable {
    public let fromUser: Bool
    public let text: String

    public init(fromUser: Bool, text: String) {
        self.fromUser = fromUser
        self.text = String(text.prefix(4000))
    }

    public static func recent(for session: AgentSession) -> [ConversationTurn] {
        if !session.isRemote {
            let source: (AgentTranscriptAccess, String?)?
            switch session.tool {
            case .claudeCode: source = (.claude, session.claudeMetadata?.transcriptPath)
            case .codex: source = (.codex, session.codexMetadata?.transcriptPath)
            case .cursor: source = (.cursor, session.cursorMetadata?.transcriptPath)
            default: source = nil
            }
            if let (access, candidate) = source, let path = candidate, access.permits(path),
               let file = AgentTranscriptAccess.openRegularFile(path) {
                defer { try? file.close() }
                let turns = recent(in: file)
                if !turns.isEmpty { return turns }
            }
        }
        var turns: [ConversationTurn] = []
        if let prompt = session.latestUserPromptText, !prompt.isEmpty {
            turns.append(Self(fromUser: true, text: prompt))
        }
        if let answer = session.completionAssistantMessageText, !answer.isEmpty {
            turns.append(Self(fromUser: false, text: answer))
        }
        return turns
    }

    static func recent(in file: FileHandle) -> [ConversationTurn] {
        var turns: [ConversationTurn] = []
        TranscriptLineReader.forEachLine(inLast: 256 * 1024, of: file) { line in
            if let turn = parse(line) { turns.append(turn) }
        }
        return Array(turns.suffix(24))
    }

    static func parse(_ line: String) -> ConversationTurn? {
        guard let record = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              record["isMeta"] as? Bool != true, record["isSidechain"] as? Bool != true else { return nil }
        let user: Bool
        let text: String
        if record["type"] as? String == "event_msg", let payload = record["payload"] as? [String: Any] {
            guard let type = payload["type"] as? String, ["user_message", "agent_message"].contains(type),
                  let message = payload["message"] as? String else { return nil }
            user = type == "user_message"
            text = message
        } else {
            guard let message = record["message"] as? [String: Any],
                  let role = (message["role"] ?? record["role"]) as? String,
                  role == "user" || role == "assistant" else { return nil }
            user = role == "user"
            if let value = message["content"] as? String {
                text = value
            } else if let parts = message["content"] as? [[String: Any]] {
                text = parts.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
                    .joined(separator: "\n")
            } else { return nil }
        }
        let raw = user ? CursorTranscriptReader.extractUserQuery(from: text) ?? text : text
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.hasPrefix("<task-notification>"), !value.hasPrefix("<system-reminder>"),
              !value.hasPrefix("<local-command-") else { return nil }
        return Self(fromUser: user, text: value)
    }
}
