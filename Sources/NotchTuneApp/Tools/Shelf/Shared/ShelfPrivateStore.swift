import Foundation

/// A feature's private files: a 0700 folder in the app's Application
/// Support, every file 0600. Work happens in order on one background queue.
final class ShelfPrivateStore: @unchecked Sendable {
    enum Loaded<Value: Sendable>: Sendable {
        case value(Value)
        case missing
        /// Unreadable. The file was set aside next to it, not deleted.
        case damaged
    }

    /// `~/Library/Application Support/NotchTune/Shelf`
    static var defaultRoot: URL {
        (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support"))
            .appendingPathComponent("NotchTune/Shelf", isDirectory: true)
    }

    let folder: URL
    /// Off for what's only passing through, like what was copied.
    private let isBackedUp: Bool
    /// Whether the folder's backup setting was looked at since launch. Only
    /// touched on the queue.
    private var isMarked = false
    private let queue: DispatchQueue

    init(folder: URL, isBackedUp: Bool) {
        self.folder = folder
        self.isBackedUp = isBackedUp
        queue = DispatchQueue(label: "app.notchtune.shelf.store.\(folder.lastPathComponent)", qos: .utility)
    }

    func url(_ name: String) -> URL { folder.appendingPathComponent(name) }

    func load<Value: Decodable & Sendable>(_ type: Value.Type, from name: String) async -> Loaded<Value> {
        await perform { store in
            let url = store.url(name)
            let data = try? Data(contentsOf: url)
            var isFolder: ObjCBool = false
            // A file that's there but refused isn't missing: the next save
            // would replace it.
            guard data != nil || FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) && !isFolder.boolValue
            else { return .missing }
            if let data, let value = try? JSONDecoder().decode(type, from: data) { return .value(value) }
            let aside = url.appendingPathExtension("damaged")
            try? FileManager.default.removeItem(at: aside)
            try? FileManager.default.moveItem(at: url, to: aside)
            return .damaged
        }
    }

    func save<Value: Encodable & Sendable>(_ value: Value, as name: String) {
        queue.async {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            guard let data = try? encoder.encode(value) else { return }
            self.write(data, as: name)
        }
    }

    func save(_ data: Data, as name: String) {
        queue.async { self.write(data, as: name) }
    }

    func data(_ name: String) async -> Data? {
        await perform { try? Data(contentsOf: $0.url(name)) }
    }

    func remove(_ names: [String]) {
        guard !names.isEmpty else { return }
        queue.async { for name in names { try? FileManager.default.removeItem(at: self.url(name)) } }
    }

    /// Removes files in the folder whose names `keep` doesn't list.
    func prune(prefix: String, keep: Set<String>) {
        queue.async {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: self.folder.path)) ?? []
            where name.hasPrefix(prefix) && !keep.contains(name) {
                try? FileManager.default.removeItem(at: self.url(name))
            }
        }
    }

    /// Everything this feature saved is gone.
    func removeAll() {
        queue.async { try? FileManager.default.removeItem(at: self.folder) }
    }

    /// Waits for pending writes. Quick: they're already under way.
    func flush() { queue.sync {} }

    func perform<T: Sendable>(_ work: @escaping @Sendable (ShelfPrivateStore) -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work(self)) }
        }
    }

    /// Runs `work` after pending writes, without waiting for it.
    func perform(async work: @escaping @Sendable () -> Void) { queue.async(execute: work) }

    private func write(_ data: Data, as name: String) {
        let files = FileManager.default
        do {
            if !files.fileExists(atPath: folder.path) {
                try files.createDirectory(
                    at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
                )
                isMarked = false
            }
            if !isMarked {
                isMarked = true
                var folder = folder
                var values = URLResourceValues()
                values.isExcludedFromBackup = !isBackedUp
                try? folder.setResourceValues(values)
            }
            // Private from its first byte, then swapped in whole.
            let temporary = folder.appendingPathComponent(".\(UUID().uuidString)")
            guard files.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600])
            else { return }
            guard rename(temporary.path, url(name).path) == 0 else {
                try? files.removeItem(at: temporary)
                return
            }
        } catch {
            return
        }
    }
}
