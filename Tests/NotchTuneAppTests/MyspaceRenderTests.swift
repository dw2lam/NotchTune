import AppKit
import SwiftUI
import Testing
@testable import NotchTuneApp

/// Renders Myspace, which holds the reminders now, offscreen: the stream
/// with Up Next on top, the Reminders filter, and the composer with the
/// bell on. Set `NOTCHTUNE_MYSPACE_RENDER_DIR` to also write the PNGs.
@MainActor
struct MyspaceRenderTests {
    @Test
    func theStreamPinsUpNextAboveTheDays() throws {
        let store = try seededStore()
        #expect(store.activeReminders.count == 2)
        _ = try render(MyspacePanelView(store: store, onFilesHeld: {}), name: "myspace-all")
    }

    @Test
    func theRemindersFilterShowsUpNextThenDone() throws {
        let store = try seededStore()
        #expect(store.archivedReminders.count == 1)
        _ = try render(MyspacePanelView(store: store, onFilesHeld: {}, filter: .reminders), name: "myspace-reminders")
    }

    @Test
    func theBellTurnsTheComposerIntoAReminder() throws {
        let store = try seededStore()
        _ = try render(MyspacePanelView(store: store, onFilesHeld: {}, composesReminder: true), name: "myspace-bell")
    }

    @Test
    func emptyRemindersSayHowToMakeOne() throws {
        let store = MyspaceStore(rootURL: Self.temporaryRoot(), notificationsEnabled: false)
        _ = try render(MyspacePanelView(store: store, onFilesHeld: {}, filter: .reminders), name: "myspace-reminders-empty")
    }

    private func seededStore() throws -> MyspaceStore {
        let store = MyspaceStore(rootURL: Self.temporaryRoot(), notificationsEnabled: false)
        try store.addThought(text: "Checkout feels fast now. Try lazy images on the product grid too.")
        try store.addThought(text: "Send the release notes to the beta testers", reminderAt: .now.addingTimeInterval(5 * 3600))
        try store.addThought(text: "Renew the passport", isReminder: true)
        let done = try store.addThought(text: "Rotate the staging API key", isReminder: true)
        store.toggleReminderCompleted(id: done.id)
        return store
    }

    private static func temporaryRoot() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("myspace-render-\(UUID().uuidString)", isDirectory: true)
    }

    /// Through an offscreen hosting view, not ImageRenderer: the lists
    /// scroll, and ImageRenderer can't draw an AppKit scroll view.
    private func render<V: View>(_ view: V, name: String) throws -> CGFloat {
        let host = NSHostingView(rootView: view
            .frame(width: OverlayPanelController.preferredNotchOpenedPanelWidth)
            .padding(.top, 10)
            .background(Color(red: 0.035, green: 0.035, blue: 0.04))
            .environment(\.colorScheme, .dark))
        host.appearance = NSAppearance(named: .darkAqua)
        let size = host.fittingSize
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        if let directory = ProcessInfo.processInfo.environment["NOTCHTUNE_MYSPACE_RENDER_DIR"],
           let png = rep.representation(using: .png, properties: [:]) {
            try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
        }
        return size.height
    }
}

struct ReminderTimeTests {
    @Test
    func nearbyDaysReadByName() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Toronto"))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 4, hour: 9)))
        let later = try #require(calendar.date(byAdding: .hour, value: 5, to: now))
        let tomorrow = try #require(calendar.date(byAdding: .day, value: 1, to: now))
        let nextWeek = try #require(calendar.date(byAdding: .day, value: 7, to: now))
        #expect(MyspacePanelView.reminderTime(later, now: now, calendar: calendar).hasPrefix("Today, "))
        #expect(MyspacePanelView.reminderTime(tomorrow, now: now, calendar: calendar).hasPrefix("Tomorrow, "))
        #expect(!MyspacePanelView.reminderTime(nextWeek, now: now, calendar: calendar).hasPrefix("T"))
    }
}
