// Ported from Vorssaint (Services/Switcher/AppSwitcher.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import Foundation

/// macOS's own keyboard shortcuts, which can only be switched off through a
/// call it doesn't document. Without it, ⌘Tab isn't offered.
struct SystemShortcuts: Sendable {
    var canChange: @Sendable () -> Bool
    var isOn: @Sendable (Int32) -> Bool
    var set: @Sendable (Int32, Bool) -> Bool

    static let live = SystemShortcuts(
        canChange: { WindowPrivate.canChangeSystemShortcuts }, isOn: { WindowPrivate.isSystemShortcutOn($0) },
        set: { WindowPrivate.setSystemShortcut($0, on: $1) }
    )
}

/// Holds ⌘Tab and ⇧⌘Tab away from the macOS app switcher. The change lasts
/// until logout even if NotchTune crashes, so what was taken is written down
/// before it's taken and given back at the next start.
@MainActor
final class CommandTabTakeover {
    static let ids: [Int32] = [1, 2]

    private let shortcuts: SystemShortcuts
    private let defaults: () -> UserDefaults
    private let key = ToolFeatureID.appSwitcher.defaultsPrefix + "takenShortcuts"

    init(_ shortcuts: SystemShortcuts, defaults: @escaping () -> UserDefaults) {
        self.shortcuts = shortcuts
        self.defaults = defaults
    }

    var isAvailable: Bool { shortcuts.canChange() }
    private(set) var isActive = false

    private var taken: [Int32] {
        (defaults().array(forKey: key) as? [NSNumber] ?? []).map(\.int32Value).filter(Self.ids.contains)
    }

    @discardableResult
    func take() -> Bool {
        guard !isActive else { return true }
        guard isAvailable else { return false }
        // Only what was on is taken, so only that is given back.
        let mine = Set(taken).union(Self.ids.filter(shortcuts.isOn)).sorted()
        defaults().set(mine.map(Int.init), forKey: key)
        isActive = mine.map { shortcuts.set($0, false) }.allSatisfy { $0 }
        if !isActive { giveBack() }
        return isActive
    }

    /// Also puts right what an earlier crash left behind.
    func giveBack() {
        isActive = false
        let mine = taken
        guard !mine.isEmpty, mine.map({ shortcuts.set($0, true) }).allSatisfy({ $0 }) else { return }
        defaults().removeObject(forKey: key)
    }
}
