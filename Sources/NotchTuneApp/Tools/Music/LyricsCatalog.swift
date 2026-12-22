// Ported from Vorssaint (Services/Notch/NotchLyricsSupport.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import Foundation

/// What was found for a track, as the catalog wrote it.
struct LyricsRecord: Codable, Equatable, Sendable {
    var synced: String?
    var plain: String?
    var isInstrumental = false

    func sheet(duration: Double) -> LyricsSheet {
        guard !isInstrumental else { return .instrumental }
        let lines = LyricsParser.timeline(synced ?? "", duration: duration)
        let text = (plain ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return LyricsSheet(lines: lines, plain: text)
    }
}

/// LRCLIB's two requests, and which of its answers are this recording. The
/// title, artist, album and length of the track are all that's ever sent.
enum LyricsCatalog {
    static let host = "lrclib.net"
    static let maximumBytes = 128 * 1024
    /// A search answers with up to twenty whole records.
    static let maximumSearchBytes = 1024 * 1024

    static func lookupURL(for track: MusicToolsTrack) -> URL? {
        guard canLookUp(track) else { return nil }
        let album = catalogAlbum(track.album)
        // The album only tells two recordings of a song apart: a player that
        // gives none leaves the field out.
        var items = [URLQueryItem(name: "track_name", value: track.title),
                     URLQueryItem(name: "artist_name", value: track.artist)]
        if !album.isEmpty { items.append(URLQueryItem(name: "album_name", value: album)) }
        items.append(URLQueryItem(name: "duration", value: String(Int(track.duration))))
        return url("/api/get", items)
    }

    /// The one search tried when there's no exact match: the main artist,
    /// and the title without guest credits or a remaster's year.
    static func searchURL(for track: MusicToolsTrack) -> URL? {
        guard canLookUp(track) else { return nil }
        let title = searchText(catalogTitle(track.title))
        let artist = searchText(artistNames(track.artist).first ?? track.artist)
        guard !title.isEmpty, !artist.isEmpty else { return nil }
        return url("/api/search", [URLQueryItem(name: "track_name", value: title),
                                   URLQueryItem(name: "artist_name", value: artist)])
    }

    private static func canLookUp(_ track: MusicToolsTrack) -> Bool {
        track.isSong && (1...3600).contains(track.duration) && track.album.utf8.count <= 1024
            && [track.title, track.artist].allSatisfy {
                !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.utf8.count <= 1024
            }
    }

    private static func url(_ path: String, _ items: [URLQueryItem]) -> URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.path = path
        components.queryItems = items
        // "+" is a space to the server, not a plus sign.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url
    }

    // MARK: Answers

    /// The record in a lookup's answer, or the best of a search's.
    static func record(in data: Data, for track: MusicToolsTrack) -> LyricsRecord? {
        guard data.count <= maximumSearchBytes, let object = try? JSONSerialization.jsonObject(with: data) else { return nil }
        let entries = (object as? [[String: Any]]) ?? (object as? [String: Any]).map { [$0] } ?? []
        guard entries.count <= 100 else { return nil }
        return entries.compactMap { candidate($0, for: track) }.min(by: isBetter)?.record
    }

    private struct Candidate {
        let record: LyricsRecord
        let score: Int
        let distance: Double
        let id: Int
    }

    /// Settles ties the same way every time, whatever order they came in.
    private static func isBetter(_ a: Candidate, _ b: Candidate) -> Bool {
        if a.score != b.score { return a.score > b.score }
        if a.distance != b.distance { return a.distance < b.distance }
        return a.id < b.id
    }

    private static func candidate(_ object: [String: Any], for track: MusicToolsTrack) -> Candidate? {
        guard let title = object["trackName"] as? String, titlesMatch(title, track),
              let artist = object["artistName"] as? String, creditsMatch(artist, track),
              let duration = object["duration"] as? Double, duration.isFinite,
              abs(duration - track.duration) <= 2 else { return nil }
        let album = object["albumName"] as? String ?? ""
        guard recordingKinds(album) == recordingKinds(track.album) else { return nil }

        let synced = object["syncedLyrics"] as? String ?? "", plain = object["plainLyrics"] as? String ?? ""
        guard synced.utf8.count + plain.utf8.count <= maximumBytes else { return nil }
        let record = LyricsRecord(
            synced: synced.isEmpty ? nil : synced, plain: plain.isEmpty ? nil : plain,
            isInstrumental: object["instrumental"] as? Bool == true
        )
        let sheet = record.sheet(duration: track.duration)
        guard !sheet.isEmpty else { return nil }
        let score = (sheet.isSynced ? 16 : 0)
            + (key(catalogAlbum(album)) == key(catalogAlbum(track.album)) ? 8 : 0)
            + (key(artist) == key(track.artist) ? 4 : 0)
            + (key(title) == key(track.title) ? 2 : 0)
        return Candidate(record: record, score: score, distance: abs(duration - track.duration), id: object["id"] as? Int ?? .max)
    }

    // MARK: Is it the same recording?

    /// Guest credits belong to the artist, "Original Mix" is the usual
    /// version, and a remaster is sung at the same times. Every other
    /// qualifier (live, remix, acoustic) names a different recording.
    static func catalogTitle(_ title: String) -> String {
        [
            #"\s*[\(\[]\s*(?:feat\.?|ft\.?|featuring)\s+[^\)\]]+[\)\]]"#,
            #"\s*(?:[\(\[]\s*original mix\s*[\)\]]|[-–—]\s*original mix)\s*$"#,
            #"\s*(?:[-–—]|[\(\[])\s*(?:\d{4}\s+)?(?:digital\s+)?remaster(?:ed)?(?:\s+\d{4})?(?:\s+version)?\s*[\)\]]?\s*$"#,
        ].reduce(title) { text, pattern in
            text.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
        .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func featuredNames(_ title: String) -> [String] {
        let pattern = #"[\(\[]\s*(?:feat\.?|ft\.?|featuring)\s+([^\)\]]+)[\)\]]"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return [] }
        return regex.matches(in: title, range: NSRange(title.startIndex..., in: title)).flatMap { match -> [String] in
            guard let range = Range(match.range(at: 1), in: title) else { return [] }
            return artistNames(String(title[range]))
        }
    }

    private static func titlesMatch(_ title: String, _ track: MusicToolsTrack) -> Bool {
        let wanted = key(catalogTitle(track.title))
        return !wanted.isEmpty && key(catalogTitle(title)) == wanted
    }

    /// Catalog credits may leave guests out or reorder them, but sharing one
    /// performer doesn't make an unrelated collaboration the same track.
    private static func creditsMatch(_ artist: String, _ track: MusicToolsTrack) -> Bool {
        guard let primary = artistNames(track.artist).first, !key(primary).isEmpty else { return false }
        if key(artist) == key(track.artist) { return true }
        let names = Set(artistNames(artist).map(key))
        let expected = Set((artistNames(track.artist) + featuredNames(track.title)).map(key))
        return names.contains(key(primary)) && names.isSubset(of: expected)
    }

    private static func recordingKinds(_ album: String) -> Set<String> {
        let words = Set(searchText(album).components(separatedBy: " "))
        return Set(["live", "concert", "концерт", "концертная", "remix", "remixes", "ремикс",
                    "acoustic", "акустика", "instrumental", "karaoke"]).intersection(words)
    }

    /// Apple Music names singles and EPs "Title - Single" and "Title - EP",
    /// while LRCLIB keeps the title alone.
    static func catalogAlbum(_ album: String) -> String {
        let trimmed = album.trimmingCharacters(in: .whitespacesAndNewlines)
        for suffix in [" - Single", " - EP"] {
            guard let range = trimmed.range(of: suffix, options: [.anchored, .backwards, .caseInsensitive]),
                  range.lowerBound > trimmed.startIndex else { continue }
            return String(trimmed[..<range.lowerBound])
        }
        return trimmed
    }

    static func artistNames(_ text: String) -> [String] {
        text.replacingOccurrences(
            of: #"[,;，、]|\s+[/&•]\s+|\s+(?:feat\.?|ft\.?|featuring)\s+"#,
            with: "\n", options: [.regularExpression, .caseInsensitive])
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// Folds Latin accents, without turning Cyrillic й into и.
    private static func folded(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping.map { character -> String in
            let value = String(character)
            return character.unicodeScalars.allSatisfy { $0.value < 0x0250 }
                ? value.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                : value.lowercased()
        }.joined().replacingOccurrences(of: "ё", with: "е")
    }

    static func searchText(_ text: String) -> String {
        // "Don't" is one word, not two.
        folded(text).replacingOccurrences(of: #"['’`]"#, with: "", options: .regularExpression)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    static func key(_ text: String) -> String {
        searchText(text).replacingOccurrences(of: " ", with: "")
    }
}
