import Foundation
import Testing
@testable import NotchTuneCore

struct SessionConversationTests {
    @Test func visibleTurnsOnly() {
        #expect(ConversationTurn.parse(#"{"message":{"role":"assistant","content":[{"type":"thinking","thinking":"private"},{"type":"text","text":"Done"}]}}"#)
            == ConversationTurn(fromUser: false, text: "Done"))
        #expect(ConversationTurn.parse(#"{"type":"event_msg","payload":{"type":"user_message","message":"Hi"}}"#)
            == ConversationTurn(fromUser: true, text: "Hi"))
        #expect(ConversationTurn.parse(#"{"role":"user","message":{"content":[{"type":"text","text":"context <user_query>edit</user_query>"}]}}"#)?.text == "edit")
        for raw in [
            #"{"message":{"role":"user","content":[{"type":"tool_result","content":"secret"}]}}"#,
            #"{"message":{"role":"user","content":"<task-notification>internal"}}"#,
            #"{"message":{"role":"system","content":"internal"}}"#,
            #"{"type":"event_msg","payload":{"type":"agent_reasoning","message":"private"}}"#,
            #"{"isMeta":true,"message":{"role":"user","content":"internal"}}"#,
            #"{"isCompactSummary":true,"message":{"role":"user","content":"This session is being continued"}}"#,
            #"{"message":{"role":"user","content":"<command-name>/clear</command-name>"}}"#,
            #"{"message":{"role":"user","content":[{"type":"text","text":"[Request interrupted by user]"}]}}"#,
            #"{"type":"event_msg","payload":{"type":"item_completed","item":{"type":"Reasoning","content":[{"type":"text","text":"private"}]}}}"#,
            "{",
        ] {
            #expect(ConversationTurn.parse(raw) == nil)
        }
    }

    /// Codex since 0.179 logs messages as finished items.
    @Test func codexItemsAndWhatWasPasted() {
        #expect(ConversationTurn.parse(#"{"type":"event_msg","payload":{"type":"item_completed","item":{"type":"UserMessage","content":[{"type":"text","text":"Hi"}]}}}"#)
            == ConversationTurn(fromUser: true, text: "Hi"))
        #expect(ConversationTurn.parse(#"{"type":"event_msg","payload":{"type":"item_completed","item":{"type":"AgentMessage","content":[{"type":"Text","text":"Done"}]}}}"#)
            == ConversationTurn(fromUser: false, text: "Done"))
        #expect(ConversationTurn.parse(#"{"message":{"role":"user","content":"<pasted_content id=\"4744\">\nlog\n</pasted_content>\nfix it"}}"#)?.text == "log\n\nfix it")
        #expect(ConversationTurn.parse(#"{"message":{"role":"user","content":[{"type":"text","text":"Go"},{"type":"text","text":"<system-reminder>x</system-reminder>"}]}}"#)?.text == "Go")
    }

    @Test func historyReadsOnlyRecentTurns() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let lines = (0..<35).map { #"{"message":{"role":"user","content":"\#($0)"}}"# }
        try (String(repeating: "x", count: 300_000) + "\n" + lines.joined(separator: "\n")).write(to: url, atomically: true, encoding: .utf8)
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let turns = ConversationTurn.recent(in: file)
        #expect(turns.count == 24 && turns.first?.text == "11" && turns.last?.text == "34")
        let home = URL(fileURLWithPath: "/Users/example")
        #expect(AgentTranscriptAccess.claude.permits("/Users/example/.claude/projects/repo/one.jsonl", home: home))
        #expect(!AgentTranscriptAccess.claude.permits("/Users/example/.claude/projects/../one.jsonl", home: home))
    }
}
