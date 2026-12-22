// Ported from Vorssaint (Sources/Vorssaint/Services/ManagedDownloads), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import CryptoKit
import Foundation
import Observation
import UniformTypeIdentifiers

struct ChatFile: Identifiable, Equatable, Sendable {
    enum Kind: String, CaseIterable, Identifiable, Sendable {
        case image, video, audio, document, archive, other
        var id: String { rawValue }

        var title: String {
            switch self {
            case .image: "Images"
            case .video: "Videos"
            case .audio: "Audio"
            case .document: "Documents"
            case .archive: "Archives"
            case .other: "Other"
            }
        }

        var symbol: String {
            switch self {
            case .image: "photo"
            case .video: "film"
            case .audio: "waveform"
            case .document: "doc.text"
            case .archive: "archivebox"
            case .other: "doc"
            }
        }
    }

    let path: String
    /// The app that saved it.
    let app: String
    let kind: Kind
    let size: Int64
    let downloaded: Date
    let modified: Date
    let identity: FileIdentity
    var id: String { path }
    var name: String { (path as NSString).lastPathComponent }
    /// Stays the same when the file is renamed. Without the disk's number,
    /// which can be another after a restart; they're all on one disk.
    var keepKey: String { "\(identity.inode)" }
}

enum ChatFiles {
    /// Names macOS writes on a file as the app that saved it.
    static let apps = [
        "WhatsApp", "Telegram", "Telegram Desktop", "Signal", "Messages", "Messenger", "Discord", "Slack", "Microsoft Teams",
        "WeChat", "LINE", "Viber", "Skype",
    ]
    static let ages = [1, 2, 7, 14, 30]
    private static let incomplete: Set<String> = ["download", "part", "partial", "crdownload", "tmp"]
    private static let archives: Set<String> = ["7z", "bz", "bz2", "cab", "dmg", "gz", "iso", "rar", "tar", "tgz", "xz", "zip"]
    private static let documents: Set<String> = [
        "csv", "doc", "docm", "docx", "epub", "key", "md", "numbers", "odp", "ods", "odt", "pages", "pdf", "ppt", "pptm", "pptx",
        "rtf", "tex", "txt", "xls", "xlsm", "xlsx",
    ]

    /// "0083;65a1b2c3;WhatsApp;UUID": when it was saved, and by which app.
    /// Only a chat app's exact name counts.
    static func origin(_ quarantine: Data) -> (app: String, date: Date?)? {
        let parts = String(decoding: quarantine, as: UTF8.self).split(separator: ";", omittingEmptySubsequences: false)
        guard parts.count >= 3 else { return nil }
        // WhatsApp puts an invisible mark in front of its name.
        let name = parts[2].filter { $0 != "\u{200E}" }.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let app = apps.first(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else { return nil }
        let seconds = UInt64(parts[1], radix: 16)
        return (app == "Telegram Desktop" ? "Telegram" : app, seconds.flatMap { $0 > 0 ? Date(timeIntervalSince1970: Double($0)) : nil })
    }

    static func kind(_ name: String) -> ChatFile.Kind {
        let ext = (name as NSString).pathExtension.lowercased()
        if archives.contains(ext) { return .archive }
        if documents.contains(ext) { return .document }
        guard let type = UTType(filenameExtension: ext) else { return .other }
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        if type.conforms(to: .audio) { return .audio }
        if type.conforms(to: .archive) { return .archive }
        return type.conforms(to: .pdf) || type.conforms(to: .text) ? .document : .other
    }

    /// Both the download and the last edit must be old: working on a file
    /// keeps it.
    static func isOld(_ file: ChatFile, days: Int, now: Date) -> Bool {
        now.timeIntervalSince(max(file.downloaded, file.modified)) >= Double(days) * 86_400
    }

    /// A plain file directly in Downloads that a chat app saved.
    static func read(_ path: String, home: String) -> ChatFile? {
        guard let parts = SafePath.components(of: path, below: home), parts.count == 2, parts[0] == "Downloads",
              !parts[1].hasPrefix("."), !incomplete.contains((parts[1] as NSString).pathExtension.lowercased()),
              SafePath.isReal(path, below: home), let info = SafePath.status(path), info.st_mode & S_IFMT == S_IFREG,
              let identity = SafePath.identity(path),
              let mark = SafePath.attribute("com.apple.quarantine", of: path), let origin = origin(mark) else { return nil }
        let modified = Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec))
        return ChatFile(path: path, app: origin.app, kind: kind(parts[1]), size: info.st_size,
                        downloaded: origin.date ?? modified, modified: modified, identity: identity)
    }

    static func scan(home: String) -> [ChatFile] {
        SafePath.names(in: home + "/Downloads").compactMap { name in
            Task.isCancelled ? nil : read(home + "/Downloads/" + name, home: home)
        }.sorted { $0.downloaded > $1.downloaded }
    }

    static func digest(_ path: String) -> SHA256Digest? {
        guard let file = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? file.close() }
        var hash = SHA256()
        while let chunk = try? file.read(upToCount: 1 << 20), !chunk.isEmpty {
            if Task.isCancelled { return nil }
            hash.update(data: chunk)
        }
        return hash.finalize()
    }
}

/// Moves chosen files, to the Trash or into folders inside Downloads.
struct ChatFileWorker: Sendable {
    enum Layout: String, CaseIterable, Sendable { case flat, kind, month }

    struct Move: Equatable, Sendable {
        let from: String
        let to: String
        let identity: FileIdentity
    }

    struct Outcome: Equatable, Sendable {
        var organized = 0
        var trashed = 0
        var bytes: Int64 = 0
        var kept: [String] = []
        var moves: [Move] = []
    }

    let services: AppToolServices
    var layout = Layout.flat
    /// Send a second copy of something already filed to the Trash.
    var trashesDuplicates = true

    /// Still the file that was listed, and unedited since.
    private func isUnchanged(_ file: ChatFile) -> Bool {
        ChatFiles.read(file.path, home: services.home) == file
    }

    func trash(_ files: [ChatFile]) -> Outcome {
        var outcome = Outcome()
        for file in files {
            if isUnchanged(file), let place = try? services.trash(file.path) {
                outcome.trashed += 1
                outcome.bytes += file.size
                outcome.moves.append(Move(from: file.path, to: place, identity: file.identity))
            } else {
                outcome.kept.append(file.name)
            }
        }
        return outcome
    }

    static func folder(for file: ChatFile, layout: Layout, calendar: Calendar = .current) -> [String] {
        switch layout {
        case .flat: return [file.app]
        case .kind: return [file.app, file.kind.title]
        case .month:
            let parts = calendar.dateComponents([.year, .month], from: file.downloaded)
            return [file.app, String(format: "%04d-%02d", parts.year ?? 0, parts.month ?? 0)]
        }
    }

    func organize(_ files: [ChatFile]) -> Outcome {
        var outcome = Outcome()
        for file in files {
            guard isUnchanged(file), let folder = makeFolder(Self.folder(for: file, layout: layout)) else {
                outcome.kept.append(file.name)
                continue
            }
            if trashesDuplicates, isDuplicate(file, in: folder) {
                let result = trash([file])
                outcome.trashed += result.trashed
                outcome.bytes += result.bytes
                outcome.kept += result.kept
                outcome.moves += result.moves
                continue
            }
            let place = Self.free(folder + "/" + file.name)
            // Within one disk this is a rename, and it never overwrites.
            guard isUnchanged(file), (try? FileManager.default.moveItem(atPath: file.path, toPath: place)) != nil else {
                outcome.kept.append(file.name)
                continue
            }
            outcome.organized += 1
            outcome.moves.append(Move(from: file.path, to: place, identity: file.identity))
        }
        return outcome
    }

    /// Makes each folder on the way unless something else has its name.
    private func makeFolder(_ parts: [String]) -> String? {
        var path = services.home + "/Downloads"
        guard SafePath.isReal(path, below: services.home) else { return nil }
        for part in parts {
            path += "/" + part
            if !SafePath.exists(path) { try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false) }
            guard SafePath.isFolder(path) else { return nil }
        }
        return path
    }

    private func isDuplicate(_ file: ChatFile, in folder: String) -> Bool {
        var digest: SHA256Digest?
        for name in SafePath.names(in: folder) {
            let path = folder + "/" + name
            guard let info = SafePath.status(path), info.st_mode & S_IFMT == S_IFREG, info.st_size == file.size, file.size > 0 else { continue }
            if digest == nil { digest = ChatFiles.digest(file.path) }
            if let digest, ChatFiles.digest(path) == digest { return true }
        }
        return false
    }

    /// "Photo.jpg", then "Photo 2.jpg".
    static func free(_ path: String) -> String {
        let folder = (path as NSString).deletingLastPathComponent
        let name = (path as NSString).lastPathComponent as NSString
        var candidate = path, number = 2
        while SafePath.exists(candidate) {
            candidate = folder + "/" + name.deletingPathExtension + " \(number)" + (name.pathExtension.isEmpty ? "" : "." + name.pathExtension)
            number += 1
        }
        return candidate
    }

    /// Puts files back where they were, as long as they're the same files
    /// and nothing took their place. Answers how many stayed.
    func undo(_ moves: [Move]) -> Int {
        moves.reversed().filter { move in
            guard SafePath.identity(move.to) == move.identity, !SafePath.exists(move.from) else { return true }
            return (try? FileManager.default.moveItem(atPath: move.to, toPath: move.from)) == nil
        }.count
    }
}

@MainActor
@Observable
final class MessagingDownloadsModel {
    enum Action: Equatable { case trash, organize }

    private(set) var files: [ChatFile] = []
    private(set) var hasLoaded = false
    private(set) var isWorking = false
    private(set) var outcome: ChatFileWorker.Outcome?
    private(set) var undoProblem: String?
    var selected: Set<String> = []
    var confirming: Action?
    private(set) var kept: Set<String>
    var age: Int { didSet { options.set("age", age); selectSuggested() } }
    var kinds: Set<ChatFile.Kind> { didSet { options.set("kinds", ChatFile.Kind.allCases.filter(kinds.contains).map(\.rawValue)); selectSuggested() } }
    var layout: ChatFileWorker.Layout { didSet { options.set("layout", layout.rawValue) } }
    var trashesDuplicates: Bool { didSet { options.set("trashesDuplicates", trashesDuplicates) } }

    @ObservationIgnored let services: AppToolServices
    @ObservationIgnored private let options: AppToolOptions
    @ObservationIgnored private var work: Task<Void, Never>?

    init(services: AppToolServices, options: AppToolOptions) {
        self.services = services
        self.options = options
        age = options.int("age", 7, allowed: ChatFiles.ages)
        kinds = options.defaults.stringArray(forKey: options.key("kinds")).map { Set($0.compactMap(ChatFile.Kind.init)) } ?? [.image, .video, .audio]
        layout = options.choice("layout", .flat)
        trashesDuplicates = options.bool("trashesDuplicates", true)
        // They used to be saved as "disk:file".
        kept = Set(options.strings("kept").compactMap { $0.split(separator: ":").last.map(String.init) })
    }

    var selectedFiles: [ChatFile] { files.filter { selected.contains($0.id) } }
    var selectedBytes: Int64 { selectedFiles.reduce(0) { $0 + $1.size } }

    func load() {
        work?.cancel()
        let home = services.home
        work = Task { [weak self] in
            let search = Task.detached(priority: .utility) { ChatFiles.scan(home: home) }
            let found = await withTaskCancellationHandler { await search.value } onCancel: { search.cancel() }
            guard !Task.isCancelled, let self else { return }
            files = found
            hasLoaded = true
            selectSuggested()
        }
    }

    func isKept(_ file: ChatFile) -> Bool { kept.contains(file.keepKey) }

    /// Old enough, of a kind you clean, and not marked to keep.
    private func selectSuggested() {
        let now = services.now()
        selected = Set(files.filter { !isKept($0) && kinds.contains($0.kind) && ChatFiles.isOld($0, days: age, now: now) }.map(\.id))
    }

    func toggle(_ file: ChatFile) {
        if selected.remove(file.id) == nil, !isKept(file) { selected.insert(file.id) }
    }

    func toggleKept(_ file: ChatFile) {
        if kept.remove(file.keepKey) == nil {
            kept.insert(file.keepKey)
            selected.remove(file.id)
        }
        options.set("kept", kept.sorted())
    }

    func confirm() {
        guard let action = confirming, !isWorking else { return }
        confirming = nil
        let chosen = selectedFiles
        guard !chosen.isEmpty else { return }
        run { worker in action == .trash ? worker.trash(chosen) : worker.organize(chosen) }
    }

    private func run(_ body: @escaping @Sendable (ChatFileWorker) -> ChatFileWorker.Outcome) {
        isWorking = true
        undoProblem = nil
        let worker = ChatFileWorker(services: services, layout: layout, trashesDuplicates: trashesDuplicates)
        Task { [weak self] in
            let outcome = await Task.detached(priority: .utility) { body(worker) }.value
            guard let self else { return }
            isWorking = false
            self.outcome = outcome
            load()
        }
    }

    func undo() {
        guard let moves = outcome?.moves, !moves.isEmpty, !isWorking else { return }
        isWorking = true
        let worker = ChatFileWorker(services: services)
        Task { [weak self] in
            let stayed = await Task.detached(priority: .utility) { worker.undo(moves) }.value
            guard let self else { return }
            isWorking = false
            outcome = nil
            undoProblem = stayed == 0 ? nil : "\(stayed) file\(stayed == 1 ? "" : "s") couldn't be put back. Look in the Trash or the chat app's folder."
            load()
        }
    }

    func reset() {
        work?.cancel()
        work = nil
        files = []
        selected = []
        hasLoaded = false
        confirming = nil
        outcome = nil
        undoProblem = nil
    }
}
