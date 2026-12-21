import AppKit
import Carbon.HIToolbox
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
