import Foundation
import Testing
@testable import NotchTuneApp

struct UsageParserTests {
    private let date = Date(timeIntervalSince1970: 1_798_000_000)

    @Test func claudeRepliesCarryEveryBilledCount() throws {
        let extra = #","cache_creation":{"ephemeral_1h_input_tokens":30},"output_tokens_details":{"thinking_tokens":20},"server_tool_use":{"web_search_requests":2},"speed":"fast","inference_geo":"us""#
        let line = Lines.claude("m1", at: date, input: 10, output: 40, cacheRead: 500, cacheWrite: 70, extra: extra)
        let reply = try #require(parseAll([line], .claude).events.replies.first)
        #expect(reply.billable.tokens == UsageTokens(input: 10, cacheWrite: 70, cacheRead: 500, output: 40, reasoning: 20))
        #expect(reply.billable.longCacheWrite == 30)
        #expect(reply.billable.webSearches == 2)
        #expect(reply.billable.tier == .fast)
        #expect(reply.billable.domestic)
        #expect(reply.model == "claude-opus-5-6")
        #expect(reply.project == "alpha")
        #expect(abs(reply.date.timeIntervalSince(date)) < 0.01)
    }

    @Test func claudeSkipsWhatIsNotAReply() {
        let quoted = #"{"type":"user","sessionId":"s","message":{"role":"user","content":[{"type":"tool_result","content":"{\"type\":\"assistant\",\"message\":{\"usage\":{\"input_tokens\":999}}}"}]}}"#
        let nested = #"{"type":"user","toolUseResult":{"type":"assistant","message":{"model":"claude-opus-5-6","usage":{"input_tokens":9}}}}"#
        let synthetic = Lines.claude("m", at: date, model: "<synthetic>")
        #expect(parseAll([quoted, nested, synthetic, "", "{", "not json \"usage\": \"type\":\"assistant\""], .claude).events.isEmpty)
    }

    @Test func claudeKeepsTheSessionsFirstFolder() {
        let lines = [Lines.claude("a", at: date, folder: "/w/one/.claude/worktrees/x"), Lines.claude("b", at: date, folder: "/w/two")]
        #expect(parseAll(lines, .claude).events.replies.map(\.project) == ["one", "one"])
    }

    @Test func codexTotalsBecomeResponses() {
        let lines = [
            Lines.codexMeta("t1", at: date), Lines.codexContext("gpt-6.2-sol", at: date),
            Lines.codexTotal(1000, cached: 400, output: 50, last: (1000, 400, 50), at: date),
            // Repeated when only the limits changed.
            Lines.codexTotal(1000, cached: 400, output: 50, last: (1000, 400, 50), at: date),
            Lines.codexTotal(3000, cached: 1400, output: 90, at: date),
        ]
        let replies = parseAll(lines, .codex).events.replies
        #expect(replies.map(\.billable.tokens) == [
            UsageTokens(input: 600, cacheRead: 400, output: 50), UsageTokens(input: 1000, cacheRead: 1000, output: 40),
        ])
        #expect(replies.allSatisfy { $0.model == "gpt-6.2-sol" && $0.project == "beta" })
        #expect(Set(replies.map(\.key)).count == 2)
    }

    @Test func codexRecordsReplaceTotalsAndNameTheirModel() {
        let lines = [
            Lines.codexMeta("t1", at: date), Lines.codexContext("gpt-6.2-sol", at: date),
            Lines.codexRecord("r1", model: "gpt-6.2-astra", input: 100, cached: 60, output: 5, at: date),
            Lines.codexTotal(100, cached: 60, output: 5, at: date),
        ]
        let replies = parseAll(lines, .codex).events.replies
        #expect(replies.count == 1)
        #expect(replies.first?.model == "gpt-6.2-astra")
        #expect(replies.first?.billable.tokens == UsageTokens(input: 40, cacheRead: 60, output: 5))
    }

    @Test func codexCopiedHistoryKeepsTheLogsOwnProject() {
        let lines = [Lines.codexMeta("child", folder: "/w/child", at: date), Lines.codexMeta("parent", folder: "/w/parent", at: date)]
        let state = parseAll(lines, .codex).state
        #expect(state.project == "child")
        #expect(state.totalsSession == "parent")
    }

    @Test func codexToolOutputThatLooksLikeUsageIsIgnored() {
        let line = #"{"timestamp":"2026-12-01T10:00:00Z","type":"response_item","payload":{"type":"function_call_output","output":"{\"type\":\"token_usage_record\"}","usage":{"input_tokens":5}}}"#
        #expect(parseAll([line], .codex).events.isEmpty)
    }

    @Test func codexLimitsKeepOnlyTheMainAllowance() throws {
        let main = #"{"limit_id":"codex","primary":{"used_percent":42.5,"window_minutes":300,"resets_in_seconds":600},"secondary":{"used_percent":180,"window_minutes":10080,"resets_at":1798100000},"plan_type":"plus"}"#
        let other = #"{"limit_id":"codex_spark","primary":{"used_percent":99,"window_minutes":300}}"#
        let events = parseAll([Lines.codexTotal(0, cached: 0, output: 0, limits: main, at: date),
                               Lines.codexTotal(0, cached: 0, output: 0, limits: other, at: date)], .codex).events
        guard case .codexLimits(let reading) = try #require(events.first), events.count == 1 else { Issue.record("\(events)"); return }
        #expect(reading.windows.map(\.usedPercent) == [42.5, 100])
        #expect(reading.windows.map(\.minutes) == [300, 10080])
        #expect(abs((reading.windows[0].resetsAt ?? .distantPast).timeIntervalSince(date) - 600) < 0.01)
        #expect(reading.plan == "plus")
    }

    @Test func copilotCountsRepliesThenTheSessionsTokens() {
        func line(_ type: String, _ data: String, id: String = UUID().uuidString) -> String {
            #"{"type":"\#(type)","id":"\#(id)","timestamp":"\#(Lines.stamp(date))","data":\#(data)}"#
        }
        let metrics = #"{"modelMetrics":{"claude-sonnet-5.5":{"requests":{"count":2},"usage":{"inputTokens":0,"outputTokens":30},"tokenDetails":{"input":{"tokenCount":10},"cache_read":{"tokenCount":90},"output":{"tokenCount":30}}}}}"#
        let grown = metrics.replacingOccurrences(of: #""tokenCount":30"#, with: #""tokenCount":45"#)
        let (events, _) = parseAll([
            line("session.start", #"{"sessionId":"c1","selectedModel":"claude-sonnet-5.5","context":{"cwd":"/w/gamma"}}"#),
            line("assistant.message", #"{"messageId":"m1","apiCallId":"a1"}"#),
            // A second message of the same call.
            line("assistant.message", #"{"messageId":"m2","apiCallId":"a1"}"#),
            line("session.shutdown", metrics, id: "end1"),
            line("session.shutdown", grown, id: "end2"),
        ], .copilot)
        let replies = events.replies
        #expect(replies.reduce(0) { $0 + $1.replies } == 2)
        #expect(replies.reduce(0) { $0 + $1.billable.tokens.output } == 45)
        #expect(replies.reduce(0) { $0 + $1.billable.tokens.cacheRead } == 90)
        #expect(replies.allSatisfy { $0.project == "gamma" })
        #expect(UsagePricing.price(for: "claude-sonnet-5.5") == UsagePricing.price(for: "claude-sonnet-5-5"))
    }

    @Test func cursorRepliesAreDatedByTheirPrompt() throws {
        let prompt = #"{"role":"user","message":{"content":[{"type":"text","text":"<timestamp>Wednesday, Nov 18, 2026, 6:09 PM (UTC+8)</timestamp>\n<user_query>do it</user_query>"}]}}"#
        let bare = #"{"role":"assistant","message":{"content":[{"type":"text","text":"ok"}]}}"#
        let counted = #"{"role":"assistant","message":{"id":"x","model":"gpt-6.2-sol","usage":{"input_tokens":7,"output_tokens":3}}}"#
        let replies = parseAll([prompt, bare, counted], .cursor).events.replies
        #expect(replies.count == 2)
        #expect(replies.map(\.date) == Array(repeating: try #require(UsageTimestamp.parse("2026-11-18T10:09:00Z")), count: 2))
        #expect(replies.map(\.isUnmetered) == [true, false])
        #expect(replies[1].billable.tokens.total == 10)
    }

    @Test func cursorFoldersReadBackFromTheirSlug() {
        let folders: Set<String> = ["/Users/someone/Developer", "/Users/someone/Developer/my-app"]
        func name(_ slug: String) -> String { UsageLogParser.cursorProject(slug: slug, home: "/Users/someone") { folders.contains($0) } }
        #expect(name("Users-someone-Developer-my-app") == "my-app")
        #expect(name("Users-someone-Gone-thing") == "Gone-thing")
        #expect(name("Users-someone") == "someone" || name("Users-someone") == "Home folder")
        var looked = false
        #expect(UsageLogParser.cursorProject(slug: "Users-someone-Documents-notes", home: "/Users/someone") { _ in looked = true; return true } == "notes")
        #expect(!looked)
    }

    @Test func timestamps() throws {
        let expected = Date(timeIntervalSince1970: 1_790_034_165)
        #expect(UsageTimestamp.parse("2026-09-21T23:42:45Z") == expected)
        #expect(UsageTimestamp.parse("2026-09-22T01:42:45+02:00") == expected)
        #expect(abs(try #require(UsageTimestamp.parse("2026-09-21T23:42:45.078Z")).timeIntervalSince(expected) - 0.078) < 0.0001)
        for bad in ["", "2026-09-21", "2026-13-21T23:42:45Z", "2026-02-30T23:42:45Z", "2026-09-21T23:42:45", "2026-09-21T23:42:45Zjunk"] {
            #expect(UsageTimestamp.parse(bad) == nil, "\(bad)")
        }
        #expect(UsageTimestamp.unix(1_790_034_165_000) == expected)
    }

    @Test func damagedJSONIsRefused() {
        for text in ["", "{", "[]", #"{"a":1"#, #"{"a":}"#, #"{"a":1,"a":2}"#, #"{"a":"open}"#, String(repeating: "[", count: 400)] {
            #expect(UsageLogObject(Data(text.utf8)) == nil, "\(text.prefix(20))")
        }
        let object = UsageLogObject(Data(#" { "n" : -5 , "big" : 1e99, "s" : "a\"b\\", "o":{"x":true}, "z":null } "#.utf8))
        #expect(object?.int("n") == 0)
        #expect(object?.int("big") == 1_000_000_000_000)
        #expect(object?.string("s") == #"a"b\"#)
        #expect(object?.object("o")?.isTrue("x") == true)
        #expect(object?.has("z") == false)
    }
}
