// Ported from Vorssaint (Sources/Vorssaint/Services/Notch/NotchDownloadSupport.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import Foundation

struct DownloadItem: Identifiable, Equatable, Sendable {
    var url: URL
    /// The finished file's name, even while it has a browser's own.
    var name: String
    var bytes: Int64
    /// Known for some browsers only.
    var totalBytes: Int64?
    /// When it was added (finished) or last grew (in progress).
    var date: Date
    /// The same file after its browser renames it.
    var fileNumber: UInt64

    var id: String { url.path }
    var fraction: Double? {
        guard let totalBytes, totalBytes > 0 else { return nil }
        return min(1, max(0, Double(bytes) / Double(totalBytes)))
    }

    /// Nothing arrived for two minutes: paused, or abandoned.
    func isStalled(now: Date) -> Bool { now.timeIntervalSince(date) > DownloadFiles.stallTime }
}

struct DownloadScan: Equatable, Sendable {
    var active: [DownloadItem] = []
    /// Newest first.
    var finished: [DownloadItem] = []
    /// The folder couldn't be read.
    var isUnreadable = false
}

enum DownloadFiles {
    static let partialExtensions: Set<String> = ["crdownload", "download", "part", "partial", "opdownload"]
    static let stallTime: TimeInterval = 120
    /// A leftover from last week isn't a download in progress.
    static let abandonedTime: TimeInterval = 86400
    static let maxActive = 16
    static let maxFinished = 20

    static func isPartial(_ name: String) -> Bool {
        partialExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    /// "report.pdf.crdownload" is report.pdf. Chrome hides the name until
    /// the download is confirmed.
    static func finalName(ofPartial name: String) -> String {
        let base = (name as NSString).deletingPathExtension
        return base.hasPrefix("Unconfirmed ") || base.isEmpty ? "Download" : base
    }

    private static let keys: Set<URLResourceKey> = [
        .addedToDirectoryDateKey, .creationDateKey, .contentModificationDateKey, .fileSizeKey, .isDirectoryKey,
        .fileIdentifierKey, .totalFileSizeKey,
    ]

    static func scan(_ folder: URL, now: Date = Date()) -> DownloadScan {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles
        ) else { return DownloadScan(isUnreadable: true) }

        var result = DownloadScan()
        for url in entries {
            guard let values = try? url.resourceValues(forKeys: keys) else { continue }
            let name = url.lastPathComponent
            let modified = values.contentModificationDate ?? .distantPast
            let number = values.fileIdentifier ?? 0
            if isPartial(name) {
                let isPackage = values.isDirectory == true
                guard let item = isPackage
                    ? safariDownload(url, number: number)
                    : DownloadItem(
                        url: url, name: finalName(ofPartial: name), bytes: Int64(values.fileSize ?? 0),
                        date: modified, fileNumber: number
                    ),
                    now.timeIntervalSince(item.date) < abandonedTime
                else { continue }
                result.active.append(item)
            } else {
                result.finished.append(DownloadItem(
                    url: url, name: name, bytes: Int64(values.fileSize ?? 0),
                    date: values.addedToDirectoryDate ?? values.creationDate ?? modified, fileNumber: number
                ))
            }
        }
        result.active = Array(result.active.sorted { $0.date > $1.date }.prefix(maxActive))
        // Firefox puts an empty file under the final name while it works.
        let pending = Set(result.active.map(\.name))
        result.finished = Array(
            result.finished.filter { !($0.bytes == 0 && pending.contains($0.name)) }
                .sorted { $0.date > $1.date }.prefix(maxFinished)
        )
        return result
    }

    /// Safari downloads into a folder with the file and a note of how far
    /// it is.
    private static func safariDownload(_ package: URL, number: UInt64) -> DownloadItem? {
        let inside = (try? FileManager.default.contentsOfDirectory(
            at: package, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]
        )) ?? []
        guard let payload = inside.first(where: { $0.lastPathComponent != "Info.plist" }) else { return nil }
        let values = try? payload.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        var total: Int64?
        if let data = try? Data(contentsOf: package.appendingPathComponent("Info.plist")),
           let note = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            total = (note["DownloadEntryProgressTotalToLoad"] as? NSNumber)?.int64Value
        }
        return DownloadItem(
            url: package, name: finalName(ofPartial: package.lastPathComponent), bytes: Int64(values?.fileSize ?? 0),
            totalBytes: total.flatMap { $0 > 0 ? $0 : nil }, date: values?.contentModificationDate ?? .distantPast,
            fileNumber: number
        )
    }

    /// The file whose growth shows a partial's progress.
    static func growingFile(of item: DownloadItem) -> URL {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: item.url.path, isDirectory: &isFolder), isFolder.boolValue,
              let inside = try? FileManager.default.contentsOfDirectory(at: item.url, includingPropertiesForKeys: nil)
        else { return item.url }
        return inside.first { $0.lastPathComponent != "Info.plist" } ?? item.url
    }

    /// Downloads that were in progress and now have a finished file: the
    /// same file renamed, or a new one with its name. The rest were
    /// cancelled. `earlier` is the file that had a download's name before it
    /// began, by the download's id: still there unchanged, it isn't a new one.
    static func completed(
        from old: [DownloadItem], in scan: DownloadScan, earlier: [String: DownloadItem] = [:]
    ) -> [DownloadItem] {
        let active = Set(scan.active.map(\.id))
        return old.filter { !active.contains($0.id) }.compactMap { item in
            scan.finished.first {
                ($0.fileNumber == item.fileNumber && item.fileNumber != 0)
                    || ($0.name == item.name && $0 != earlier[item.id] && $0.bytes >= item.bytes && $0.date >= item.date.addingTimeInterval(-86400))
            }
        }
    }
}

/// Bytes a second, smoothed so the number doesn't jump about.
struct DownloadRate: Equatable {
    private(set) var bytesPerSecond: Double = 0
    private var last: (bytes: Int64, at: Date)?

    static func == (a: Self, b: Self) -> Bool { a.bytesPerSecond == b.bytesPerSecond && a.last?.at == b.last?.at }

    mutating func note(_ bytes: Int64, at now: Date) {
        defer { last = (bytes, now) }
        guard let last, bytes >= last.bytes else { return }
        let elapsed = now.timeIntervalSince(last.at)
        guard elapsed > 0.1 else { return }
        let current = Double(bytes - last.bytes) / elapsed
        bytesPerSecond = bytesPerSecond == 0 ? current : bytesPerSecond * 0.6 + current * 0.4
    }
}

/// Follows a folder with file system events: one for the folder, one for
/// each file that's still growing. Nothing runs between events.
final class DownloadsWatcher: @unchecked Sendable {
    private let folder: URL
    private let onScan: @Sendable (DownloadScan) -> Void
    private let queue = DispatchQueue(label: "app.notchtune.shelf.downloads", qos: .utility)
    // On `queue`.
    private var folderSource: (any DispatchSourceFileSystemObject)?
    private var growing: [String: any DispatchSourceFileSystemObject] = [:]
    private var isScanPending = false
    private var isStopped = false
    private var stallCheck: DispatchWorkItem?

    init(folder: URL, onScan: @escaping @Sendable (DownloadScan) -> Void) {
        self.folder = folder
        self.onScan = onScan
    }

    func start() {
        queue.async { [self] in
            folderSource = watch(folder, for: [.write, .delete, .rename], after: 0.3)
            scan()
        }
    }

    func stop() {
        queue.async { [self] in
            isStopped = true
            folderSource?.cancel()
            folderSource = nil
            for source in growing.values { source.cancel() }
            growing = [:]
            stallCheck?.cancel()
            stallCheck = nil
        }
    }

    private func watch(
        _ url: URL, for events: DispatchSource.FileSystemEvent, after delay: TimeInterval
    ) -> (any DispatchSourceFileSystemObject)? {
        let descriptor = open(url.path, O_EVTONLY)
        guard descriptor >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: events, queue: queue)
        source.setEventHandler { [weak self] in self?.scanSoon(after: delay) }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        return source
    }

    private func scanSoon(after delay: TimeInterval) {
        guard !isScanPending, !isStopped else { return }
        isScanPending = true
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.isScanPending = false
            self.scan()
        }
    }

    private func scan() {
        guard !isStopped else { return }
        let result = DownloadFiles.scan(folder)
        let active = Set(result.active.map(\.id))
        for (path, source) in growing where !active.contains(path) {
            source.cancel()
            growing[path] = nil
        }
        for item in result.active where growing[item.id] == nil {
            growing[item.id] = watch(DownloadFiles.growingFile(of: item), for: [.extend, .write], after: 1)
        }
        // Looks once more later, to notice one that stopped.
        stallCheck?.cancel()
        stallCheck = nil
        if result.active.contains(where: { !$0.isStalled(now: Date()) }) {
            let check = DispatchWorkItem { [weak self] in self?.scan() }
            stallCheck = check
            queue.asyncAfter(deadline: .now() + DownloadFiles.stallTime + 5, execute: check)
        }
        onScan(result)
    }
}
