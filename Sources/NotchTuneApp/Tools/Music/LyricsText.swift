// Ported from Vorssaint (Services/Notch/NotchLyricsSupport.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import Foundation

struct LyricsLine: Equatable, Sendable {
    let time: Double
    /// Empty where the singing stops for a while.
    let text: String
}

/// One track's lyrics, timed line by line or as plain text.
struct LyricsSheet: Equatable, Sendable {
    var lines: [LyricsLine] = []
    var plain = ""
    var isInstrumental = false

    var isSynced: Bool { !lines.isEmpty }
    var isEmpty: Bool { lines.isEmpty && plain.isEmpty && !isInstrumental }

    static let instrumental = LyricsSheet(isInstrumental: true)

    init(lines: [LyricsLine] = [], plain: String = "", isInstrumental: Bool = false) {
        self.lines = lines
        self.plain = plain
        self.isInstrumental = isInstrumental
    }

    /// Text that may or may not carry LRC time tags, such as the lyrics
    /// stored in a music file.
    init(text: String, duration: Double) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.utf8.count <= LyricsParser.maximumBytes else { return }
        lines = LyricsParser.timeline(trimmed, duration: duration)
        // Music stores line breaks as carriage returns.
        plain = lines.isEmpty
            ? trimmed.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            : ""
    }

    /// The line being sung at `time`, nil before the first.
    func index(at time: Double) -> Int? {
        guard time.isFinite else { return nil }
        var lower = 0
        var upper = lines.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if lines[middle].time <= time { lower = middle + 1 } else { upper = middle }
        }
        return lower == 0 ? nil : lower - 1
    }

    /// When the line after `index` starts.
    func nextTime(after index: Int?) -> Double? {
        let next = index.map { $0 + 1 } ?? 0
        return lines.indices.contains(next) ? lines[next].time : nil
    }
}

/// Reads LRC files.
enum LyricsParser {
    static let maximumBytes = 128 * 1024
    static let maximumLines = 2000

    /// Wrong lengths in the catalog can come with a full-length LRC. A
    /// timeline that runs past the track isn't this recording's: better none
    /// than one cut short and shown as in time.
    static func timeline(_ source: String, duration: Double) -> [LyricsLine] {
        let lines = parse(source, duration: max(duration, 604_800))
        guard (lines.last?.time ?? 0) <= duration + 2 else { return [] }
        return lines.filter { $0.time <= duration }
    }

    static func parse(_ source: String, duration: Double) -> [LyricsLine] {
        guard source.utf8.count <= maximumBytes, duration.isFinite, duration > 0 else { return [] }
        var entries: [LyricsLine] = []
        var expandedBytes = 0
        var fileOffset = 0.0
        for rawLine in source.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
            if line.lowercased().hasPrefix("[offset:"), line.hasSuffix("]"),
               let value = Double(line.dropFirst(8).dropLast().trimmingCharacters(in: .whitespaces)),
               value.isFinite, abs(value) <= 60_000 {
                fileOffset = value / 1000
                continue
            }
            var text = line[...]
            var times: [Double] = []
            while text.first == "[", let end = text.firstIndex(of: "]") {
                guard let time = timestamp(text[text.index(after: text.startIndex)..<end]) else { break }
                guard times.count < maximumLines else { return [] }
                times.append(time)
                text = text[text.index(after: end)...]
            }
            let words = text.trimmingCharacters(in: .whitespaces)
            // Repeated time tags turn one line into many. Bound that before
            // any copies are kept.
            let bytesPerEntry = words.utf8.count + (words.isEmpty ? 0 : 1)
            // An empty timed line ends the verse before an instrumental part.
            for time in times {
                guard entries.count < maximumLines, bytesPerEntry <= maximumBytes - expandedBytes else { return [] }
                expandedBytes += bytesPerEntry
                entries.append(LyricsLine(time: time, text: words))
            }
        }
        var adjusted: [(index: Int, line: LyricsLine)] = []
        for (index, line) in entries.enumerated() {
            let time = max(0, line.time - fileOffset)
            if time <= duration { adjusted.append((index, LyricsLine(time: time, text: line.text))) }
        }
        adjusted.sort { $0.line.time == $1.line.time ? $0.index < $1.index : $0.line.time < $1.line.time }

        // Lines sharing a time (a translation, a second voice) are one verse.
        var result: [LyricsLine] = []
        for (_, line) in adjusted {
            guard let last = result.last, last.time == line.time else {
                result.append(line)
                continue
            }
            guard !line.text.isEmpty else { continue }
            result[result.count - 1] = LyricsLine(
                time: line.time, text: last.text.isEmpty ? line.text : last.text + "\n" + line.text)
        }
        return result.contains { !$0.text.isEmpty } ? result : []
    }

    private static func timestamp(_ value: Substring) -> Double? {
        let components = value.split(separator: ":", omittingEmptySubsequences: false)
        guard components.count == 2, !components[0].isEmpty,
              components[0].allSatisfy(\.isNumber), let minutes = Double(components[0]),
              let seconds = Double(components[1]), seconds.isFinite, (0..<60).contains(seconds),
              components[1].allSatisfy({ $0.isNumber || $0 == "." }),
              minutes <= 10_080 else { return nil }
        return minutes * 60 + seconds
    }
}

/// Where the player is between two reports.
struct LyricsPosition: Equatable, Sendable {
    var position = 0.0
    var sampledAt = 0.0
    var isPlaying = false

    func position(at now: TimeInterval) -> Double {
        isPlaying ? position + max(0, now - sampledAt) : position
    }
}
