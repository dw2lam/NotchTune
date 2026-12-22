import AppKit
import Darwin
import UserNotifications

/// Every way the Apps & Cleanup features touch the Mac: launching a program,
/// moving a file to the Trash, signalling a process, going online, opening
/// something. Features only do those things through here, so tests can hand
/// them fakes and nothing real is ever deleted, killed or installed.
struct AppToolServices: Sendable {
    var home: String

    /// A path the way people read it, with ~ for the home folder.
    func short(_ path: String) -> String {
        path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    /// The folders installed apps live in.
    var applicationFolders: [String]
    /// Where Homebrew installs itself: Apple silicon, then Intel.
    var brewPaths = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]

    /// Runs a program and returns when it ends. Cancelling the task stops it.
    var run: @Sendable (AppToolCommand, (@Sendable (String) -> Void)?) async -> AppToolOutput
    /// Moves one item to the Trash and returns where it went, or "" if macOS
    /// doesn't say.
    var trash: @Sendable (String) throws -> String
    /// Empties the Trash, through Finder. The only permanent removal here.
    var emptyTrash: @Sendable () async -> Bool
    /// Reads a public https address.
    var fetch: @Sendable (URL) async -> AppToolFetch
    /// Sends a signal; 0, or the errno.
    var signal: @Sendable (pid_t, Int32) -> Int32

    var runningApps: @MainActor () -> [AppToolRunningApp]
    /// Asks an app to quit, as ⌘Q does.
    var quitApp: @MainActor (pid_t) -> Void
    /// Where macOS knows an app with this identifier, if anywhere.
    var appPath: @Sendable (String) -> String?
    /// Every place macOS knows one, gone or not.
    var appPaths: @Sendable (String) -> [String] = { _ in [] }
    var open: @MainActor (URL) -> Void
    var reveal: @MainActor ([String]) -> Void
    var copy: @MainActor (String) -> Void
    /// Posts a notification, if notifications were already allowed.
    var notify: @MainActor (_ id: String, _ title: String, _ body: String) -> Void
    var now: @Sendable () -> Date = { Date() }
    /// Tests never put a window on screen.
    var showsWindows = true

    static let live = AppToolServices(
        home: NSHomeDirectory(),
        applicationFolders: ["/Applications", NSHomeDirectory() + "/Applications"],
        run: { await AppToolProcess.run($0, onOutput: $1) },
        trash: { path in
            var result: NSURL?
            try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: &result)
            return result?.path ?? ""
        },
        emptyTrash: {
            await AppToolProcess.run(AppToolCommand(
                "/usr/bin/osascript", ["-e", "tell application \"Finder\" to empty trash"], timeout: 600
            )).status == 0
        },
        fetch: { await AppToolFeedLoader.load($0) },
        signal: { Darwin.kill($0, $1) == 0 ? 0 : errno },
        runningApps: {
            NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }.map {
                AppToolRunningApp(pid: $0.processIdentifier, bundleID: $0.bundleIdentifier, path: $0.bundleURL?.path)
            }
        },
        quitApp: { NSRunningApplication(processIdentifier: $0)?.terminate() },
        appPath: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)?.path },
        appPaths: { NSWorkspace.shared.urlsForApplications(withBundleIdentifier: $0).map(\.path) },
        open: { NSWorkspace.shared.open($0) },
        reveal: { NSWorkspace.shared.activateFileViewerSelecting($0.map { URL(fileURLWithPath: $0) }) },
        copy: {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString($0, forType: .string)
        },
        notify: { id, title, body in
            // Traps outside an app bundle.
            guard Bundle.main.bundleURL.pathExtension == "app" else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
        }
    )
}

struct AppToolRunningApp: Equatable, Sendable {
    let pid: pid_t
    let bundleID: String?
    let path: String?
}

// MARK: - Programs

struct AppToolCommand: Equatable, Sendable {
    var executable: String
    var arguments: [String]
    /// Added to the app's own environment.
    var environment: [String: String] = [:]
    /// The longest it may run.
    var timeout: TimeInterval
    /// Finishes on its own when NotchTune quits. Its output goes to a file:
    /// a pipe would close with the app and break it.
    var outlivesApp = false

    init(_ executable: String, _ arguments: [String], environment: [String: String] = [:],
         timeout: TimeInterval = 30, outlivesApp: Bool = false) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.timeout = timeout
        self.outlivesApp = outlivesApp
    }
}

struct AppToolOutput: Equatable, Sendable {
    /// The exit code; -1 if it never started or was stopped.
    var status: Int32
    var output = Data()
    var errors = ""
    var timedOut = false

    var text: String { String(decoding: output, as: UTF8.self) }
}

/// Runs a child at utility priority with bounded time and output.
///
/// Watched through its termination handler, so no thread is parked on it. A
/// helper the child leaves behind can hold the pipes open; the result waits
/// for them only a moment.
enum AppToolProcess {
    static func run(_ command: AppToolCommand, onOutput: (@Sendable (String) -> Void)? = nil) async -> AppToolOutput {
        let child = AppToolChild(command, onOutput: onOutput)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { child.start($0) }
        } onCancel: {
            child.stop()
        }
    }
}

private final class AppToolChild: @unchecked Sendable {
    private static let outputLimit = 32 * 1024 * 1024
    private let command: AppToolCommand
    private let onOutput: (@Sendable (String) -> Void)?
    private let process = Process()
    private let lock = NSLock()
    private var continuation: CheckedContinuation<AppToolOutput, Never>?
    private var output = Data()
    private var errors = Data()
    private var openPipes = 2
    private var exited = false
    private var stopped = false
    private var timedOut = false
    private var readers: [FileHandle] = []
    /// Reads the output file of a command that outlives the app.
    private let logQueue = DispatchQueue(label: "app.notchtune.child", qos: .utility)
    private var log: FileHandle?
    private var logChanges: (any DispatchSourceFileSystemObject)?

    init(_ command: AppToolCommand, onOutput: (@Sendable (String) -> Void)?) {
        self.command = command
        self.onOutput = onOutput
    }

    func start(_ continuation: CheckedContinuation<AppToolOutput, Never>) {
        lock.lock()
        defer { lock.unlock() }
        guard !stopped else { return continuation.resume(returning: AppToolOutput(status: -1)) }
        let out = Pipe(), err = Pipe()
        let file = command.outlivesApp ? Self.outputFile() : nil
        guard !command.outlivesApp || file != nil else {
            return continuation.resume(returning: AppToolOutput(status: -1, errors: String(cString: strerror(errno))))
        }
        process.executableURL = URL(fileURLWithPath: command.executable)
        process.arguments = command.arguments
        process.environment = ProcessInfo.processInfo.environment.merging(command.environment) { $1 }
        process.qualityOfService = .utility
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = file?.writing ?? out
        process.standardError = file?.writing ?? err
        process.terminationHandler = { [self] _ in ended() }
        do {
            try process.run()
        } catch {
            return continuation.resume(returning: AppToolOutput(status: -1, errors: error.localizedDescription))
        }
        self.continuation = continuation
        if let file {
            follow(file.reading)
        } else {
            readers = [out.fileHandleForReading, err.fileHandleForReading]
            for (reader, isError) in zip(readers, [false, true]) {
                reader.readabilityHandler = { [self] in received($0.availableData, isError: isError, from: $0) }
            }
        }
        if command.timeout.isFinite { watch(after: command.timeout) }
    }

    /// A temporary file with both ends open and no name, so it's gone when
    /// the last program lets go of it.
    private static func outputFile() -> (writing: FileHandle, reading: FileHandle)? {
        var path = Array((NSTemporaryDirectory() + "notchtune.XXXXXX").utf8CString)
        let writing = mkostemp(&path, O_CLOEXEC)
        guard writing >= 0 else { return nil }
        let reading = open(path, O_RDONLY | O_CLOEXEC)
        unlink(path)
        let writer = FileHandle(fileDescriptor: writing, closeOnDealloc: true)
        return reading >= 0 ? (writer, FileHandle(fileDescriptor: reading, closeOnDealloc: true)) : nil
    }

    private func follow(_ file: FileHandle) {
        log = file
        let changes = DispatchSource.makeFileSystemObjectSource(fileDescriptor: file.fileDescriptor, eventMask: [.write, .extend], queue: logQueue)
        changes.setEventHandler { [self] in readLog() }
        // The source needs the file open until it's done.
        changes.setCancelHandler { try? file.close() }
        logChanges = changes
        changes.resume()
        logQueue.async { [self] in readLog() }
    }

    private func readLog() {
        guard let log, let data = try? log.readToEnd(), !data.isEmpty else { return }
        received(data, isError: false, from: log)
    }

    func stop() {
        lock.lock()
        stopped = true
        lock.unlock()
        end()
    }

    /// SIGTERM, then SIGKILL if the child ignores it. Only ever our own child.
    private func end() {
        guard process.isRunning else { return }
        process.terminate()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) { [process] in
            if process.isRunning { Darwin.kill(process.processIdentifier, SIGKILL) }
        }
    }

    private func watch(after delay: TimeInterval) {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            lock.lock()
            let isOver = exited
            if !isOver { timedOut = true }
            lock.unlock()
            if !isOver { end() }
        }
    }

    private func received(_ data: Data, isError: Bool, from handle: FileHandle) {
        if data.isEmpty {
            handle.readabilityHandler = nil
            lock.lock()
            openPipes -= 1
            let isDone = exited && openPipes == 0
            lock.unlock()
            if isDone { finish() }
            return
        }
        lock.lock()
        // Keep draining past the limit so the child never blocks on a full pipe.
        if isError {
            errors.append(data.prefix(max(0, 1024 * 1024 - errors.count)))
        } else {
            output.append(data.prefix(max(0, Self.outputLimit - output.count)))
        }
        lock.unlock()
        onOutput?(String(decoding: data, as: UTF8.self))
    }

    private func ended() {
        lock.lock()
        exited = true
        let isDone = openPipes == 0
        let hasLog = log != nil
        lock.unlock()
        if hasLog {
            return logQueue.async { [self] in
                readLog()
                finish()
            }
        }
        if isDone { return finish() }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1) { [self] in finish() }
    }

    private func finish() {
        lock.lock()
        let waiting = continuation
        continuation = nil
        let wasStopped = stopped || timedOut
        let result = AppToolOutput(
            status: wasStopped ? -1 : process.terminationStatus, output: output,
            errors: String(decoding: errors, as: UTF8.self), timedOut: timedOut
        )
        let readers = readers
        self.readers = []
        let changes = logChanges
        logChanges = nil
        log = nil
        lock.unlock()
        changes?.cancel()
        guard let waiting else { return }
        for reader in readers { reader.readabilityHandler = nil }
        waiting.resume(returning: result)
    }
}

// MARK: - Files

struct FileIdentity: Hashable, Sendable {
    let device: UInt64
    let inode: UInt64
}

/// Path checks shared by everything that moves files. They work on the path
/// as written and on `lstat`, so a link is never followed.
enum SafePath {
    static func status(_ path: String) -> stat? {
        var info = stat()
        return lstat(path, &info) == 0 ? info : nil
    }

    static func identity(_ path: String) -> FileIdentity? {
        status(path).map { FileIdentity(device: UInt64(bitPattern: Int64($0.st_dev)), inode: UInt64($0.st_ino)) }
    }

    static func isLink(_ path: String) -> Bool {
        status(path).map { $0.st_mode & S_IFMT == S_IFLNK } ?? false
    }

    static func isFolder(_ path: String) -> Bool {
        status(path).map { $0.st_mode & S_IFMT == S_IFDIR } ?? false
    }

    static func exists(_ path: String) -> Bool { status(path) != nil }

    /// A disk image or a backup, rather than a disk someone keeps apps on.
    static func isOnReadOnlyDisk(_ path: String) -> Bool {
        var info = statfs()
        guard statfs(path, &info) == 0 else { return false }
        return info.f_flags & UInt32(MNT_RDONLY) != 0 && info.f_flags & UInt32(MNT_LOCAL) != 0
    }

    /// The parts of `path` below `root`, or nil when it isn't strictly
    /// inside it as written ("..", "." and empty parts are refused, never
    /// resolved).
    static func components(of path: String, below root: String) -> [String]? {
        guard root.hasPrefix("/"), path.hasPrefix(root + "/") else { return nil }
        let parts = path.dropFirst(root.count + 1).split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\0") })
        else { return nil }
        return parts
    }

    /// Whether `path` exists strictly inside `root` with no symbolic link
    /// anywhere from `root` down to it, both included.
    static func isReal(_ path: String, below root: String) -> Bool {
        guard let parts = components(of: path, below: root), isFolder(root) else { return false }
        var current = root
        for (index, part) in parts.enumerated() {
            current += "/" + part
            guard exists(current), !isLink(current), index == parts.count - 1 || isFolder(current) else { return false }
        }
        return true
    }

    /// Bytes on disk. Links count as nothing and aren't followed; a file
    /// with several names counts once. Nil when cancelled.
    static func size(_ path: String) -> Int64? {
        guard let info = status(path) else { return 0 }
        switch info.st_mode & S_IFMT {
        case S_IFLNK: return 0
        case S_IFDIR: break
        default: return Int64(info.st_blocks) * 512
        }
        var total: Int64 = 0
        var linked = Set<UInt64>()
        guard let name = strdup(path) else { return 0 }
        defer { free(name) }
        var roots: [UnsafeMutablePointer<CChar>?] = [name, nil]
        // Never follows links, never leaves the disk the folder is on.
        guard let walk = fts_open(&roots, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return 0 }
        defer { fts_close(walk) }
        while let entry = fts_read(walk) {
            if Task.isCancelled { return nil }
            guard Int32(entry.pointee.fts_info) != FTS_DP, let file = entry.pointee.fts_statp else { continue }
            if file.pointee.st_nlink > 1, file.pointee.st_mode & S_IFMT == S_IFREG,
               !linked.insert(UInt64(file.pointee.st_ino)).inserted { continue }
            total += Int64(file.pointee.st_blocks) * 512
        }
        return total
    }

    /// When anything in a folder last changed. Nil when that can't be told:
    /// cancelled, a part we may not read, or more than `limit` items.
    static func newestChange(in folder: String, limit: Int) -> Date? {
        guard let name = strdup(folder) else { return nil }
        defer { free(name) }
        var roots: [UnsafeMutablePointer<CChar>?] = [name, nil]
        guard let walk = fts_open(&roots, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return nil }
        defer { fts_close(walk) }
        var newest = 0, count = 0
        while let entry = fts_read(walk) {
            let kind = Int32(entry.pointee.fts_info)
            if kind == FTS_DP { continue }
            count += 1
            guard ![FTS_DNR, FTS_ERR, FTS_NS].contains(kind), count <= limit, !Task.isCancelled,
                  let file = entry.pointee.fts_statp else { return nil }
            newest = max(newest, file.pointee.st_mtimespec.tv_sec)
        }
        return Date(timeIntervalSince1970: TimeInterval(newest))
    }

    static func attribute(_ name: String, of path: String) -> Data? {
        let length = getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)
        guard length > 0, length <= 65536 else { return nil }
        var data = Data(count: length)
        let read = data.withUnsafeMutableBytes { getxattr(path, name, $0.baseAddress, length, 0, XATTR_NOFOLLOW) }
        return read == length ? data : nil
    }

    /// The names in a real folder; empty for a link or one we may not read.
    static func names(in folder: String) -> [String] {
        guard isFolder(folder) else { return [] }
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).sorted()
    }
}

extension Int64 {
    /// "1.2 GB"
    var fileSize: String { ByteCountFormatter.string(fromByteCount: self, countStyle: .file) }
}

// MARK: - Installed apps

/// An app bundle as its Info.plist describes it.
struct InstalledApp: Hashable, Sendable, Identifiable {
    var name: String
    var bundleID: String
    var path: String
    var version = ""
    var build = ""
    var isFromAppStore = false
    var id: String { path }
    var fileName: String { (path as NSString).lastPathComponent }
}

enum InstalledApps {
    static func info(_ appPath: String) -> [String: Any]? {
        CFBundleCopyInfoDictionaryInDirectory(URL(fileURLWithPath: appPath) as CFURL) as? [String: Any]
    }

    static func read(_ path: String) -> InstalledApp? {
        guard let info = info(path), let bundleID = info["CFBundleIdentifier"] as? String, !bundleID.isEmpty else { return nil }
        let fileName = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        return InstalledApp(
            name: fileName, bundleID: bundleID, path: path,
            version: info["CFBundleShortVersionString"] as? String ?? "",
            build: (info["CFBundleVersion"]).map { "\($0)" } ?? "",
            isFromAppStore: SafePath.exists(path + "/Contents/_MASReceipt/receipt")
        )
    }

    /// Apps in `folders`, up to three folders deep (suites keep theirs in a
    /// subfolder). Links are left out: what they point at lives elsewhere.
    static func scan(_ folders: [String]) -> [InstalledApp] {
        var found: [InstalledApp] = []
        func collect(_ folder: String, depth: Int) {
            guard depth > 0, !Task.isCancelled else { return }
            for name in SafePath.names(in: folder) where !name.hasPrefix(".") {
                let path = folder + "/" + name
                guard SafePath.isFolder(path) else { continue }
                if name.lowercased().hasSuffix(".app") {
                    if let app = read(path) { found.append(app) }
                } else {
                    collect(path, depth: depth - 1)
                }
            }
        }
        for folder in folders { collect(folder, depth: 3) }
        return found.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

/// Bundle identifiers that no removal feature may touch.
enum ProtectedApps {
    /// macOS itself (in any wrapping, such as a team-prefixed group) and NotchTune.
    static func isProtected(_ bundleID: String) -> Bool {
        let wrapped = "." + bundleID.lowercased() + "."
        return wrapped.contains(".com.apple.") || wrapped.contains(".app.notchtune.") || wrapped.contains(".notchtune.")
            || wrapped.contains(".is.workflow.")
    }

    /// Parts of macOS, wherever a path says they are.
    static func isSystemPath(_ path: String) -> Bool {
        ["/System/", "/Library/Apple/", "/usr/", "/bin/", "/sbin/"].contains { path.hasPrefix($0) }
    }
}
