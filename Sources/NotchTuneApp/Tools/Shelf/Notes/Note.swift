import Foundation
import NotchTuneCore

/// Something jotted down, which can also be a reminder.
struct Note: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var text: String
    var createdAt: Date
    var isReminder = false
    /// When it alerts. A reminder without one just waits in the list.
    var reminderAt: Date?
    var isDone = false
    /// When it was ticked. Ones from older versions don't say.
    var doneAt: Date?

    // The names Myspace saved them under, so both files read the same.
    private enum CodingKeys: String, CodingKey {
        case id, text, createdAt, isReminder, reminderAt
        case isDone = "isReminderCompleted"
        case doneAt = "completedAt"
    }

    init(id: UUID = UUID(), text: String, createdAt: Date, isReminder: Bool = false, reminderAt: Date? = nil, isDone: Bool = false) {
        self.id = id
        self.text = text
        self.createdAt = createdAt
        self.isReminder = isReminder || reminderAt != nil
        self.reminderAt = reminderAt
        self.isDone = isDone
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        text = try values.decode(String.self, forKey: .text)
        createdAt = try values.decode(Date.self, forKey: .createdAt)
        reminderAt = try values.decodeIfPresent(Date.self, forKey: .reminderAt)
        isReminder = try values.decodeIfPresent(Bool.self, forKey: .isReminder) ?? (reminderAt != nil)
        isDone = try values.decodeIfPresent(Bool.self, forKey: .isDone) ?? false
        doneAt = try values.decodeIfPresent(Date.self, forKey: .doneAt)
    }

    func isOverdue(now: Date = Date()) -> Bool { !isDone && (reminderAt.map { $0 <= now } ?? false) }
}

enum NoteList {
    /// Still to do: the next one due first, then those without a time.
    static func due(_ notes: [Note]) -> [Note] {
        notes.filter { $0.isReminder && !$0.isDone }.sorted {
            switch ($0.reminderAt, $1.reminderAt) {
            case let (left?, right?): left < right
            case (_?, nil): true
            case (nil, _?): false
            case (nil, nil): $0.createdAt > $1.createdAt
            }
        }
    }

    static func plain(_ notes: [Note]) -> [Note] {
        notes.filter { !$0.isReminder }.sorted { $0.createdAt > $1.createdAt }
    }

    static func done(_ notes: [Note]) -> [Note] {
        notes.filter { $0.isReminder && $0.isDone }.sorted { $0.createdAt > $1.createdAt }
    }

    /// Reminders finished more than `days` ago. 0 keeps them.
    static func stale(_ notes: [Note], days: Int, now: Date) -> Set<UUID> {
        guard days > 0 else { return [] }
        let oldest = now.addingTimeInterval(-Double(days) * 86400)
        return Set(done(notes).filter { ($0.doneAt ?? max($0.createdAt, $0.reminderAt ?? .distantPast)) < oldest }.map(\.id))
    }

    /// "Today, 2:53 PM", "Tomorrow, 9:30 AM", "Fri, Dec 12, 9:30 AM".
    static func time(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        for (name, offset) in [("Today", 0), ("Tomorrow", 1), ("Yesterday", -1)] {
            if let day = calendar.date(byAdding: .day, value: offset, to: now), calendar.isDate(date, inSameDayAs: day) {
                return "\(name), \(time)"
            }
        }
        return date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute())
    }
}

/// The notes on disk. Everything happens in order on one background queue;
/// a damaged file is set aside, never written over.
final class NotesFile: @unchecked Sendable {
    struct Loaded: Sendable {
        var notes: [Note] = []
        /// What to tell the user, when something was lost or saved from damage.
        var problem: String?
    }

    private let url: URL
    private let myspace: URL
    private let queue = DispatchQueue(label: "app.notchtune.shelf.notes", qos: .utility)

    /// `myspace` is where the tab this replaced kept its own.
    init(folder: URL, myspace: URL) {
        url = folder.appendingPathComponent("notes.json")
        self.myspace = myspace
    }

    func load() async -> Loaded {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.read()) }
        }
    }

    /// `failed` hears about a save that didn't work.
    func save(_ notes: [Note], failed: @escaping @Sendable (String) -> Void) {
        queue.async {
            do { try self.write(notes) } catch { failed(error.localizedDescription) }
        }
    }

    /// Waits for pending writes. Quick: they're already under way.
    func flush() { queue.sync {} }

    private func read() -> Loaded {
        switch Self.open(url, as: Note.self) {
        case let .intact(notes): return Loaded(notes: notes)
        case let .recovered(notes):
            // The damaged file is out of the way: without this there'd be
            // none at all next time.
            try? write(notes)
            return Loaded(notes: notes, problem: "Some of your notes were damaged. NotchTune saved what it could and kept the old file.")
        case .lost:
            return Loaded(problem: "Your notes couldn’t be read. NotchTune kept the damaged file beside them.")
        case .missing: return carryOver()
        }
    }

    private func write(_ notes: [Note]) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        try RecoverableJSONFile(url: url).write(encoder.encode(notes))
    }

    // MARK: From Myspace

    private struct Thought: Decodable, Identifiable, Sendable {
        struct Attachment: Decodable, Sendable { let originalFilename: String }
        var note: Note
        var id: UUID { note.id }

        private enum CodingKeys: String, CodingKey { case attachments }

        init(from decoder: any Decoder) throws {
            note = try Note(from: decoder)
            let files = try decoder.container(keyedBy: CodingKeys.self)
                .decodeIfPresent([Attachment].self, forKey: .attachments) ?? []
            // A reminder about a file: its files go to the shelf, its name stays.
            if note.text.isEmpty, note.isReminder { note.text = files.map(\.originalFilename).joined(separator: ", ") }
        }
    }

    /// Myspace's notes and reminders, once. Its file goes only after they're
    /// saved here.
    private func carryOver() -> Loaded {
        let old = myspace.appendingPathComponent("thoughts.json")
        let thoughts: [Thought], problem: String?
        switch Self.open(old, as: Thought.self) {
        case .missing: return Loaded()
        case .lost: return Loaded(problem: "Your Myspace notes couldn’t be read. NotchTune kept the damaged file.")
        case let .intact(found): (thoughts, problem) = (found, nil)
        case let .recovered(found):
            (thoughts, problem) = (found, "Some of your Myspace notes were damaged. NotchTune saved what it could and kept the old file.")
        }
        let notes = thoughts.map(\.note).filter { !$0.text.isEmpty }
        guard (try? write(notes)) != nil else { return Loaded(notes: notes, problem: problem) }
        try? FileManager.default.removeItem(at: old)
        try? FileManager.default.removeItem(at: old.appendingPathExtension("bak"))
        MyspaceFolder.tidy(myspace)
        return Loaded(notes: notes, problem: problem)
    }

    private static func open<Entry: Decodable & Identifiable>(
        _ url: URL, as type: Entry.Type
    ) -> RecoverableJSONFile.Outcome<[Entry]> where Entry.ID == UUID {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return RecoverableJSONFile(url: url).load(
            decode: { RecoverableJSONFile.survivors(of: try decoder.decode([LossyElement<Entry>].self, from: $0)) },
            merge: { survivors, backup in
                let kept = Set(survivors.map(\.id))
                return survivors + backup.filter { !kept.contains($0.id) }
            }
        )
    }
}

/// What the Myspace tab left on disk: notes, which `NotesFile` takes, and
/// copies of dropped files, which the file shelf takes.
enum MyspaceFolder {
    struct Move: Equatable, Sendable { let from: URL, to: URL }

    /// Its files as pinned shelf items, and where each has to go. They stay
    /// where they are until the shelf's list is saved, so a crash in between
    /// loses nothing: the next launch finds them again.
    static func files(in myspace: URL, to received: URL) -> (items: [ShelfItem], moves: [Move]) {
        let files = FileManager.default
        let attachments = myspace.appendingPathComponent("Attachments", isDirectory: true)
        var items: [ShelfItem] = [], moves: [Move] = []
        for folder in list(attachments) {
            let found = list(folder)
            let added = (try? files.attributesOfItem(atPath: folder.path)[.creationDate] as? Date) ?? Date()
            let stack = found.count > 1 ? UUID(uuidString: folder.lastPathComponent) ?? UUID() : nil
            var taken: Set<String> = []
            for file in found {
                let name = name(file.lastPathComponent)
                var target = received.appendingPathComponent(folder.lastPathComponent, isDirectory: true)
                // Two of the same name were held together: one keeps a folder of its own.
                if !taken.insert(name.lowercased()).inserted {
                    target.appendPathComponent(String(file.lastPathComponent.prefix(36)), isDirectory: true)
                }
                target.appendPathComponent(name)
                moves.append(Move(from: file, to: target))
                items.append(ShelfItem(content: .file(bookmark: nil, path: target.standardizedFileURL.path), addedAt: added, isPinned: true, stack: stack))
            }
        }
        return (items.sorted { $0.addedAt > $1.addedAt }, moves)
    }

    static func carry(out moves: [Move], from myspace: URL) {
        let files = FileManager.default
        for move in moves {
            try? files.createDirectory(
                at: move.to.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )
            try? files.moveItem(at: move.from, to: move.to)
        }
        tidy(myspace)
    }

    /// Removes the folders that are empty by now, and what was already
    /// deleted in Myspace.
    static func tidy(_ myspace: URL) {
        try? FileManager.default.removeItem(at: myspace.appendingPathComponent("Trash", isDirectory: true))
        let attachments = myspace.appendingPathComponent("Attachments", isDirectory: true)
        // rmdir takes only an empty folder.
        for folder in list(attachments) { rmdir(folder.path) }
        rmdir(attachments.path)
        rmdir(myspace.path)
    }

    /// "<UUID>-photo.jpg", as Myspace stored it, without the UUID.
    static func name(_ stored: String) -> String {
        guard stored.count > 37, UUID(uuidString: String(stored.prefix(36))) != nil else { return stored }
        return String(stored.dropFirst(37))
    }

    private static func list(_ folder: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [])
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}
