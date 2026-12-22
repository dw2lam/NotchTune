// Ported from Vorssaint (Sources/Vorssaint/Services/ScrollWheelSupport.swift,
// SmoothScrollService.swift, MouseButtons/MouseButtonShortcutSupport.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import CoreGraphics
import Foundation

/// How far one axis of a wheel event moves, in its three units.
struct WheelDelta: Equatable, Sendable {
    var line: Int64 = 0
    var point: Int64 = 0
    /// Fractional lines.
    var fixed = 0.0

    var moves: Bool { line != 0 || point != 0 || fixed != 0 }

    mutating func reverse() {
        line = -line
        point = -point
        fixed = -fixed
    }
}

/// A scroll event, read once.
struct WheelTick: Equatable, Sendable {
    var vertical = WheelDelta()
    var horizontal = WheelDelta()
    var isContinuous = false
    var momentumPhase: Int64 = 0
    var scrollPhase: Int64 = 0
    var scrollCount: Int64 = 0
    var flags: CGEventFlags = []
    /// Nanoseconds.
    var time: UInt64 = 0
}

extension WheelTick {
    init(_ event: CGEvent, time: UInt64) {
        vertical = WheelDelta(line: event.getIntegerValueField(.scrollWheelEventDeltaAxis1),
                              point: event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1),
                              fixed: event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1))
        horizontal = WheelDelta(line: event.getIntegerValueField(.scrollWheelEventDeltaAxis2),
                                point: event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2),
                                fixed: event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2))
        isContinuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
        momentumPhase = event.getIntegerValueField(.scrollWheelEventMomentumPhase)
        scrollPhase = event.getIntegerValueField(.scrollWheelEventScrollPhase)
        scrollCount = event.getIntegerValueField(.scrollWheelEventScrollCount)
        flags = event.flags
        self.time = time
    }

    /// Writing a line count makes macOS work the other two units out again,
    /// so both line counts go first and the exact values after them.
    func write(to event: CGEvent, linesOnly: Bool) {
        event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: vertical.line)
        event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: horizontal.line)
        if !linesOnly {
            event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: vertical.fixed)
            event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: horizontal.fixed)
            event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: vertical.point)
            event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: horizontal.point)
        }
        if event.flags != flags { event.flags = flags }
    }
}

struct ScrollConfig: Equatable, Sendable {
    var reverseVertical = false
    var reverseHorizontal = false
    var sidewaysKey: HoldKey?
    /// Wins over `linesPerNotch` when both are set.
    var smooth: SmoothScroll.Options?
    var linesPerNotch: Int?
    /// `MouseInput.sideWheelLeft` and `Right` to a shortcut.
    var sideWheel: [Int64: ToolShortcut] = [:]
    /// Settings is waiting for a button or side wheel to be used.
    var isCapturing = false
    var leaveAlone: Set<pid_t> = []

    /// Whether anything needs the wheel at all.
    var needsTap: Bool {
        reverseVertical || reverseHorizontal || sidewaysKey != nil || smooth != nil || linesPerNotch != nil
            || !sideWheel.isEmpty || isCapturing
    }
}

/// What happens to one wheel event, in this order:
///
/// 1. Direction: each axis of the wheel is reversed on its own setting.
/// 2. Side wheel: a sideways notch with a shortcut runs it and ends here.
/// 3. Sideways: with the key held, vertical travel becomes horizontal. It
///    keeps the direction step 1 gave it.
/// 4. Smooth or linear, never both: smooth wins.
///
/// A trackpad or Magic Mouse is never touched. Value types only, so a notch
/// costs no allocation.
struct ScrollPipeline {
    enum Outcome: Equatable {
        /// Not a wheel, or nothing to change.
        case pass(isTouch: Bool)
        case rewrite(WheelTick, linesOnly: Bool)
        case glide(Glide)
        /// Runs a side wheel's shortcut; `isNew` once per push of the wheel.
        case sideWheel(Int64, isNew: Bool)
        /// Less than a line, saved up for the next notch.
        case swallow
    }

    struct Glide: Equatable {
        var vertical: Double
        var horizontal: Double
        var flags: CGEventFlags
        var isContinuous: Bool
        var isSideways: Bool
    }

    static let pointsPerLine = 10.0
    /// How long after a trackpad gesture an event without a phase still
    /// belongs to it.
    static let touchGrace: UInt64 = 1_000_000_000

    private var lastTouch: UInt64?
    private var lineCarry = (vertical: 0.0, horizontal: 0.0)
    private var sideWheelGate = SideWheelGate()

    /// `canGlide`: the event has a window of another app to scroll.
    mutating func process(
        _ original: WheelTick, _ config: ScrollConfig, isLeftAlone: Bool, canGlide: Bool
    ) -> Outcome {
        guard isWheel(original) else { return .pass(isTouch: true) }
        guard !isLeftAlone else { return .pass(isTouch: false) }
        var tick = original

        if config.reverseVertical { tick.vertical.reverse() }
        if config.reverseHorizontal { tick.horizontal.reverse() }

        if let side = Self.sideWheel(tick), config.isCapturing || config.sideWheel[side] != nil {
            return .sideWheel(side, isNew: sideWheelGate.isNew(side, at: tick.time))
        }

        var isSideways = false
        if let key = config.sidewaysKey, key.isHeldAlone(in: tick.flags), tick.vertical.moves, !tick.horizontal.moves {
            tick.horizontal = tick.vertical
            tick.vertical = WheelDelta()
            // The key has done its work: left in, the app would turn the
            // scroll sideways again, or zoom.
            tick.flags.remove(key.flag)
            isSideways = true
        }

        // Control and the wheel is macOS's zoom.
        if !tick.flags.contains(.maskControl) {
            if let smooth = config.smooth {
                if canGlide, let glide = Self.glide(tick, smooth, isSideways: isSideways) { return .glide(glide) }
            } else if let lines = config.linesPerNotch {
                return linear(tick, lines)
            }
        }
        return tick == original ? .pass(isTouch: false) : .rewrite(tick, linesOnly: false)
    }

    /// Wheels report whole notches, or (some drivers) a continuous stream
    /// with no gesture phase. A trackpad can also send one event without a
    /// phase between a gesture and its momentum, with the gesture's count.
    private mutating func isWheel(_ tick: WheelTick) -> Bool {
        guard tick.isContinuous else { return true }
        if tick.momentumPhase != 0 || tick.scrollPhase != 0 {
            lastTouch = tick.time
            return false
        }
        guard tick.scrollCount != 0, let lastTouch else { return true }
        return tick.time < lastTouch || tick.time - lastTouch > Self.touchGrace
    }

    // MARK: Smooth

    private static func glide(_ tick: WheelTick, _ options: SmoothScroll.Options, isSideways: Bool) -> Glide? {
        let step = Double(options.step)
        var vertical, horizontal: Double
        if tick.isContinuous {
            // Already a distance: the step only scales it, and the default
            // step travels exactly what macOS would have.
            func distance(_ delta: WheelDelta) -> Double {
                let points = delta.point != 0 ? Double(delta.point) : delta.fixed * pointsPerLine
                return points * step / Double(SmoothScroll.Options().step)
            }
            vertical = distance(tick.vertical)
            horizontal = distance(tick.horizontal)
        } else {
            // Fine-grained wheels put fractions of a line in the fixed field
            // while the whole count reads zero.
            func notches(_ delta: WheelDelta) -> Double {
                if delta.fixed != 0 { return delta.fixed }
                return delta.line != 0 ? Double(delta.line) : Double(delta.point) / pointsPerLine
            }
            vertical = notches(tick.vertical) * step
            horizontal = notches(tick.horizontal) * step
            // Apps turn a Shift-notch sideways themselves, but not a glide.
            if tick.flags.contains(.maskShift), vertical != 0, horizontal == 0 {
                horizontal = vertical
                vertical = 0
            }
        }
        guard vertical.isFinite, horizontal.isFinite, vertical != 0 || horizontal != 0 else { return nil }
        return Glide(vertical: vertical, horizontal: horizontal, flags: tick.flags,
                     isContinuous: tick.isContinuous, isSideways: isSideways)
    }

    // MARK: Linear

    /// macOS keeps its wheel acceleration in the distance itself: a fast spin
    /// is several lines in one event, a slow notch a tenth of one. Counting
    /// notches instead takes both out.
    private mutating func linear(_ tick: WheelTick, _ lines: Int) -> Outcome {
        var result = tick
        if tick.vertical.moves {
            (result.vertical, lineCarry.vertical) = Self.linear(
                tick.vertical, isContinuous: tick.isContinuous, lines: lines, carry: lineCarry.vertical)
        }
        if tick.horizontal.moves {
            (result.horizontal, lineCarry.horizontal) = Self.linear(
                tick.horizontal, isContinuous: tick.isContinuous, lines: lines, carry: lineCarry.horizontal)
        }
        guard result.vertical.moves || result.horizontal.moves else {
            return tick.vertical.moves || tick.horizontal.moves ? .swallow : .pass(isTouch: false)
        }
        // For whole notches macOS works the pixels out from the line count.
        return .rewrite(result, linesOnly: !tick.isContinuous)
    }

    static func linear(
        _ delta: WheelDelta, isContinuous: Bool, lines: Int, carry: Double
    ) -> (WheelDelta, carry: Double) {
        let notches: Double
        if isContinuous {
            notches = delta.point != 0 ? Double(delta.point) / pointsPerLine : delta.fixed
        } else if delta.line != 0 {
            notches = delta.line > 0 ? 1 : -1
        } else {
            notches = delta.fixed != 0 ? delta.fixed : Double(delta.point) / pointsPerLine
        }
        guard notches.isFinite else { return (delta, 0) }
        // A fine-grained wheel's part of a notch stays a part.
        let wanted = min(max(notches, -1), 1) * Double(lines)
        let total = wanted + (SmoothScroll.opposes(carry, wanted) ? 0 : carry)
        if isContinuous {
            let points = (total * pointsPerLine).rounded(.towardZero)
            let whole = points / pointsPerLine
            return (WheelDelta(line: Int64(whole.rounded(.towardZero)), point: Int64(points), fixed: whole), total - whole)
        }
        let whole = total.rounded(.towardZero)
        return (WheelDelta(line: Int64(whole)), total - whole)
    }

    // MARK: Side wheel

    /// The direction a side wheel was pushed, nil for anything else.
    static func sideWheel(_ tick: WheelTick) -> Int64? {
        func distance(_ delta: WheelDelta) -> Double {
            let point = Double(delta.point), line = Double(delta.line)
            if tick.isContinuous { return point != 0 ? point : (delta.fixed != 0 ? delta.fixed : line) }
            return delta.fixed != 0 ? delta.fixed : (line != 0 ? line : point)
        }
        let horizontal = distance(tick.horizontal)
        guard horizontal.isFinite, horizontal != 0, abs(horizontal) > abs(distance(tick.vertical)) else { return nil }
        return horizontal > 0 ? MouseInput.sideWheelLeft : MouseInput.sideWheelRight
    }
}

/// One push of a side wheel can arrive as several events. The first of each
/// direction counts; a quiet moment starts the next push.
struct SideWheelGate {
    static let quiet: UInt64 = 250_000_000

    private var last: UInt64?
    private var seen: (left: Bool, right: Bool) = (false, false)

    mutating func isNew(_ side: Int64, at time: UInt64) -> Bool {
        if let last, time >= last, time - last <= Self.quiet {} else { seen = (false, false) }
        last = time
        if side == MouseInput.sideWheelLeft {
            defer { seen.left = true }
            return !seen.left
        }
        defer { seen.right = true }
        return !seen.right
    }
}
