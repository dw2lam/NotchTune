import AppKit
import Testing
@testable import NotchTuneApp

@MainActor
struct NotesTests {
    @MainActor
    final class Alerts {
        private(set) var waiting: [UUID: NoteAlert] = [:]
        func forget() { waiting = [:] }
        var all: NoteAlerts {
            NoteAlerts(schedule: { self.waiting[$0.id] = $0 }, cancel: { ids in ids.forEach { self.waiting[$0] = nil } })
        }
    }

    private func module(_ rig: ShelfRig, _ alerts: Alerts = Alerts(), undo: Duration = .seconds(60)) async -> NotesModule {
        let module = NotesModule(context: rig.context, services: rig.services, alerts: alerts.all, undoTime: undo)
        module.start()
        await module.waitUntilLoaded()
        return module
    }

    private func folder(_ rig: ShelfRig) -> URL { rig.services.storage.appendingPathComponent("Notes") }

    // MARK: Notes

    @Test
    func notesAreKeptAcrossALaunch() async {
        await withShelfRig { rig in
            let alerts = Alerts(), later = Date().addingTimeInterval(3600)
            let first = await module(rig, alerts)
            #expect(first.add("  Buy film\n"))
            #expect(first.add("Call the lab", isReminder: true, at: later))
            #expect(!first.add(" \n ") && first.notes.count == 2)
            first.prepareForQuit()

            let second = await module(rig, alerts)
            #expect(second.plain.map(\.text) == ["Buy film"])
            #expect(second.due.map(\.text) == ["Call the lab"])
            #expect(abs(second.due[0].reminderAt!.timeIntervalSince(later)) < 1)
            second.stop()
        }
    }

    @Test
    func whatIsDueNextComesFirst() {
        let now = Date()
        func note(_ text: String, _ date: TimeInterval?, age: TimeInterval = 0, done: Bool = false) -> Note {
            Note(text: text, createdAt: now.addingTimeInterval(-age), isReminder: true, reminderAt: date.map(now.addingTimeInterval), isDone: done)
        }
        let notes = [note("some day", nil, age: 5), note("later", 900), note("done", 60, done: true), note("soon", 60), note("newer", nil)]
        #expect(NoteList.due(notes).map(\.text) == ["soon", "later", "newer", "some day"])
        #expect(NoteList.done(notes).map(\.text) == ["done"] && NoteList.plain(notes).isEmpty)
        #expect(!notes[3].isOverdue(now: now) && notes[3].isOverdue(now: now.addingTimeInterval(61)))
    }

    @Test
    func remindersAlertUntilTheyreDoneDeletedOrOff() async {
        await withShelfRig { rig in
            let alerts = Alerts(), module = await module(rig, alerts), date = Date().addingTimeInterval(3600)
            #expect(!module.add("Too late", isReminder: true, at: Date().addingTimeInterval(-1)))
            module.add("No time", isReminder: true)
            #expect(alerts.waiting.isEmpty)
            module.add("Call", isReminder: true, at: date)
            let note = module.due[0]
            #expect(alerts.waiting[note.id] == NoteAlert(id: note.id, body: "Call", date: date, playsSound: true))

            module.setDone(note, true)
            #expect(alerts.waiting.isEmpty && module.done.count == 1)
            module.setDone(note, false)
            #expect(alerts.waiting.count == 1)
            module.playsSound = false
            #expect(alerts.waiting[note.id]?.playsSound == false)
            module.delete([note.id])
            #expect(alerts.waiting.isEmpty)
            module.undoDelete()
            #expect(alerts.waiting.count == 1 && module.due.map(\.text) == ["Call", "No time"])

            // Off: silent, but still there when it's turned back on.
            module.stop()
            #expect(alerts.waiting.isEmpty && module.notes.isEmpty)
            module.start()
            await module.waitUntilLoaded()
            #expect(alerts.waiting.count == 1 && module.notes.count == 2)
            // Quitting leaves them to macOS.
            module.prepareForQuit()
            #expect(alerts.waiting.count == 1)
            module.stop()
        }
    }

    @Test
    func aDeleteCanBeTakenBackForAWhile() async {
        await withShelfRig { rig in
            let module = await module(rig, undo: .milliseconds(30))
            module.add("One")
            module.add("Two")
            module.delete(Set(module.notes.map(\.id)))
            #expect(module.deleted.count == 2 && module.notes.isEmpty)
            #expect(await rig.wait { module.deleted.isEmpty })
            module.undoDelete()
            #expect(module.notes.isEmpty)
            module.stop()
        }
    }

    @Test
    func finishedRemindersClearOnlyWhenAsked() async {
        await withShelfRig { rig in
            let module = await module(rig), old = Date().addingTimeInterval(-10 * 86_400)
            module.add("Old", isReminder: true, now: old)
            module.add("Old note", now: old)
            module.setDone(module.due[0], true, now: old)
            #expect(module.done.count == 1)
            module.days = 30
            #expect(module.done.count == 1)
            module.days = 7
            #expect(module.done.isEmpty && module.plain.count == 1)
            module.stop()
        }
    }

    @Test
    func finishedCountsFromWhenItWasTicked() async throws {
        try await withShelfRig { rig in
            let module = await module(rig), old = Date().addingTimeInterval(-10 * 86_400)
            module.add("Ticked today", isReminder: true, now: old)
            module.add("Ticked long ago", isReminder: true, now: old)
            module.setDone(module.due.first { $0.text == "Ticked long ago" }!, true, now: old)
            module.setDone(module.due[0], true)
            module.days = 7
            #expect(module.done.map(\.text) == ["Ticked today"])
            module.stop()

            // Kept on disk, and gone once it's undone.
            module.start()
            await module.waitUntilLoaded()
            #expect(module.done.first?.doneAt != nil)
            module.setDone(try #require(module.done.first), false)
            #expect(module.due.first?.doneAt == nil)
            module.stop()

            let before = #"{"id":"\#(UUID().uuidString)","text":"x","createdAt":0,"isReminder":true,"isReminderCompleted":true}"#
            let note = try JSONDecoder().decode(Note.self, from: Data(before.utf8))
            #expect(note.isDone && note.doneAt == nil)
            #expect(NoteList.stale([note], days: 7, now: Date()) == [note.id])
        }
    }

    /// The question macOS asks can stay up for minutes.
    @Test
    func anAlertCancelledWhileMacOSAsksNeverComes() {
        final class Held: @unchecked Sendable {
            var answers: [@Sendable (Bool) -> Void] = [], added: [NoteAlert] = []
        }
        let held = Held()
        let alerts = NoteAlerts.asking({ _, answered in held.answers.append(answered) }, add: { held.added.append($0) }, cancel: { _ in })
        func alert(_ body: String, id: UUID = UUID()) -> NoteAlert { NoteAlert(id: id, body: body, date: .distantFuture, playsSound: true) }
        let deleted = alert("deleted"), kept = alert("kept"), quiet = NoteAlert(id: kept.id, body: "kept", date: .distantFuture, playsSound: false)
        alerts.schedule(deleted)
        alerts.schedule(kept)
        alerts.cancel([deleted.id])
        alerts.schedule(quiet)
        held.answers.forEach { $0(true) }
        #expect(held.added == [quiet])
        alerts.schedule(deleted)
        held.answers.last?(false)
        #expect(held.added.count == 1)
    }

    @Test
    func remindersAreSetOnceMacOSAllowsThem() async {
        await withShelfRig { rig in
            let answer = EverydayBox(PermissionStatus.denied)
            let permissions = PermissionCenter(probe: PermissionProbe(status: { _ in .allowed }, notifications: { answer.value }))
            let alerts = Alerts()
            let module = NotesModule(
                context: ToolContext(store: rig.context.store, permissions: permissions), services: rig.services, alerts: alerts.all
            )
            module.start()
            await module.waitUntilLoaded()
            permissions.refresh()
            #expect(await rig.wait { permissions.status(.notifications) == .denied })
            module.add("Call", isReminder: true, at: Date().addingTimeInterval(3600))
            // macOS turned it down.
            alerts.forget()
            answer.value = .allowed
            permissions.refresh()
            #expect(await rig.wait(5) { alerts.waiting.count == 1 })
            module.stop()
            alerts.forget()
            answer.value = .denied
            permissions.refresh()
            #expect(await rig.wait { permissions.status(.notifications) == .denied })
            answer.value = .allowed
            permissions.refresh()
            #expect(await rig.wait { permissions.status(.notifications) == .allowed })
            #expect(alerts.waiting.isEmpty)
        }
    }

    /// System Settings doesn't say what the user did there.
    @Test
    func notificationsAreLookedUpAfterSystemSettings() async {
        let answer = EverydayBox(PermissionStatus.denied), looks = EverydayBox(0)
        let permissions = PermissionCenter(probe: PermissionProbe(status: { _ in .denied }, notifications: {
            looks.value += 1
            return answer.value
        }))
        var allowed = 0
        let watch = NotificationsWatch(permissions, workspace: NotificationCenter()) { allowed += 1 }
        watch.activated("com.apple.TextEdit")
        await settleTasks { looks.value > 0 }
        #expect(looks.value == 0)
        watch.activated("com.apple.systempreferences")
        answer.value = .allowed
        watch.activated("com.apple.TextEdit")
        await settleTasks { allowed == 1 }
        #expect(allowed == 1 && looks.value == 1)
        watch.activated("com.apple.TextEdit")
        #expect(looks.value == 1)
        watch.stop()
    }

    @Test
    func copyingTakesTheWholeNote() async {
        await withShelfRig { rig in
            let module = await module(rig)
            module.add("One\nTwo")
            await module.copy(module.notes[0])
            #expect(rig.pasteboard.string(forType: .string) == "One\nTwo")
            #expect(module.justCopied == module.notes[0].id)
            module.stop()
        }
    }

    @Test
    func theyWarnOnlyWhenAnAlertCantCome() async {
        await withShelfRig { rig in
            let permissions = PermissionCenter(probe: PermissionProbe(status: { _ in .allowed }, notifications: { .denied }))
            permissions.refresh()
            let context = ToolContext(store: rig.context.store, permissions: permissions)
            let module = NotesModule(context: context, services: rig.services, alerts: Alerts().all)
            module.start()
            await module.waitUntilLoaded()
            #expect(await rig.wait { permissions.status(.notifications) == .denied })
            module.add("No time", isReminder: true)
            #expect(!module.cannotAlert)
            module.add("Timed", isReminder: true, at: Date().addingTimeInterval(600))
            #expect(module.cannotAlert)
            module.stop()
        }
    }

    @Test
    func aDamagedFileIsSetAsideNotWrittenOver() async throws {
        try await withShelfRig { rig in
            let first = await module(rig)
            first.add("Kept")
            first.add("Newest")
            first.stop()
            let file = folder(rig).appendingPathComponent("notes.json")
            try Data("{ nonsense".utf8).write(to: file)
            let second = await module(rig)
            // The backup is one save behind.
            #expect(second.notes.map(\.text) == ["Kept"])
            second.stop()
            let names = try FileManager.default.contentsOfDirectory(atPath: folder(rig).path)
            #expect(names.contains { $0.contains("corrupt") } && names.contains("notes.json"))
        }
    }

    @Test
    func timesAreInPlainWords() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 10, minute: 40))!
        func at(_ day: Int) -> String { NoteList.time(calendar.date(byAdding: .day, value: day, to: now)!, now: now, calendar: calendar) }
        #expect(at(0).hasPrefix("Today, ") && at(1).hasPrefix("Tomorrow, ") && at(-1).hasPrefix("Yesterday, ") && !at(5).hasPrefix("T"))
        #expect(calendar.dateComponents([.hour, .minute], from: NotesSection.nextHour(after: now, calendar: calendar)) == DateComponents(hour: 12, minute: 0))
        // Fires at the moment picked, wherever the Mac is by then.
        #expect(NoteAlerts.components(for: now, calendar: calendar).timeZone == calendar.timeZone)
    }

    // MARK: From Myspace

    /// Myspace's folder as 2.4 left it: a note, a reminder, one about a
    /// file, two files held together, and one held alone.
    private func leaveMyspace(_ rig: ShelfRig) throws -> (note: UUID, reminder: UUID) {
        let note = UUID(), reminder = UUID(), about = UUID(), two = UUID(), one = UUID()
        func thought(_ id: UUID, _ text: String, _ extra: String = "", files: [String] = []) throws -> String {
            let attachments = try files.map { name in
                let stored = "\(UUID().uuidString)-\(name)"
                try rig.file("Myspace/Attachments/\(id.uuidString)/\(stored)", name)
                return #"{"id":"\#(UUID().uuidString)","originalFilename":"\#(name)","storedFilename":"\#(stored)"}"#
            }.joined(separator: ",")
            return #"{"id":"\#(id.uuidString)","text":"\#(text)","createdAt":"2026-12-01T09:00:00Z","isReminderCompleted":false,"attachments":[\#(attachments)]\#(extra)}"#
        }
        let all = try [
            thought(note, "Try lazy images"),
            thought(reminder, "Renew the domain", #","isReminder":true,"reminderAt":"2099-01-01T09:00:00Z""#),
            thought(about, "", #","isReminder":true"#, files: ["contract.pdf"]),
            thought(two, "", files: ["photo.jpg", "photo.jpg"]),
            thought(one, "", files: [".env"]),
        ]
        try rig.file("Myspace/thoughts.json", "[\(all.joined(separator: ","))]")
        try rig.file("Myspace/thoughts.json.bak", "[]")
        try rig.file("Myspace/Trash/\(UUID().uuidString)/item", "deleted already")
        return (note, reminder)
    }

    @Test
    func myspacesNotesAndFilesMoveInOnce() async throws {
        try await withShelfRig { rig in
            let ids = try leaveMyspace(rig), alerts = Alerts()
            let notes = await module(rig, alerts)
            #expect(Set(notes.notes.map(\.text)) == ["Try lazy images", "Renew the domain", "contract.pdf"])
            #expect(notes.plain.map(\.id) == [ids.note] && alerts.waiting.keys.contains(ids.reminder))
            // The files are still waiting for the file shelf.
            #expect(FileManager.default.fileExists(atPath: rig.services.myspace.appendingPathComponent("Attachments").path))

            let files = FileShelfModule(context: rig.context, services: rig.services, thumbnailer: { _ in nil }, discard: { _ in })
            files.start()
            await files.waitUntilLoaded()
            files.prepareForQuit()
            #expect(files.items.map(\.title).sorted() == [".env", "contract.pdf", "photo.jpg", "photo.jpg"])
            #expect(files.items.allSatisfy(\.isPinned) && files.stacks.count == 3)
            #expect(await rig.wait { !FileManager.default.fileExists(atPath: rig.services.myspace.path) })
            for item in files.items {
                #expect(try String(contentsOfFile: #require(item.path), encoding: .utf8) == item.title)
            }
            await files.refresh()
            #expect(files.missing.isEmpty)
            notes.delete(Set(notes.notes.map(\.id)))
            notes.stop()
            files.stop()

            // Not a second time.
            let again = await module(rig)
            #expect(again.notes.isEmpty)
            again.stop()
            files.start()
            await files.waitUntilLoaded()
            #expect(files.items.count == 4)
            files.stop()
        }
    }

    /// Quit between saving the list and moving the files: nothing is lost
    /// and nothing shows twice.
    @Test
    func aMoveCutShortIsFinishedNextTime() async throws {
        try await withShelfRig { rig in
            _ = try leaveMyspace(rig)
            let received = rig.services.storage.appendingPathComponent("Files/Received")
            let (items, moves) = MyspaceFolder.files(in: rig.services.myspace, to: received)
            #expect(items.count == 4 && Set(moves.map(\.to)).count == 4)
            try FileManager.default.createDirectory(at: received, withIntermediateDirectories: true)
            try JSONEncoder().encode(items).write(to: received.deletingLastPathComponent().appendingPathComponent("shelf.json"))

            let files = FileShelfModule(context: rig.context, services: rig.services, thumbnailer: { _ in nil }, discard: { _ in })
            files.start()
            await files.waitUntilLoaded()
            #expect(files.items.count == 4)
            #expect(await rig.wait { moves.allSatisfy { FileManager.default.fileExists(atPath: $0.to.path) } })
            files.stop()
        }
    }

    @Test
    func filesStayInMyspaceWhenTheListCantBeSaved() async throws {
        try await withShelfRig { rig in
            _ = try leaveMyspace(rig)
            // A folder where the list should go.
            try rig.file("Store/Files/shelf.json/in the way")
            let (_, moves) = MyspaceFolder.files(in: rig.services.myspace, to: rig.services.storage.appendingPathComponent("Files/Received"))
            let files = FileShelfModule(context: rig.context, services: rig.services, thumbnailer: { _ in nil }, discard: { _ in })
            files.start()
            await files.waitUntilLoaded()
            files.prepareForQuit()
            #expect(moves.count == 4 && moves.allSatisfy { FileManager.default.fileExists(atPath: $0.from.path) })
            files.stop()
        }
    }

    @Test
    func notesStayInMyspaceWhenTheyCantBeSaved() async throws {
        try await withShelfRig { rig in
            _ = try leaveMyspace(rig)
            // A file where the folder should go.
            try rig.file("Store/Notes")
            let module = await module(rig)
            #expect(module.notes.count == 3)
            #expect(FileManager.default.fileExists(atPath: rig.services.myspace.appendingPathComponent("thoughts.json").path))
            module.stop()
        }
    }

    @Test
    func nothingFromMyspaceMeansNothingToDo() async {
        await withShelfRig { rig in
            let module = await module(rig)
            #expect(module.notes.isEmpty)
            #expect(!FileManager.default.fileExists(atPath: folder(rig).path))
            module.stop()
        }
    }
}
