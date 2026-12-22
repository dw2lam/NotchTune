// Ported from Vorssaint (Services/AgentUsage/AgentUsageStore.swift, Harness/CursorTranscriptAccess.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import Darwin
import Foundation

/// A folder one agent keeps its session logs in.
struct UsageLogRoot: Hashable, Sendable {
    let agent: UsageAgent
    let url: URL
    /// The extra Codex folder (a `CODEX_HOME`) these logs belong to.
    var codexHome: String?

    /// The agents' standard folders, plus the ones the user chose. A standard
    /// folder that is itself a link is left alone, like any link inside one;
    /// a chosen folder is followed once, to the place it was chosen for.
    static func all(home: URL, claudeFolder: URL?, codexHomes: [String]) -> [UsageLogRoot] {
        func standard(_ agent: UsageAgent, _ path: String) -> UsageLogRoot {
            UsageLogRoot(agent: agent, url: home.appendingPathComponent(path, isDirectory: true))
        }
        let defaultClaude = home.appendingPathComponent(".claude", isDirectory: true)
        let claude = claudeFolder.flatMap { $0.path == defaultClaude.path ? nil : canonical($0) } ?? defaultClaude
        return [
            UsageLogRoot(agent: .claude, url: claude.appendingPathComponent("projects", isDirectory: true)),
            standard(.codex, ".codex/sessions"), standard(.codex, ".codex/archived_sessions"),
            standard(.opencode, ".local/share/opencode"), standard(.copilot, ".copilot/session-state"),
            standard(.cursor, ".cursor/projects"),
        ] + codexHomes.flatMap { path in
            let folder = URL(fileURLWithPath: path, isDirectory: true)
            return ["sessions", "archived_sessions"].map {
                UsageLogRoot(agent: .codex, url: folder.appendingPathComponent($0, isDirectory: true), codexHome: path)
            }
        }
    }

    static func canonical(_ url: URL) -> URL {
        guard let resolved = realpath(url.path, nil) else { return url }
        defer { free(resolved) }
        return URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
    }

    enum Access { case missing, readable, unreadable, linked }

    /// macOS, or the folder's own permissions, may keep it closed to us, and
    /// a folder reached through a link is never opened.
    var access: Access {
        guard let fd = UsageLogFile.open(url.path, flags: O_RDONLY | O_DIRECTORY) else {
            switch errno {
            case EPERM, EACCES: return .unreadable
            // OpenCode's is inside ~/.local, which other apps share: a link
            // there doesn't mean OpenCode is on this Mac.
            case ELOOP where agent != .opencode: return .linked
            default: return .missing
            }
        }
        close(fd)
        return .readable
    }

    /// The one place each agent's logs may be, under the root.
    func accepts(_ path: String) -> Bool {
        let prefix = url.path + "/"
        guard path.hasPrefix(prefix), !path.utf8.contains(0) else { return false }
        let parts = path.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return false }
        switch agent {
        case .opencode: return parts == [Substring(UsageOpenCodeReader.database)]
        case .copilot: return parts.count == 2 && !parts[0].hasPrefix(".") && parts[1] == "events.jsonl"
        case .cursor:
            guard (3...4).contains(parts.count), !parts[0].hasPrefix("."), parts[1] == "agent-transcripts",
                  path.hasSuffix(".jsonl") else { return false }
            return parts.count == 3 || parts[3] == parts[2] + ".jsonl"
        case .claude, .codex: return path.hasSuffix(".jsonl")
        case .gemini: return false
        }
    }
}

/// Opens logs read-only. The same open that checks the path supplies the
/// descriptor that is read, and any link on the way fails it, so nothing
/// outside the agent's own folder is ever read.
enum UsageLogFile {
    static func open(_ path: String, flags: Int32 = O_RDONLY) -> Int32? {
        // Temporary folders go through these two system aliases. Expand only
        // the known prefix, never a link in the path.
        let physical = path.hasPrefix("/var/") || path.hasPrefix("/tmp/") ? "/private" + path : path
        let fd = Darwin.open(physical, flags | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY)
        return fd >= 0 ? fd : nil
    }

    /// Details of a regular file; nil for a link, a folder or nothing.
    static func info(_ descriptor: Int32) -> stat? {
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        return info
    }

    static func info(at path: String) -> stat? {
        guard let fd = open(path, flags: O_EVTONLY) else { return nil }
        defer { close(fd) }
        return info(fd)
    }

    static func isDirectory(_ path: String) -> Bool {
        guard let fd = open(path, flags: O_EVTONLY | O_DIRECTORY) else { return false }
        close(fd)
        return true
    }

    static func modified(_ info: stat) -> Date {
        Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9)
    }
}

/// How far into one log reading has got.
struct UsageLogCursor: Codable, Equatable, Sendable {
    let path: String
    let agent: UsageAgent
    var codexHome: String?
    /// The start of the first line not read yet.
    var offset: UInt64 = 0
    var size: UInt64 = 0
    var identity: UInt64 = 0
    var modified = Date.distantPast
    /// Tells the log that was read from one rewritten in place.
    var fingerprint: UInt64 = 0
    /// Inside a line too long to keep, until its end.
    var discarding = false
    var state = UsageLogState()
}

/// Memory straight from the system, given back at once. The allocator would
/// hold on to blocks this large long after a first read is over.
private final class ReadBuffer {
    let base: UnsafeMutableRawPointer
    let count: Int

    init(count: Int) {
        guard let memory = mmap(nil, count, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0), memory != MAP_FAILED else {
            fatalError("out of memory")
        }
        base = memory
        self.count = count
    }

    /// Twice the room, with the first `filled` bytes kept.
    func grown(keeping filled: Int) -> ReadBuffer {
        let larger = ReadBuffer(count: count * 2)
        memcpy(larger.base, base, filled)
        return larger
    }

    deinit { munmap(base, count) }
}

/// Reads what was added to a log since the last look, in bounded memory.
struct UsageLogReader {
    static let chunk = 1 << 20
    /// A longer line is a pasted file or a tool's output, never a usage record.
    static let maximumLine = 32 << 20

    /// Bytes of log content read since the reader was made.
    private(set) var bytesRead: UInt64 = 0
    private var buffer = ReadBuffer(count: Self.chunk)

    /// Hands every new complete line to `line`. A log replaced, cut short or
    /// written again starts over with a fresh state; replies already counted
    /// are recognised by their keys. Returns false when nothing was new.
    @discardableResult
    mutating func read(_ cursor: inout UsageLogCursor, shouldContinue: () -> Bool = { true },
                       line: (UnsafeRawBufferPointer, inout UsageLogState, Date) -> Void) -> Bool {
        guard shouldContinue(), let fd = UsageLogFile.open(cursor.path) else { return false }
        defer { close(fd) }
        guard let info = UsageLogFile.info(fd) else { return false }
        let size = UInt64(max(0, info.st_size)), identity = UInt64(info.st_ino), modified = UsageLogFile.modified(info)
        guard size != cursor.size || identity != cursor.identity || modified != cursor.modified else { return false }

        let sameLength = size == cursor.size
        if identity != cursor.identity || size < cursor.offset
            // Cursor edits its transcripts in place; the others only append.
            || (sameLength && cursor.agent == .cursor && cursor.offset > 0)
            || (cursor.offset > 0 && Self.fingerprint(fd, upTo: cursor.offset) != cursor.fingerprint) {
            cursor.offset = 0
            cursor.discarding = false
            cursor.state = Self.freshState(cursor)
        }
        cursor.identity = identity
        cursor.modified = modified
        if size - cursor.offset > 16 << 20 {
            // A first read can cover gigabytes nobody will want cached.
            _ = fcntl(fd, F_NOCACHE, 1)
        }

        var filled = 0
        var isInterrupted = false
        while cursor.offset + UInt64(filled) < size {
            guard shouldContinue() else { isInterrupted = true; break }
            if filled == buffer.count {
                if buffer.count >= Self.maximumLine {
                    cursor.offset += UInt64(filled)
                    cursor.discarding = true
                    filled = 0
                } else {
                    buffer = buffer.grown(keeping: filled)
                }
            }
            let wanted = Int(min(UInt64(buffer.count - filled), size - cursor.offset - UInt64(filled)))
            let start = filled
            let got = pread(fd, buffer.base + start, wanted, off_t(cursor.offset) + off_t(start))
            guard got > 0 else { break }
            bytesRead += UInt64(got)
            filled += got
            let used = autoreleasepool { split(filled, searchFrom: start, cursor: &cursor, line: line) }
            if used > 0 {
                memmove(buffer.base, buffer.base + used, filled - used)
                cursor.offset += UInt64(used)
                filled -= used
            }
        }
        // What an interrupted read left is new again next time.
        cursor.size = isInterrupted ? cursor.offset : size
        if isInterrupted { cursor.modified = .distantPast }
        cursor.fingerprint = Self.fingerprint(fd, upTo: cursor.offset) ?? 0
        if buffer.count > 4 << 20 { rest() }
        return true
    }

    /// Gives the buffer's memory back; a fresh one takes none until used.
    mutating func rest() { buffer = ReadBuffer(count: Self.chunk) }

    /// Hands over the complete lines and returns how many bytes they took.
    private func split(_ filled: Int, searchFrom: Int, cursor: inout UsageLogCursor,
                       line: (UnsafeRawBufferPointer, inout UsageLogState, Date) -> Void) -> Int {
        let base = UnsafeRawPointer(buffer.base)
        var start = 0
        // What was carried over holds no line break.
        var position = searchFrom
        while position < filled, let found = memchr(base + position, 0x0A, filled - position) {
            let end = base.distance(to: UnsafeRawPointer(found))
            if cursor.discarding {
                cursor.discarding = false
            } else if end > start {
                line(UnsafeRawBufferPointer(start: base + start, count: end - start), &cursor.state, cursor.modified)
            }
            start = end + 1
            position = start
        }
        return start
    }

    /// Where a Cursor transcript is says whose it is, before any line does.
    static func freshState(_ cursor: UsageLogCursor, home: String = NSHomeDirectory()) -> UsageLogState {
        var state = UsageLogState()
        guard cursor.agent == .cursor else { return state }
        let url = URL(fileURLWithPath: cursor.path)
        state.session = url.deletingPathExtension().lastPathComponent
        let parts = url.pathComponents
        if let index = parts.lastIndex(of: "agent-transcripts"), index > 0 {
            state.project = UsageLogParser.cursorProject(slug: parts[index - 1], home: home)
        }
        return state
    }

    /// A hash of the log's first and last few kilobytes before `offset`, and
    /// of the offset itself. A log written again with a different start, or
    /// different lines just before where reading stopped, no longer matches.
    static func fingerprint(_ descriptor: Int32, upTo offset: UInt64) -> UInt64? {
        let span: UInt64 = 4096
        var hash = withUnsafeBytes(of: offset.littleEndian) { UsageHash.mix($0, into: UsageHash.basis) }
        var sample = [UInt8](repeating: 0, count: Int(span))
        for start in [0, offset - min(span, offset)] {
            let length = Int(min(span, offset - start))
            let ok = sample.withUnsafeMutableBytes { bytes -> Bool in
                guard pread(descriptor, bytes.baseAddress, length, off_t(start)) == length else { return false }
                hash = UsageHash.mix(UnsafeRawBufferPointer(rebasing: bytes[..<length]), into: hash)
                return true
            }
            guard ok else { return nil }
        }
        return hash
    }

    // MARK: Finding logs

    struct Found: Equatable {
        let path: String
        let root: UsageLogRoot
        let modified: Date
        let size: UInt64
    }

    /// Logs in readable `roots` written since `horizon`, newest first, so today's numbers come
    /// before last month's while a long first read goes on.
    static func discover(_ roots: [UsageLogRoot], since horizon: Date, shouldContinue: () -> Bool = { true }) -> [Found] {
        var found: [Found] = []
        func include(_ path: String, _ root: UsageLogRoot) {
            guard root.accepts(path), let info = UsageLogFile.info(at: path) else { return }
            let modified = UsageLogFile.modified(info)
            if modified >= horizon { found.append(Found(path: path, root: root, modified: modified, size: UInt64(max(0, info.st_size)))) }
        }
        for root in roots {
            guard shouldContinue() else { break }
            let base = root.url.path
            switch root.agent {
            case .opencode:
                // Never walked: the database sits beside whole repositories.
                let path = base + "/" + UsageOpenCodeReader.database
                if let modified = UsageOpenCodeReader.modified(path), modified >= horizon {
                    found.append(Found(path: path, root: root, modified: modified, size: 0))
                }
            case .copilot:
                // A session can hold a whole checkout beside its one log.
                for session in names(in: base) { include("\(base)/\(session)/events.jsonl", root) }
            case .cursor:
                for project in names(in: base) {
                    let folder = "\(base)/\(project)/agent-transcripts"
                    // Newer versions move a conversation into its own folder
                    // and can leave the old copy behind.
                    let sessions = Set(names(in: folder).map { $0.hasSuffix(".jsonl") ? String($0.dropLast(6)) : $0 })
                    for session in sessions {
                        let nested = "\(folder)/\(session)/\(session).jsonl"
                        include(UsageLogFile.info(at: nested) != nil ? nested : "\(folder)/\(session).jsonl", root)
                    }
                }
            case .claude, .codex:
                // Never enters a linked folder.
                let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey]
                guard let files = FileManager.default.enumerator(at: root.url, includingPropertiesForKeys: Array(keys)) else { continue }
                for case let url as URL in files where url.pathExtension == "jsonl" {
                    guard shouldContinue() else { break }
                    guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true,
                          (values.contentModificationDate ?? .distantPast) >= horizon else { continue }
                    include(url.path, root)
                }
            case .gemini: continue
            }
        }
        return found.sorted { $0.modified != $1.modified ? $0.modified > $1.modified : $0.path < $1.path }
    }

    private static func names(in folder: String) -> [String] {
        guard let fd = UsageLogFile.open(folder, flags: O_RDONLY | O_DIRECTORY) else { return [] }
        guard let stream = fdopendir(fd) else { close(fd); return [] }
        defer { closedir(stream) }
        var names: [String] = []
        while let entry = readdir(stream) {
            let length = Int(entry.pointee.d_namlen)
            let name = withUnsafeBytes(of: &entry.pointee.d_name) { String(bytes: $0.prefix(length), encoding: .utf8) }
            if let name, !name.hasPrefix(".") { names.append(name) }
        }
        return names
    }
}
