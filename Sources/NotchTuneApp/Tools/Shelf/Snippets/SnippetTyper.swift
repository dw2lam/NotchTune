// Ported from Vorssaint (Sources/Vorssaint/Services/Snippets/TextSnippetService.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import Carbon.HIToolbox

/// The key listener's side of snippets: runs on the event tap's thread,
/// holds back the key that completes a trigger, and anything typed while
/// the text goes in.
final class SnippetTyper: @unchecked Sendable {
    /// The longest keys are held for, in case an expansion gets stuck.
    static let maxHold: TimeInterval = 2

    private let lock = NSLock()
    private var snippets: [Snippet] = []
    private var suspensions: Set<String> = []
    private var matcher = SnippetMatcher()
    private var expandingSince: Date?
    private var held: [CGEvent] = []
    /// How many of them were typed before the cursor went somewhere else.
    private var heldElsewhere = 0
    private let isSecureInput: @Sendable () -> Bool
    private let onMatch: @Sendable (SnippetMatcher.Match, CGKeyCode) -> Void

    init(
        isSecureInput: @escaping @Sendable () -> Bool,
        onMatch: @escaping @Sendable (SnippetMatcher.Match, CGKeyCode) -> Void
    ) {
        self.isSecureInput = isSecureInput
        self.onMatch = onMatch
    }

    func setSnippets(_ snippets: [Snippet]) {
        lock.withLock {
            self.snippets = snippets.filter { $0.isOn && !$0.trigger.isEmpty }
            matcher.reset()
        }
    }

    /// An excluded app, one of NotchTune's own windows, or an input method
    /// that composes characters.
    func setSuspended(_ isSuspended: Bool, for reason: String) {
        lock.withLock {
            if isSuspended { suspensions.insert(reason) } else { suspensions.remove(reason) }
            matcher.reset()
            heldElsewhere = held.count
        }
    }

    var isSuspended: Bool { lock.withLock { !suspensions.isEmpty } }

    /// The cursor is somewhere else now.
    func reset() {
        lock.withLock {
            matcher.reset()
            heldElsewhere = held.count
        }
    }

    private static let editingKeys: Set<Int> = [
        kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow, kVK_Escape, kVK_Home, kVK_End, kVK_PageUp,
        kVK_PageDown, kVK_ForwardDelete, kVK_Help,
    ]

    func handle(_ type: CGEventType, _ event: CGEvent) -> CGEvent? {
        guard type == .keyDown else {
            reset()
            return event
        }
        // A password field: nothing typed there is even looked at.
        guard !isSecureInput() else {
            reset()
            return event
        }
        switch lock.withLock({ decide(event) }) {
        case .pass: return event
        case .hold: return nil
        case let .expand(match, key):
            onMatch(match, key)
            return nil
        }
    }

    private enum Decision {
        case pass, hold
        case expand(SnippetMatcher.Match, CGKeyCode)
    }

    /// With the lock held.
    private func decide(_ event: CGEvent) -> Decision {
        if let since = expandingSince {
            if Date().timeIntervalSince(since) < Self.maxHold, held.count < 64, let copy = event.copy() {
                held.append(copy)
                return .hold
            }
            expandingSince = nil
        }
        guard suspensions.isEmpty, !snippets.isEmpty else { return .pass }
        let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags
        if flags.contains(.maskCommand) || flags.contains(.maskControl) || Self.editingKeys.contains(keyCode) {
            matcher.reset()
            return .pass
        }
        if keyCode == kVK_Delete {
            if flags.contains(.maskAlternate) { matcher.reset() } else { matcher.deleteBackward() }
            return .pass
        }
        guard let match = matcher.type(Self.characters(event), in: snippets) else { return .pass }
        expandingSince = Date()
        return .expand(match, CGKeyCode(keyCode))
    }

    /// The text is in: hands back what was typed meanwhile. When the user
    /// left for another app instead, what was meant for the first one is
    /// left out.
    func finished(hasLeft: Bool = false) -> [CGEvent] {
        lock.withLock {
            defer {
                held = []
                heldElsewhere = 0
                expandingSince = nil
            }
            return hasLeft ? Array(held.dropFirst(heldElsewhere)) : held
        }
    }

    private static func characters(_ event: CGEvent) -> String {
        var length = 0
        var units = [UniChar](repeating: 0, count: 8)
        event.keyboardGetUnicodeString(maxStringLength: units.count, actualStringLength: &length, unicodeString: &units)
        return String(utf16CodeUnits: units, count: min(length, units.count))
    }
}

/// Types or pastes a snippet's text where the cursor is.
@MainActor
final class SnippetInserter {
    /// Longer text, or more than one line, is pasted: typing a Return could
    /// send a message half way through.
    nonisolated static let maxTyped = 200
    nonisolated static let maxCursorSteps = 2000

    private let services: ShelfServices
    /// Something is selected, such as a browser's completed address, which
    /// the first ⌫ removes on its own.
    private let hasSelection: @Sendable () -> Bool

    init(services: ShelfServices, hasSelection: @escaping @Sendable () -> Bool = SnippetInserter.focusHasSelection) {
        self.services = services
        self.hasSelection = hasSelection
    }

    func fill(_ snippet: Snippet) async -> SnippetTemplate.Result {
        var values = SnippetTemplate.Values()
        if SnippetTemplate.usesClipboard(snippet.text) {
            values.clipboard = await services.board.read { board in
                PasteboardMark.isSecret(board.allTypeNames) ? "" : board.string(forType: .string) ?? ""
            }
        }
        return SnippetTemplate.fill(snippet.text, values)
    }

    /// False when the user left `target` first. Nothing is typed then, nor
    /// is the trigger removed.
    @discardableResult
    func insert(
        _ snippet: Snippet, replacing typed: Int = 0, thenPressing key: CGKeyCode? = nil, into target: ShelfServices.Target
    ) async -> Bool {
        let result = await fill(snippet)
        let services = services
        let keyboard = services.keyboard
        let hasSelection = hasSelection
        var isRemoved = false
        /// Takes the trigger out, at the last moment.
        func makeRoom() async -> Bool {
            guard typed > 0 else { return services.isStillIn(target) }
            let extra = await Task.detached(priority: .userInitiated) { hasSelection() ? 1 : 0 }.value
            guard services.isStillIn(target) else { return false }
            isRemoved = true
            await Task.detached(priority: .userInitiated) {
                for _ in 0..<(typed + extra) {
                    keyboard.press(CGKeyCode(kVK_Delete), [])
                    usleep(1200)
                }
            }.value
            return services.isStillIn(target)
        }
        let isPasted = result.text.count > Self.maxTyped || result.text.contains(where: \.isNewline)
        if isPasted {
            let outcome = await services.paster.paste(result.text, ifStill: makeRoom)
            guard outcome != .leftApp, services.isStillIn(target) else { return false }
            guard outcome == .pasted else {
                // Nothing came in its place, so the trigger stays as it was typed.
                if typed > 0 {
                    let missing = isRemoved ? snippet.trigger : String(snippet.trigger.dropFirst(typed))
                    if !missing.isEmpty { keyboard.type(missing) }
                    if let key { keyboard.press(key, []) }
                }
                return true
            }
        } else {
            guard await makeRoom() else { return false }
            if !result.text.isEmpty { keyboard.type(result.text) }
        }
        if result.charactersAfterCursor > 0 {
            // A paste lands when the app gets round to it.
            if isPasted { try? await Task.sleep(for: .milliseconds(160)) }
            guard services.isStillIn(target) else { return false }
            await Task.detached(priority: .userInitiated) {
                for _ in 0..<min(result.charactersAfterCursor, Self.maxCursorSteps) {
                    keyboard.press(CGKeyCode(kVK_LeftArrow), [])
                    usleep(600)
                }
            }.value
        } else if let key, !snippet.text.contains(SnippetTemplate.cursor) {
            if isPasted { try? await Task.sleep(for: .milliseconds(160)) }
            guard services.isStillIn(target) else { return false }
            keyboard.press(key, [])
        }
        return true
    }

    nonisolated static func focusHasSelection() -> Bool {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.2)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID()
        else { return false }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            focused as! AXUIElement, kAXSelectedTextRangeAttribute as CFString, &value
        ) == .success, let value, CFGetTypeID(value) == AXValueGetTypeID() else { return false }
        var range = CFRange()
        return AXValueGetValue(value as! AXValue, .cfRange, &range) && range.length > 0
    }
}
