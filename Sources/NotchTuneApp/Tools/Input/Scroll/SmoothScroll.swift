// Ported from Vorssaint (Sources/Vorssaint/Services/SmoothScrollSupport.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import CoreGraphics
import Foundation

/// The math of the glide. Each notch adds a distance to a per-axis budget;
/// frames spend it by elapsed time, so a gesture has the same shape at every
/// refresh rate.
enum SmoothScroll {
    struct Options: Equatable, Sendable {
        /// Pixels one notch travels.
        var step = 40
        /// Higher follows the wheel sooner.
        var response = 65
        /// How much longer the end of the glide runs, over the same distance.
        var coast = 0
    }

    static let stepRange = 20...100

    /// A stall must not dump an old tail in one jump.
    static let longestFrame: TimeInterval = 1.0 / 20.0
    /// Leftovers below this go out in one last frame.
    static let finishThreshold = 1.0
    private static let slowResponseTime = 0.16
    private static let fastResponseTime = 0.04
    private static let fullCoastStretch = 3.0
    /// Pixels a second.
    private static let slowestGlide = 60.0

    struct Frame: Equatable {
        var vertical = 0.0
        var horizontal = 0.0
        var isLast = false
    }

    struct Axis: Equatable {
        private(set) var remaining = 0.0
        /// The budget right after its latest notch. Coast measures how far
        /// the glide has come against it, so a fresh notch starts sharp.
        private(set) var glide = 0.0
        private(set) var carry = 0.0

        /// Turning back drops the old tail, so the first opposite notch
        /// answers at once.
        mutating func add(_ distance: Double) {
            guard distance.isFinite, distance != 0 else { return }
            if opposes(distance, remaining) { remaining = 0 }
            if opposes(distance, carry) { carry = 0 }
            remaining += distance
            glide = abs(remaining)
        }

        mutating func advance(_ elapsed: TimeInterval, _ options: Options) -> Double {
            let distance = SmoothScroll.frameDistance(remaining, elapsed: elapsed, options: options, glide: glide)
            remaining -= distance
            return distance
        }

        /// Whole pixels to post. What rounding leaves is carried into the
        /// next frame, and spent in the last one.
        mutating func pixels(_ distance: Double, isLast: Bool) -> Double {
            let total = distance + carry
            guard total.isFinite else { carry = 0; return 0 }
            let whole = total.rounded(isLast ? .toNearestOrAwayFromZero : .towardZero)
            carry = isLast ? 0 : total - whole
            return whole
        }
    }

    struct Engine: Equatable {
        private(set) var vertical = Axis()
        private(set) var horizontal = Axis()

        var isActive: Bool { vertical.remaining != 0 || horizontal.remaining != 0 }

        mutating func add(vertical v: Double, horizontal h: Double) {
            vertical.add(v)
            horizontal.add(h)
        }

        /// The next frame, in whole pixels.
        mutating func advance(_ elapsed: TimeInterval, _ options: Options) -> Frame {
            let v = vertical.advance(elapsed, options), h = horizontal.advance(elapsed, options)
            let isLast = !isActive
            return Frame(vertical: vertical.pixels(v, isLast: isLast),
                         horizontal: horizontal.pixels(h, isLast: isLast), isLast: isLast)
        }

        mutating func reset() { self = Engine() }
    }

    static func opposes(_ a: Double, _ b: Double) -> Bool { a != 0 && b != 0 && (a < 0) != (b < 0) }

    /// Exponential decay: two short frames travel as far as one long one.
    static func frameDistance(_ remaining: Double, elapsed: TimeInterval, options: Options, glide: Double) -> Double {
        guard remaining.isFinite, remaining != 0, elapsed.isFinite, elapsed > 0 else { return 0 }
        let distance = abs(remaining)
        let stretch = coastStretch(options.coast, remaining: distance, glide: glide)
        if distance <= finishThreshold / stretch { return remaining }
        let time = min(elapsed, longestFrame)
        let response = Double(min(max(options.response, 0), 100)) / 100
        let responseTime = (slowResponseTime - response * (slowResponseTime - fastResponseTime)) * stretch
        let eased = distance * (1 - exp(-time / responseTime))
        let travelled = min(distance, max(eased, slowestGlide / stretch * time))
        return remaining < 0 ? -travelled : travelled
    }

    /// One at the start of a notch, growing as the glide nears its end.
    private static func coastStretch(_ coast: Int, remaining: Double, glide: Double) -> Double {
        guard glide.isFinite, glide > remaining else { return 1 }
        let travelled = 1 - remaining / glide
        return 1 + Double(min(max(coast, 0), 100)) / 100 * (fullCoastStretch - 1) * travelled * travelled
    }

    /// Where the glide goes. Moving the pointer leaves a running tail alone;
    /// a notch in another window, or well away in this one, starts afresh. A
    /// hand on the mouse drifts a little between notches.
    struct Target: Equatable {
        var point: CGPoint
        var pid: pid_t
        var window: Int

        func isElsewhere(from other: Target) -> Bool {
            pid != other.pid || window != other.window || hypot(point.x - other.point.x, point.y - other.point.y) > 24
        }
    }
}
