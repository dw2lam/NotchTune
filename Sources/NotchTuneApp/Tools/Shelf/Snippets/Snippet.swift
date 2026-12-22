// Ported from Vorssaint (Sources/Vorssaint/Services/Snippets/TextSnippetSupport.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import Foundation

struct Snippet: Codable, Identifiable, Equatable, Sendable {
    static let maxTrigger = 40
    static let maxText = 100_000

    var id = UUID()
    var name = ""
    /// Empty: only in the list, never typed.
    var trigger = ""
    var text = ""
    var folder = ""
    var isOn = true
    /// Expands only once a space, Tab or Return follows.
    var waitsForSpace = false
    var matchesCase = false

    init(
        id: UUID = UUID(), name: String = "", trigger: String = "", text: String = "", folder: String = "",
        isOn: Bool = true, waitsForSpace: Bool = false, matchesCase: Bool = false
    ) {
        self.id = id
        self.name = name
        self.trigger = trigger
        self.text = text
        self.folder = folder
        self.isOn = isOn
        self.waitsForSpace = waitsForSpace
        self.matchesCase = matchesCase
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, trigger, text, folder, isOn, waitsForSpace, matchesCase
        /// Other apps' names for the same things.
        case keyword, snippet, content
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func string(_ keys: CodingKeys...) -> String? {
            keys.lazy.compactMap { try? values.decodeIfPresent(String.self, forKey: $0) }.first
        }
        guard let text = string(.text, .snippet, .content) else {
            throw DecodingError.keyNotFound(CodingKeys.text, .init(codingPath: values.codingPath, debugDescription: "No text"))
        }
        self.init(
            id: (try? values.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID(),
            name: string(.name) ?? "",
            trigger: Self.cleanTrigger(string(.trigger, .keyword) ?? "") ?? "",
            text: String(text.prefix(Self.maxText)),
            folder: string(.folder)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            isOn: (try? values.decodeIfPresent(Bool.self, forKey: .isOn)) ?? true,
            waitsForSpace: (try? values.decodeIfPresent(Bool.self, forKey: .waitsForSpace)) ?? false,
            matchesCase: (try? values.decodeIfPresent(Bool.self, forKey: .matchesCase)) ?? false
        )
    }

    func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(name, forKey: .name)
        try values.encode(trigger, forKey: .trigger)
        try values.encode(text, forKey: .text)
        try values.encode(folder, forKey: .folder)
        try values.encode(isOn, forKey: .isOn)
        try values.encode(waitsForSpace, forKey: .waitsForSpace)
        try values.encode(matchesCase, forKey: .matchesCase)
    }

    /// Nil when it can't be typed as one run of characters.
    static func cleanTrigger(_ text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.count <= maxTrigger && !text.contains(where: \.isWhitespace) ? text : nil
    }

    var title: String { name.isEmpty ? ShelfText.firstLine(text, limit: 60) : name }

    func hasSameTrigger(as other: Snippet) -> Bool {
        !trigger.isEmpty && id != other.id && trigger.lowercased() == other.trigger.lowercased()
    }
}

/// The saved list, and the file it's exported to.
struct SnippetLibrary: Equatable, Sendable {
    var snippets: [Snippet] = []

    struct File: Codable {
        var version = 1
        var snippets: [Snippet]
    }

    /// Folders by name, loose snippets first.
    var folders: [(name: String, snippets: [Snippet])] {
        Dictionary(grouping: snippets, by: \.folder)
            .map { (name: $0.key, snippets: $0.value) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func search(_ query: String) -> [Snippet] {
        let words = query.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return folders.flatMap(\.snippets) }
        return folders.flatMap(\.snippets).filter { snippet in
            let text = [snippet.trigger, snippet.name, snippet.folder, String(snippet.text.prefix(2000))].joined(separator: " ")
            return words.allSatisfy { text.localizedStandardContains(String($0)) }
        }
    }

    mutating func save(_ snippet: Snippet) {
        if let index = snippets.firstIndex(where: { $0.id == snippet.id }) {
            snippets[index] = snippet
        } else {
            snippets.append(snippet)
        }
    }

    mutating func remove(_ id: UUID) { snippets.removeAll { $0.id == id } }

    func exported() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(File(snippets: snippets))
    }

    struct ImportResult: Equatable {
        var added = 0
        var updated = 0
        /// Already here, word for word.
        var skipped = 0
        /// Added but switched off: something else has the trigger.
        var switchedOff = 0
    }

    /// Reads NotchTune's own file or a plain list (Raycast's export).
    /// Nothing that's here already is lost.
    mutating func importing(_ data: Data) throws -> ImportResult {
        let decoder = JSONDecoder()
        let incoming = try (try? decoder.decode(File.self, from: data).snippets) ?? decoder.decode([Snippet].self, from: data)
        var result = ImportResult()
        for var snippet in incoming {
            if snippets.contains(snippet) || snippets.contains(where: {
                $0.trigger == snippet.trigger && $0.text == snippet.text
            }) {
                result.skipped += 1
            } else if snippets.contains(where: { $0.id == snippet.id }) {
                save(snippet)
                result.updated += 1
            } else {
                if snippets.contains(where: { $0.hasSameTrigger(as: snippet) }) {
                    snippet.isOn = false
                    result.switchedOff += 1
                }
                snippets.append(snippet)
                result.added += 1
            }
        }
        return result
    }
}

/// `{{date}}`, `{{clipboard}}` and friends.
enum SnippetTemplate {
    struct Values: Sendable {
        var now = Date()
        var clipboard = ""
        var locale = Locale.current
        var timeZone = TimeZone.current
    }

    struct Result: Equatable {
        var text: String
        /// Characters between the cursor's place and the end.
        var charactersAfterCursor = 0
    }

    static let cursor = "{{cursor}}"
    static let clipboard = "{{clipboard}}"

    static func usesClipboard(_ text: String) -> Bool { text.contains(clipboard) }

    /// Filled in from left to right, once: what a variable adds is never
    /// read as another variable. Unknown ones stay as they were typed.
    static func fill(_ template: String, _ values: Values) -> Result {
        var output = ""
        var cursorAt: Int?
        var rest = template[...]
        while let open = rest.range(of: "{{") {
            output += rest[..<open.lowerBound]
            guard let close = rest[open.upperBound...].range(of: "}}") else {
                rest = rest[open.lowerBound...]
                break
            }
            let name = String(rest[open.upperBound..<close.lowerBound])
            if name == "cursor" {
                if cursorAt == nil { cursorAt = output.count }
            } else if let value = value(name, values) {
                output += value
            } else {
                output += rest[open.lowerBound..<close.upperBound]
            }
            rest = rest[close.upperBound...]
        }
        output += rest
        return Result(text: output, charactersAfterCursor: cursorAt.map { output.count - $0 } ?? 0)
    }

    /// date, time, datetime, each with an optional zone, shift and pattern:
    /// `date-tz(Asia/Tokyo)+3d:yyyy-MM-dd`.
    private static func value(_ name: String, _ values: Values) -> String? {
        if name == "clipboard" { return values.clipboard }
        if name == "uuid" { return UUID().uuidString }
        guard let match = name.wholeMatch(of: /(datetime|date|time)(?:-tz\(([^)]+)\))?(?:([+-]\d{1,4})([hdwmy]))?(?::(.+))?/)
        else { return nil }
        let formatter = DateFormatter()
        formatter.locale = values.locale
        formatter.timeZone = values.timeZone
        if let zone = match.2 {
            guard let zone = TimeZone(identifier: String(zone)) ?? TimeZone(abbreviation: String(zone)) else { return nil }
            formatter.timeZone = zone
        }
        var date = values.now
        if let amount = match.3.flatMap({ Int($0) }), let unit = match.4 {
            let component: Calendar.Component = switch unit {
            case "h": .hour
            case "d": .day
            case "w": .weekOfYear
            case "m": .month
            default: .year
            }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = formatter.timeZone
            date = calendar.date(byAdding: component, value: amount, to: date) ?? date
        }
        if let pattern = match.5 {
            formatter.dateFormat = String(pattern)
        } else {
            formatter.dateStyle = match.1 == "time" ? .none : .medium
            formatter.timeStyle = match.1 == "date" ? .none : .short
        }
        return formatter.string(from: date)
    }
}

/// Watches what's typed for a trigger. Holds only the last few characters,
/// and forgets them as soon as the cursor may have moved.
struct SnippetMatcher: Equatable, Sendable {
    struct Match: Equatable, Sendable {
        var snippet: Snippet
        /// Characters of the trigger already on screen; the key that
        /// completed it is held back.
        var typed: Int
        /// That key was a space, Tab or Return, which still has to be typed.
        var isFollowedByKey: Bool
    }

    static let bufferLength = 64

    private(set) var buffer: [Character] = []

    mutating func reset() { buffer = [] }
    mutating func deleteBackward() { _ = buffer.popLast() }

    mutating func type(_ text: String, in snippets: [Snippet]) -> Match? {
        guard !text.isEmpty, !text.unicodeScalars.contains(where: { $0.properties.generalCategory == .privateUse }) else {
            reset()
            return nil
        }
        let isDelimiter = [" ", "\t", "\r", "\n", "\u{3}"].contains(text)
        if isDelimiter {
            defer { reset() }
            return longest(in: snippets.filter(\.waitsForSpace)).map {
                Match(snippet: $0, typed: $0.trigger.count, isFollowedByKey: true)
            }
        }
        buffer.append(contentsOf: text)
        if buffer.count > Self.bufferLength { buffer.removeFirst(buffer.count - Self.bufferLength) }
        guard text.count == 1, let snippet = longest(in: snippets.filter { !$0.waitsForSpace }) else { return nil }
        reset()
        return Match(snippet: snippet, typed: snippet.trigger.count - 1, isFollowedByKey: false)
    }

    /// The longest trigger the buffer ends with. One that starts with a
    /// letter must start a word: "btw" isn't in "subtweet".
    private func longest(in snippets: [Snippet]) -> Snippet? {
        snippets.filter { snippet in
            let trigger = Array(snippet.trigger)
            guard snippet.isOn, !trigger.isEmpty, buffer.count >= trigger.count else { return false }
            let tail = buffer.suffix(trigger.count)
            guard snippet.matchesCase ? tail.elementsEqual(trigger)
                : tail.elementsEqual(trigger, by: { $0.lowercased() == $1.lowercased() })
            else { return false }
            guard trigger[0].isLetter || trigger[0].isNumber, buffer.count > trigger.count else { return true }
            let before = buffer[buffer.count - trigger.count - 1]
            return !(before.isLetter || before.isNumber)
        }
        .max { $0.trigger.count < $1.trigger.count }
    }
}
