import AppKit
import Observation
import SwiftUI
@preconcurrency import UserNotifications

/// Notes and reminders on the Shelf. Nothing runs while it's on: macOS keeps
/// the alerts.
@MainActor
@Observable
final class NotesModule: ToolModule {
    static let dayChoices = [0, 7, 30]

    let id = ToolFeatureID.notes

    /// How long finished reminders stay. 0 is for good.
    var days = 0 {
        didSet {
            guard days != oldValue else { return }
            options.set(days, "days")
            removeStale()
        }
    }
    var playsSound = true {
        didSet {
            guard playsSound != oldValue else { return }
            options.set(playsSound, "playsSound")
            scheduleAll()
        }
    }
    private(set) var notes: [Note] = []
    /// The last delete, while it can still be taken back.
    private(set) var deleted: [Note] = []
    private(set) var justCopied: UUID?

    @ObservationIgnored private let context: ToolContext
    @ObservationIgnored private let services: ShelfServices
    @ObservationIgnored private let options: ShelfOptions
    @ObservationIgnored private let file: NotesFile
    @ObservationIgnored private let alerts: NoteAlerts
    @ObservationIgnored private let undoTime: Duration
    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private var allowance: NotificationsWatch?
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var forgetting: Task<Void, Never>?
    @ObservationIgnored private var uncopying: Task<Void, Never>?

    init(context: ToolContext, services: ShelfServices, alerts: NoteAlerts = .system, undoTime: Duration = .seconds(10)) {
        self.context = context
        self.services = services
        self.alerts = alerts
        self.undoTime = undoTime
        options = ShelfOptions(context.defaults, .notes)
        file = NotesFile(folder: services.storage.appendingPathComponent("Notes", isDirectory: true), myspace: services.myspace)
    }

    // MARK: Life

    func start() {
        guard !isRunning else { return }
        isRunning = true
        days = options.choice("days", of: Self.dayChoices, 0)
        playsSound = options.bool("playsSound", true)
        allowance = NotificationsWatch(context.permissions) { [weak self] in self?.scheduleAll() }
        loading = Task { [weak self] in
            await self?.load()
            self?.loading = nil
        }
    }

    /// Off means no alerts either. The notes stay on disk.
    func stop() {
        guard isRunning else { return }
        isRunning = false
        allowance?.stop()
        allowance = nil
        loading?.cancel()
        loading = nil
        forgetting?.cancel()
        uncopying?.cancel()
        file.flush()
        alerts.cancel(NoteList.due(notes).map(\.id))
        notes = []
        deleted = []
        justCopied = nil
    }

    /// Alerts go on without NotchTune.
    func prepareForQuit() { if isRunning { file.flush() } }

    func waitUntilLoaded() async { await loading?.value }

    private func load() async {
        let loaded = await file.load()
        guard isRunning, !Task.isCancelled else { return }
        let early = notes
        notes = early + loaded.notes
        if !early.isEmpty { save() }
        if let problem = loaded.problem { context.notice(problem) }
        removeStale()
        scheduleAll()
    }

    private func save() {
        guard isRunning else { return }
        file.save(notes) { [weak self] reason in
            Task { @MainActor in self?.context.notice("Couldn’t save your notes: \(reason)") }
        }
    }

    // MARK: Writing

    var due: [Note] { NoteList.due(notes) }
    var plain: [Note] { NoteList.plain(notes) }
    var done: [Note] { NoteList.done(notes) }

    /// False when there's nothing to keep, or the time has passed: an alert
    /// in the past would never come.
    @discardableResult
    func add(_ text: String, isReminder: Bool = false, at date: Date? = nil, now: Date = Date()) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isRunning, !text.isEmpty, date.map({ $0 > now }) ?? true else { return false }
        let note = Note(text: text, createdAt: now, isReminder: isReminder, reminderAt: date)
        notes.insert(note, at: 0)
        save()
        schedule(note)
        return true
    }

    func setDone(_ note: Note, _ isDone: Bool, now: Date = Date()) {
        guard let index = notes.firstIndex(where: { $0.id == note.id }), notes[index].isDone != isDone else { return }
        notes[index].isDone = isDone
        notes[index].doneAt = isDone ? now : nil
        save()
        if isDone { alerts.cancel([note.id]) } else { schedule(notes[index]) }
    }

    func delete(_ ids: Set<UUID>) {
        let gone = notes.filter { ids.contains($0.id) }
        guard !gone.isEmpty else { return }
        notes.removeAll { ids.contains($0.id) }
        save()
        alerts.cancel(gone.filter { $0.isReminder }.map(\.id))
        deleted = gone
        forgetting?.cancel()
        forgetting = Task { [weak self, undoTime] in
            try? await Task.sleep(for: undoTime)
            if !Task.isCancelled { self?.deleted = [] }
        }
    }

    func undoDelete() {
        forgetting?.cancel()
        guard !deleted.isEmpty else { return }
        let back = deleted
        deleted = []
        notes += back
        save()
        back.forEach(schedule)
    }

    func copy(_ note: Note) async {
        await services.board.write(as: .copied) { $0.setString(note.text, forType: .string) }
        justCopied = note.id
        uncopying?.cancel()
        uncopying = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            if !Task.isCancelled { self?.justCopied = nil }
        }
    }

    /// The Shelf was opened: the days pass while NotchTune just runs, and
    /// alerts may have been allowed in System Settings since.
    func opened() {
        removeStale()
        if cannotAlert { context.permissions.refresh() }
    }

    private func removeStale() {
        let stale = NoteList.stale(notes, days: days, now: Date())
        guard !stale.isEmpty else { return }
        notes.removeAll { stale.contains($0.id) }
        save()
    }

    // MARK: Alerts

    /// Timed reminders are waiting on alerts macOS won't show.
    var cannotAlert: Bool {
        context.permissions.status(.notifications) == .denied && due.contains { !$0.isOverdue() && $0.reminderAt != nil }
    }

    func allowAlerts() {
        context.ask(for: .notifications)
        allowance?.lookAfterSettings()
    }

    private func schedule(_ note: Note) {
        guard isRunning, !note.isDone, let date = note.reminderAt, date > Date() else { return }
        alerts.schedule(NoteAlert(id: note.id, body: String(note.text.prefix(160)), date: date, playsSound: playsSound))
    }

    private func scheduleAll() { notes.forEach(schedule) }

    // MARK: The notch

    func notchSection(isLive: Bool) -> AnyView? { AnyView(NotesSection(module: self, isLive: isLive)) }
    var settingsView: AnyView? { AnyView(NotesSettings(module: self)) }
}

struct NoteAlert: Equatable, Sendable {
    let id: UUID
    let body: String
    let date: Date
    let playsSound: Bool
}

/// macOS's scheduled notifications, replaced in tests.
@MainActor
struct NoteAlerts {
    /// The prefix Myspace used. Alerts set before the update are still
    /// waiting under it.
    nonisolated static let formerPrefix = "notchtune.myspace."

    var schedule: (NoteAlert) -> Void
    var cancel: ([UUID]) -> Void

    static let system = asking({ alert, answered in
        guard isAvailable else { return }
        let center = UNUserNotificationCenter.current()
        // The old one would alert as well.
        center.removePendingNotificationRequests(withIdentifiers: [formerPrefix + alert.id.uuidString])
        // Asks only the first time a reminder has a time.
        center.requestAuthorization(options: [.alert, .sound]) { isAllowed, _ in answered(isAllowed) }
    }, add: { alert in
        let content = UNMutableNotificationContent()
        content.title = "Reminder"
        content.body = alert.body
        content.sound = alert.playsSound ? .default : nil
        UNUserNotificationCenter.current().add(UNNotificationRequest(
            identifier: ToolFeatureID.notes.notificationPrefix + alert.id.uuidString, content: content,
            trigger: UNCalendarNotificationTrigger(dateMatching: components(for: alert.date), repeats: false)
        ))
    }, cancel: { ids in
        guard isAvailable, !ids.isEmpty else { return }
        let names = [ToolFeatureID.notes.notificationPrefix, formerPrefix].flatMap { prefix in ids.map { prefix + $0.uuidString } }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: names)
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: names)
    })

    /// Each alert waits for `ask` to be answered. macOS may answer minutes
    /// later, from a thread of its own.
    static func asking(
        _ ask: @escaping (NoteAlert, @escaping @Sendable (Bool) -> Void) -> Void,
        add: @escaping @Sendable (NoteAlert) -> Void,
        cancel: @escaping ([UUID]) -> Void
    ) -> NoteAlerts {
        let wanted = Wanted()
        return NoteAlerts(schedule: { alert in
            wanted.want(alert)
            ask(alert) { isAllowed in
                wanted.take(alert) { if isAllowed { add(alert) } }
            }
        }, cancel: { ids in
            wanted.forget(ids)
            cancel(ids)
        })
    }

    /// The alerts still waiting for an answer. Deleted or changed meanwhile,
    /// one must not be added after all.
    private final class Wanted: @unchecked Sendable {
        private let lock = NSLock()
        private var alerts: [UUID: NoteAlert] = [:]

        func want(_ alert: NoteAlert) { lock.withLock { alerts[alert.id] = alert } }
        func forget(_ ids: [UUID]) { lock.withLock { ids.forEach { alerts[$0] = nil } } }

        /// Under the lock, so a cancel comes wholly before or after.
        func take(_ alert: NoteAlert, _ body: () -> Void) {
            lock.withLock {
                guard alerts[alert.id] == alert else { return }
                alerts[alert.id] = nil
                body()
            }
        }
    }

    /// `UNUserNotificationCenter` raises in a process with no app bundle.
    private static var isAvailable: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    /// Pinned to a time zone: floating components fire at that wall-clock
    /// time wherever the Mac is by then, not at the moment the list shows.
    nonisolated static func components(for date: Date, calendar: Calendar = .current) -> DateComponents {
        var components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        components.timeZone = calendar.timeZone
        return components
    }
}
