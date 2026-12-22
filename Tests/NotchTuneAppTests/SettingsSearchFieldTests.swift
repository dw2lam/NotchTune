import AppKit
import SwiftUI
import Testing
@testable import NotchTuneApp

/// The search field at the top of the Settings sidebar, in a window parked
/// off every screen: ⌘F goes to it, typing fills the query, Escape clears it.
@MainActor
struct SettingsSearchFieldTests {
    /// On its own, since other tests switch the pages of every open
    /// `SettingsView`, and that ends a search.
    @Observable final class Search {
        var query = ""
        /// The query as last drawn.
        @ObservationIgnored var drawn = ""
    }

    private struct Host: View {
        @Bindable var search: Search
        var body: some View {
            SettingsSearchField(query: $search.query)
                .frame(width: 200, height: 60)
                .onChange(of: search.query) { _, query in search.drawn = query }
        }
    }

    private func editableField(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable { return field }
        return view.subviews.lazy.compactMap { editableField(in: $0) }.first
    }

    private func until(_ condition: () -> Bool) async {
        for _ in 0..<100 where !condition() { try? await Task.sleep(for: .milliseconds(20)) }
    }

    @Test
    func commandFTypingAndEscape() async throws {
        let search = Search()
        let controller = NSHostingController(rootView: Host(search: search))
        let window = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: 200, height: 60),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        defer { window.close() }
        await until { editableField(in: controller.view) != nil }

        let field = try #require(editableField(in: controller.view))
        #expect(field.currentEditor() == nil)
        let commandF = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "f", charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3
        ))
        #expect(window.performKeyEquivalent(with: commandF))
        await until { field.currentEditor() != nil }
        let editor = try #require(field.currentEditor() as? NSTextView)

        editor.insertText("ocr", replacementRange: editor.selectedRange())
        // Drawn, not just set: a change undone within one frame never
        // reaches the field.
        await until { search.drawn == "ocr" }
        #expect(search.query == "ocr")

        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        await until { search.query.isEmpty && field.stringValue.isEmpty }
        #expect(search.query.isEmpty)
        #expect(field.stringValue.isEmpty)
    }
}
