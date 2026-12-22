// Ported from Vorssaint (Services/Notch/NotchLyricsService.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import Foundation
import ScriptingBridge

enum LyricsReply: Equatable, Sendable {
    case payload(Data)
    case missing
    /// The server had a problem: its search may still answer.
    case unavailable
    /// No connection, or a refusal. Asking for more won't help.
    case failed
}

/// Finds one track's lyrics: the ones Music stores with it, then the ones
/// already looked up, then LRCLIB.
struct LyricsFinder: Sendable {
    enum Outcome: Equatable, Sendable {
        case found(LyricsSheet)
        case missing
        case failed
        /// Nothing on this Mac, and looking online is off.
        case offline
    }

    /// Lyrics the player keeps with the track, without any new permission.
    var stored: @Sendable (MusicToolsTrack) async -> String?
    var cache: LyricsCache
    /// The only way out to the network.
    var fetch: @Sendable (URL, _ maximumBytes: Int) async -> LyricsReply
    /// Skipping through tracks shouldn't ask about each one.
    var settle: Duration = .milliseconds(700)

    static var live: LyricsFinder {
        LyricsFinder(
            stored: { await LyricsMusicApp.lyrics(for: $0) },
            cache: LyricsCache(),
            fetch: { await LyricsDownload.load($0, maximumBytes: $1) }
        )
    }

    func find(_ track: MusicToolsTrack, online: Bool, allowsPlain: Bool) async -> Outcome {
        var fallback = Outcome.missing
        if let text = await stored(track) {
            let sheet = LyricsSheet(text: text, duration: track.duration)
            if sheet.isSynced || (!sheet.isEmpty && allowsPlain) { return .found(sheet) }
            if !sheet.isEmpty { fallback = .found(sheet) }
        }
        if let entry = await cache.entry(for: track) {
            return entry.record.map { .found($0.sheet(duration: track.duration)) } ?? fallback
        }
        guard let exact = LyricsCatalog.lookupURL(for: track) else { return fallback }
        guard online else { return fallback == .missing ? .offline : fallback }

        try? await Task.sleep(for: settle)
        guard !Task.isCancelled else { return .failed }
        let first = await fetch(exact, LyricsCatalog.maximumBytes)
        if case .payload(let data) = first, let record = LyricsCatalog.record(in: data, for: track) {
            return await keep(record, for: track)
        }
        guard first != .failed, !Task.isCancelled else { return fallback == .missing ? .failed : fallback }

        // Two requests per track at most, and never again once answered.
        guard let search = LyricsCatalog.searchURL(for: track) else { return fallback }
        switch await fetch(search, LyricsCatalog.maximumSearchBytes) {
        case .payload(let data):
            if let record = LyricsCatalog.record(in: data, for: track) { return await keep(record, for: track) }
        case .missing:
            break
        case .unavailable, .failed:
            return fallback == .missing ? .failed : fallback
        }
        if first != .unavailable { await cache.save(nil, for: track) }
        return fallback
    }

    private func keep(_ record: LyricsRecord, for track: MusicToolsTrack) async -> Outcome {
        await cache.save(record, for: track)
        return .found(record.sheet(duration: track.duration))
    }
}

/// The lyrics Music keeps with a song in your library. Uses the Automation
/// permission the Music tab already has, and never starts Music.
enum LyricsMusicApp {
    private static let queue = DispatchQueue(label: "app.notchtune.lyrics.music", qos: .utility)

    static func lyrics(for track: MusicToolsTrack) async -> String? {
        guard track.player == .appleMusic, MusicHarnessOverride.current == nil else { return nil }
        return await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: read(track)) }
        }
    }

    private static func read(_ track: MusicToolsTrack) -> String? {
        guard let pid = MusicPlayerProcess.runningPID(bundleID: MusicPlayerKind.appleMusic.bundleID),
              let app = SBApplication.runningInstance(pid: pid, timeoutSeconds: 3) else { return nil }
        let playing = (app as MusicApplication).currentTrack
        // Another track may have started since.
        guard let text = playing?.lyrics, !text.isEmpty, playing?.name == track.title else { return nil }
        return text
    }
}

/// One request that keeps nothing: no cookies, no cache, no credentials.
/// The size is checked as bytes arrive, and redirects are refused, so a
/// track's name only ever reaches the host Settings names.
final class LyricsDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    /// Touched only on the session's own serial queue.
    private var data = Data()
    private var status: Int?
    private var isAccepted = false
    private let maximumBytes: Int
    private let finish: @Sendable (LyricsReply) -> Void

    private init(maximumBytes: Int, finish: @escaping @Sendable (LyricsReply) -> Void) {
        self.maximumBytes = maximumBytes
        self.finish = finish
    }

    static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 15
        configuration.waitsForConnectivity = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpAdditionalHeaders = ["User-Agent": "NotchTune", "Accept": "application/json"]
        return configuration
    }

    static func load(
        _ url: URL, maximumBytes: Int, configuration: URLSessionConfiguration? = nil
    ) async -> LyricsReply {
        // Tests and harness runs only reach a stand-in.
        guard configuration != nil || MusicHarnessOverride.current == nil else { return .failed }
        guard url.scheme == "https", url.host == LyricsCatalog.host else { return .failed }
        let box = LyricsSessionBox()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let delegate = LyricsDownload(maximumBytes: maximumBytes) { continuation.resume(returning: $0) }
                let session = URLSession(configuration: configuration ?? Self.configuration(), delegate: delegate, delegateQueue: nil)
                let task = session.dataTask(with: url)
                box.hold(task)
                task.resume()
                session.finishTasksAndInvalidate()
            }
        } onCancel: {
            box.cancel()
        }
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        status = (response as? HTTPURLResponse)?.statusCode
        isAccepted = status == 200 && response.expectedContentLength <= Int64(maximumBytes)
        completionHandler(isAccepted ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        guard isAccepted, chunk.count <= maximumBytes - data.count else {
            isAccepted = false
            dataTask.cancel()
            return
        }
        data.append(chunk)
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        if error == nil, isAccepted {
            finish(.payload(data))
        } else if status == 404 {
            finish(.missing)
        } else if let status, (500...599).contains(status) {
            finish(.unavailable)
        } else {
            finish(.failed)
        }
    }
}

private final class LyricsSessionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionTask?
    private var isCancelled = false

    func hold(_ task: URLSessionTask) {
        lock.withLock {
            self.task = task
            if isCancelled { task.cancel() }
        }
    }

    func cancel() {
        lock.withLock {
            isCancelled = true
            task?.cancel()
        }
    }
}
