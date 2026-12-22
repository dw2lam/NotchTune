// Ported from Vorssaint (Sources/Vorssaint/Services/KeyboardDebounce/
// KeyboardDebounceSupport.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import Foundation

/// Drops the second letter of a worn key: a press that follows the key's own
/// last press or release faster than a finger can. Holding a key to repeat it
/// is untouched, and a release always gets through.
struct KeyDebounce {
    static let windowRange = 0...200

    struct Options: Equatable, Sendable {
        /// Milliseconds.
        var window = 20
        /// Keys with a time of their own; 0 leaves a key alone.
        var keyWindows: [UInt16: Int] = [:]

        func nanoseconds(for key: UInt16) -> UInt64 { UInt64(max(0, keyWindows[key] ?? window)) * 1_000_000 }

        /// "code:ms,code:ms"
        static func decode(_ raw: String) -> [UInt16: Int] {
            var result: [UInt16: Int] = [:]
            for entry in raw.split(separator: ",") {
                let parts = entry.split(separator: ":")
                guard parts.count == 2, let key = UInt16(parts[0]), key < 128, let window = Int(parts[1]),
                      windowRange.contains(window) else { continue }
                result[key] = window
            }
            return result
        }

        static func encode(_ windows: [UInt16: Int]) -> String {
            windows.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value)" }.joined(separator: ",")
        }
    }

    private struct Key {
        var isDown = false
        var press: UInt64?
        var release: UInt64?
        var lastEvent: UInt64 = 0
    }

    /// After this long, what is known about a key is stale.
    private static let stale: UInt64 = 5_000_000_000

    /// One per virtual key code, so nothing is allocated while typing.
    private var keys = [Key](repeating: Key(), count: 128)
    /// Only a repeat of the key typed last is an echo: "e" in "ere" isn't.
    private var lastTyped: UInt16?

    mutating func reset() { self = KeyDebounce() }

    mutating func drops(_ code: UInt16, isDown: Bool, isRepeat: Bool, at time: UInt64, _ options: Options) -> Bool {
        let index = Int(code)
        guard keys.indices.contains(index) else { return false }
        if time < keys[index].lastEvent || time - keys[index].lastEvent > Self.stale {
            keys[index] = Key()
            if lastTyped == code { lastTyped = nil }
        }
        keys[index].lastEvent = time

        guard isDown else {
            if keys[index].isDown {
                keys[index].isDown = false
                keys[index].release = time
            }
            return false
        }
        guard !isRepeat else {
            keys[index].isDown = true
            return false
        }
        let window = options.nanoseconds(for: code)
        if window > 0 {
            if keys[index].isDown, let press = keys[index].press, time >= press, time - press < window { return true }
            if lastTyped == code, let release = keys[index].release, time >= release, time - release < window { return true }
        }
        keys[index].isDown = true
        keys[index].press = time
        lastTyped = code
        return false
    }
}
