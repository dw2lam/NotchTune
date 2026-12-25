import AppKit
import SwiftUI
import Testing
@testable import NotchTuneApp

/// A Settings row that opens to its options, clicked with events sent
/// straight to an offscreen window: nothing appears on screen.
@MainActor
@Suite(.serialized)
struct SettingsOpeningRowTests {
    @Observable
    final class State {
        var isOn = true
        var isOpen = false
    }

    private struct Host: View {
        @Bindable var state: State
        var opens = true
        var isMovable = false

        var body: some View {
            SettingsOpeningRow(
                title: "Timers", subtitle: "Countdowns in the notch.", systemImage: "timer", isOn: $state.isOn,
                opens: opens, isOpen: $state.isOpen, drag: isMovable ? { NSItemProvider() } : nil, identifier: "test"
            ) {
                if state.isOpen { Color.clear.frame(height: 80) }
            }
            .frame(width: 560, height: 200, alignment: .top)
        }
    }

    @Test(arguments: [false, true])
    func aClickOpensItAndOneInItsOptionsDoesNot(isMovable: Bool) async throws {
        try await hosted(isMovable: isMovable) { state, click in
            await click(CGPoint(x: 160, y: 24))
            #expect(state.isOpen && state.isOn, "its name opens it")
            await click(CGPoint(x: 160, y: 100))
            #expect(state.isOpen, "blank space among its options isn't its name")
            await click(CGPoint(x: 480, y: 24))
            #expect(!state.isOpen, "so does its chevron")
            await click(CGPoint(x: 538, y: 24))
            #expect(!state.isOn && !state.isOpen, "its switch only switches")
        }
    }

    @Test
    func withNothingToOpenAClickDoesNothing() async throws {
        try await hosted(opens: false) { state, click in
            await click(CGPoint(x: 160, y: 24))
            #expect(!state.isOpen && state.isOn)
        }
    }

    private func hosted(
        opens: Bool = true, isMovable: Bool = false, _ body: @MainActor (State, @MainActor (CGPoint) async -> Void) async throws -> Void
    ) async throws {
        try await OffscreenGestureLock.shared.run {
            let state = State()
            let host = NSHostingView(rootView: Host(state: state, opens: opens, isMovable: isMovable))
            host.frame = CGRect(x: 0, y: 0, width: 560, height: 200)
            let window = NSWindow(
                contentRect: CGRect(origin: CGPoint(x: HarnessHeadless.offscreenOffsetX, y: 0), size: host.frame.size),
                styleMask: [.borderless], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.orderFrontRegardless()
            defer { window.orderOut(nil) }
            await settle(seconds: 0.2)
            try await body(state) { point in
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    if let event = NSEvent.mouseEvent(
                        with: type, location: CGPoint(x: point.x, y: 200 - point.y), modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                        eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1
                    ) { window.sendEvent(event) }
                    await settle(seconds: type == .leftMouseUp ? 0.35 : 0.04)
                }
            }
        }
    }
}
