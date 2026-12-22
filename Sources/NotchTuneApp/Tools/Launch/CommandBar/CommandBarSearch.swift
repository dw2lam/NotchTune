// Ported from Vorssaint (Sources/Vorssaint/Services/CommandBar/CommandBarSupport.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import Foundation

/// A row's searchable text, folded once and kept as UTF-8 bytes. Ranking
/// compares bytes, so a keystroke over thousands of rows never breaks a
/// string into characters.
struct CommandBarText: Sendable {
    let title: [UInt8]
    let titleWords: [Range<Int>]
    let keywords: [UInt8]
    let keywordWords: [Range<Int>]
    /// The name the user gave the row, folded; empty when none.
    let alias: [UInt8]

    init(title: String, keywords: String = "", alias: String = "") {
        self.title = Array(CommandBarSearch.normalized(title).utf8)
        titleWords = Self.words(self.title)
        self.keywords = Array(CommandBarSearch.normalized(keywords).utf8)
        keywordWords = Self.words(self.keywords)
        self.alias = Array(CommandBarSearch.normalized(alias).utf8)
    }

    /// Folded text is joined by single spaces.
    private static func words(_ bytes: [UInt8]) -> [Range<Int>] {
        var result: [Range<Int>] = []
        var start = 0
        for index in bytes.indices where bytes[index] == 0x20 {
            if index > start { result.append(start..<index) }
            start = index + 1
        }
        if start < bytes.count { result.append(start..<bytes.count) }
        return result
    }
}

/// The typed text, measured once per keystroke rather than once per row.
struct CommandBarQuery: Sendable {
    struct Token: Sendable {
        let bytes: [UInt8]
        /// Digits are values, never typos, and the typo passes compare bytes,
        /// which are only characters in ASCII.
        let isFuzzy: Bool
    }

    let bytes: [UInt8]
    let tokens: [Token]
    var isEmpty: Bool { tokens.isEmpty }

    init(_ query: String) {
        bytes = Array(CommandBarSearch.normalized(query).utf8)
        tokens = bytes.split(separator: 0x20).map { token in
            Token(
                bytes: Array(token),
                isFuzzy: token.count >= 3 && token.allSatisfy { $0 < 0x80 }
                    && !token.allSatisfy { (0x30...0x39).contains($0) }
            )
        }
    }
}

/// How well a row answers a query. Compared field by field: a name the user
/// gave, then the kind of textual match, then the score within that kind.
struct CommandBarMatch: Comparable, Sendable {
    var isAlias: Bool
    /// 5 the title itself, 4 its start, 3 inside it, 2 a keyword, 1 its words
    /// apart or a typo.
    var tier: Int
    var score: Int

    static func < (a: Self, b: Self) -> Bool {
        if a.isAlias != b.isAlias { return b.isAlias }
        if a.tier != b.tier { return a.tier < b.tier }
        return a.score < b.score
    }
}

/// Pure text matching for the command bar. Typing mistakes must not break it:
/// a word of the query also matches as an in-order subsequence of a word
/// ("sfri" finds "Safari") and, as a last resort, within one edit ("safrai").
enum CommandBarSearch {
    /// A leading colon searches emoji: ":fire".
    static func emojiQuery(from query: String) -> String? {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix(":") else { return nil }
        return String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
    }

    /// Case, accent and width differences never matter. Folded without a
    /// locale on purpose: Turkish lowercases a capital I to a dotless one, so
    /// a locale-aware fold would stop "insta" from finding a title that begins
    /// with that letter on a Mac set to Turkish.
    static func normalized(_ value: String) -> String {
        let folded = strippingInvisibles(value)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .lowercased()
        // Any whitespace, not just the ASCII space: some input methods type
        // the full-width one (U+3000).
        return folded.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Drops the characters that take up no space and that nobody can type:
    /// direction marks, zero-width joiners, soft hyphens. At least one widely
    /// installed app carries a left-to-right mark in front of its name, and a
    /// single invisible character was enough to stop the app from being an
    /// exact match for its own name.
    static func strippingInvisibles(_ value: String) -> String {
        guard value.unicodeScalars.contains(where: isInvisible) else { return value }
        return String(String.UnicodeScalarView(value.unicodeScalars.filter { !isInvisible($0) }))
    }

    /// Every format character sits above this point, so plain text never pays
    /// for the lookup.
    private static func isInvisible(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value >= 0x00AD && scalar.properties.generalCategory == .format
    }

    /// The Latin spellings an ideographic title also answers to: the pinyin
    /// run together, the way it is typed, plus its initials.
    static func pinyinKeywords(_ title: String) -> String {
        guard title.unicodeScalars.contains(where: \.properties.isIdeographic) else { return "" }
        let romanized = NSMutableString(string: title)
        guard CFStringTransform(romanized, nil, kCFStringTransformMandarinLatin, false) else { return "" }
        CFStringTransform(romanized, nil, kCFStringTransformStripDiacritics, false)
        let syllables = (romanized as String).split { !$0.isLetter && !$0.isNumber }.map { $0.lowercased() }
        let joined = syllables.joined()
        let initials = String(syllables.compactMap(\.first))
        return joined == initials ? joined : joined + " " + initials
    }

    /// Nil when some word of the query is nowhere in the row.
    static func match(_ text: CommandBarText, _ query: CommandBarQuery) -> CommandBarMatch? {
        guard !query.isEmpty else { return nil }
        if !text.alias.isEmpty, text.alias == query.bytes {
            return CommandBarMatch(isAlias: true, tier: 5, score: 1200)
        }
        var score = 0
        for token in query.tokens {
            guard let best = tokenScore(token, in: text) else { return nil }
            score += best
        }
        let title = text.title
        if title == query.bytes { return CommandBarMatch(isAlias: false, tier: 5, score: score) }
        if title.starts(with: query.bytes) { return CommandBarMatch(isAlias: false, tier: 4, score: score) }
        if let at = firstIndex(of: query.bytes, in: title) {
            // "store" is a better answer to "App Store" than to "Restore".
            return CommandBarMatch(isAlias: false, tier: 3, score: score + (at == 0 || title[at - 1] == 0x20 ? 40 : 0))
        }
        if query.tokens.count == 1, isInitials(query.bytes, of: text) {
            return CommandBarMatch(isAlias: false, tier: 3, score: score + 20)
        }
        if contains(text.keywords, query.bytes) { return CommandBarMatch(isAlias: false, tier: 2, score: score) }
        return CommandBarMatch(isAlias: false, tier: 1, score: score)
    }

    /// Whole word > start of a word > inside > in-order letters > one typo.
    /// Only the title forgives typos: a settings page answers to a hundred
    /// keywords, and one of them is always a letter away from something.
    private static func tokenScore(_ token: CommandBarQuery.Token, in text: CommandBarText) -> Int? {
        let needle = token.bytes
        var best = 0
        for word in text.titleWords where word.count >= needle.count && hasPrefix(text.title, word, needle) {
            if word.count == needle.count { return 140 }
            best = 80
        }
        if best > 0 { return best }
        for word in text.keywordWords where word.count >= needle.count && hasPrefix(text.keywords, word, needle) {
            if word.count == needle.count { return 70 }
            best = 60
        }
        if !text.alias.isEmpty, text.alias.starts(with: needle) { best = max(best, 75) }
        if best > 0 { return best }
        if isInitials(needle, of: text) { return 64 }
        if contains(text.title, needle) { return 44 }
        if contains(text.keywords, needle) { return 30 }
        guard token.isFuzzy else { return nil }
        // The first letter is nearly always right; without it, three letters
        // are a subsequence of half the list.
        for word in text.titleWords where word.count >= needle.count && text.title[word.lowerBound] == needle[0]
            && isSubsequence(needle, of: text.title, word) { return 24 }
        if needle.count >= 4 {
            for word in text.titleWords where abs(word.count - needle.count) <= 1
                && oneEditApart(needle, text.title, word) { return 16 }
            // "sytem" is a slip in the start of "systemwide" too.
            for word in text.titleWords where word.count > needle.count + 1
                && oneEditApart(needle, text.title, word.lowerBound..<(word.lowerBound + needle.count)) { return 12 }
        }
        return nil
    }

    /// "vsc" for Visual Studio Code.
    private static func isInitials(_ needle: [UInt8], of text: CommandBarText) -> Bool {
        needle.count >= 2 && text.titleWords.count >= needle.count
            && zip(needle, text.titleWords).allSatisfy { $0 == text.title[$1.lowerBound] }
    }

    private static func hasPrefix(_ bytes: [UInt8], _ word: Range<Int>, _ needle: [UInt8]) -> Bool {
        var index = word.lowerBound
        for byte in needle {
            if bytes[index] != byte { return false }
            index += 1
        }
        return true
    }

    private static func contains(_ bytes: [UInt8], _ needle: [UInt8]) -> Bool {
        firstIndex(of: needle, in: bytes) != nil
    }

    private static func firstIndex(of needle: [UInt8], in bytes: [UInt8]) -> Int? {
        guard let first = needle.first, needle.count <= bytes.count else { return nil }
        return bytes.withUnsafeBufferPointer { bytes in
            needle.withUnsafeBufferPointer { needle in
                var start = 0
                let last = bytes.count - needle.count
                while start <= last {
                    if bytes[start] == first {
                        var offset = 1
                        while offset < needle.count, bytes[start + offset] == needle[offset] { offset += 1 }
                        if offset == needle.count { return start }
                    }
                    start += 1
                }
                return nil
            }
        }
    }

    private static func isSubsequence(_ needle: [UInt8], of bytes: [UInt8], _ word: Range<Int>) -> Bool {
        var next = 0
        for index in word where next < needle.count && bytes[index] == needle[next] { next += 1 }
        return next == needle.count
    }

    /// At most one letter changed, added, dropped, or swapped with its
    /// neighbour.
    private static func oneEditApart(_ a: [UInt8], _ bytes: [UInt8], _ word: Range<Int>) -> Bool {
        let b = bytes[word]
        let base = word.lowerBound
        var i = 0, j = 0, edited = false
        while i < a.count, j < b.count {
            if a[i] == b[base + j] {
                i += 1; j += 1
                continue
            }
            if edited { return false }
            edited = true
            if a.count == b.count {
                if i + 1 < a.count, a[i] == b[base + j + 1], a[i + 1] == b[base + j] { i += 1; j += 1 }
                i += 1; j += 1
            } else if a.count > b.count {
                i += 1
            } else {
                j += 1
            }
        }
        return !edited || (a.count - i) + (b.count - j) == 0
    }

    /// Character positions of the title the query literally matched, so a row
    /// can show why it's there. A typo has no honest range to point at.
    static func highlightOffsets(title: String, query: String) -> Set<Int> {
        let folded = title.map { character in
            String(character).folding(
                options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil
            ).first ?? character
        }
        guard !folded.isEmpty else { return [] }
        var offsets = Set<Int>()
        for token in normalized(query).split(separator: " ").map(Array.init) where token.count <= folded.count {
            let starts = (0...(folded.count - token.count)).filter { Array(folded[$0..<($0 + token.count)]) == token }
            // Word starts first: marking "set" inside "Reset" when the title
            // also has "Settings" would point at the wrong place.
            guard let start = starts.first(where: { $0 == 0 || folded[$0 - 1] == " " }) ?? starts.first else { continue }
            offsets.formUnion(start..<(start + token.count))
        }
        return offsets
    }
}

/// How often and how recently one row ran.
struct CommandBarUse: Codable, Equatable, Sendable {
    var count: Int
    var lastUsed: Double
}

/// The order favours what the user runs most and most recently.
enum CommandBarUsage {
    static let storedLimit = 200

    static func decode(_ data: Data?) -> [String: CommandBarUse] {
        data.flatMap { try? JSONDecoder().decode([String: CommandBarUse].self, from: $0) } ?? [:]
    }

    /// The map after one more run of `id`. The oldest fall off past the cap.
    static func recording(_ usage: [String: CommandBarUse], id: String, now: Double) -> [String: CommandBarUse] {
        var next = usage
        next[id] = CommandBarUse(count: min((next[id]?.count ?? 0) + 1, 999), lastUsed: now)
        if next.count > storedLimit {
            for entry in next.sorted(by: { $0.value.lastUsed < $1.value.lastUsed }).prefix(next.count - storedLimit) {
                next.removeValue(forKey: entry.key)
            }
        }
        return next
    }

    /// The boost a habit earns within one kind of match, so what was typed
    /// always beats what's usual.
    static func boost(for use: CommandBarUse?, now: Double) -> Int {
        guard let use, use.count > 0 else { return 0 }
        let weight = switch max(0, now - use.lastUsed) {
        case ..<(2 * 3600): 12
        case ..<(48 * 3600): 8
        case ..<(14 * 86400): 5
        default: 2
        }
        return min(use.count, 40) * weight
    }
}
