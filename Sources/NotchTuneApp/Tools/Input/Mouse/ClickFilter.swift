// Ported from Vorssaint (Sources/Vorssaint/Services/MouseClickDebounce/
// MouseClickDebounceSupport.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import Foundation

enum PressPhase: Equatable, Sendable { case down, drag, up }

/// Drops the extra clicks of a worn switch: a press that follows the last
/// release faster than a finger can. A dropped press takes its own release with
/// it, and its drags if the tap sees them; the release of a press that got
/// through always gets through.
struct ClickFilter {
    private struct Button {
        var isDown = false
        var isDropping = false
        var lastPress: UInt64 = 0
        var lastRelease: UInt64?
        var lastEvent: UInt64 = 0
    }

    private var buttons: [Button] = [Button(), Button(), Button()]

    /// Left, right and middle only. `isExcused` is asked only before a press
    /// would be dropped.
    mutating func drops(
        _ phase: PressPhase, _ button: Int64, at time: UInt64, window: UInt64, isExcused: () -> Bool
    ) -> Bool {
        guard let index = Int(exactly: button), buttons.indices.contains(index) else { return false }
        // Time running backwards means events went past unseen.
        if time < buttons[index].lastEvent { buttons[index] = Button() }
        buttons[index].lastEvent = time

        switch phase {
        case .down:
            // Contacts chattering within one press: its release is still to
            // come. Any later, that release went missing somewhere, and the
            // button must not stay dead for it.
            if buttons[index].isDown || buttons[index].isDropping {
                if time - buttons[index].lastPress < window { return true }
                buttons[index] = Button(lastEvent: time)
            }
            buttons[index].lastPress = time
            if let release = buttons[index].lastRelease, time >= release, time - release < window, !isExcused() {
                buttons[index].isDropping = true
                return true
            }
            buttons[index].isDown = true
            return false
        case .drag:
            return buttons[index].isDropping
        case .up:
            if buttons[index].isDropping {
                buttons[index].isDropping = false
                return true
            }
            // A release without its press lets go of something: never held back.
            if buttons[index].isDown {
                buttons[index].isDown = false
                buttons[index].lastRelease = time
            }
            return false
        }
    }

    mutating func reset() { buttons = [Button(), Button(), Button()] }
}
