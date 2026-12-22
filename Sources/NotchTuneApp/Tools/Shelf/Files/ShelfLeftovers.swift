import Foundation

/// Files only the shelf had, once nothing on it points to them any more:
/// dragged out, cleared by age, or lost track of. The app one was dropped on
/// may only have its path, so it stays another week and then goes to the
/// Trash. Never looks outside the shelf's own `Received` folder.
enum ShelfLeftovers {
    static let patience: TimeInterval = 7 * 86400
    /// When each was first seen off the shelf, by its place in `Received`.
    private static let file = "left.json"

    private struct Unit {
        let url: URL
        let name: String
        let key: String
    }

    /// Runs on the store's queue. `shelved` are the paths on the shelf now,
    /// `left` those just taken off it.
    static func sweep(
        _ store: ShelfPrivateStore, index: String, shelved: [String], left: [String], now: Date, discard: (URL) -> Void
    ) {
        let files = FileManager.default
        let list = store.url(index)
        // With the list lost or unreadable, nobody knows which files it held.
        guard !files.fileExists(atPath: list.appendingPathExtension("damaged").path) else { return }
        var listed: [ShelfItem] = []
        if files.fileExists(atPath: list.path) {
            guard let data = try? Data(contentsOf: list), let items = try? JSONDecoder().decode([ShelfItem].self, from: data)
            else { return }
            listed = items
        }
        let known = (try? Data(contentsOf: store.url(file)))
            .flatMap { try? JSONDecoder().decode([String: Date].self, from: $0) } ?? [:]
        let pointedAt = keys(shelved + listed.compactMap(\.path)), justLeft = keys(left)

        var waiting: [String: Date] = [:]
        for unit in units(in: store.url("Received")) where !touches(unit, pointedAt) {
            let since = touches(unit, justLeft) ? now : min(known[unit.name] ?? now, now)
            if now.timeIntervalSince(since) >= patience {
                discard(unit.url)
                // Takes only an empty folder.
                rmdir(unit.url.deletingLastPathComponent().path)
                guard files.fileExists(atPath: unit.url.path) else { continue }
            }
            waiting[unit.name] = since
        }
        guard waiting != known else { return }
        if waiting.isEmpty { store.remove([file]) } else { store.save(waiting, as: file) }
    }

    /// Each drop has a folder of its own; what's inside goes one by one.
    private static func units(in received: URL) -> [Unit] {
        guard isFolder(received) else { return [] }
        let root = key(received.path)
        return names(in: received).flatMap { drop -> [Unit] in
            let folder = received.appendingPathComponent(drop)
            guard isFolder(folder) else { return [] }
            return names(in: folder).flatMap { name -> [String] in
                let inner = folder.appendingPathComponent(name)
                // Two files of one name from Myspace: one has a folder of its own.
                guard UUID(uuidString: name) != nil, isFolder(inner) else { return ["\(drop)/\(name)"] }
                return names(in: inner).map { "\(drop)/\(name)/\($0)" }
            }
            .map { Unit(url: received.appendingPathComponent($0), name: $0, key: root + "/" + folded($0)) }
        }
    }

    private static func names(in folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0 != ".DS_Store" }
    }

    /// A link to a folder isn't one.
    private static func isFolder(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType == .typeDirectory
    }

    /// The unit itself, something inside it, or a folder around it.
    private static func touches(_ unit: Unit, _ paths: Set<String>) -> Bool {
        paths.contains { $0 == unit.key || $0.hasPrefix(unit.key + "/") || unit.key.hasPrefix($0 + "/") }
    }

    /// As listed and with links followed, whichever way it was saved.
    private static func keys(_ paths: [String]) -> Set<String> {
        Set(paths.flatMap { path -> [String] in
            let url = URL(fileURLWithPath: path)
            return [key(path), key(url.deletingLastPathComponent().path) + "/" + folded(url.lastPathComponent)]
        })
    }

    private static func key(_ path: String) -> String {
        folded(URL(fileURLWithPath: path).resolvingSymlinksInPath().path)
    }

    /// The disk doesn't tell these apart either.
    private static func folded(_ path: String) -> String {
        path.precomposedStringWithCanonicalMapping.lowercased()
    }
}
