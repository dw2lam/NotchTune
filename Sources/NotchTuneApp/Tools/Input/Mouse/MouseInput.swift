// Ported from Vorssaint (Sources/Vorssaint/Services/MouseButtons/
// MouseButtonShortcutSupport.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import Foundation

/// The mouse inputs that can be given something to do. macOS numbers buttons
/// from 0: left, right, middle, then the extra ones. A side wheel's two
/// directions get numbers no button has.
enum MouseInput {
    static let middle: Int64 = 2
    static let back: Int64 = 3
    static let forward: Int64 = 4
    static let extra: ClosedRange<Int64> = 3...31
    static let sideWheelLeft: Int64 = -2
    static let sideWheelRight: Int64 = -1

    /// The middle button keeps its own job; everything past it can have a
    /// shortcut.
    static func canMap(_ input: Int64) -> Bool {
        extra.contains(input) || input == sideWheelLeft || input == sideWheelRight
    }

    /// A drag needs something to hold.
    static func canDrag(_ input: Int64) -> Bool { input == middle || extra.contains(input) }

    static func name(_ input: Int64) -> String {
        switch input {
        case 0: "Left button"
        case 1: "Right button"
        case middle: "Middle button"
        case back: "Back button"
        case forward: "Forward button"
        case sideWheelLeft: "Side wheel left"
        case sideWheelRight: "Side wheel right"
        // Mouse software counts from 1.
        default: "Button \(input + 1)"
        }
    }
}
