import AppKit
import Observation
import SwiftUI
import Testing
@testable import NotchTuneApp

/// Drags the playback slider with mouse events sent straight to an offscreen
/// window in this process: nothing reaches the system's event stream.
@MainActor
@Suite(.serialized)
struct MusicSliderTests {
    @MainActor
    @Observable
    final class Scrub {
        var value: CGFloat = 0
        var isDragging = false
        var isShown = true
        var seeks = 0
    }

    private struct Host: View {
        @Bindable var scrub: Scrub

        var body: some View {
            ZStack {
                if scrub.isShown {
                    MusicCustomSliderView(
                        value: $scrub.value, isDragging: $scrub.isDragging, range: 0...100,
                        onEndedDragging: { _ in scrub.seeks += 1 }
                    )
                }
            }
            .frame(width: 200, height: 20)
        }
    }

    @Test
    func aDragMovesTheValueAndSeeksOnce() async {
        await withSlider { scrub, window in
            send(.leftMouseDown, at: CGPoint(x: 40, y: 10), in: window)
            await settle(seconds: 0.05)
            send(.leftMouseDragged, at: CGPoint(x: 100, y: 10), in: window)
            await settle(seconds: 0.05)
            #expect(scrub.isDragging)
            #expect(abs(scrub.value - 50) < 1)
            send(.leftMouseUp, at: CGPoint(x: 100, y: 10), in: window)
            await settle(seconds: 0.1)
            #expect(!scrub.isDragging)
            #expect(scrub.seeks == 1)
        }
    }

    /// The notch closing mid-drag takes the slider away before the mouse is
    /// let go: the position has to follow the song again.
    @Test
    func aSliderTakenAwayMidDragIsNoLongerDragging() async {
        await withSlider { scrub, window in
            send(.leftMouseDown, at: CGPoint(x: 40, y: 10), in: window)
            await settle(seconds: 0.05)
            send(.leftMouseDragged, at: CGPoint(x: 100, y: 10), in: window)
            await settle(seconds: 0.05)
            #expect(scrub.isDragging)
            scrub.isShown = false
            await settle(seconds: 0.1)
            #expect(!scrub.isDragging)
            send(.leftMouseUp, at: CGPoint(x: 100, y: 10), in: window)
            await settle(seconds: 0.1)
            #expect(!scrub.isDragging)
            #expect(scrub.seeks == 0)
        }
    }

    private func withSlider(_ body: @MainActor (Scrub, NSWindow) async -> Void) async {
        await OffscreenGestureLock.shared.run {
            let scrub = Scrub()
            let window = NSWindow(
                contentRect: CGRect(x: HarnessHeadless.offscreenOffsetX, y: 0, width: 200, height: 20),
                styleMask: [.borderless], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: Host(scrub: scrub))
            window.orderFrontRegardless()
            defer { window.close() }
            await settle(seconds: 0.2)
            await body(scrub, window)
        }
    }

    private func send(_ type: NSEvent.EventType, at point: CGPoint, in window: NSWindow) {
        guard let event = NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
            pressure: type == .leftMouseUp ? 0 : 1
        ) else { return }
        window.sendEvent(event)
    }
}
