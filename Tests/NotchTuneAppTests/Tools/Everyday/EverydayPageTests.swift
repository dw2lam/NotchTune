import AppKit
import SwiftUI
import Testing
@testable import NotchTuneApp

@MainActor
struct EverydayPageTests {
    @Test
    func everyFeatureIsHereAndIdle() {
        withScratchDefaults { defaults in
            let modules = EverydayTools.modules(everydayContext(defaults))
            #expect(modules.map(\.id) == [.timers, .keepAwake, .quickToggles, .quitApps, .cleaningMode])
            #expect(!modules.contains { $0.settingsView == nil })
            #expect(!modules.contains { $0.closedActivity != nil })
        }
    }

    /// The three that are on from the start, as the Tools tab stacks them.
    @Test
    func theDefaultPageFits() throws {
        try withScratchDefaults { defaults in
            let timers = TimersTests.Rig(defaults)
            timers.store.options.lastSeconds = 1500
            let awake = KeepAwakeTests.Rig(defaults)
            let toggles = QuickTogglesTests.Rig(defaults)
            toggles.isDark = true
            toggles.store.refresh()
            @MainActor func page(_ name: String) throws -> CGFloat {
                let size = try renderToolView(
                    VStack(alignment: .leading, spacing: 10) {
                        TimersCard(store: timers.store, isLive: false)
                        KeepAwakeCard(controller: awake.controller, isLive: false)
                        QuickTogglesCard(store: toggles.store, isLive: false)
                    }
                    .padding(.top, 2)
                    .padding(.bottom, 14), name: "page-\(name)"
                )
                return size.height - 32
            }
            let idle = try page("idle")
            #expect(idle <= 330, "\(idle)")
            timers.store.startCountdown(420, label: "Tea")
            timers.store.startFocus()
            timers.clock.advance(100)
            awake.controller.start(minutes: 120)
            let busy = try page("busy")
            #expect(busy <= 330, "\(busy)")
        }
    }
}
