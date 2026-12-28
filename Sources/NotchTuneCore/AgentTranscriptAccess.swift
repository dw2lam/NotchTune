import Darwin
import Foundation

/// Hook and persisted metadata are hints, never permission to open an arbitrary file.
public enum AgentTranscriptAccess {
    case codex, cursor, gemini, claude

    public func permits(_ path: String, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        let directory: String
        switch self {
        case .claude: directory = ".claude/projects"
        case .codex: directory = ".codex/sessions"
        case .cursor: directory = ".cursor/projects"
        case .gemini: directory = ".gemini/tmp"
        }
        let prefix = home.appendingPathComponent(directory, isDirectory: true).path + "/"
        guard path.hasPrefix(prefix), !path.utf8.contains(0),
              path.hasSuffix(".jsonl") || (self == .gemini && path.hasSuffix(".json")) else { return false }
        return path.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: false)
            .allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    // Check links at open time on every poll, including links in parent directories.
    static func openRegularFile(_ path: String) -> FileHandle? {
        // macOS exposes temporary directories through these two system aliases.
        // Expand only the known prefix, never resolve a supplied symlink.
        let physical = path.hasPrefix("/var/") || path.hasPrefix("/tmp/") ? "/private" + path : path
        let fd = Darwin.open(physical, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY)
        guard fd >= 0 else { return nil }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            Darwin.close(fd)
            return nil
        }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    public func modificationDate(_ path: String) -> Date? {
        guard permits(path), let file = Self.openRegularFile(path) else { return nil }
        defer { try? file.close() }
        var info = stat()
        guard fstat(file.fileDescriptor, &info) == 0 else { return nil }
        return Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9)
    }
}
