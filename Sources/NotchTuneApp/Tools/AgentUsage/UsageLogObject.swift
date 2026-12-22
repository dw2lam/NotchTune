// Ported from Vorssaint (Services/AgentUsage/AgentLogObject.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import Darwin
import Foundation

/// Indexes one JSON object's own fields. Strings and nested payloads are
/// skipped in place; only the small fields asked for are decoded, so a
/// prompt, a reply or a tool's output never is. A nested tool result can
/// never supply an envelope's type.
struct UsageLogObject {
    private let data: Data
    private let fields: [String: Range<Int>]

    init?(_ data: Data) {
        self.init(data, range: data.startIndex..<data.endIndex)
    }

    private init?(_ data: Data, range: Range<Int>, firstArrayElement: Bool = false) {
        let base = data.startIndex
        let fields: [String: Range<Int>]? = data.withUnsafeBytes { raw in
            var scanner = Scanner(bytes: raw.bindMemory(to: UInt8.self),
                                  position: range.lowerBound - base, end: range.upperBound - base)
            return scanner.object(firstArrayElement: firstArrayElement)
        }
        guard let fields else { return nil }
        self.data = data
        self.fields = base == 0 ? fields
            : fields.mapValues { ($0.lowerBound + base)..<($0.upperBound + base) }
    }

    private struct Scanner {
        let bytes: UnsafeBufferPointer<UInt8>
        var position: Int
        let end: Int

        private func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09 }

        private mutating func space() {
            while position < end, isSpace(bytes[position]) { position += 1 }
        }

        private mutating func quoted() -> Range<Int>? {
            let start = position
            guard position < end, bytes[position] == 0x22, let base = bytes.baseAddress else { return nil }
            position += 1
            while position < end {
                guard let found = memchr(base + position, 0x22, end - position) else { return nil }
                let quote = base.distance(to: found.assumingMemoryBound(to: UInt8.self))
                // An odd run of backslashes escapes the quote.
                var back = quote
                while back > start + 1, bytes[back - 1] == 0x5C { back -= 1 }
                position = quote + 1
                if (quote - back).isMultiple(of: 2) { return start..<position }
            }
            return nil
        }

        private mutating func value() -> Range<Int>? {
            let start = position
            guard position < end else { return nil }
            switch bytes[position] {
            case 0x22:
                return quoted()
            case 0x7B, 0x5B:
                var closing: [UInt8] = []
                repeat {
                    guard position < end else { return nil }
                    switch bytes[position] {
                    case 0x22:
                        guard quoted() != nil else { return nil }
                        continue
                    case 0x7B: closing.append(0x7D)
                    case 0x5B: closing.append(0x5D)
                    case 0x7D, 0x5D:
                        guard closing.popLast() == bytes[position] else { return nil }
                    default: break
                    }
                    guard closing.count <= 128 else { return nil }
                    position += 1
                } while !closing.isEmpty
            default:
                while position < end {
                    let byte = bytes[position]
                    if isSpace(byte) || byte == 0x2C || byte == 0x7D || byte == 0x5D { break }
                    position += 1
                }
            }
            return position > start ? start..<position : nil
        }

        mutating func object(firstArrayElement: Bool) -> [String: Range<Int>]? {
            space()
            if firstArrayElement {
                guard position < end, bytes[position] == 0x5B else { return nil }
                position += 1
                space()
            }
            guard position < end, bytes[position] == 0x7B else { return nil }
            position += 1
            space()
            var fields: [String: Range<Int>] = [:]
            if position < end, bytes[position] != 0x7D {
                while true {
                    guard let key = quoted(), key.count <= 256, let name = UsageLogObject.string(bytes, key),
                          fields[name] == nil else { return nil }
                    space()
                    guard position < end, bytes[position] == 0x3A else { return nil }
                    position += 1
                    space()
                    guard let field = value() else { return nil }
                    fields[name] = field
                    space()
                    guard position < end else { return nil }
                    if bytes[position] != 0x2C { break }
                    position += 1
                    space()
                }
            }
            guard position < end, bytes[position] == 0x7D else { return nil }
            position += 1
            space()
            if firstArrayElement { return fields }
            return position == end ? fields : nil
        }
    }

    // MARK: Fields

    private static func string(_ bytes: UnsafeBufferPointer<UInt8>, _ range: Range<Int>) -> String? {
        guard range.count >= 2, bytes[range.lowerBound] == 0x22, bytes[range.upperBound - 1] == 0x22 else { return nil }
        let contents = UnsafeBufferPointer(rebasing: bytes[(range.lowerBound + 1)..<(range.upperBound - 1)])
        if !contents.contains(0x5C) { return String(decoding: contents, as: UTF8.self) }
        let data = Data(UnsafeBufferPointer(rebasing: bytes[range]))
        return (try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)) as? String
    }

    /// Text up to `maxBytes`: an oversized value isn't metadata.
    func string(_ key: String, maxBytes: Int = 4096) -> String? {
        guard let range = fields[key], range.count <= maxBytes + 2 else { return nil }
        let base = data.startIndex
        let text = data.withUnsafeBytes {
            Self.string($0.bindMemory(to: UInt8.self), (range.lowerBound - base)..<(range.upperBound - base))
        }
        return text.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// A count; anything negative, damaged or absent is zero.
    func int(_ key: String) -> Int {
        guard let range = fields[key], range.count <= 32 else { return 0 }
        if range.count <= 15, data[range].allSatisfy({ (48...57).contains($0) }) {
            return data[range].reduce(0) { $0 * 10 + Int($1) - 48 }.clampedCount
        }
        guard let value = Double(String(decoding: data[range], as: UTF8.self)), value.isFinite, value > 0 else { return 0 }
        return Int(min(value, 1e12))
    }

    func number(_ key: String) -> Double? {
        guard let range = fields[key], range.count <= 32,
              let value = Double(String(decoding: data[range], as: UTF8.self)), value.isFinite else { return nil }
        return value
    }

    func isTrue(_ key: String) -> Bool {
        fields[key].map { data[$0].elementsEqual("true".utf8) } ?? false
    }

    func has(_ key: String) -> Bool {
        fields[key].map { !data[$0].elementsEqual("null".utf8) } ?? false
    }

    func object(_ key: String) -> UsageLogObject? {
        fields[key].flatMap { UsageLogObject(data, range: $0) }
    }

    /// The object's own field names, for maps keyed by model.
    var keys: [String] { Array(fields.keys) }

    func firstObject(inArray key: String) -> UsageLogObject? {
        fields[key].flatMap { UsageLogObject(data, range: $0, firstArrayElement: true) }
    }

    /// The first bytes of a string as written in the file, to look at a
    /// short tag without decoding the message after it.
    func stringPrefix(_ key: String, maxBytes: Int) -> Data? {
        guard let range = fields[key], range.count >= 2, data[range.lowerBound] == 0x22 else { return nil }
        let start = range.lowerBound + 1
        return Data(data[start..<(start + min(maxBytes, range.count - 2))])
    }

    /// Unix seconds or milliseconds, or ISO 8601 text.
    func date(_ key: String) -> Date? {
        if let text = string(key, maxBytes: 64) { return UsageTimestamp.parse(text) }
        return number(key).flatMap(UsageTimestamp.unix)
    }
}

private extension Int {
    /// A damaged line must not overflow the sums it joins.
    var clampedCount: Int { Swift.min(self, 1_000_000_000_000) }
}

/// ISO 8601 times as the agents write them, "2026-09-21T23:42:45.078Z",
/// read without a formatter, and Cursor's prompt times.
enum UsageTimestamp {
    static func unix(_ raw: Double) -> Date? {
        guard raw.isFinite, raw > 0 else { return nil }
        return Date(timeIntervalSince1970: raw > 100_000_000_000 ? raw / 1000 : raw)
    }

    static func parse(_ text: String) -> Date? {
        var text = text
        return text.withUTF8(iso)
    }

    private static func iso(_ b: UnsafeBufferPointer<UInt8>) -> Date? {
        guard b.count >= 20, b[4] == 0x2D, b[7] == 0x2D, b[10] == 0x54, b[13] == 0x3A, b[16] == 0x3A else { return nil }
        func number(_ range: Range<Int>) -> Int? {
            var value = 0
            for index in range {
                let digit = Int(b[index]) - 0x30
                guard (0...9).contains(digit) else { return nil }
                value = value * 10 + digit
            }
            return value
        }
        guard let year = number(0..<4), let month = number(5..<7), let day = number(8..<10),
              let hour = number(11..<13), let minute = number(14..<16), let second = number(17..<19),
              (1...12).contains(month), day >= 1, day <= lastDay(year: year, month: month),
              hour < 24, minute < 60, second < 61 else { return nil }
        var index = 19
        var fraction = 0.0
        if b[index] == 0x2E {
            var scale = 0.1
            index += 1
            while index < b.count, (0x30...0x39).contains(b[index]) {
                fraction += Double(b[index] - 0x30) * scale
                scale /= 10
                index += 1
            }
        }
        guard index < b.count else { return nil }
        var offset = 0
        if b[index] == 0x5A {
            guard index == b.count - 1 else { return nil }
        } else if b[index] == 0x2B || b[index] == 0x2D, b.count == index + 6, b[index + 3] == 0x3A,
                  let hours = number(index + 1..<index + 3), let minutes = number(index + 4..<index + 6) {
            offset = (hours * 3600 + minutes * 60) * (b[index] == 0x2B ? 1 : -1)
        } else {
            return nil
        }
        // Days since 1970 from the civil date, valid for every Gregorian year.
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        let days = era * 146_097 + doe - 719_468
        return Date(timeIntervalSince1970: Double(days * 86_400 + hour * 3600 + minute * 60 + second - offset) + fraction)
    }

    private static func lastDay(year: Int, month: Int) -> Int {
        switch month {
        case 2: year.isMultiple(of: 4) && (!year.isMultiple(of: 100) || year.isMultiple(of: 400)) ? 29 : 28
        case 4, 6, 9, 11: 30
        default: 31
        }
    }

    /// Cursor's prompts carry local time like
    /// `Wednesday, Nov 18, 2026, 6:09 PM (UTC+8)`, or ISO 8601.
    static func parseCursor(_ text: String) -> Date? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.first?.isNumber == true { return parse(text) }
        guard text.hasSuffix(")"), let open = text.range(of: " (UTC", options: .backwards) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .gmt
        formatter.dateFormat = "EEEE, MMM d, yyyy, h:mm a"
        guard let date = formatter.date(from: String(text[..<open.lowerBound])),
              let offset = offset(text[open.upperBound...].dropLast()) else { return nil }
        return date.addingTimeInterval(-TimeInterval(offset))
    }

    private static func offset(_ zone: Substring) -> Int? {
        if zone.isEmpty { return 0 }
        guard zone.first == "+" || zone.first == "-" else { return nil }
        let parts = zone.dropFirst().split(separator: ":", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), let hours = Int(parts[0]), (0...23).contains(hours),
              let minutes = parts.count == 2 ? Int(parts[1]) : 0, (0..<60).contains(minutes) else { return nil }
        return (hours * 3600 + minutes * 60) * (zone.first == "-" ? -1 : 1)
    }
}
