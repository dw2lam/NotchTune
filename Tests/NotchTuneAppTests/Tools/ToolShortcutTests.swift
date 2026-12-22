import AppKit
import Carbon.HIToolbox
import SwiftUI
import Testing
@testable import NotchTuneApp

@MainActor
struct ToolShortcutTests {
    private let commandK = ToolShortcut(keyCode: UInt16(kVK_ANSI_K), modifiers: [.command, .control])

    /// A center that takes no real shortcut.
    private func center(accepts: Bool = true) -> ToolShortcutCenter {
        ToolShortcutCenter(registrar: .init(
            register: { _, number in accepts ? OpaquePointer(bitPattern: Int(number)) : nil },
            unregister: { _ in }
        ))
    }

    @Test
    func labelsAndUsability() {
        #expect(commandK.label.hasPrefix("⌃⌘"))
        #expect(ToolShortcut(keyCode: UInt16(kVK_LeftArrow), modifiers: [.option, .shift]).label == "⌥⇧←")
        #expect(commandK.isUsable)
        #expect(!ToolShortcut(keyCode: UInt16(kVK_ANSI_K), modifiers: [.shift]).isUsable)
        #expect(ToolShortcut(keyCode: UInt16(kVK_F5), modifiers: []).isUsable)
    }

    @Test
    func aShortcutFiresOnceSetAndNotAfterRemoval() {
        let center = center()
        var count = 0
        center.set("timers.new", commandK) { count += 1 }
        center.fire(number: 1)
        #expect(count == 1)
        center.removeAll(for: .timers)
        center.fire(number: 1)
        #expect(count == 1 && center.shortcut("timers.new") == nil)
    }

    @Test
    func twoFeaturesCantShareOne() {
        let center = center()
        center.set("timers.new", commandK) {}
        center.set("snippets.menu", commandK) {}
        #expect(center.conflicts == ["snippets.menu"])
        center.removeAll(for: .snippets)
        #expect(center.conflicts.isEmpty)
    }

    @Test
    func aRefusedShortcutIsAConflict() {
        let center = center(accepts: false)
        center.set("timers.new", commandK) {}
        #expect(center.conflicts == ["timers.new"])
    }

    @Test
    func aRefusedShortcutWorksOnceTheClashIsGone() {
        let center = center()
        var fired: [String] = []
        center.set("timers.new", commandK) { fired.append("timers") }
        center.set("snippets.menu", commandK) { fired.append("snippets") }
        center.set("notes.new", commandK) { fired.append("notes") }
        // Set again, as a feature does with every change: it keeps what it has.
        center.set("timers.new", commandK) { fired.append("timers") }
        #expect(center.conflicts == ["snippets.menu", "notes.new"])

        // Changed to another one: the first in line gets it.
        center.set("timers.new", ToolShortcut(keyCode: UInt16(kVK_F5), modifiers: [])) {}
        #expect(center.shortcut("snippets.menu") == commandK && center.conflicts == ["notes.new"])
        // Turned off: the next.
        center.removeAll(for: .snippets)
        #expect(center.shortcut("notes.new") == commandK && center.conflicts.isEmpty)
        (1...20).forEach { center.fire(number: $0) }
        #expect(fired == ["notes"])

        // Given up while refused: it doesn't come back.
        center.set("snippets.menu", commandK) {}
        center.set("snippets.menu", nil) {}
        center.remove("notes.new")
        #expect(center.shortcut("snippets.menu") == nil && center.conflicts.isEmpty)
    }

    /// Keys this app holds, as macOS would.
    @MainActor private final class Held {
        var numbers: Set<UInt32> = []
        lazy var center = ToolShortcutCenter(registrar: .init(
            register: { [unowned self] _, number in
                numbers.insert(number)
                return OpaquePointer(bitPattern: Int(number))
            },
            unregister: { [unowned self] in numbers.remove(UInt32(Int(bitPattern: $0))) }
        ))
    }

    @Test
    func shortcutsRestWhileOneIsRecorded() {
        let held = Held(), center = held.center
        center.set("timers.new", commandK) {}
        #expect(held.numbers.count == 1)

        var recorded: [ToolShortcut] = []
        center.record("snippets.menu") { recorded.append($0) }
        #expect(center.recording == "snippets.menu" && held.numbers.isEmpty, "the keys reach the recorder")
        // Turned on meanwhile: waits like the others.
        let f5 = ToolShortcut(keyCode: UInt16(kVK_F5), modifiers: [])
        center.set("notes.new", f5) {}
        #expect(held.numbers.isEmpty && center.shortcut("notes.new") == f5)

        center.recordKey(commandK)
        #expect(recorded == [commandK] && center.recording == nil)
        #expect(held.numbers.count == 2)
        center.set("snippets.menu", commandK) {}
        #expect(center.conflicts == ["snippets.menu"])
    }

    /// Another app's shortcut would run there and never reach the recorder.
    @Test
    func otherAppsShortcutsRestTooAndMacOSsOwnAreRefused() {
        var resting = 0
        let f5 = ToolShortcut(keyCode: UInt16(kVK_F5), modifiers: [])
        let center = ToolShortcutCenter(registrar: .init(
            register: { _, number in OpaquePointer(bitPattern: Int(number)) }, unregister: { _ in },
            isSystems: { $0 == f5 }, rest: { resting += 1; return { resting -= 1 } }
        ))
        var recorded: [ToolShortcut] = []
        center.record("a") { recorded.append($0) }
        center.record("b") { recorded.append($0) }
        #expect(resting == 1)
        center.recordKey(f5)
        #expect(center.refusedForSystem == f5 && center.recording == "b" && recorded.isEmpty)
        center.recordKey(commandK)
        #expect(recorded == [commandK] && center.refusedForSystem == nil && resting == 0)

        // Keys that are only pressed, not taken: any will do.
        let escape = ToolShortcut(keyCode: UInt16(kVK_Escape), modifiers: [])
        for key in [f5, escape, ToolShortcut(keyCode: UInt16(kVK_ANSI_K), modifiers: [])] {
            center.record("keys", anyKey: true) { recorded.append($0) }
            center.recordKey(key)
            #expect(recorded.last == key && center.recording == nil && resting == 0)
        }
    }

    @Test
    func readsMacOSsOwnShortcuts() {
        func one(_ key: Int, _ modifiers: Int, isOn: Bool = true) -> [String: Any] {
            [kHISymbolicHotKeyCode as String: key, kHISymbolicHotKeyModifiers as String: modifiers,
             kHISymbolicHotKeyEnabled as String: isOn]
        }
        let globe = 1 << 17
        let list = SystemShortcutList([
            one(kVK_Space, cmdKey), one(kVK_ANSI_4, cmdKey | shiftKey, isOn: false),
            one(kVK_LeftArrow, controlKey | globe), one(kVK_ANSI_F, controlKey | globe),
        ])
        func has(_ key: Int, _ modifiers: NSEvent.ModifierFlags) -> Bool {
            list.contains(ToolShortcut(keyCode: UInt16(key), modifiers: modifiers))
        }
        #expect(has(kVK_Space, .command) && has(kVK_LeftArrow, .control))
        #expect(!has(kVK_ANSI_4, [.command, .shift]), "turned off")
        #expect(!has(kVK_ANSI_F, .control), "that one needs 🌐 as well")
        // None of the suggested layouts is one of this Mac's.
        let current = SystemShortcutList.current()
        #expect(LayoutAction.allCases.compactMap(\.suggestedShortcut).filter(current.contains).isEmpty)
    }

    @MainActor @Observable fileprivate final class Saved { var shortcut: ToolShortcut? }

    /// The real row in a window of this process: a click, then a key.
    @Test
    func theRowRecordsWhatIsPressed() async throws {
        _ = NSApplication.shared
        struct Row: View {
            let saved: Saved
            var body: some View {
                ToolShortcutRow(title: "Maximize", name: "tests.row", shortcut: saved.shortcut) { saved.shortcut = $0 }
            }
        }
        let saved = Saved()
        let window = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: 500, height: 60), styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Row(saved: saved).frame(width: 500, height: 60))
        window.orderFrontRegardless()
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(200))
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try #require(NSEvent.mouseEvent(
                with: type, location: NSPoint(x: 470, y: 30), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            )))
        }
        await eventually { ToolShortcutCenter.shared.recording == "tests.row" }
        NSApp.sendEvent(try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.control, .option], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: UInt16(kVK_Return)
        )))
        #expect(saved.shortcut?.label == "⌃⌥↩" && ToolShortcutCenter.shared.recording == nil)
    }

    @Test
    func onlyOneRowRecordsAtATime() {
        let held = Held(), center = held.center
        center.set("timers.new", commandK) {}
        var recorded: [String] = []
        center.record("a") { _ in recorded.append("a") }
        center.record("b") { _ in recorded.append("b") }
        // The first row going away doesn't stop the second.
        center.stopRecording("a")
        #expect(center.recording == "b" && held.numbers.isEmpty)
        center.recordKey(commandK)
        center.recordKey(commandK)
        #expect(recorded == ["b"] && held.numbers.count == 1)
    }

    @Test
    func recordingEndsWithoutAKey() {
        let held = Held(), center = held.center
        center.set("timers.new", commandK) {}
        let ends: [() -> Void] = [
            { center.recordKey(ToolShortcut(keyCode: UInt16(kVK_Escape), modifiers: [])) },
            { center.stopRecording("snippets.menu") },
            // Settings closed or another window came forward; another app did.
            { NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: nil) },
            { NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: nil) },
        ]
        for end in ends {
            center.record("snippets.menu") { _ in Issue.record("nothing was recorded") }
            #expect(held.numbers.isEmpty)
            end()
            #expect(center.recording == nil && held.numbers.count == 1)
        }
    }

    @Test
    func clearingADefaultStaysCleared() {
        withScratchDefaults { defaults in
            #expect(ToolShortcutCenter.saved(.timers, "new", default: commandK, in: defaults) == commandK)
            ToolShortcutCenter.save(nil, .timers, "new", in: defaults)
            #expect(ToolShortcutCenter.saved(.timers, "new", default: commandK, in: defaults) == nil)
            ToolShortcutCenter.save(commandK, .timers, "new", in: defaults)
            #expect(ToolShortcutCenter.saved(.timers, "new", in: defaults) == commandK)
        }
    }

    @Test
    func anUntrustedTapDoesNotStart() {
        guard !AXIsProcessTrusted() else { return }
        let tap = ToolEventTap(events: [.scrollWheel]) { _, event in event }
        #expect(!tap.start())
        #expect(!tap.isRunning)
    }
}
