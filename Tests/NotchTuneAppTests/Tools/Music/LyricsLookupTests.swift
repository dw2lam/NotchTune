import Foundation
import Testing
@testable import NotchTuneApp

struct LyricsParserTests {
    @Test
    func readsTimesRepeatsAndOffsets() {
        let lines = LyricsParser.parse("""
        [ti:Fixture]
        [offset:500]
        [00:20.50][01:00.5] Again
        [00:10] First
        [00:30.00]
        not a line
        """, duration: 100)
        #expect(lines == [
            LyricsLine(time: 9.5, text: "First"), LyricsLine(time: 20, text: "Again"),
            LyricsLine(time: 29.5, text: ""), LyricsLine(time: 60, text: "Again"),
        ])
    }

    @Test
    func linesAtOneTimeAreOneVerse() {
        let lines = LyricsParser.parse("[00:01.00] Placeholder\n[00:01.00] Translation\n[00:02.00] Next", duration: 10)
        #expect(lines.map(\.text) == ["Placeholder\nTranslation", "Next"])
    }

    @Test
    func refusesWhatIsNotThisRecordingOrIsTooBig() {
        #expect(LyricsParser.timeline("[00:01.00] A\n[05:00.00] B", duration: 60).isEmpty)
        #expect(LyricsParser.parse("[00:01.00] A\n[00:61.00] B", duration: 90).map(\.text) == ["A"])
        #expect(LyricsParser.timeline("[00:01.00] A\n[01:01.00] B", duration: 60).map(\.text) == ["A"])
        #expect(LyricsParser.parse("[00:01.00] \(String(repeating: "x", count: LyricsParser.maximumBytes))", duration: 60).isEmpty)
        // One line repeated thousands of times.
        #expect(LyricsParser.parse(String(repeating: "[00:01.00]", count: 3000) + "x", duration: 60).isEmpty)
        #expect(LyricsParser.parse("[00:01.00]\n[00:02.00]", duration: 60).isEmpty)
    }

    @Test
    func findsTheLineAndTheNext() {
        let sheet = LyricsSheet(lines: LyricsParser.parse(PlaceholderLyrics.synced, duration: 180))
        #expect(sheet.index(at: 5) == nil && sheet.nextTime(after: nil) == 10)
        #expect(sheet.index(at: 10) == 0 && sheet.index(at: 19.9) == 0 && sheet.index(at: 20) == 1)
        #expect(sheet.index(at: 999) == 7 && sheet.nextTime(after: 7) == nil)
        #expect(sheet.index(at: .nan) == nil)
    }

    @Test
    func storedTextMayBeTimedOrPlain() {
        #expect(LyricsSheet(text: PlaceholderLyrics.synced, duration: 180).isSynced)
        let plain = LyricsSheet(text: "One\rTwo\r\nThree\n", duration: 180)
        #expect(!plain.isSynced && plain.plain == "One\nTwo\nThree")
        #expect(LyricsSheet(text: "  \n", duration: 180).isEmpty)
    }
}

struct LyricsCatalogTests {
    private func items(_ url: URL?) -> [String: String] {
        let items = url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }

    /// The whole of what leaves this Mac.
    @Test
    func requestsHoldTheTrackAndNothingElse() {
        var track = MusicToolsTrack(
            title: "Paper + Harbour (feat. Someone) - 2011 Remaster", artist: "The Test Fixtures & Friends",
            album: "Made Up - Single", duration: 180.4, player: .spotify)
        track.uri = "spotify:track:abc"
        let exact = LyricsCatalog.lookupURL(for: track)
        #expect(exact?.scheme == "https" && exact?.host == "lrclib.net" && exact?.path == "/api/get")
        #expect(items(exact) == ["track_name": track.title, "artist_name": track.artist, "album_name": "Made Up", "duration": "180"])
        #expect(exact?.absoluteString.contains("Paper%20%2B%20Harbour") == true)
        let search = LyricsCatalog.searchURL(for: track)
        #expect(search?.host == "lrclib.net" && search?.path == "/api/search")
        #expect(items(search) == ["track_name": "paper harbour", "artist_name": "the test fixtures"])
    }

    @Test
    func onlySongsAreLookedUp() {
        for uri in ["spotify:episode:1", "spotify:ad:2"] {
            var track = MusicToolsTrack.sample
            track.uri = uri
            #expect(LyricsCatalog.lookupURL(for: track) == nil && LyricsCatalog.searchURL(for: track) == nil)
        }
        for (title, duration) in [("", 180.0), ("Long", 5000), ("None", 0)] {
            let track = MusicToolsTrack(title: title, artist: "A", album: "", duration: duration, player: .spotify)
            #expect(LyricsCatalog.lookupURL(for: track) == nil)
        }
    }

    static func answer(
        title: String = "Paper Harbour", artist: String = "The Test Fixtures", album: String = "Made Up",
        duration: Double = 180, synced: String? = PlaceholderLyrics.synced, plain: String? = nil,
        instrumental: Bool = false, id: Int = 1
    ) -> [String: Any] {
        var object: [String: Any] = ["id": id, "trackName": title, "artistName": artist, "albumName": album,
                                     "duration": duration, "instrumental": instrumental]
        object["syncedLyrics"] = synced
        object["plainLyrics"] = plain
        return object
    }

    private func record(_ answers: [[String: Any]], _ track: MusicToolsTrack = .sample) throws -> LyricsRecord? {
        LyricsCatalog.record(in: try JSONSerialization.data(withJSONObject: answers), for: track)
    }

    @Test
    func acceptsOnlyTheSameRecording() throws {
        #expect(try record([Self.answer()]) != nil)
        #expect(try record([Self.answer(title: "PAPER HARBOUR - Remastered 2009")]) != nil)
        #expect(try record([Self.answer(title: "Paper Harbour (Live)")]) == nil)
        #expect(try record([Self.answer(album: "Made Up (Live)")]) == nil)
        #expect(try record([Self.answer(artist: "Somebody Else")]) == nil)
        #expect(try record([Self.answer(artist: "The Test Fixtures, Somebody Else")]) == nil)
        #expect(try record([Self.answer(duration: 184)]) == nil)
        #expect(try record([Self.answer(synced: nil)]) == nil)
        #expect(try record([Self.answer(synced: nil, instrumental: true)])?.isInstrumental == true)
        #expect(LyricsCatalog.record(in: Data("not json".utf8), for: .sample) == nil)
    }

    @Test
    func prefersTimedLyricsThenTheAlbum() throws {
        let best = try record([
            Self.answer(synced: nil, plain: "plain", id: 1),
            Self.answer(album: "Elsewhere", synced: "[00:01.00] Elsewhere", id: 2),
            Self.answer(synced: "[00:01.00] Here", id: 3),
        ])
        #expect(best?.synced == "[00:01.00] Here")
    }
}

struct LyricsCacheTests {
    private let folder = scratchMusicToolsFolder()

    private func files() -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] }

    @Test
    func keepsAnswersAndForgetsMissesInTime() async {
        defer { try? FileManager.default.removeItem(at: folder) }
        let clock = EqualizerGuarded(Date(timeIntervalSince1970: 1_000_000))
        let cache = LyricsCache(directory: folder, now: { clock.withLock { $0 } })
        await cache.save(LyricsRecord(synced: PlaceholderLyrics.synced), for: .sample)
        await cache.save(nil, for: .other)
        #expect(await cache.entry(for: .sample)?.record?.synced == PlaceholderLyrics.synced)
        #expect(await cache.entry(for: .other) != nil)
        #expect(files().count == 2 && !files().contains { $0.localizedCaseInsensitiveContains("harbour") })
        clock.withLock { $0 += LyricsCache.missingLifetime + 1 }
        #expect(await cache.entry(for: .other) == nil)
        #expect(await cache.entry(for: .sample) != nil)
        await cache.clear()
        #expect(await cache.usage() == LyricsCache.Usage())
    }

    @Test
    func staysSmallAndDropsTheLeastPlayed() async {
        defer { try? FileManager.default.removeItem(at: folder) }
        let clock = EqualizerGuarded(Date(timeIntervalSince1970: 1_000_000))
        let cache = LyricsCache(directory: folder, maximumTracks: 3, now: { clock.withLock { $0 += 1; return $0 } })
        func track(_ number: Int) -> MusicToolsTrack {
            MusicToolsTrack(title: "Fixture \(number)", artist: "A", album: "", duration: 100, player: .spotify)
        }
        for number in 1...3 { await cache.save(nil, for: track(number)) }
        _ = await cache.entry(for: track(1))
        await cache.save(nil, for: track(4))
        #expect(await cache.usage().tracks == 3)
        #expect(await cache.entry(for: track(2)) == nil)
        #expect(await cache.entry(for: track(1)) != nil)

        let small = LyricsCache(directory: folder, maximumBytes: 400)
        await small.save(LyricsRecord(plain: String(repeating: "x", count: 250)), for: track(5))
        await small.save(LyricsRecord(plain: String(repeating: "x", count: 1000)), for: track(6))
        #expect(await small.usage().bytes <= 400)
        #expect(await small.entry(for: track(6)) == nil)
    }
}

/// Answers without a network, and remembers what was asked.
final class FakeLyricsServer: Sendable {
    let asked = EqualizerGuarded<[URL]>([])
    let replies: EqualizerGuarded<[LyricsReply]>

    init(_ replies: [LyricsReply]) { self.replies = EqualizerGuarded(replies) }

    static func found(_ answer: [String: Any] = LyricsCatalogTests.answer()) -> LyricsReply {
        .payload(try! JSONSerialization.data(withJSONObject: answer))
    }

    var count: Int { asked.withLock { $0.count } }

    func finder(folder: URL, stored: String? = nil) -> LyricsFinder {
        LyricsFinder(
            stored: { _ in stored }, cache: LyricsCache(directory: folder),
            fetch: { [self] url, _ in
                asked.withLock { $0.append(url) }
                return replies.withLock { $0.isEmpty ? .failed : $0.removeFirst() }
            },
            settle: .zero
        )
    }
}

struct LyricsFinderTests {
    private let folder = scratchMusicToolsFolder()

    @Test
    func aTrackIsAskedForOnce() async {
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = FakeLyricsServer([FakeLyricsServer.found()])
        for _ in 0..<3 {
            guard case .found(let sheet) = await server.finder(folder: folder).find(.sample, online: true, allowsPlain: true)
            else { Issue.record("not found"); return }
            #expect(sheet.lines.count == 8)
        }
        #expect(server.count == 1)
    }

    @Test
    func aMissIsTwoRequestsThenNone() async {
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = FakeLyricsServer([.missing, .payload(Data("[]".utf8))])
        for _ in 0..<3 {
            #expect(await server.finder(folder: folder).find(.sample, online: true, allowsPlain: true) == .missing)
        }
        #expect(server.asked.withLock { $0.map(\.path) } == ["/api/get", "/api/search"])
    }

    @Test
    func aFailureIsNotRemembered() async {
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = FakeLyricsServer([.failed, FakeLyricsServer.found()])
        let finder = server.finder(folder: folder)
        #expect(await finder.find(.sample, online: true, allowsPlain: true) == .failed)
        #expect(server.count == 1)
        #expect(await finder.find(.sample, online: true, allowsPlain: true) != .failed)
        // A server in trouble that finds nothing isn't an answer either.
        let troubled = FakeLyricsServer([.unavailable, .missing, .missing, .missing])
        #expect(await troubled.finder(folder: folder).find(.other, online: true, allowsPlain: true) == .missing)
        #expect(await troubled.finder(folder: folder).find(.other, online: true, allowsPlain: true) == .missing)
        #expect(troubled.count == 4)
    }

    @Test
    func storedLyricsNeedNoNetwork() async {
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = FakeLyricsServer([])
        let timed = await server.finder(folder: folder, stored: PlaceholderLyrics.synced).find(.sample, online: true, allowsPlain: false)
        let plain = await server.finder(folder: folder, stored: PlaceholderLyrics.plain).find(.sample, online: true, allowsPlain: true)
        #expect(timed == .found(LyricsSheet(text: PlaceholderLyrics.synced, duration: 180)))
        #expect(plain == .found(LyricsSheet(plain: PlaceholderLyrics.plain)))
        #expect(server.count == 0)
    }

    @Test
    func offlineMeansOffline() async {
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = FakeLyricsServer([FakeLyricsServer.found()])
        #expect(await server.finder(folder: folder).find(.sample, online: false, allowsPlain: true) == .offline)
        var episode = MusicToolsTrack.sample
        episode.uri = "spotify:episode:1"
        #expect(await server.finder(folder: folder).find(episode, online: true, allowsPlain: true) == .missing)
        #expect(server.count == 0)
    }
}

/// Stands in for the network: every request ends here.
final class LyricsStubProtocol: URLProtocol, @unchecked Sendable {
    static let requests = EqualizerGuarded<[URLRequest]>([])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        Self.requests.withLock { $0.append(request) }
        let url = request.url!
        let status = Int(url.lastPathComponent) ?? 200
        var headers: [String: String] = [:]
        if status == 302 { headers["Location"] = "https://example.invalid/200" }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!
        if status == 302 {
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string: "https://example.invalid/200")!), redirectResponse: response)
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(repeating: 0x61, count: 100))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite(.serialized)
struct LyricsDownloadTests {
    private func load(_ path: String, limit: Int = 1000) async -> LyricsReply {
        let configuration = LyricsDownload.configuration()
        configuration.protocolClasses = [LyricsStubProtocol.self]
        return await LyricsDownload.load(URL(string: path)!, maximumBytes: limit, configuration: configuration)
    }

    @Test
    func keepsToItsHostAndLimits() async {
        LyricsStubProtocol.requests.withLock { $0 = [] }
        #expect(await load("https://lrclib.net/200") == .payload(Data(repeating: 0x61, count: 100)))
        #expect(await load("https://lrclib.net/404") == .missing)
        #expect(await load("https://lrclib.net/503") == .unavailable)
        #expect(await load("https://lrclib.net/429") == .failed)
        #expect(await load("https://lrclib.net/200", limit: 50) == .failed)
        #expect(await load("https://lrclib.net/302") == .failed)
        #expect(await load("http://lrclib.net/200") == .failed)
        #expect(await load("https://example.invalid/200") == .failed)
        let requests = LyricsStubProtocol.requests.withLock { $0 }
        #expect(requests.allSatisfy { $0.url?.host == "lrclib.net" })
    }

    @Test
    func saysNothingAboutTheUser() {
        let configuration = LyricsDownload.configuration()
        #expect(configuration.httpAdditionalHeaders as? [String: String] == ["User-Agent": "NotchTune", "Accept": "application/json"])
        #expect(configuration.httpCookieStorage == nil && configuration.urlCache == nil && configuration.urlCredentialStorage == nil)
    }

    /// Without a stand-in, tests can't reach the network at all.
    @Test
    func theRealNetworkIsOutOfReachHere() async {
        #expect(await LyricsDownload.load(LyricsCatalog.lookupURL(for: .sample)!, maximumBytes: 1000) == .failed)
    }
}
