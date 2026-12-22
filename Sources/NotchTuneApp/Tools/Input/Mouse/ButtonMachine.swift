// Ported from Vorssaint (Sources/Vorssaint/Services/MouseButtons/
// MouseButtonShortcutService.swift, MiddleClick/MiddleClickService.swift,
// MouseNavigation/MouseNavigationSupport.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import CoreGraphics
import Foundation

struct ButtonConfig: Equatable, Sendable {
    /// Nanoseconds; nil when the click filter is off.
    var clickWindow: UInt64?
    var middleClick = false
    var isThreeFingerDragOn = false
    var shortcuts: [Int64: ToolShortcut] = [:]
    var dragButton: Int64?
    var dragMovesDesktop = false
    var sideButtons = false
    /// Settings is waiting for an extra button to be pressed.
    var isCapturing = false
    /// Super Key adds its modifiers to clicks.
    var superKey = false

    var events: Set<CGEventType> {
        var events: Set<CGEventType> = []
        if superKey { events.formUnion([.leftMouseDown, .rightMouseDown, .otherMouseDown]) }
        if clickWindow != nil {
            events.formUnion([.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp])
        }
        if middleClick { events.formUnion([.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp]) }
        if !shortcuts.isEmpty || dragButton != nil || sideButtons || isCapturing {
            events.formUnion([.otherMouseDown, .otherMouseUp])
        }
        // Dragging sends an event for every move, so only what must follow
        // the pointer or change its button asks for them. Apps ignore the
        // drag of a press they never got.
        if middleClick { events.formUnion([.leftMouseDragged, .rightMouseDragged]) }
        if dragButton != nil { events.insert(.otherMouseDragged) }
        return events
    }
}

enum SideButton: Equatable, Sendable {
    case back, forward

    init?(_ button: Int64) {
        switch button {
        case MouseInput.back: self = .back
        case MouseInput.forward: self = .forward
        default: return nil
        }
    }
}

/// Decides what happens to each press, in this order: click filter, middle
/// click, then for the extra buttons a shortcut or drag, then Back and
/// Forward.
///
/// Drags and the release follow their press, whatever changes in between:
/// a press that went through always gets its release, a swallowed one never
/// leaks half a click. A release this has no record of goes through, because
/// a stray release is harmless and a missing one is not.
struct ButtonMachine {
    struct Event: Equatable {
        var phase: PressPhase
        var button: Int64
        var point: CGPoint = .zero
        /// Nanoseconds.
        var time: UInt64
    }

    /// What the machine may need to know, asked only when it matters.
    struct Surroundings {
        var isLeftAlone: () -> Bool = { false }
        var canNavigate: () -> Bool = { true }
        var fingers: () -> MiddleClick.Fingers = { MiddleClick.Fingers() }
    }

    enum Verdict: Equatable {
        case pass
        case swallow
        /// Goes on as the middle button.
        case middle
        /// The rest swallow the event and do something.
        case shortcut(ToolShortcut)
        /// Held back until it's clear whether it's a drag.
        case hold
        case drag(DesktopDrag.Action)
        case navigate(SideButton)
        case captured(Int64)
        /// It was only a click: put the held press back, then let this
        /// release through.
        case release
    }

    private enum Custody {
        case swallowed
        case mayDrag(DesktopDrag)
    }

    private var filter = ClickFilter()
    private var custody: [Int64: Custody] = [:]
    /// The button being passed on as the middle one, and since when.
    private var middle: (button: Int64, since: UInt64)?
    private var lastMiddle: UInt64?
    private var owesMiddleRelease = false

    /// The rest of some press is still ours to deal with.
    var isBusy: Bool { !custody.isEmpty || middle != nil }

    mutating func handle(_ event: Event, _ config: ButtonConfig, _ around: Surroundings) -> Verdict {
        if let window = config.clickWindow, filter.drops(
            event.phase, event.button, at: event.time, window: window, isExcused: around.isLeftAlone
        ) { return .swallow }
        return switch event.phase {
        case .down: press(event, config, around)
        case .drag: drag(event, config)
        case .up: release(event)
        }
    }

    private mutating func press(_ event: Event, _ config: ButtonConfig, _ around: Surroundings) -> Verdict {
        let button = event.button
        // A new press: the last one's release was lost.
        custody[button] = nil

        if button <= 1 {
            if let middle {
                // A second press while one is held is the trackpad's echo,
                // unless the held one's release went missing.
                let isLost = event.time < middle.since
                    || Self.seconds(event.time - middle.since) > MiddleClick.longestHold
                    || (!config.middleClick && button == middle.button)
                if isLost {
                    self.middle = nil
                    owesMiddleRelease = true
                } else if config.middleClick {
                    custody[button] = .swallowed
                    return .swallow
                }
            }
            guard config.middleClick, middle == nil else { return .pass }
            let since = lastMiddle.flatMap { event.time >= $0 ? Self.seconds(event.time - $0) : nil }
            let click = MiddleClick.click(around.fingers(), sinceLast: since, isThreeFingerDragOn: config.isThreeFingerDragOn)
            guard click != .native, !around.isLeftAlone() else { return .pass }
            if click == .drop {
                custody[button] = .swallowed
                return .swallow
            }
            middle = (button, event.time)
            return .middle
        }

        if config.isCapturing, MouseInput.canMap(button) {
            custody[button] = .swallowed
            return .captured(button)
        }
        let shortcut = config.shortcuts[button]
        let isDrag = shortcut == nil && button == config.dragButton
        let side = config.sideButtons ? SideButton(button) : nil
        guard shortcut != nil || isDrag || side != nil, !around.isLeftAlone() else { return .pass }
        if let shortcut {
            custody[button] = .swallowed
            return .shortcut(shortcut)
        }
        if isDrag {
            custody[button] = .mayDrag(DesktopDrag(from: event.point))
            return .hold
        }
        guard let side, around.canNavigate() else { return .pass }
        custody[button] = .swallowed
        return .navigate(side)
    }

    private mutating func drag(_ event: Event, _ config: ButtonConfig) -> Verdict {
        if middle?.button == event.button { return .middle }
        switch custody[event.button] {
        case nil: return .pass
        case .swallowed: return .swallow
        case var .mayDrag(drag):
            let action = drag.move(to: event.point, at: Self.seconds(event.time))
            custody[event.button] = .mayDrag(drag)
            return action.map { .drag(DesktopDrag.action($0, movesDesktop: config.dragMovesDesktop)) } ?? .swallow
        }
    }

    private mutating func release(_ event: Event) -> Verdict {
        if middle?.button == event.button {
            middle = nil
            lastMiddle = event.time
            return .middle
        }
        switch custody.removeValue(forKey: event.button) {
        case nil: return .pass
        case .swallowed: return .swallow
        case let .mayDrag(drag): return drag.hasFired ? .swallow : .release
        }
    }

    /// True once after a middle press whose own release never came: the app
    /// it went to still needs one.
    mutating func takeLostMiddle() -> Bool {
        defer { owesMiddleRelease = false }
        return owesMiddleRelease
    }

    /// Clicks made without the machine (a trackpad tap) have echoes too.
    mutating func madeMiddleClick(at time: UInt64) { lastMiddle = time }

    /// Events went past unseen. Keeps only what `isDown` says is still held;
    /// a press held back for a drag is given up. True if the middle button
    /// was left down and needs releasing.
    mutating func interrupted(at time: UInt64, isDown: (Int64) -> Bool) -> Bool {
        filter.reset()
        custody = custody.filter { isDown($0.key) }.mapValues { _ in .swallowed }
        guard middle != nil else { return false }
        middle = nil
        lastMiddle = time
        return true
    }

    /// Lets go of everything. True as for `interrupted`.
    mutating func reset() -> Bool {
        defer { self = ButtonMachine() }
        return middle != nil
    }

    static func seconds(_ nanoseconds: UInt64) -> TimeInterval { Double(nanoseconds) / 1_000_000_000 }
}
