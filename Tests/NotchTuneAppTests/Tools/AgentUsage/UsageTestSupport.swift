import Foundation
@testable import NotchTuneApp

/// A folder that stands in for a home, removed after the test. Its real path
/// is used because the reader follows no links, and `/var` is one.
struct ScratchHome {
    let url: URL

    init() throws {
        let made = FileManager.default.temporaryDirectory.appendingPathComponent("usage-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        url = UsageLogRoot.canonical(made)
    }

    func remove() { try? FileManager.default.removeItem(at: url) }

    @discardableResult
    func write(_ path: String, _ lines: [String], modified: Date? = nil) throws -> URL {
        let file = url.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: file)
        if let modified { try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: file.path) }
        return file
    }

    func append(_ path: String, _ text: String) throws {
        let handle = try FileHandle(forWritingTo: url.appendingPathComponent(path))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
    }

    var sources: UsageScanner.Sources { UsageScanner.Sources(home: url) }
}

/// Synthetic log lines in each agent's shape.
enum Lines {
    static func stamp(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    static func claude(_ id: String, at date: Date, model: String = "claude-opus-5-6", input: Int = 100, output: Int = 50,
                       cacheRead: Int = 0, cacheWrite: Int = 0, folder: String = "/Users/someone/Projects/alpha",
                       extra: String = "", text: String = "hello") -> String {
        #"{"parentUuid":null,"isSidechain":false,"cwd":"\#(folder)","sessionId":"s1","message":{"model":"\#(model)","id":"\#(id)","type":"message","role":"assistant","content":[{"type":"text","text":"\#(text)"}],"usage":{"input_tokens":\#(input),"cache_creation_input_tokens":\#(cacheWrite),"cache_read_input_tokens":\#(cacheRead),"output_tokens":\#(output)\#(extra)}},"requestId":"req-\#(id)","type":"assistant","uuid":"u-\#(id)","timestamp":"\#(stamp(date))"}"#
    }

    static func codexMeta(_ id: String, folder: String = "/Users/someone/Projects/beta", at date: Date) -> String {
        #"{"timestamp":"\#(stamp(date))","type":"session_meta","payload":{"id":"\#(id)","cwd":"\#(folder)"}}"#
    }

    static func codexContext(_ model: String, at date: Date) -> String {
        #"{"timestamp":"\#(stamp(date))","type":"turn_context","payload":{"model":"\#(model)","cwd":"/Users/someone/Projects/beta"}}"#
    }

    static func codexTotal(_ input: Int, cached: Int, output: Int, last: (Int, Int, Int)? = nil, limits: String = "null", at date: Date) -> String {
        func usage(_ value: (Int, Int, Int)) -> String {
            #"{"input_tokens":\#(value.0),"cached_input_tokens":\#(value.1),"output_tokens":\#(value.2),"total_tokens":\#(value.0 + value.2)}"#
        }
        let lastUsage = last.map { #","last_token_usage":\#(usage($0))"# } ?? ""
        return #"{"timestamp":"\#(stamp(date))","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":\#(usage((input, cached, output)))\#(lastUsage)},"rate_limits":\#(limits)}}"#
    }

    static func codexRecord(_ id: String, model: String, input: Int, cached: Int, output: Int, at date: Date) -> String {
        #"{"timestamp":"\#(stamp(date))","type":"token_usage_record","payload":{"response_id":"\#(id)","model":"\#(model)","usage":{"input_tokens":\#(input),"cached_input_tokens":\#(cached),"output_tokens":\#(output),"total_tokens":\#(input + output)}}}"#
    }
}

/// Runs lines through the parser as one log would be.
func parseAll(_ lines: [String], _ agent: UsageAgent, state: UsageLogState = UsageLogState(),
              modified: Date = Date()) -> (events: [UsageLogEvent], state: UsageLogState) {
    var state = state
    var events: [UsageLogEvent] = []
    for line in lines {
        Array(line.utf8).withUnsafeBytes { events += UsageLogParser.parse($0, agent: agent, state: &state, modified: modified) }
    }
    return (events, state)
}

extension [UsageLogEvent] {
    var replies: [UsageEntry] {
        compactMap { if case .reply(let entry) = $0 { entry } else { nil } }
    }
}
