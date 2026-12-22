// Ported from Vorssaint (Services/AgentUsage/AgentOpenCodeReader.swift, Harness/OpenCodeReader.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import Darwin
import Foundation
import SQLite3

/// How far into OpenCode's database reading has got.
struct UsageOpenCodeCursor: Codable, Equatable, Sendable {
    struct Row: Codable, Equatable, Sendable {
        var rowid: Int64
        var id: String
    }

    var path = ""
    var identity: UInt64 = 0
    var modified = Date.distantPast
    /// The last row read.
    var rowid: Int64 = 0
    /// Replies still being written, with when each was last seen to change.
    var open: [String: Date] = [:]
    /// The rows read last, oldest first.
    var tail: [Row] = []
}

/// Reads OpenCode's own usage records from its SQLite database without
/// writing beside it. Only counts, model names, times and the session's
/// folder are taken out; messages never leave the database.
enum UsageOpenCodeReader {
    static let database = "opencode.db"
    /// Rows remembered to notice when the newest were deleted.
    private static let tailLength = 64
    /// A reply unchanged for this long is not being written any more.
    private static let abandoned: TimeInterval = 86_400

    /// When the database or its write-ahead log last changed; nil without a
    /// database.
    static func modified(_ path: String) -> Date? {
        guard let info = UsageLogFile.info(at: path) else { return nil }
        let wal = UsageLogFile.info(at: path + "-wal").map(UsageLogFile.modified) ?? .distantPast
        return max(UsageLogFile.modified(info), wal)
    }

    /// Reads the replies saved since the last look, or since `horizon` the
    /// first time, and those still being written. Returns false when the
    /// database couldn't be read; it is tried again next time.
    @discardableResult
    static func read(_ cursor: inout UsageOpenCodeCursor, since horizon: Date, now: Date = Date(),
                     shouldContinue: () -> Bool = { true }, entry: (UsageEntry) -> Void) -> Bool {
        guard shouldContinue(), let info = UsageLogFile.info(at: cursor.path),
              let changed = modified(cursor.path) else { return false }
        let identity = UInt64(info.st_ino)
        if identity == cursor.identity, changed == cursor.modified { return true }
        // Without its write-ahead log and that log's index, the database is
        // read as a plain file, with nothing to hold off a writer.
        let isAlone = [cursor.path + "-wal", cursor.path + "-shm"].contains { UsageLogFile.info(at: $0) == nil }
        if isAlone, (UsageLogFile.info(at: cursor.path + "-journal")?.st_size ?? 0) > 0 { return false }
        guard let db = open(cursor.path, isAlone: isAlone) else { return false }
        defer { sqlite3_close(db) }
        var next = cursor
        var entries: [UsageEntry] = []
        let finished = read(db, &next, identity: identity, changed: changed, since: horizon, now: now,
                            shouldContinue: shouldContinue) { entries.append($0) }
        // Written to meanwhile: what was read could be half of each.
        if isAlone, modified(cursor.path) != changed { return false }
        cursor = next
        entries.forEach(entry)
        return finished
    }

    private static func read(_ db: OpaquePointer, _ cursor: inout UsageOpenCodeCursor, identity: UInt64, changed: Date,
                             since horizon: Date, now: Date, shouldContinue: () -> Bool, entry: (UsageEntry) -> Void) -> Bool {
        // OpenCode 1 also has a `session_message` table, so only its session
        // table tells OpenCode 2's layout apart.
        let version2 = exists(db, "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'session_v2'")
        let messages = version2 ? "session_message" : "message"
        let sessions = version2 ? "session_v2" : "session"
        let floor = Int64(max(0, horizon.timeIntervalSince1970) * 1000)

        // SQLite keeps rows in the order they were saved and leaves an
        // updated row in place. New replies are the ones past the last row
        // read, unless a revert deleted that row and its number was reused.
        if identity != cursor.identity || !resumes(db, &cursor, table: messages) {
            cursor.rowid = 0
            cursor.open = [:]
            cursor.tail = []
        }

        let role = version2 ? "m.type" : field("$.role")
        // SQLite may weigh the two conditions in either order, so the JSON is
        // only opened for a reply recent enough to count.
        func recent(_ value: String) -> String { "CASE WHEN m.time_created >= \(floor) AND json_valid(m.data) THEN \(value) END" }
        let columns = [
            "m.rowid", "m.id", "m.session_id", "m.time_created", "s.directory", recent(role),
            recent("coalesce(json_extract(m.data, '$.modelID'), json_extract(m.data, '$.model.id'), json_extract(m.data, '$.model.modelID'))"),
            recent("json_extract(m.data, '$.tokens.input')"), recent("json_extract(m.data, '$.tokens.output')"),
            recent("json_extract(m.data, '$.tokens.reasoning')"), recent("json_extract(m.data, '$.tokens.cache.read')"),
            recent("json_extract(m.data, '$.tokens.cache.write')"), recent("json_extract(m.data, '$.cost')"),
            recent("json_extract(m.data, '$.time.completed') IS NULL"), recent("json_extract(m.data, '$.path.cwd')"),
            recent("json_extract(m.data, '$.status') = 'running'"),
        ]
        let select = "SELECT \(columns.joined(separator: ", ")) FROM \(messages) m JOIN \(sessions) s ON m.session_id = s.id"

        func take(_ row: OpaquePointer) {
            guard let id = text(row, 1), let session = text(row, 2), let role = text(row, 5) else { return }
            let isWriting: Bool
            switch role {
            case "assistant": isWriting = sqlite3_column_int(row, 13) != 0
            // OpenCode 2 records what compacting a session used in a row of its own.
            case "compaction": isWriting = sqlite3_column_int(row, 15) != 0
            default: return
            }
            if isWriting {
                let first = cursor.open[id] ?? now
                cursor.open[id] = now.timeIntervalSince(first) > abandoned ? nil : first
            } else {
                cursor.open[id] = nil
            }
            func count(_ column: Int32) -> Int { Int(min(max(0, sqlite3_column_int64(row, column)), 1_000_000_000_000)) }
            let reasoning = count(9)
            let tokens = UsageTokens(input: count(7), cacheWrite: count(11), cacheRead: count(10),
                                     output: count(8) + reasoning, reasoning: reasoning)
            // No single reply costs a million dollars: that's a damaged number.
            let cost = sqlite3_column_double(row, 12), recorded = cost < 1_000_000 ? cost : 0
            // A reply is saved before its answer arrives, and one that failed
            // never holds any usage.
            guard tokens.total > 0 || recorded > 0 else { return }
            let folder = text(row, 14) ?? text(row, 4) ?? ""
            entry(UsageEntry(
                key: UsageHash.of("opencode:\(session):\(id)"), agent: .opencode,
                date: UsageTimestamp.unix(Double(sqlite3_column_int64(row, 3))) ?? now, model: text(row, 6) ?? "",
                project: folder.isEmpty ? "" : UsageLogParser.projectName(folder), billable: UsageBillable(tokens: tokens),
                reportedCost: recorded > 0 ? recorded : nil
            ))
        }

        var finished = true
        // Replies still being written, in batches SQLite accepts.
        let open = Array(cursor.open.keys)
        for start in stride(from: 0, to: open.count, by: 200) {
            let ids = open[start..<min(start + 200, open.count)]
            let marks = ids.map { _ in "?" }.joined(separator: ", ")
            var found = Set<String>()
            let ran = each(db, "\(select) WHERE m.id IN (\(marks))", bind: { statement in
                for (offset, id) in ids.enumerated() { sqlite3_bind_text(statement, Int32(offset + 1), id, -1, transient) }
            }, shouldContinue: shouldContinue) { row in
                if let id = text(row, 1) { found.insert(id) }
                take(row)
            }
            finished = finished && ran
            // Deleted with its session, or by a revert.
            if ran { for id in ids where !found.contains(id) { cursor.open[id] = nil } }
        }

        // An upgraded database's history was copied session by session, so
        // its rows are not in time order and older ones are passed by date.
        let ran = each(db, "\(select) WHERE m.rowid > ? ORDER BY m.rowid", bind: { sqlite3_bind_int64($0, 1, cursor.rowid) },
                       shouldContinue: shouldContinue) { row in
            cursor.rowid = sqlite3_column_int64(row, 0)
            if let id = text(row, 1) {
                cursor.tail.append(.init(rowid: cursor.rowid, id: id))
                if cursor.tail.count > tailLength { cursor.tail.removeFirst() }
            }
            take(row)
        }
        finished = finished && ran
        cursor.identity = identity
        // Read again next time if this was cut short.
        cursor.modified = finished ? changed : .distantPast
        return finished
    }

    // MARK: SQLite

    /// Opens the database so that SQLite can neither change it nor create
    /// anything beside it.
    private static func open(_ path: String, isAlone: Bool) -> OpaquePointer? {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "?#%;")
        guard let escaped = path.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        let uri = "file:\(escaped)?mode=ro" + (isAlone ? "&immutable=1" : "&readonly_shm=1")
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX | SQLITE_OPEN_NOFOLLOW
        guard sqlite3_open_v2(uri, &db, flags, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return nil
        }
        sqlite3_busy_timeout(db, 500)
        return db
    }

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    /// Runs a query; false when it failed or was cut short.
    private static func each(_ db: OpaquePointer, _ sql: String, bind: (OpaquePointer) -> Void,
                             shouldContinue: () -> Bool, row: (OpaquePointer) -> Void) -> Bool {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return false }
        defer { sqlite3_finalize(statement) }
        bind(statement)
        while true {
            guard shouldContinue() else { return false }
            switch sqlite3_step(statement) {
            case SQLITE_ROW: row(statement)
            case SQLITE_DONE: return true
            default: return false
            }
        }
    }

    /// False when none of the rows read last is still there. When only the
    /// newest are gone, reading goes on after the newest one left.
    private static func resumes(_ db: OpaquePointer, _ cursor: inout UsageOpenCodeCursor, table: String) -> Bool {
        guard !cursor.tail.isEmpty else { return true }
        for index in cursor.tail.indices.reversed() {
            let known = cursor.tail[index]
            var isThere = false
            _ = each(db, "SELECT id FROM \(table) WHERE rowid = ?", bind: { sqlite3_bind_int64($0, 1, known.rowid) },
                     shouldContinue: { true }) { isThere = text($0, 0) == known.id }
            guard isThere else { continue }
            cursor.rowid = known.rowid
            cursor.tail.removeSubrange((index + 1)...)
            return true
        }
        return false
    }

    private static func text(_ statement: OpaquePointer, _ column: Int32) -> String? {
        sqlite3_column_text(statement, column).map { String(cString: $0) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    private static func field(_ path: String) -> String { "json_extract(m.data, '\(path)')" }

    private static func exists(_ db: OpaquePointer, _ query: String) -> Bool {
        var found = false
        _ = each(db, query, bind: { _ in }, shouldContinue: { true }) { _ in found = true }
        return found
    }
}
