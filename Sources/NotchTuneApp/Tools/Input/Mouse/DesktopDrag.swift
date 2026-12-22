// Ported from Vorssaint (Sources/Vorssaint/Services/MouseButtons/
// MouseSpacesGestureSupport.swift, Switcher/SpaceWindowBridge.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import CoreGraphics
import Foundation

/// Hold a button and drag: sideways moves between spaces, up opens Mission
/// Control, down shows the app's windows.
struct DesktopDrag: Equatable, Sendable {
    enum Action: Equatable, Sendable, CaseIterable { case spaceLeft, spaceRight, missionControl, appWindows }

    /// Far enough that a nudge never moves the desktop, short enough to
    /// cross two spaces in one stroke. In points.
    static let sidewaysStep: CGFloat = 220
    /// Shorter: it fires once, and a mouse has less room upwards.
    static let verticalStep: CGFloat = 150
    /// macOS drops a space change posted during the slide of the last one.
    static let cooldown: TimeInterval = 0.35

    private enum Axis { case horizontal, vertical }

    private var axis: Axis?
    /// Once a press has done something its release belongs to the drag; one
    /// that never did is still a click.
    private(set) var hasFired = false
    private var last: CGPoint
    private var travel = CGVector.zero
    private var firedAt: TimeInterval?

    init(from point: CGPoint) { last = point }

    /// `point` is in the window server's space: a smaller y is up.
    mutating func move(to point: CGPoint, at now: TimeInterval) -> Action? {
        guard point.x.isFinite, point.y.isFinite else { return nil }
        travel.dx += point.x - last.x
        travel.dy += point.y - last.y
        last = point

        // The first axis to fire keeps the press, so a wandering drag can't
        // change space and open Mission Control at once.
        guard let axis = axis ?? firstAxis() else { return nil }
        self.axis = axis
        switch axis {
        case .vertical:
            // Asking twice would close it again.
            guard !hasFired else { return nil }
            hasFired = true
            return travel.dy < 0 ? .missionControl : .appWindows
        case .horizontal:
            if let firedAt, now - firedAt < Self.cooldown {
                // One step at most is kept, so a flick doesn't go on moving
                // after the hand has stopped.
                travel.dx = min(max(travel.dx, -Self.sidewaysStep), Self.sidewaysStep)
                return nil
            }
            guard abs(travel.dx) >= Self.sidewaysStep else { return nil }
            let goesLeft = travel.dx < 0
            travel.dx += goesLeft ? Self.sidewaysStep : -Self.sidewaysStep
            firedAt = now
            hasFired = true
            return goesLeft ? .spaceLeft : .spaceRight
        }
    }

    private func firstAxis() -> Axis? {
        let horizontal = abs(travel.dx) / Self.sidewaysStep, vertical = abs(travel.dy) / Self.verticalStep
        if horizontal >= 1, horizontal >= vertical { return .horizontal }
        return vertical >= 1 ? .vertical : nil
    }

    /// The desktop follows the hand, as it does on a trackpad.
    static func action(_ action: Action, movesDesktop: Bool) -> Action {
        guard movesDesktop else { return action }
        return switch action {
        case .spaceLeft: .spaceRight
        case .spaceRight: .spaceLeft
        default: action
        }
    }
}

/// The user's own keyboard shortcuts for Spaces and Mission Control. macOS
/// refuses made-up trackpad gestures, but takes the keys it has registered.
enum DesktopShortcuts {
    struct Keys: Equatable, Sendable {
        var keyCode: CGKeyCode
        var flags: CGEventFlags
    }

    private typealias ValueFunction = @convention(c) (
        Int32, UnsafeMutablePointer<UInt32>, UnsafeMutablePointer<UInt32>, UnsafeMutablePointer<UInt32>
    ) -> CGError
    private typealias EnabledFunction = @convention(c) (Int32) -> Bool

    private static func symbol<T>(_ name: String, as type: T.Type) -> T? {
        dlsym(UnsafeMutableRawPointer(bitPattern: -2) /* RTLD_DEFAULT */, name).map { unsafeBitCast($0, to: type) }
    }

    private static let value = symbol("CGSGetSymbolicHotKeyValue", as: ValueFunction.self)
    private static let isEnabled = symbol("CGSIsSymbolicHotKeyEnabled", as: EnabledFunction.self)

    /// Nil when that shortcut is off in System Settings.
    static func keys(for action: DesktopDrag.Action) -> Keys? {
        let id: Int32 = switch action {
        case .spaceLeft: 79
        case .spaceRight: 81
        case .missionControl: 32
        case .appWindows: 33
        }
        guard let value, let isEnabled, isEnabled(id) else { return nil }
        var options: UInt32 = 0, keyCode: UInt32 = 0, modifiers: UInt32 = 0
        guard value(id, &options, &keyCode, &modifiers) == .success, keyCode != 0, keyCode < 0xFFFF else { return nil }
        return Keys(keyCode: CGKeyCode(keyCode), flags: flags(modifiers))
    }

    /// The function bit matters: the keys only count if they match exactly,
    /// and arrow keys carry it.
    static func flags(_ modifiers: UInt32) -> CGEventFlags {
        CGEventFlags(rawValue: UInt64(modifiers)).intersection(
            [.maskShift, .maskControl, .maskAlternate, .maskCommand, .maskSecondaryFn])
    }

    static func press(_ action: DesktopDrag.Action, _ system: InputSystem) {
        guard let keys = system.desktopKeys(action) else { return }
        KeyPress.post(keys.keyCode, keys.flags, to: .hardware, system)
    }
}
