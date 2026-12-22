// Ported from Vorssaint (Sources/Vorssaint/Services/MiddleClick/MiddleClickSupport.swift,
// MiddleClickService.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import CoreGraphics
import Foundation

/// The rules that tell a three-finger press or tap from every other way
/// fingers land on a trackpad.
enum MiddleClick {
    /// Frames stream while fingers touch, so an older count has already gone.
    static let freshness: TimeInterval = 0.25
    /// A press needs the fingers down before the force; a click that lands
    /// with the last finger is tap-to-click.
    static let settle: TimeInterval = 0.04
    /// A click right behind one we changed is the trackpad's own echo.
    static let echo: TimeInterval = 0.30
    /// Longer than this, the release has gone missing.
    static let longestHold: TimeInterval = 10

    enum Click: Equatable { case middle, native, drop }

    struct Fingers: Equatable, Sendable {
        var count = 0
        /// Seconds since the last frame, and since the count changed.
        var age: TimeInterval = .infinity
        var settled: TimeInterval = 0
    }

    /// While macOS's three-finger drag is on, three fingers are its own
    /// and it makes clicks from them, so a press takes four.
    static func click(_ fingers: Fingers, sinceLast: TimeInterval?, isThreeFingerDragOn: Bool) -> Click {
        guard fingers.count == (isThreeFingerDragOn ? 4 : 3), fingers.age <= freshness else { return .native }
        if let sinceLast, sinceLast >= 0, sinceLast < echo { return .drop }
        return fingers.settled >= settle ? .middle : .native
    }

    // MARK: Tap

    static let longestTap: TimeInterval = 0.35
    /// In trackpad widths. Swipes between spaces travel much further.
    static let tapTravel: Float = 0.03
    /// A pinch keeps its centre still but changes its spread.
    static let tapSpread: Float = 0.04
    /// The palm lands on the trackpad while typing.
    static let typingPause: TimeInterval = 0.5

    struct Touch: Equatable, Sendable {
        var x: Float
        var y: Float
        /// Mean distance of the fingers from their centre.
        var spread: Float
    }

    /// Follows the fingers on the trackpads, from their contact frames.
    struct Tracker: Sendable {
        /// 0 (off), 3 or 4.
        var tapFingers = 0
        var isThreeFingerDragOn = false

        private var count = 0
        private var lastFrame: TimeInterval = -.infinity
        private var countSince: TimeInterval = -.infinity
        private var tap: Tap?
        /// More fingers than a tap takes came down: not a tap until they lift.
        private var isSpoiled = false

        private struct Tap {
            var start: TimeInterval
            var origin: Touch?
            var travel: Float = 0
            var spread: Float = 0
            var isUnreadable = false
            var hadClick = false
        }

        func fingers(at now: TimeInterval) -> Fingers {
            Fingers(count: count, age: now - lastFrame, settled: now - countSince)
        }

        /// The button went down during the touch, so it isn't a tap.
        mutating func clicked() { tap?.hadClick = true }

        /// One contact frame. True when it ends a tap.
        mutating func frame(
            _ fingers: Int, _ touch: () -> Touch?, at now: TimeInterval, sinceTyping: () -> TimeInterval
        ) -> Bool {
            if fingers != count { countSince = now }
            count = fingers
            lastFrame = now
            guard tapFingers == 3 || tapFingers == 4 else { return false }

            if fingers == 0 {
                defer { tap = nil; isSpoiled = false }
                guard let tap, !isSpoiled else { return false }
                return isTap(tap, now, sinceTyping)
            }
            if fingers > tapFingers {
                isSpoiled = true
            } else if fingers == tapFingers, !isSpoiled {
                let touch = touch()
                var tap = tap ?? Tap(start: now, origin: touch)
                if let touch, let origin = tap.origin {
                    tap.travel = max(tap.travel, abs(touch.x - origin.x), abs(touch.y - origin.y))
                    tap.spread = max(tap.spread, abs(touch.spread - origin.spread))
                } else {
                    tap.isUnreadable = true
                }
                self.tap = tap
            }
            return false
        }

        private func isTap(_ tap: Tap, _ now: TimeInterval, _ sinceTyping: () -> TimeInterval) -> Bool {
            let duration = now - tap.start
            return !tap.isUnreadable && !tap.hadClick && duration > 0 && duration <= longestTap
                && tap.travel <= tapTravel && tap.spread <= tapSpread
                && !(tapFingers == 3 && isThreeFingerDragOn) && sinceTyping() >= typingPause
        }

        /// The trackpads went away, or the feature did.
        mutating func reset() {
            count = 0
            lastFrame = -.infinity
            countSince = -.infinity
            tap = nil
            isSpoiled = false
        }
    }
}
