import CryptoKit
import Foundation

/// Lyrics already looked up, one small file per track, so a track is asked
/// for once. File names are hashes; nothing in the folder names a track.
actor LyricsCache {
    struct Entry: Codable, Equatable, Sendable {
        /// Nil when the catalog has nothing for the track.
        var record: LyricsRecord?
        var savedAt: Date
    }

    struct Usage: Equatable, Sendable {
        var tracks = 0
        var bytes = 0
    }

    static let maximumBytes = 4 * 1024 * 1024
    static let maximumTracks = 600
    /// The catalog grows: a track it didn't have is asked for again in time.
    static let missingLifetime: TimeInterval = 7 * 24 * 3600

    static let defaultDirectory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("NotchTune", isDirectory: true)
        .appendingPathComponent("Lyrics", isDirectory: true)

    private let directory: URL
    private let maximumBytes: Int
    private let maximumTracks: Int
    private let now: @Sendable () -> Date

    init(
        directory: URL = LyricsCache.defaultDirectory, maximumBytes: Int = LyricsCache.maximumBytes,
        maximumTracks: Int = LyricsCache.maximumTracks, now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.directory = directory
        self.maximumBytes = maximumBytes
        self.maximumTracks = maximumTracks
        self.now = now
    }

    static func key(for track: MusicToolsTrack) -> String {
        let text = [LyricsCatalog.key(track.title), LyricsCatalog.key(track.artist),
                    LyricsCatalog.key(track.album), String(Int(track.duration))].joined(separator: "\n")
        return SHA256.hash(data: Data(text.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    private func file(for track: MusicToolsTrack) -> URL {
        directory.appendingPathComponent(Self.key(for: track)).appendingPathExtension("json")
    }

    func entry(for track: MusicToolsTrack) -> Entry? {
        let file = file(for: track)
        guard let data = try? Data(contentsOf: file) else { return nil }
        guard let entry = try? JSONDecoder().decode(Entry.self, from: data),
              entry.record != nil || abs(now().timeIntervalSince(entry.savedAt)) < Self.missingLifetime
        else {
            try? FileManager.default.removeItem(at: file)
            return nil
        }
        // The least recently played goes first when the folder is full.
        try? FileManager.default.setAttributes([.modificationDate: now()], ofItemAtPath: file.path)
        return entry
    }

    func save(_ record: LyricsRecord?, for track: MusicToolsTrack) {
        guard let data = try? JSONEncoder().encode(Entry(record: record, savedAt: now())), data.count <= maximumBytes else { return }
        try? FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = file(for: track)
        try? data.write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.modificationDate: now()], ofItemAtPath: file.path)
        trim()
    }

    func clear() {
        for file in files() { try? FileManager.default.removeItem(at: file.url) }
    }

    func usage() -> Usage {
        files().reduce(into: Usage()) { usage, file in
            usage.tracks += 1
            usage.bytes += file.bytes
        }
    }

    private func trim() {
        let newest = files().sorted { $0.used > $1.used }
        var bytes = 0
        for (index, file) in newest.enumerated() {
            bytes += file.bytes
            if index >= maximumTracks || bytes > maximumBytes { try? FileManager.default.removeItem(at: file.url) }
        }
    }

    private func files() -> [(url: URL, bytes: Int, used: Date)] {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))) ?? []
        return urls.filter { $0.pathExtension == "json" }.map { url in
            let values = try? url.resourceValues(forKeys: keys)
            return (url, values?.fileSize ?? 0, values?.contentModificationDate ?? .distantPast)
        }
    }
}
