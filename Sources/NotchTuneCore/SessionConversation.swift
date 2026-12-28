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
                if !turns.isEmpty {
                    // What was asked is further back than was read.
                    guard !turns.contains(where: \.fromUser), let prompt = session.latestUserPromptText, !prompt.isEmpty else { return turns }
                    return [Self(fromUser: true, text: prompt)] + turns
                }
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
        // Between two messages there can be megabytes of what tools printed:
        // further back only while there's too little to show.
        for size in [256, 1024, 4096] as [UInt64] {
            turns = []
            let isWhole = TranscriptLineReader.forEachLine(inLast: size * 1024, of: file) { line in
                // Some Codex versions log a message as an event and as an item.
                if let turn = parse(line), turn != turns.last { turns.append(turn) }
            }
            if isWhole || turns.count >= 24 { break }
        }
        return Array(turns.suffix(24))
    }

    static func parse(_ line: String) -> ConversationTurn? {
        guard let record = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              record["isMeta"] as? Bool != true, record["isSidechain"] as? Bool != true,
              record["isCompactSummary"] as? Bool != true else { return nil }
        let user: Bool
        let text: String
        if record["type"] as? String == "event_msg", let payload = record["payload"] as? [String: Any] {
            switch payload["type"] as? String {
            case "user_message", "agent_message":
                guard let message = payload["message"] as? String else { return nil }
                user = payload["type"] as? String == "user_message"
                text = message
            case "item_completed":
                // Codex since 0.179.
                guard let item = payload["item"] as? [String: Any], let type = item["type"] as? String,
                      ["UserMessage", "AgentMessage"].contains(type), let parts = item["content"] as? [[String: Any]] else { return nil }
                user = type == "UserMessage"
                text = visibleText(parts)
            default: return nil
            }
        } else {
            guard let message = record["message"] as? [String: Any],
                  let role = (message["role"] ?? record["role"]) as? String,
                  role == "user" || role == "assistant" else { return nil }
            user = role == "user"
            if let value = message["content"] as? String {
                text = isInjected(value) ? "" : value
            } else if let parts = message["content"] as? [[String: Any]] {
                text = visibleText(parts)
            } else { return nil }
        }
        let raw = user ? CursorTranscriptReader.extractUserQuery(from: text) ?? text : text
        // What was pasted is the user's message; the marks around it aren't.
        let value = raw.replacingOccurrences(of: #"</?pasted_content\b[^>]*>"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !isInjected(value) else { return nil }
        return Self(fromUser: user, text: value)
    }

    private static func visibleText(_ parts: [[String: Any]]) -> String {
        parts.compactMap { part in
            guard (part["type"] as? String)?.lowercased() == "text", let text = part["text"] as? String, !isInjected(text) else { return nil }
            return text
        }.joined(separator: "\n")
    }

    /// Written by the agent's app in the user's name.
    private static func isInjected(_ text: String) -> Bool {
        let text = text.drop(while: \.isWhitespace)
        return ["<task-notification>", "<system-reminder", "<artifact-content-", "<local-command-", "<command-name>", "<command-message>", "<bash-",
                "[SYSTEM NOTIFICATION", "[Request interrupted by user"].contains { text.hasPrefix($0) }
    }
}
