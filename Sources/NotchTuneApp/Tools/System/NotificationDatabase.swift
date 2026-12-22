import Foundation
import SQLite3

/// A notification macOS showed: which app, its title and when. Its
/// message is never kept.
struct FeedNotification: Equatable, Identifiable, Sendable {
    let id: Int64
    let bundleIdentifier: String
    let title: String
    let date: Date
}

/// Reads the list macOS keeps for Notification Center. Read-only, and every
/// surprise (another layout, a locked file) is an answer, not an error: the
/// format is macOS's own business and changes.
struct NotificationDatabase: Sendable {
    enum Result: Equatable, Sendable {
        case items([FeedNotification])
        /// macOS wants Full Disk Access first.
        case needsAccess
        case unreadable
    }

    let path: String

    /// Where this macOS keeps it. macOS 26.3 moved it out of every app's
    /// reach (CVE-2026-20648); what it left behind is empty.
    static func location(
        for version: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,
        home: String = NSHomeDirectory(), userDirectory: String? = Self.userDirectory
    ) -> String? {
        switch (version.majorVersion, version.minorVersion) {
        case (..<15, _): userDirectory.map { $0 + "com.apple.notificationcenter/db2/db" }
        case (..<26, _), (26, ..<3): home + "/Library/Group Containers/group.com.apple.usernoted/db2/db"
        default: nil
        }
    }

    static var userDirectory: String? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard confstr(_CS_DARWIN_USER_DIR, &buffer, buffer.count) > 0 else { return nil }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// The newest `limit`, newest first, without those of the `hidden` apps.
    /// Blocks; call it off the main actor.
    func newest(_ limit: Int, hiding hidden: [String] = []) -> Result {
        let file = open(path, O_RDONLY)
        guard file >= 0 else { return errno == EPERM || errno == EACCES ? .needsAccess : .unreadable }
        close(file)

        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        guard sqlite3_open_v2(path, &database, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else { return .unreadable }
        sqlite3_busy_timeout(database, 250)

        let query = """
        SELECT record.rec_id, app.identifier, record.data, record.delivered_date
        FROM record JOIN app ON app.app_id = record.app_id
        WHERE record.delivered_date IS NOT NULL AND app.identifier NOT IN (\(hidden.map { _ in "?" }.joined(separator: ", ")))
        ORDER BY record.delivered_date DESC LIMIT ?
        """
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        // A column that's gone or renamed fails here.
        guard sqlite3_prepare_v2(database, query, -1, &statement, nil) == SQLITE_OK,
              sqlite3_bind_int(statement, Int32(hidden.count + 1), Int32(clamping: limit)) == SQLITE_OK else { return .unreadable }
        for (index, identifier) in hidden.enumerated() {
            let copied = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            guard sqlite3_bind_text(statement, Int32(index + 1), identifier, -1, copied) == SQLITE_OK else { return .unreadable }
        }
        var items: [FeedNotification] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                guard let identifier = sqlite3_column_text(statement, 1) else { continue }
                var data = Data()
                if let bytes = sqlite3_column_blob(statement, 2) {
                    data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 2)))
                }
                items.append(FeedNotification(
                    id: sqlite3_column_int64(statement, 0), bundleIdentifier: String(cString: identifier),
                    title: Self.title(in: data),
                    date: Date(timeIntervalSinceReferenceDate: sqlite3_column_double(statement, 3))
                ))
            case SQLITE_DONE: return .items(items)
            default: return .unreadable
            }
        }
    }

    /// Only the title is taken out of a record.
    static func title(in data: Data) -> String {
        guard let record = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let request = record["req"] as? [String: Any], let title = request["titl"] as? String else { return "" }
        return String(title.prefix(200))
    }
}
