// Ported from Vorssaint (Sources/Vorssaint/Services/TransientPaste.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import Carbon.HIToolbox

/// The keys NotchTune presses for the user. Tests replace it, so nothing is
/// really typed.
struct ShelfKeyboard: Sendable {
    /// Whether macOS lets NotchTune control this app: the user may have
    /// allowed only some. Never asks.
    var canReach: @Sendable (pid_t) -> Bool
    /// ⌘⌥⌃⇧ are still held from the shortcut that started this.
    var hasModifiersDown: @Sendable () -> Bool
    var press: @Sendable (_ keyCode: CGKeyCode, _ flags: CGEventFlags) -> Void
    /// Types a few characters, whatever the keyboard layout.
    var type: @Sendable (_ text: String) -> Void
    /// A password field has the keyboard.
    var isSecureInput: @Sendable () -> Bool = { IsSecureEventInputEnabled() }

    static let system = ShelfKeyboard(
        canReach: { process in
            let app = AXUIElementCreateApplication(process)
            AXUIElementSetMessagingTimeout(app, 0.25)
            var role: CFTypeRef?
            // Any other answer, or none, says nothing about permission.
            return AXUIElementCopyAttributeValue(app, kAXRoleAttribute as CFString, &role) != .apiDisabled
        },
        hasModifiersDown: {
            !CGEventSource.flagsState(.combinedSessionState)
                .isDisjoint(with: [.maskCommand, .maskAlternate, .maskControl, .maskShift])
        },
        press: { keyCode, flags in
            for isDown in [true, false] {
                guard let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: isDown) else { continue }
                event.flags = flags
                post(event)
            }
        },
        type: { text in
            for chunk in chunks(of: text) {
                for isDown in [true, false] {
                    guard let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: isDown) else { continue }
                    event.flags = []
                    event.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                    post(event)
                }
            }
        }
    )

    private static var source: CGEventSource? { CGEventSource(stateID: .privateState) }

    private static func post(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: ToolEventTap.ownEventMark)
        event.post(tap: .cgSessionEventTap)
    }

    /// One event carries at most 20 UTF-16 units; a character is never cut
    /// in two.
    static func chunks(of text: String, limit: Int = 20) -> [[UniChar]] {
        var result: [[UniChar]] = []
        var current: [UniChar] = []
        for character in text {
            let units = Array(String(character).utf16)
            if current.count + units.count > limit, !current.isEmpty {
                result.append(current)
                current = []
            }
            if units.count <= limit {
                current += units
            } else {
                // A very long emoji sequence: split between its scalars.
                for scalar in character.unicodeScalars {
                    let part = Array(String(scalar).utf16)
                    if current.count + part.count > limit {
                        result.append(current)
                        current = []
                    }
                    current += part
                }
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    /// The key that types `letter` while ⌘ is held on the current layout, so
    /// ⌘V is ⌘V on Dvorak too.
    @MainActor
    static func keyCode(typing letter: Character, fallback: Int) -> CGKeyCode {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return CGKeyCode(fallback) }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        let wanted = String(letter).lowercased()
        // The usual key first: on most layouts it's the answer.
        for keyCode in [UInt16(fallback)] + (0..<127).map(UInt16.init) {
            var dead: UInt32 = 0, length = 0
            var characters = [UniChar](repeating: 0, count: 4)
            let status = data.withUnsafeBytes { raw in
                UCKeyTranslate(
                    raw.bindMemory(to: UCKeyboardLayout.self).baseAddress, keyCode, UInt16(kUCKeyActionDown),
                    UInt32((cmdKey >> 8) & 0xFF), UInt32(LMGetKbdType()),
                    OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, 4, &length, &characters
                )
            }
            if status == noErr, length > 0,
               String(utf16CodeUnits: characters, count: length).lowercased() == wanted {
                return CGKeyCode(keyCode)
            }
        }
        return CGKeyCode(fallback)
    }
}

/// Pastes text through the clipboard and puts back what was there, with
/// every type it had.
@MainActor
final class TransientPaster {
    enum Outcome: Equatable {
        case pasted
        /// NotchTune may not control the app in front.
        case notAllowed
        /// Something else was copied meanwhile; it was left alone.
        case interrupted
        /// The user went somewhere else before the text could go in.
        case leftApp
        /// Too much on the clipboard to set aside.
        case tooLarge
    }

    private struct Pending {
        let original: PasteboardSnapshot
        let count: Int
        var task: Task<Void, Never>?
    }

    private let board: ShelfPasteboard
    private let keyboard: ShelfKeyboard
    private let isAllowed: @MainActor () async -> Bool
    /// How long the app in front has to read the paste.
    private let holdTime: Duration
    private let settleTime: Duration
    private var pending: Pending?
    /// What was copied a moment ago has to be noticed first: afterwards the
    /// clipboard looks like NotchTune's own doing.
    var beforePaste: @MainActor () async -> Void = {}

    init(
        board: ShelfPasteboard, keyboard: ShelfKeyboard, isAllowed: @escaping @MainActor () async -> Bool = { true },
        holdTime: Duration = .milliseconds(500), settleTime: Duration = .milliseconds(60)
    ) {
        self.board = board
        self.keyboard = keyboard
        self.isAllowed = isAllowed
        self.holdTime = holdTime
        self.settleTime = settleTime
    }

    var isHoldingContents: Bool { pending != nil }

    /// `isStillThere` is asked last, right before ⌘V.
    func paste(_ text: String, ifStill isStillThere: @MainActor () async -> Bool = { true }) async -> Outcome {
        guard await isAllowed() else { return .notAllowed }
        await beforePaste()
        // Two pastes in a row share the first one's originals.
        let original: PasteboardSnapshot
        let expected: Int
        if let pending, pending.count == board.changeCount {
            pending.task?.cancel()
            original = pending.original
            expected = pending.count
        } else {
            pending = nil
            guard let snapshot = await board.read({ $0.snapshot() }) else { return .tooLarge }
            original = snapshot
            expected = snapshot.changeCount
        }
        guard let count = await board.write(as: .transient, ifStill: expected, { board in
            let item = NSPasteboardItem()
            item.setString(text, forType: .string)
            // Asks other clipboard managers to look away too.
            item.setString("", forType: .init(PasteboardMark.transient))
            item.setString("", forType: .init(PasteboardMark.autoGenerated))
            board.writeObjects([item])
        }) else {
            pending = nil
            return .interrupted
        }
        pending = Pending(original: original, count: count)
        await Self.waitForModifiers(keyboard)
        try? await Task.sleep(for: settleTime)
        guard board.changeCount == count else {
            forget(count)
            return .interrupted
        }
        let isThere = await isStillThere()
        guard board.changeCount == count else {
            forget(count)
            return isThere ? .interrupted : .leftApp
        }
        guard isThere else {
            await restore()
            return .leftApp
        }
        keyboard.press(ShelfKeyboard.keyCode(typing: "v", fallback: kVK_ANSI_V), .maskCommand)
        pending?.task = Task { [weak self, holdTime] in
            try? await Task.sleep(for: holdTime)
            guard !Task.isCancelled else { return }
            await self?.restore()
        }
        return .pasted
    }

    /// Unless another paste has taken over the originals.
    private func forget(_ count: Int) {
        if pending?.count == count { pending = nil }
    }

    /// Puts the originals back now, for tests and for turning a feature off.
    func finish() async {
        pending?.task?.cancel()
        await restore()
    }

    func restoreBeforeQuitting() {
        guard let pending else { return }
        pending.task?.cancel()
        self.pending = nil
        let original = pending.original
        board.writeBeforeReturning(as: .restored, ifStill: pending.count) { $0.put(original) }
    }

    private func restore() async {
        guard let pending else { return }
        let original = pending.original
        await board.write(as: .restored, ifStill: pending.count) { $0.put(original) }
        if self.pending?.count == pending.count { self.pending = nil }
    }

    /// ⌘V typed while ⌥ is still down is a different shortcut.
    static func waitForModifiers(_ keyboard: ShelfKeyboard) async {
        for _ in 0..<100 where keyboard.hasModifiersDown() {
            try? await Task.sleep(for: .milliseconds(15))
        }
    }
}
