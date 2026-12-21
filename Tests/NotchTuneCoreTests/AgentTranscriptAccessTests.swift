import Foundation
import Testing
@testable import NotchTuneCore

struct AgentTranscriptAccessTests {
    @Test func scopeBeforeFileAccess() {
        let home = URL(fileURLWithPath: "/Users/example", isDirectory: true)
        let root = home.path + "/.codex/sessions/"
        #expect(AgentTranscriptAccess.codex.permits(root + "2026/test.jsonl", home: home))
        #expect(!AgentTranscriptAccess.cursor.permits(root + "test.jsonl", home: home))
        for path in [root + "../../Library/Messages/test.jsonl", root + "test.db", home.path + "/Library/Messages/chat.db",
                     home.path + "/.codex/sessions-copy/test.jsonl", root + "test\0.jsonl"] {
            #expect(!AgentTranscriptAccess.codex.permits(path, home: home))
        }
    }

    @Test func privateUsageAndNoLinkedTranscripts() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: dir) }
        let file = dir.appendingPathComponent("usage.json")
        try GeminiUsageLoader.cache(Data(#"{"windows":[{"label":"RPM","usedPercentage":42,"extra":"discard"}],"other":"discard"}"#.utf8), to: file)
        let stored = try String(contentsOf: file, encoding: .utf8)
        #expect(!stored.contains("discard"))
        let usage = try GeminiUsageLoader.load(from: file)
        #expect(usage?.windows.first?.usedPercentage == 42)
        let link = dir.appendingPathComponent("alias")
        try fm.createSymbolicLink(at: link, withDestinationURL: dir)
        #expect(AgentTranscriptAccess.openRegularFile(file.path) != nil)
        #expect(AgentTranscriptAccess.openRegularFile(link.appendingPathComponent("usage.json").path) == nil)
    }
}
