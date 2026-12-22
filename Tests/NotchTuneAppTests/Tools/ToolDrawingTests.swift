import AppKit
import Observation
import SwiftUI
import Testing
@testable import NotchTuneApp

/// Every real feature, drawn more than once. A view that changes what it
/// reads asks to be drawn again, so the app never gets past that drawing:
/// it froze when App Switcher's options were opened in 2.5.0.
@MainActor
@Suite(.serialized)
struct ToolDrawingTests {
    /// Everything on, nothing started.
    private func host(_ defaults: UserDefaults) -> ToolHost {
        let host = ToolHost(defaults: defaults, permissions: PermissionCenter(probe: PermissionProbe(
            status: { _ in .allowed }, notifications: { .allowed }
        )))
        for id in host.available { host.store.setEnabled(id, true) }
        return host
    }

    @Test
    func drawingAFeatureAgainChangesNothing() {
        withScratchDefaults { defaults in
            let host = host(defaults)
            #expect(host.available.count >= 60)
            for id in host.available {
                guard let module = host.module(id) else { continue }
                @MainActor func draw() {
                    _ = module.unavailableReason
                    _ = module.settingsView
                    _ = module.tiles
                    _ = module.closedActivity
                    _ = module.notchSection(isLive: false)
                }
                // Saved options may load the first time.
                draw()
                let changed = LockedBox(false)
                withObservationTracking { draw() } onChange: { changed.withLock { $0 = true } }
                draw()
                #expect(!changed.withLock { $0 }, "\(id.title) changes what it reads each time it's drawn")
            }
        }
    }

    @Test
    func openingEveryFeaturesOptionsFinishes() {
        withScratchDefaults { defaults in
            let host = host(defaults)
            for id in host.available {
                // A drawing that never ends can't be interrupted, only named.
                let watchdog = DispatchWorkItem { fatalError("Opening the options of \(id.title) never finishes") }
                DispatchQueue.global().asyncAfter(deadline: .now() + 30, execute: watchdog)
                defer { watchdog.cancel() }

                let hosting = NSHostingView(rootView: ToolFeatureRow(host: host, id: id)
                    // Opens the options as the row appears, as a link to it does.
                    .environment(\.settingsScrollAnchor, id.rawValue)
                    .frame(width: 560))
                let window = NSWindow(
                    contentRect: NSRect(x: -20000, y: -20000, width: 560, height: 900),
                    styleMask: [.borderless], backing: .buffered, defer: false
                )
                window.isReleasedWhenClosed = false
                window.contentView = hosting
                // Far off every screen, but drawn like any window in use.
                window.orderFrontRegardless()
                RunLoop.main.run(until: .now + 0.03)
                hosting.layoutSubtreeIfNeeded()
                if let module = host.module(id), module.unavailableReason == nil, module.settingsView != nil {
                    #expect(hosting.fittingSize.height > 100, "\(id.title)'s options didn't open")
                }
                // Drawn again from the outside.
                host.store.setEnabled(id, false)
                RunLoop.main.run(until: .now + 0.01)
                host.store.setEnabled(id, true)
                RunLoop.main.run(until: .now + 0.01)
                window.close()
            }
        }
    }
}
