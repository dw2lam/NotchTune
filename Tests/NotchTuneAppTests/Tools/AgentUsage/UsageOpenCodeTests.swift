import Foundation
import SQLite3
import Testing
@testable import NotchTuneApp

struct UsageOpenCodeTests {
    private let now = Date()

    /// A database made the way OpenCode makes one.
    private final class Database {
        let path: String
        private var db: OpaquePointer?

        init(_ path: String, version2: Bool, log: Bool = false) {
            self.path = path
            sqlite3_open(path, &db)
            if log { run("PRAGMA journal_mode = WAL") }
            if version2 {
                run("CREATE TABLE session_v2 (id text PRIMARY KEY, directory text NOT NULL)")
                run("CREATE TABLE session_message (id text PRIMARY KEY, session_id text, type text, seq integer, time_created integer, time_updated integer, data text)")
                run("INSERT INTO session_v2 VALUES ('s', '/w/delta')")
            } else {
                run("CREATE TABLE session (id text PRIMARY KEY, directory text NOT NULL)")
                run("CREATE TABLE message (id text PRIMARY KEY, session_id text, time_created integer, time_updated integer, data text)")
                run("INSERT INTO session VALUES ('s', '/w/delta')")
            }
        }

        func run(_ sql: String) {
            var message: UnsafeMutablePointer<CChar>?
            if sqlite3_exec(db, sql, nil, nil, &message) != SQLITE_OK { Issue.record("\(message.map { String(cString: $0) } ?? "")") }
        }

        func close() { sqlite3_close(db); db = nil }
        deinit { close() }
    }

    private func data(_ role: String?, input: Int, output: Int = 1, model: String = "claude-opus-5-6", version2: Bool, completed: Bool = true,
                      cost: Double = 0) -> String {
        let name = version2 ? #""model":{"id":"\#(model)","providerID":"x"}"# : #""modelID":"\#(model)""#
        let role = role.map { #""role":"\#($0)","# } ?? ""
        return #"{\#(role)\#(name),"cost":\#(cost),"tokens":{"input":\#(input),"output":\#(output),"reasoning":2,"cache":{"read":10,"write":5}},"time":{"created":1\#(completed ? #","completed":2"# : "")}}"#
    }

    private func milliseconds(_ date: Date) -> Int { Int(date.timeIntervalSince1970 * 1000) }

    private func read(_ cursor: inout UsageOpenCodeCursor) -> [UsageEntry] {
        var entries: [UsageEntry] = []
        let finished = UsageOpenCodeReader.read(&cursor, since: UsageLedger.horizon(now), now: now) { entries.append($0) }
        #expect(finished)
        return entries
    }

    private func touch(_ path: String, _ seconds: Double) throws {
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(seconds)], ofItemAtPath: path)
    }

    @Test(arguments: [false, true])
    func repliesAreReadOnceAndUntilTheyFinish(version2: Bool) throws {
        let home = try ScratchHome()
        defer { home.remove() }
        let path = home.url.appendingPathComponent("opencode.db").path
        let database = Database(path, version2: version2)
        func add(_ id: String, _ role: String, input: Int, at date: Date, completed: Bool = true) {
            let time = milliseconds(date)
            if version2 {
                database.run("INSERT INTO session_message VALUES ('\(id)', 's', '\(role)', 1, \(time), \(time), '\(data(nil, input: input, version2: true, completed: completed))')")
            } else {
                database.run("INSERT INTO message VALUES ('\(id)', 's', \(time), \(time), '\(data(role, input: input, version2: false, completed: completed))')")
            }
        }
        add("old", "assistant", input: 9, at: now.addingTimeInterval(-60 * 86_400))
        add("user", "user", input: 9, at: now)
        add("a", "assistant", input: 100, at: now)
        add("b", "assistant", input: 200, at: now, completed: false)
        try touch(path, 0)

        var cursor = UsageOpenCodeCursor(path: path)
        let first = read(&cursor)
        #expect(first.map(\.billable.tokens.input) == [100, 200])
        #expect(first.first?.billable.tokens == UsageTokens(input: 100, cacheWrite: 5, cacheRead: 10, output: 3, reasoning: 2))
        #expect(first.first?.project == "delta")
        #expect(first.first?.model == "claude-opus-5-6")
        #expect(Set(cursor.open.keys) == ["b"])
        #expect(read(&cursor).isEmpty)

        let table = version2 ? "session_message" : "message"
        database.run("UPDATE \(table) SET data = '\(data(version2 ? nil : "assistant", input: 250, version2: version2))' WHERE id = 'b'")
        add("c", "assistant", input: 300, at: now)
        try touch(path, 5)
        #expect(read(&cursor).map(\.billable.tokens.input).sorted() == [250, 300])
        #expect(cursor.open.isEmpty)

        // A revert deletes the newest reply, and its row number is used again.
        database.run("DELETE FROM \(table) WHERE id = 'c'")
        add("d", "assistant", input: 400, at: now)
        try touch(path, 10)
        #expect(read(&cursor).map(\.billable.tokens.input) == [400])
    }

    @Test func aCostNoReplyCanHaveIsNotCounted() throws {
        let home = try ScratchHome()
        defer { home.remove() }
        let path = home.url.appendingPathComponent("opencode.db").path
        let database = Database(path, version2: false), time = milliseconds(now)
        for (index, cost) in [0.5, 1e300].enumerated() {
            database.run("INSERT INTO message VALUES ('\(index)', 's', \(time), \(time), '\(data("assistant", input: 1, version2: false, cost: cost))')")
        }
        try touch(path, 0)
        var cursor = UsageOpenCodeCursor(path: path)
        #expect(read(&cursor).map(\.reportedCost) == [0.5, nil])
    }

    private func contents(_ folder: URL) throws -> [String: Data] {
        var found: [String: Data] = [:]
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
            found[name] = try Data(contentsOf: folder.appendingPathComponent(name))
        }
        return found
    }

    /// Replies still in the write-ahead log count, and reading leaves the
    /// agent's folder as it was.
    @Test func theLogIsReadWithoutTouchingTheFolder() throws {
        let home = try ScratchHome()
        defer { home.remove() }
        let live = home.url.appendingPathComponent("live"), left = home.url.appendingPathComponent("left")
        try FileManager.default.createDirectory(at: live, withIntermediateDirectories: true)
        let database = Database(live.appendingPathComponent("opencode.db").path, version2: true, log: true)
        let time = milliseconds(now)
        database.run("INSERT INTO session_message VALUES ('a', 's', 'assistant', 1, \(time), \(time), '\(data(nil, input: 100, version2: true))')")

        // As a killed OpenCode leaves its files behind.
        try FileManager.default.copyItem(at: live, to: left)
        let before = try contents(left)
        #expect(before.count == 3)
        var cursor = UsageOpenCodeCursor(path: left.appendingPathComponent("opencode.db").path)
        #expect(read(&cursor).count == 1)
        #expect(try contents(left) == before)

        // A database on its own stays that way.
        database.close()
        for name in ["opencode.db-wal", "opencode.db-shm"] { try? FileManager.default.removeItem(at: live.appendingPathComponent(name)) }
        let closed = try contents(live)
        cursor = UsageOpenCodeCursor(path: live.appendingPathComponent("opencode.db").path)
        #expect(read(&cursor).count == 1)
        #expect(try contents(live) == closed)
    }

    /// The same while another process has the database open and is writing.
    @Test func aRunningOpenCodeIsReadWithoutTouchingItsFiles() async throws {
        let home = try ScratchHome()
        defer { home.remove() }
        let folder = home.url.appendingPathComponent("data")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let path = folder.appendingPathComponent("opencode.db").path
        Database(path, version2: true, log: true).close()

        let writer = Process(), input = Pipe(), output = Pipe()
        writer.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        writer.arguments = [path]
        writer.standardInput = input
        writer.standardOutput = output
        try writer.run()
        defer { try? input.fileHandleForWriting.close(); writer.waitUntilExit() }
        let time = milliseconds(now)
        func add(_ id: String) throws {
            let sql = "INSERT INTO session_message VALUES ('\(id)', 's', 'assistant', 1, \(time), \(time), '\(data(nil, input: 100, version2: true))');\nSELECT 'done';\n"
            try input.fileHandleForWriting.write(contentsOf: Data(sql.utf8))
            #expect(String(decoding: output.fileHandleForReading.availableData, as: UTF8.self).contains("done"))
        }
        try add("a")
        let before = try contents(folder)
        #expect(before.count == 3)
        var cursor = UsageOpenCodeCursor(path: path)
        #expect(read(&cursor).count == 1)
        #expect(try contents(folder) == before)
        try add("b")
        #expect(read(&cursor).count == 1)
    }

    @Test func aDatabaseThatIsNotOneIsLeftAlone() throws {
        let home = try ScratchHome()
        defer { home.remove() }
        let file = try home.write("opencode.db", ["not a database"])
        var cursor = UsageOpenCodeCursor(path: file.path)
        #expect(!UsageOpenCodeReader.read(&cursor, since: .distantPast) { _ in Issue.record("read something") })
        // Nor is one with a write under way.
        Database(home.url.appendingPathComponent("busy.db").path, version2: true).close()
        try home.write("busy.db-journal", ["x"])
        cursor = UsageOpenCodeCursor(path: home.url.appendingPathComponent("busy.db").path)
        #expect(!UsageOpenCodeReader.read(&cursor, since: .distantPast) { _ in Issue.record("read something") })
        let link = home.url.appendingPathComponent("link.db")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        #expect(UsageOpenCodeReader.modified(link.path) == nil)
    }
}
