// Ported from Vorssaint (Sources/Vorssaint/Core/GlobalShortcut.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import Carbon.HIToolbox

/// Presses keys on the user's behalf.
enum KeyPress {
    static let escape = CGKeyCode(kVK_Escape)

    /// Down and up, with exactly these modifiers. No character is set:
    /// a forced one stops menus from recognising the shortcut.
    static func post(_ keyCode: CGKeyCode, _ flags: CGEventFlags, to target: InputPostTarget, _ system: InputSystem) {
        let source = CGEventSource(stateID: .hidSystemState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
        else { return }
        down.flags = flags
        up.flags = flags
        system.post(down, target)
        system.post(up, target)
    }

    static func post(_ shortcut: ToolShortcut, _ system: InputSystem) {
        post(CGKeyCode(shortcut.keyCode), flags(shortcut), to: .hardware, system)
    }

    /// The flags a finger pressing it would produce.
    static func flags(_ shortcut: ToolShortcut) -> CGEventFlags {
        var flags = CGEventFlags(rawValue: UInt64(shortcut.modifiers)).intersection(HoldKey.allFlags)
        let key = Int(shortcut.keyCode)
        if functionKeys.contains(key) { flags.insert(.maskSecondaryFn) }
        if keypadKeys.contains(key) { flags.insert(.maskNumericPad) }
        return flags
    }

    private static let arrows: Set<Int> = [kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow]

    private static let functionKeys: Set<Int> = arrows.union([
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12, kVK_F13,
        kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20, kVK_Help, kVK_Home, kVK_End, kVK_PageUp,
        kVK_PageDown, kVK_ForwardDelete,
    ])

    private static let keypadKeys: Set<Int> = arrows.union([
        kVK_ANSI_Keypad0, kVK_ANSI_Keypad1, kVK_ANSI_Keypad2, kVK_ANSI_Keypad3, kVK_ANSI_Keypad4, kVK_ANSI_Keypad5,
        kVK_ANSI_Keypad6, kVK_ANSI_Keypad7, kVK_ANSI_Keypad8, kVK_ANSI_Keypad9, kVK_ANSI_KeypadClear,
        kVK_ANSI_KeypadDecimal, kVK_ANSI_KeypadDivide, kVK_ANSI_KeypadEnter, kVK_ANSI_KeypadEquals,
        kVK_ANSI_KeypadMinus, kVK_ANSI_KeypadMultiply, kVK_ANSI_KeypadPlus,
    ])
}
