// Ported from Vorssaint (Sources/Vorssaint/Services/SuperKey/SuperKeySupport.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// Caps Lock or a right-side modifier, held as ⌃⌥⇧⌘.
///
/// Caps Lock can't be held: the keyboard reports a lock that flips, never a
/// key going down and up. So `KeyMapping` first turns the chosen key into
/// F18, an ordinary key few keyboards have, and this gives F18 its meaning.
enum SuperKey {
    enum Source: String, CaseIterable, Sendable {
        case capsLock, rightCommand, rightOption, rightControl, rightShift

        var title: String {
            switch self {
            case .capsLock: "Caps Lock"
            case .rightCommand: "Right Command"
            case .rightOption: "Right Option"
            case .rightControl: "Right Control"
            case .rightShift: "Right Shift"
            }
        }

        /// As keyboards number their keys.
        var usage: UInt64 {
            switch self {
            case .capsLock: 0x7_0000_0039
            case .rightControl: 0x7_0000_00E4
            case .rightShift: 0x7_0000_00E5
            case .rightOption: 0x7_0000_00E6
            case .rightCommand: 0x7_0000_00E7
            }
        }

        var keyCode: CGKeyCode {
            switch self {
            case .capsLock: CGKeyCode(kVK_CapsLock)
            case .rightCommand: CGKeyCode(kVK_RightCommand)
            case .rightOption: CGKeyCode(kVK_RightOption)
            case .rightControl: CGKeyCode(kVK_RightControl)
            case .rightShift: CGKeyCode(kVK_RightShift)
            }
        }
    }

    /// What the key does when it's tapped by itself.
    enum TapAction: String, CaseIterable, Sendable {
        case none, escape, capsLock, inputSource

        var title: String {
            switch self {
            case .none: "Nothing"
            case .escape: "Escape"
            case .capsLock: "Caps Lock"
            case .inputSource: "Next Input Source"
            }
        }
    }

    struct Options: Equatable, Sendable {
        var source = Source.capsLock
        var modifiers = SuperKey.allModifiers
        var tapAction = TapAction.none
    }

    /// F18, as a key code and as keyboards number it.
    static let triggerKeyCode = CGKeyCode(kVK_F18)
    static let triggerUsage: UInt64 = 0x7_0000_006D

    // MARK: Modifiers

    static let allModifiers: CGEventFlags = [.maskControl, .maskAlternate, .maskShift, .maskCommand]

    private static let names: [(name: String, flag: CGEventFlags)] = [
        ("control", .maskControl), ("option", .maskAlternate), ("shift", .maskShift), ("command", .maskCommand),
    ]

    /// Shift alone would only type capitals.
    static func isUsable(_ modifiers: CGEventFlags) -> Bool {
        !modifiers.intersection([.maskControl, .maskAlternate, .maskCommand]).isEmpty
    }

    static func modifiers(_ stored: String?) -> CGEventFlags {
        guard let stored else { return allModifiers }
        var flags: CGEventFlags = []
        for part in stored.split(separator: "+", omittingEmptySubsequences: false) {
            guard let match = names.first(where: { $0.name == part }) else { return allModifiers }
            flags.insert(match.flag)
        }
        return isUsable(flags) ? flags : allModifiers
    }

    static func string(_ modifiers: CGEventFlags) -> String {
        names.filter { modifiers.contains($0.flag) }.map(\.name).joined(separator: "+")
    }

    static func symbols(_ modifiers: CGEventFlags) -> String {
        [("⌃", CGEventFlags.maskControl), ("⌥", .maskAlternate), ("⇧", .maskShift), ("⌘", .maskCommand)]
            .filter { modifiers.contains($0.1) }.map(\.0).joined()
    }

    // MARK: Holding it

    enum Event: Equatable {
        case down(isRepeat: Bool, hasModifiers: Bool, time: UInt64)
        case up(time: UInt64)
        /// Any other key or a click.
        case other
        case modifier
        /// The chosen key itself, from a keyboard that isn't mapped yet.
        case unmapped
    }

    enum Decision: Equatable {
        case pass
        case swallow
        /// Goes on with the super key's modifiers added.
        case addModifiers
        /// Tapped by itself. Swallowed too.
        case tap
        /// Goes on, and that keyboard needs mapping.
        case requestMapping
    }

    /// The modifiers are only ever added to other events, never pressed, so
    /// there is nothing that could be left down.
    struct State: Equatable {
        static let longestTap: UInt64 = 500_000_000

        private(set) var isHeld = false
        /// Since when, while nothing else has been pressed.
        private var aloneSince: UInt64?
        /// This press began before the mapping was ours to answer, and its
        /// repeats and release go to whoever got it.
        private var isForwarded = false

        /// `isArmed`: F18 is our key now.
        mutating func handle(_ event: Event, isArmed: Bool) -> Decision {
            switch event {
            case let .down(isRepeat, hasModifiers, time):
                if !isArmed || !isRepeat { isForwarded = !isArmed }
                if isForwarded { return .pass }
                if !isHeld, !isRepeat {
                    isHeld = true
                    aloneSince = hasModifiers ? nil : time
                }
                return .swallow
            case let .up(time):
                defer { isForwarded = false; forget() }
                if !isArmed || isForwarded { return .pass }
                guard isHeld, let aloneSince, time >= aloneSince else { return .swallow }
                return time - aloneSince < Self.longestTap ? .tap : .swallow
            case .other:
                guard isHeld, isArmed else { return .pass }
                aloneSince = nil
                return .addModifiers
            case .modifier:
                aloneSince = nil
                return .pass
            case .unmapped:
                // Kept back, a keyboard that refuses the mapping would have a
                // dead key.
                return isArmed ? .requestMapping : .pass
            }
        }

        /// Whatever ended the hold went past unseen. A press that was passed
        /// on still belongs to its app.
        mutating func forget() {
            isHeld = false
            aloneSince = nil
        }
    }
}
