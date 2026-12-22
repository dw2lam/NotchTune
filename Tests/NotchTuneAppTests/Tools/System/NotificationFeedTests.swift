import Foundation
import SQLite3
import SwiftUI
import Testing
@testable import NotchTuneApp

/// A made-up database in a temporary folder; never the real one.
private final class FakeDatabase {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("notchtune-feed-\(UUID().uuidString)")
    var path: String { folder.appendingPathComponent("db").path }
    private var handle: OpaquePointer?

    init(schema: String = "CREATE TABLE app (app_id INTEGER PRIMARY KEY, identifier VARCHAR); CREATE TABLE record (rec_id INTEGER PRIMARY KEY, app_id INTEGER, uuid BLOB, data BLOB, delivered_date REAL);") throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(sqlite3_open(path, &handle) == SQLITE_OK)
        run("PRAGMA journal_mode=WAL;")
        run(schema)
    }

    deinit {
        sqlite3_close(handle)
        try? FileManager.default.removeItem(at: folder)
    }

    func run(_ sql: String) { #expect(sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK) }

    func add(_ id: Int, app: Int, title: String?, body: String = "secret words", date: Double) throws {
        var request: [String: Any] = ["body": body]
        request["titl"] = title
        let data = try PropertyListSerialization.data(fromPropertyList: ["app": "x", "req": request], format: .binary, options: 0)
        let hex = data.map { String(format: "%02x", $0) }.joined()
        run("INSERT INTO record VALUES (\(id), \(app), x'00', x'\(hex)', \(date));")
    }
}

@MainActor
struct NotificationFeedTests {
    private func filled() throws -> FakeDatabase {
        let database = try FakeDatabase()
        database.run("INSERT INTO app VALUES (1, 'com.example.mail'), (2, 'com.example.chat');")
        try database.add(1, app: 1, title: "Invoice ready", date: 700_000_000)
        try database.add(2, app: 2, title: "Sam", date: 700_000_300)
        try database.add(3, app: 1, title: nil, date: 700_000_100)
        database.run("INSERT INTO record VALUES (4, 2, x'00', x'ffff', NULL), (5, 2, x'00', x'ffff', 700000200);")
        return database
    }

    @Test
    func theNewestComeFirstWithoutTheirMessages() throws {
        let database = try filled()
        guard case let .items(items) = NotificationDatabase(path: database.path).newest(10) else { Issue.record("no items"); return }
        #expect(items.map(\.id) == [2, 5, 3, 1])
        #expect(items.map(\.title) == ["Sam", "", "", "Invoice ready"])
        #expect(items[0].bundleIdentifier == "com.example.chat")
        #expect(items[0].date == Date(timeIntervalSinceReferenceDate: 700_000_300))
        #expect(!String(describing: items).contains("secret"))
        guard case let .items(two) = NotificationDatabase(path: database.path).newest(2) else { Issue.record("no items"); return }
        #expect(two.count == 2)
    }

    /// However many a hidden app sends, the others are still found.
    @Test
    func hiddenAppsDontCrowdOutTheRest() throws {
        let database = try filled()
        for id in 10..<60 { try database.add(id, app: 2, title: "Again", date: 700_001_000 + Double(id)) }
        let hiding = NotificationDatabase(path: database.path).newest(2, hiding: ["com.example.other", "com.example.chat"])
        guard case let .items(items) = hiding else { Issue.record("no items"); return }
        #expect(items.map(\.id) == [3, 1])
    }

    @Test
    func anythingUnexpectedIsAnAnswer() throws {
        let other = try FakeDatabase(schema: "CREATE TABLE record (id INTEGER);")
        #expect(NotificationDatabase(path: other.path).newest(5) == .unreadable)
        #expect(NotificationDatabase(path: other.path + "-missing").newest(5) == .unreadable)
        let junk = other.folder.appendingPathComponent("junk")
        try Data("not a database, whatever it says".utf8).write(to: junk)
        #expect(NotificationDatabase(path: junk.path).newest(5) == .unreadable)
        try Data().write(to: junk)
        #expect(NotificationDatabase(path: junk.path).newest(5) == .unreadable)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: junk.path)
        #expect(NotificationDatabase(path: junk.path).newest(5) == .needsAccess)
        #expect(NotificationDatabase.title(in: Data([1, 2])) == "")
    }

    @Test
    func eachMacOSKeepsItSomewhereElse() {
        func path(_ major: Int, _ minor: Int) -> String? {
            NotificationDatabase.location(
                for: .init(majorVersion: major, minorVersion: minor, patchVersion: 0), home: "/h", userDirectory: "/u/0/"
            )
        }
        #expect(path(14, 6) == "/u/0/com.apple.notificationcenter/db2/db")
        let group = "/h/Library/Group Containers/group.com.apple.usernoted/db2/db"
        #expect(path(15, 0) == group && path(26, 2) == group)
        #expect(path(26, 3) == nil && path(27, 0) == nil && path(27, 3) == nil)
    }

    private func make(_ context: ToolContext, _ path: String?, _ signal: FakeSignal) -> NotificationFeedModule {
        NotificationFeedModule(context, system: .init(
            path: path, watch: { _, fire in signal.signal(fire) },
            appName: { $0.hasSuffix("mail") ? "Mail" : "Messages" }, openApp: { _ in }
        ))
    }

    @Test
    func itReadsOnlyWhileTheShelfIsOpen() async throws {
        let database = try filled()
        try await withSystemContext { context in
            let signal = FakeSignal()
            let module = make(context, database.path, signal)
            module.setLive(true)
            #expect(module.result == nil && signal.count == 0)
            module.start()
            #expect(signal.count == 0)
            module.setLive(true)
            await waitUntilTrue { module.items.count == 4 && signal.count == 1 }
            try database.add(9, app: 2, title: "New", date: 700_000_900)
            signal.fire()
            signal.fire()
            await waitUntilTrue { module.items.first?.title == "New" }
            try renderToolView(module.notchSection(isLive: true)!, name: "notificationFeed")
            module.setLive(true)
            module.hideApp(of: module.items[0])
            await waitUntilTrue { module.items.map(\.id) == [3, 1] }
            #expect(make(context, nil, signal).hiddenApps == ["com.example.chat"])
            module.showAllApps()
            await waitUntilTrue { module.items.count == 5 }
            module.setLive(false)
            #expect(signal.count == 0)
            module.stop()
            #expect(module.result == nil)
        }
    }

    @Test
    func aMacThatWontShareSaysSo() async throws {
        try await withSystemContext { context in
            let signal = FakeSignal()
            let closed = make(context, nil, signal)
            #expect(closed.unavailableReason != nil && closed.notchSection(isLive: true) == nil)
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("notchtune-\(UUID().uuidString)")
            try Data().write(to: folder)
            defer { try? FileManager.default.removeItem(at: folder) }
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: folder.path)
            let locked = make(context, folder.path, signal)
            #expect(locked.unavailableReason == nil)
            locked.start()
            locked.setLive(true)
            await waitUntilTrue { locked.result == .needsAccess }
            #expect(signal.count == 0)
            try renderToolView(locked.notchSection(isLive: true)!, name: "notificationFeed-access")
        }
    }

    @Test
    func timesReadPlainly() {
        let now = Date(timeIntervalSinceReferenceDate: 700_000_000)
        #expect(NotificationFeedRowTime.text(now, now: now) == now.formatted(date: .omitted, time: .shortened))
        #expect(!NotificationFeedRowTime.text(now.addingTimeInterval(-200_000), now: now).contains(":"))
    }
}
