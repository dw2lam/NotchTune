// Ported from Vorssaint (Services/WindowLayout/WindowLayoutSupport.swift, WindowGestureSupport.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import Carbon.HIToolbox

enum LayoutAction: String, CaseIterable, Identifiable, Sendable {
    case leftHalf, rightHalf, topHalf, bottomHalf
    case topLeft, topRight, bottomLeft, bottomRight
    case leftThird, centerThird, rightThird, leftTwoThirds, centerTwoThirds, rightTwoThirds
    case maximize, almostMaximize, maximizeHeight, center, larger, smaller
    case firstFourth, secondFourth, thirdFourth, lastFourth
    case centerHalf, firstThreeFourths, lastThreeFourths
    case topLeftSixth, topCenterSixth, topRightSixth, bottomLeftSixth, bottomCenterSixth, bottomRightSixth
    case nextDisplay, previousDisplay, restore

    var id: String { rawValue }

    var title: String {
        switch self {
        case .leftHalf: "Left half"
        case .rightHalf: "Right half"
        case .topHalf: "Top half"
        case .bottomHalf: "Bottom half"
        case .topLeft: "Top left"
        case .topRight: "Top right"
        case .bottomLeft: "Bottom left"
        case .bottomRight: "Bottom right"
        case .leftThird: "Left third"
        case .centerThird: "Center third"
        case .rightThird: "Right third"
        case .leftTwoThirds: "Left two thirds"
        case .centerTwoThirds: "Center two thirds"
        case .rightTwoThirds: "Right two thirds"
        case .maximize: "Maximize"
        case .almostMaximize: "Almost maximize"
        case .maximizeHeight: "Full height"
        case .center: "Center"
        case .larger: "Larger"
        case .smaller: "Smaller"
        case .firstFourth: "First fourth"
        case .secondFourth: "Second fourth"
        case .thirdFourth: "Third fourth"
        case .lastFourth: "Last fourth"
        case .centerHalf: "Center half"
        case .firstThreeFourths: "First three fourths"
        case .lastThreeFourths: "Last three fourths"
        case .topLeftSixth: "Top left sixth"
        case .topCenterSixth: "Top center sixth"
        case .topRightSixth: "Top right sixth"
        case .bottomLeftSixth: "Bottom left sixth"
        case .bottomCenterSixth: "Bottom center sixth"
        case .bottomRightSixth: "Bottom right sixth"
        case .nextDisplay: "Next display"
        case .previousDisplay: "Previous display"
        case .restore: "Restore"
        }
    }

    /// The part of the screen it fills, 0…1 from the top left. Nil for
    /// actions that depend on where the window is now.
    var part: CGRect? {
        let third = 1.0 / 3
        return switch self {
        case .leftHalf: CGRect(x: 0, y: 0, width: 0.5, height: 1)
        case .rightHalf: CGRect(x: 0.5, y: 0, width: 0.5, height: 1)
        case .topHalf: CGRect(x: 0, y: 0, width: 1, height: 0.5)
        case .bottomHalf: CGRect(x: 0, y: 0.5, width: 1, height: 0.5)
        case .topLeft: CGRect(x: 0, y: 0, width: 0.5, height: 0.5)
        case .topRight: CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5)
        case .bottomLeft: CGRect(x: 0, y: 0.5, width: 0.5, height: 0.5)
        case .bottomRight: CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)
        case .leftThird: CGRect(x: 0, y: 0, width: third, height: 1)
        case .centerThird: CGRect(x: third, y: 0, width: third, height: 1)
        case .rightThird: CGRect(x: 2 * third, y: 0, width: third, height: 1)
        case .leftTwoThirds: CGRect(x: 0, y: 0, width: 2 * third, height: 1)
        case .centerTwoThirds: CGRect(x: third / 2, y: 0, width: 2 * third, height: 1)
        case .rightTwoThirds: CGRect(x: third, y: 0, width: 2 * third, height: 1)
        case .maximize: CGRect(x: 0, y: 0, width: 1, height: 1)
        case .almostMaximize: CGRect(x: 0.05, y: 0.05, width: 0.9, height: 0.9)
        case .firstFourth: CGRect(x: 0, y: 0, width: 0.25, height: 1)
        case .secondFourth: CGRect(x: 0.25, y: 0, width: 0.25, height: 1)
        case .thirdFourth: CGRect(x: 0.5, y: 0, width: 0.25, height: 1)
        case .lastFourth: CGRect(x: 0.75, y: 0, width: 0.25, height: 1)
        case .centerHalf: CGRect(x: 0.25, y: 0, width: 0.5, height: 1)
        case .firstThreeFourths: CGRect(x: 0, y: 0, width: 0.75, height: 1)
        case .lastThreeFourths: CGRect(x: 0.25, y: 0, width: 0.75, height: 1)
        case .topLeftSixth: CGRect(x: 0, y: 0, width: third, height: 0.5)
        case .topCenterSixth: CGRect(x: third, y: 0, width: third, height: 0.5)
        case .topRightSixth: CGRect(x: 2 * third, y: 0, width: third, height: 0.5)
        case .bottomLeftSixth: CGRect(x: 0, y: 0.5, width: third, height: 0.5)
        case .bottomCenterSixth: CGRect(x: third, y: 0.5, width: third, height: 0.5)
        case .bottomRightSixth: CGRect(x: 2 * third, y: 0.5, width: third, height: 0.5)
        case .maximizeHeight, .center, .larger, .smaller, .nextDisplay, .previousDisplay, .restore: nil
        }
    }

    /// The common ⌃⌥ set, offered as a starting point.
    var suggestedShortcut: ToolShortcut? {
        let key: Int? = switch self {
        case .leftHalf: kVK_LeftArrow
        case .rightHalf: kVK_RightArrow
        case .topHalf: kVK_UpArrow
        case .bottomHalf: kVK_DownArrow
        case .topLeft: kVK_ANSI_U
        case .topRight: kVK_ANSI_I
        case .bottomLeft: kVK_ANSI_J
        case .bottomRight: kVK_ANSI_K
        case .leftThird: kVK_ANSI_D
        case .centerThird: kVK_ANSI_F
        case .rightThird: kVK_ANSI_G
        case .leftTwoThirds: kVK_ANSI_E
        case .centerTwoThirds: kVK_ANSI_R
        case .rightTwoThirds: kVK_ANSI_T
        case .maximize: kVK_Return
        case .center: kVK_ANSI_C
        case .larger: kVK_ANSI_Equal
        case .smaller: kVK_ANSI_Minus
        case .restore: kVK_Delete
        default: nil
        }
        if let key { return ToolShortcut(keyCode: UInt16(key), modifiers: [.control, .option]) }
        return switch self {
        case .nextDisplay: ToolShortcut(keyCode: UInt16(kVK_RightArrow), modifiers: [.control, .option, .command])
        case .previousDisplay: ToolShortcut(keyCode: UInt16(kVK_LeftArrow), modifiers: [.control, .option, .command])
        default: nil
        }
    }
}

struct LayoutGaps: Equatable, Sendable {
    /// Between windows.
    var inner: CGFloat = 0
    /// Between windows and the screen's edges.
    var outer: CGFloat = 0
}

/// What pressing the same half again does.
enum LayoutRepeat: String, CaseIterable, Sendable {
    case nothing, resize, nextDisplay
}

struct LayoutPlacement: Equatable, Sendable {
    var frame: CGRect
    var anchor: WindowAnchor
}

/// What was last done to a window, so it can be repeated or undone.
struct LayoutRecord: Equatable, Sendable {
    var original: CGRect
    var action: LayoutAction
    /// How often in a row.
    var step = 0
    /// Where the window ended up.
    var placed: CGRect
}

enum LayoutGeometry {
    static func frame(of part: CGRect, in visible: CGRect, gaps: LayoutGaps) -> CGRect {
        let outer = min(gaps.outer, min(visible.width, visible.height) / 4)
        let area = visible.insetBy(dx: outer, dy: outer)
        // An edge shared with a neighbor gives up half the gap; so does the
        // neighbor's.
        let half = min(gaps.inner, min(area.width, area.height) / 6) / 2
        let left = area.minX + part.minX * area.width + (part.minX > 0.001 ? half : 0)
        let right = area.minX + part.maxX * area.width - (part.maxX < 0.999 ? half : 0)
        let top = area.minY + part.minY * area.height + (part.minY > 0.001 ? half : 0)
        let bottom = area.minY + part.maxY * area.height - (part.maxY < 0.999 ? half : 0)
        return CGRect(
            x: left.rounded(), y: top.rounded(), width: right.rounded() - left.rounded(),
            height: bottom.rounded() - top.rounded()
        )
    }

    /// The side of its place a window keeps when the app won't take the size.
    static func anchor(for part: CGRect) -> WindowAnchor {
        func side(_ low: CGFloat, _ high: CGFloat) -> CGFloat {
            let (touchesLow, touchesHigh) = (low < 0.001, high > 0.999)
            return touchesLow == touchesHigh ? 0.5 : (touchesLow ? 0 : 1)
        }
        // A full-height window stays under the menu bar rather than centered.
        return WindowAnchor(x: side(part.minX, part.maxX), y: part.height > 0.999 ? 0 : side(part.minY, part.maxY))
    }

    /// Where `action` puts a window that is at `current`, or nil when it
    /// changes nothing. `step` is how often in a row it ran.
    static func placement(
        _ action: LayoutAction, current: CGRect, screens: [WindowScreen], gaps: LayoutGaps,
        repeats: LayoutRepeat = .nothing, record: LayoutRecord? = nil
    ) -> (placement: LayoutPlacement, step: Int)? {
        guard let screen = screens.containing(current) else { return nil }
        let isUntouched = record.map { current.isClose(to: $0.placed) } ?? false
        let step = isUntouched && record?.action == action ? (record?.step ?? 0) + 1 : 0

        func place(_ part: CGRect, on screen: WindowScreen) -> LayoutPlacement {
            // "Almost maximize" is a margin already.
            let gaps = action == .almostMaximize ? LayoutGaps() : gaps
            return LayoutPlacement(frame: frame(of: part, in: screen.visibleFrame, gaps: gaps), anchor: anchor(for: part))
        }

        switch action {
        case .restore:
            guard let record else { return nil }
            return (LayoutPlacement(frame: record.original, anchor: .topLeft), 0)

        case .center:
            let area = screen.visibleFrame
            let size = CGSize(width: min(current.width, area.width), height: min(current.height, area.height))
            let middle = WindowAnchor(x: 0.5, y: 0.5)
            return (LayoutPlacement(frame: middle.frame(for: size, in: area).integral, anchor: middle), 0)

        case .maximizeHeight:
            let area = frame(of: LayoutAction.maximize.part!, in: screen.visibleFrame, gaps: gaps)
            return (LayoutPlacement(
                frame: CGRect(x: current.minX, y: area.minY, width: current.width, height: area.height), anchor: .topLeft
            ), 0)

        case .larger, .smaller:
            let area = frame(of: LayoutAction.maximize.part!, in: screen.visibleFrame, gaps: gaps)
            let (target, anchor) = scaled(current, by: action == .larger ? growth : -growth, in: area)
            return target == current ? nil : (LayoutPlacement(frame: target, anchor: anchor), 0)

        case .nextDisplay, .previousDisplay:
            guard screens.count > 1 else { return nil }
            let ordered = screens.sorted { ($0.frame.minX, $0.frame.minY) < ($1.frame.minX, $1.frame.minY) }
            let index = ordered.firstIndex(of: screen) ?? 0
            let target = ordered[(index + (action == .nextDisplay ? 1 : ordered.count - 1)) % ordered.count]
            // A laid-out window keeps its layout on the other display.
            if isUntouched, let part = record?.action.part {
                return (LayoutPlacement(frame: frame(of: part, in: target.visibleFrame, gaps: gaps), anchor: anchor(for: part)), 0)
            }
            return (LayoutPlacement(frame: carry(current, from: screen.visibleFrame, to: target.visibleFrame), anchor: .topLeft), 0)

        default:
            guard let part = action.part else { return nil }
            guard step > 0 else { return (place(part, on: screen), 0) }
            switch repeats {
            case .nothing: return (place(part, on: screen), step)
            case .resize: return (place(resized(action, step: step) ?? part, on: screen), step)
            case .nextDisplay:
                guard let (neighbor, mirrored) = neighbor(action, of: screen, in: screens), let part = mirrored.part else {
                    return (place(part, on: screen), step)
                }
                return (place(part, on: neighbor), step)
            }
        }
    }

    /// How much one press of Larger or Smaller adds or takes, each way.
    static let growth: CGFloat = 30

    /// A little larger or smaller about its middle. A side that sits on the
    /// area's edge stays there, so a window put in a half keeps its half's
    /// edge; it never grows past the area nor under a quarter of it.
    private static func scaled(_ frame: CGRect, by change: CGFloat, in area: CGRect) -> (CGRect, WindowAnchor) {
        func along(_ low: CGFloat, _ length: CGFloat, _ start: CGFloat, _ span: CGFloat) -> (CGFloat, CGFloat, CGFloat) {
            let target = min(max(length + change, min(length, span / 4)), max(length, span))
            let (atLow, atHigh) = (low - start < 3, start + span - (low + length) < 3)
            let anchor: CGFloat = atLow == atHigh ? 0.5 : (atLow ? 0 : 1)
            let moved = low + (length - target) * anchor
            // Growing in the open, it's kept on the screen.
            return (min(max(moved, start), max(start, start + span - target)).rounded(), target.rounded(), anchor)
        }
        let (x, width, across) = along(frame.minX, frame.width, area.minX, area.width)
        let (y, height, down) = along(frame.minY, frame.height, area.minY, area.height)
        return (CGRect(x: x, y: y, width: width, height: height), WindowAnchor(x: across, y: down))
    }

    /// Half, two thirds, one third, and around again.
    private static func resized(_ action: LayoutAction, step: Int) -> CGRect? {
        let size = [0.5, 2.0 / 3, 1.0 / 3][step % 3]
        return switch action {
        case .leftHalf: CGRect(x: 0, y: 0, width: size, height: 1)
        case .rightHalf: CGRect(x: 1 - size, y: 0, width: size, height: 1)
        case .topHalf: CGRect(x: 0, y: 0, width: 1, height: size)
        case .bottomHalf: CGRect(x: 0, y: 1 - size, width: 1, height: size)
        default: nil
        }
    }

    /// Pushing a left half further left lands on the right half of the
    /// display over there, and from the last one comes around to the first.
    private static func neighbor(
        _ action: LayoutAction, of screen: WindowScreen, in screens: [WindowScreen]
    ) -> (WindowScreen, LayoutAction)? {
        let here = screen.frame
        func overlapsX(_ other: CGRect) -> Bool { other.minX < here.maxX && other.maxX > here.minX }
        func overlapsY(_ other: CGRect) -> Bool { other.minY < here.maxY && other.maxY > here.minY }
        let others = screens.filter { $0 != screen }
        switch action {
        case .leftHalf:
            let beside = others.filter { overlapsY($0.frame) }
            return (beside.filter { $0.frame.maxX <= here.minX + 1 }.max { $0.frame.maxX < $1.frame.maxX }
                ?? beside.max { $0.frame.maxX < $1.frame.maxX }).map { ($0, .rightHalf) }
        case .rightHalf:
            let beside = others.filter { overlapsY($0.frame) }
            return (beside.filter { $0.frame.minX >= here.maxX - 1 }.min { $0.frame.minX < $1.frame.minX }
                ?? beside.min { $0.frame.minX < $1.frame.minX }).map { ($0, .leftHalf) }
        case .topHalf:
            return others.filter { $0.frame.maxY <= here.minY + 1 && overlapsX($0.frame) }
                .max { $0.frame.maxY < $1.frame.maxY }.map { ($0, .bottomHalf) }
        case .bottomHalf:
            return others.filter { $0.frame.minY >= here.maxY - 1 && overlapsX($0.frame) }
                .min { $0.frame.minY < $1.frame.minY }.map { ($0, .topHalf) }
        default: return nil
        }
    }

    /// The same size in the same relative place, trimmed to fit.
    static func carry(_ frame: CGRect, from: CGRect, to: CGRect) -> CGRect {
        let size = CGSize(width: min(frame.width, to.width), height: min(frame.height, to.height))
        func along(_ origin: CGFloat, _ length: CGFloat, _ start: CGFloat, _ span: CGFloat) -> CGFloat {
            let room = span - length
            return room > 1 ? min(max((origin - start) / room, 0), 1) : 0.5
        }
        let x = along(frame.minX, frame.width, from.minX, from.width)
        let y = along(frame.minY, frame.height, from.minY, from.height)
        return CGRect(
            x: (to.minX + (to.width - size.width) * x).rounded(), y: (to.minY + (to.height - size.height) * y).rounded(),
            width: size.width, height: size.height
        )
    }
}

// MARK: - Snapping at the screen's edges

/// Sections along the top or bottom edge: the one under the pointer. Dragged
/// on to a middle one, it takes in the one it came from.
///
/// With `sixths`, dragging on from a corner gives the upper or lower half of
/// a third: a grid of six.
enum SnapTopEdge: String, CaseIterable, Sendable {
    case maximize, topHalf, thirds, fourths, sixths, off

    var columns: Int? { self == .thirds ? 3 : (self == .fourths ? 4 : nil) }
}

enum SnapBottomEdge: String, CaseIterable, Sendable {
    case off, bottomHalf, thirds, fourths, sixths

    var columns: Int? { self == .thirds || self == .sixths ? 3 : (self == .fourths ? 4 : nil) }
}

/// `halves` is the left or right half, and near a corner the top or bottom
/// one: the corners themselves are smaller then, as Rectangle has them.
enum SnapSideEdge: String, CaseIterable, Sendable { case half, halves, off }

struct SnapEdges: Equatable, Sendable {
    var top = SnapTopEdge.maximize
    var bottom = SnapBottomEdge.thirds
    var sides = SnapSideEdge.half
    var corners = true
}

enum SnapGeometry {
    static let reach: CGFloat = 12
    /// Points per second. An edge between two displays snaps only when the
    /// pointer slows down there, so windows can still cross it.
    static let crossingSpeed: CGFloat = 400
    /// With `SnapSideEdge.halves`: how far a corner reaches, and how far from
    /// it a side means the top or bottom half.
    static let tightCorner: CGFloat = 20
    static let shortSide: CGFloat = 145

    /// The display under the pointer, which stops exactly on the far edges:
    /// `contains` leaves those out.
    static func screen(at point: CGPoint, screens: [WindowScreen]) -> WindowScreen? {
        screens.first { $0.frame.insetBy(dx: -1, dy: -1).contains(point) && $0.frame.contains(CGPoint(
            x: min(point.x, $0.frame.maxX - 0.5), y: min(point.y, $0.frame.maxY - 0.5)
        )) }
    }

    /// `climbs`: the drag comes from below, on this very display. A display
    /// above doesn't stop the pointer at the top, so there the whole menu bar
    /// is the edge, at any speed.
    /// `previous` is the zone the same drag was just in. `swapsColumns` makes
    /// thirds of fourths and the other way around; asked only where that
    /// matters.
    static func zone(
        at point: CGPoint, screens: [WindowScreen], speed: CGFloat, edges: SnapEdges, climbs: Bool = false,
        after previous: LayoutAction? = nil, swapsColumns: @autoclosure () -> Bool = false
    ) -> LayoutAction? {
        guard let screen = screen(at: point, screens: screens) else { return nil }
        let frame = screen.frame
        let others = screens.filter { $0 != screen }.map(\.frame)
        func isOpen(_ probe: CGPoint) -> Bool { !others.contains { $0.contains(probe) } }

        let isSlow = speed < crossingSpeed
        let left = point.x - frame.minX <= reach && (isSlow || isOpen(CGPoint(x: frame.minX - 2, y: point.y)))
        let right = frame.maxX - point.x <= reach && (isSlow || isOpen(CGPoint(x: frame.maxX + 2, y: point.y)))
        let opensUp = isOpen(CGPoint(x: point.x, y: frame.minY - 2))
        let top = climbs && !opensUp ? point.y - frame.minY <= screen.topStrip : point.y - frame.minY <= reach && (isSlow || opensUp)
        let bottom = frame.maxY - point.y <= reach && (isSlow || isOpen(CGPoint(x: point.x, y: frame.maxY + 2)))
        guard left || right || top || bottom else { return nil }

        if edges.corners {
            let isTight = edges.sides == .halves
            let cornerX = isTight ? tightCorner : min(120, frame.width * 0.12)
            let cornerY = isTight ? tightCorner : min(120, frame.height * 0.12)
            let nearLeft = point.x - frame.minX <= cornerX, nearRight = frame.maxX - point.x <= cornerX
            let nearTop = point.y - frame.minY <= cornerY, nearBottom = frame.maxY - point.y <= cornerY
            if (left && nearTop) || (top && nearLeft) { return .topLeft }
            if (right && nearTop) || (top && nearRight) { return .topRight }
            if (left && nearBottom) || (bottom && nearLeft) { return .bottomLeft }
            if (right && nearBottom) || (bottom && nearRight) { return .bottomRight }
        }
        if left || right, edges.sides != .off {
            if edges.sides == .halves {
                let short = min(shortSide, frame.height / 4)
                if point.y - frame.minY <= short { return .topHalf }
                if frame.maxY - point.y <= short { return .bottomHalf }
            }
            return left ? .leftHalf : .rightHalf
        }
        let across = (point.x - frame.minX) / frame.width
        if top {
            switch edges.top {
            case .maximize: return .maximize
            case .topHalf: return .topHalf
            case .off: return nil
            case .sixths: return sixth(at: across, of: topSixths, corners: (.topLeft, .topRight), after: previous) ?? .maximize
            case .thirds, .fourths: return column(at: across, of: edges.top.columns ?? 3, after: previous, swaps: swapsColumns())
            }
        }
        guard bottom else { return nil }
        switch edges.bottom {
        case .off: return nil
        case .bottomHalf: return .bottomHalf
        case .sixths:
            if let sixth = sixth(at: across, of: bottomSixths, corners: (.bottomLeft, .bottomRight), after: previous) { return sixth }
            fallthrough
        case .thirds, .fourths: return column(at: across, of: edges.bottom.columns ?? 3, after: previous, swaps: swapsColumns())
        }
    }

    /// Against the top of a display with nothing above it there.
    static func pressesTop(_ point: CGPoint, screens: [WindowScreen]) -> Bool {
        screens.contains { screen in
            abs(point.y - screen.frame.minY) < 0.5 && screen.frame.minX...screen.frame.maxX ~= point.x
        } && !screens.contains { $0.frame.contains(CGPoint(x: point.x, y: point.y - 2)) }
    }

    private static func column(at across: CGFloat, of count: Int, after previous: LayoutAction?, swaps: Bool) -> LayoutAction {
        let count = swaps ? 7 - count : count
        switch min(max(Int(across * CGFloat(count)), 0), count - 1) {
        case 0: return count == 3 ? .leftThird : .firstFourth
        case count - 1: return count == 3 ? .rightThird : .lastFourth
        case 1 where count == 3:
            return switch previous {
            case .leftThird, .leftTwoThirds: .leftTwoThirds
            case .rightThird, .rightTwoThirds: .rightTwoThirds
            default: .centerThird
            }
        case 1:
            return switch previous {
            case .firstFourth, .firstThreeFourths: .firstThreeFourths
            case .thirdFourth, .lastThreeFourths, .centerHalf: .centerHalf
            default: .secondFourth
            }
        default:
            return switch previous {
            case .lastFourth, .lastThreeFourths: .lastThreeFourths
            case .secondFourth, .firstThreeFourths, .centerHalf: .centerHalf
            default: .thirdFourth
            }
        }
    }

    private static let topSixths: [LayoutAction] = [.topLeftSixth, .topCenterSixth, .topRightSixth]
    private static let bottomSixths: [LayoutAction] = [.bottomLeftSixth, .bottomCenterSixth, .bottomRightSixth]

    /// Only for a drag that came along the edge from one of its corners.
    private static func sixth(
        at across: CGFloat, of row: [LayoutAction], corners: (LayoutAction, LayoutAction), after previous: LayoutAction?
    ) -> LayoutAction? {
        guard let previous, previous == corners.0 || previous == corners.1 || row.contains(previous) else { return nil }
        return row[min(max(Int(across * 3), 0), 2)]
    }

    enum Drag: Equatable { case waiting, moving, unrelated }

    /// Whether the press that started at `start` is moving the window, or is
    /// a resize, a text selection or anything else inside it.
    static func drag(from start: CGRect, now: CGRect) -> Drag {
        if abs(now.width - start.width) > 1 || abs(now.height - start.height) > 1 { return .unrelated }
        return hypot(now.minX - start.minX, now.minY - start.minY) > 1 ? .moving : .waiting
    }

    /// The old size again, for a window pulled out of its place, keeping the
    /// pointer at the same relative spot of the title bar.
    static func pulledOut(_ frame: CGRect, size: CGSize, pointer: CGPoint) -> CGRect {
        let across = frame.width > 1 ? min(max((pointer.x - frame.minX) / frame.width, 0.05), 0.95) : 0.5
        return CGRect(x: (pointer.x - size.width * across).rounded(), y: frame.minY, width: size.width, height: size.height)
    }
}

extension WindowScreen {
    /// The menu bar, or as much as any edge has without one.
    var topStrip: CGFloat { max(SnapGeometry.reach, visibleFrame.minY - frame.minY) }
}

/// A drag up to the top of a display that has another one above it. The
/// pointer goes a little too far there, and still means that top.
struct SnapClimb: Sendable {
    static let overshoot: CGFloat = 40
    /// The display the drag is at home on: below its menu bar at some time.
    private var home: WindowScreen?

    init(from point: CGPoint? = nil, screens: [WindowScreen] = []) {
        home = point.flatMap { SnapGeometry.screen(at: $0, screens: screens) }
    }

    /// Where the pointer counts as being, and whether it came from below.
    mutating func follow(_ point: CGPoint, screens: [WindowScreen]) -> (point: CGPoint, climbs: Bool) {
        guard let screen = SnapGeometry.screen(at: point, screens: screens) else { return (point, false) }
        if screen == home { return (point, true) }
        if let home, home.frame.minX..<home.frame.maxX ~= point.x, 0...Self.overshoot ~= home.frame.minY - point.y {
            return (CGPoint(x: point.x, y: home.frame.minY), true)
        }
        // Down from the display above, the menu bar is only on the way.
        if home == nil || point.y - screen.frame.minY > screen.topStrip { home = screen }
        return (point, false)
    }
}

/// The pointer's speed over its last few positions.
struct PointerSpeed: Sendable {
    private var samples: [(point: CGPoint, time: TimeInterval)] = []

    mutating func add(_ point: CGPoint, at time: TimeInterval) -> CGFloat {
        samples.append((point, time))
        samples.removeAll { time - $0.time > 0.1 }
        guard let first = samples.first, time - first.time > 0.001 else { return .greatestFiniteMagnitude }
        return point.distance(to: first.point) / (time - first.time)
    }
}

// MARK: - Moving and resizing with a modifier

enum GestureModifiers: String, CaseIterable, Sendable {
    case controlCommand, optionCommand, controlOption

    var flags: CGEventFlags {
        switch self {
        case .controlCommand: [.maskControl, .maskCommand]
        case .optionCommand: [.maskAlternate, .maskCommand]
        case .controlOption: [.maskControl, .maskAlternate]
        }
    }

    var symbols: String {
        switch self {
        case .controlCommand: "⌃⌘"
        case .optionCommand: "⌥⌘"
        case .controlOption: "⌃⌥"
        }
    }
}

enum WindowGesture: Equatable, Sendable {
    case move
    /// Which edges follow the pointer: -1 left/top, 1 right/bottom, 0 neither.
    case resize(x: Int, y: Int)

    /// The third of the window the press is in picks the edges; the middle
    /// takes the nearest corner.
    static func resize(at point: CGPoint, in frame: CGRect) -> WindowGesture {
        func third(_ value: CGFloat, _ start: CGFloat, _ length: CGFloat) -> Int {
            let across = length > 0 ? (value - start) / length : 0.5
            return across < 1.0 / 3 ? -1 : (across > 2.0 / 3 ? 1 : 0)
        }
        let x = third(point.x, frame.minX, frame.width), y = third(point.y, frame.minY, frame.height)
        guard x == 0, y == 0 else { return .resize(x: x, y: y) }
        return .resize(x: point.x < frame.midX ? -1 : 1, y: point.y < frame.midY ? -1 : 1)
    }

    static let smallest = CGSize(width: 120, height: 80)

    func frame(from original: CGRect, by delta: CGPoint) -> CGRect {
        switch self {
        case .move: return original.offsetBy(dx: delta.x, dy: delta.y)
        case .resize(let x, let y):
            let width = max(Self.smallest.width, original.width + CGFloat(x) * delta.x)
            let height = max(Self.smallest.height, original.height + CGFloat(y) * delta.y)
            return CGRect(
                x: x < 0 ? original.maxX - width : original.minX, y: y < 0 ? original.maxY - height : original.minY,
                width: width, height: height
            )
        }
    }
}
