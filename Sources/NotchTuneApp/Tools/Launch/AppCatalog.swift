import CoreServices
import Foundation

/// An installed app, as the command bar and the pickers list it.
struct LaunchableApp: Equatable, Sendable, Identifiable {
    let path: String
    let name: String
    /// The name on disk, when it differs from the one shown.
    var otherName = ""

    var id: String { path }
}

/// Finds the apps on this Mac. Reads folder listings only, never inside an
/// app, so a scan of a few hundred apps takes milliseconds.
enum AppCatalog {
    /// Folders apps are installed in and change; the ones worth watching.
    static let watched = ["/Applications", NSHomeDirectory() + "/Applications"]
    static let folders = watched + ["/System/Applications", "/System/Library/CoreServices/Applications"]
    static let extras = ["/System/Library/CoreServices/Finder.app"]

    static func scan(
        folders: [String] = folders, extras: [String] = extras, depth: Int = 2,
        displayName: (String) -> String = { FileManager.default.displayName(atPath: $0) }
    ) -> [LaunchableApp] {
        var apps: [LaunchableApp] = []
        var seen = Set<String>()
        func add(_ path: String) {
            guard seen.insert(path).inserted else { return }
            let file = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            var name = displayName(path)
            if name.lowercased().hasSuffix(".app") { name = String(name.dropLast(4)) }
            apps.append(LaunchableApp(path: path, name: name.isEmpty ? file : name, otherName: name == file ? "" : file))
        }
        func walk(_ folder: String, _ remaining: Int) {
            guard !Task.isCancelled, let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return }
            for name in names where !name.hasPrefix(".") {
                let path = folder + "/" + name
                if name.lowercased().hasSuffix(".app") {
                    add(path)
                } else if remaining > 0, !CommandBarFileSearch.isPackage(path) {
                    // "Chrome Apps.localized" and "Python 3.13" are folders. A
                    // plain file isn't listed: contentsOfDirectory fails.
                    walk(path, remaining - 1)
                }
            }
        }
        for folder in folders { walk(folder, depth) }
        for path in extras where FileManager.default.fileExists(atPath: path) { add(path) }
        return apps.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Whether a change at `path` can add, remove or rename an app. An app
    /// updating files inside itself can't.
    static func affectsList(_ path: String) -> Bool {
        let parts = path.split(separator: "/")
        guard let app = parts.firstIndex(where: { $0.lowercased().hasSuffix(".app") }) else { return true }
        return app == parts.count - 1
    }
}

/// Tells when an app is added or removed: an FSEvents stream on the
/// Applications folders. macOS wakes it only for a change there, at most
/// once every few seconds.
final class AppFolderWatcher: @unchecked Sendable {
    /// What the callback borrows. Not the watcher itself, which may be let go
    /// while a callback starts.
    private final class Handler: Sendable {
        let onChange: @Sendable () -> Void
        init(_ onChange: @escaping @Sendable () -> Void) { self.onChange = onChange }
    }

    private let handler: Handler
    private let queue = DispatchQueue(label: "app.notchtune.launch.apps", qos: .utility)
    private let lock = NSLock()
    private var stream: FSEventStreamRef?

    init(onChange: @escaping @Sendable () -> Void) { handler = Handler(onChange) }

    deinit { stop() }

    func start(_ paths: [String] = AppCatalog.watched, latency: TimeInterval = 4) {
        lock.withLock {
            guard stream == nil else { return }
            var context = FSEventStreamContext()
            context.info = Unmanaged.passUnretained(handler).toOpaque()
            guard let stream = FSEventStreamCreate(nil, { _, info, count, paths, _, _ in
                guard let info else { return }
                let handler = Unmanaged<Handler>.fromOpaque(info).takeUnretainedValue()
                let paths = paths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
                if (0..<count).contains(where: { AppCatalog.affectsList(String(cString: paths[$0])) }) {
                    handler.onChange()
                }
            }, &context, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency,
               FSEventStreamCreateFlags(kFSEventStreamCreateFlagWatchRoot)) else { return }
            FSEventStreamSetDispatchQueue(stream, queue)
            FSEventStreamStart(stream)
            self.stream = stream
        }
    }

    func stop() {
        let stream = lock.withLock { defer { self.stream = nil }; return self.stream }
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        // Callbacks run on this queue: the last one is over when this runs.
        queue.async { [handler] in withExtendedLifetime(handler) {} }
    }
}
