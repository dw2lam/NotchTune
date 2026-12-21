import AppKit
import SwiftUI
import Testing
@testable import NotchTuneApp

/// Renders the onboarding pages that introduce Vitals, Gadgets and tab
/// choice. Set `NOTCHTUNE_ONBOARDING_RENDER_DIR` to also write the PNGs.
@MainActor
struct OnboardingRenderTests {
    private static let orderKey = "island.tabOrder"
    private static let hiddenKey = "island.hiddenTabs.v2"

    @Test
    func theTabsStepFollowsTheSavedOrder() throws {
        try withTabDefaults(hidden: ["mirror"]) {
            let model = AppModel()
            #expect(model.islandTabOrder == IslandTab.allCases)
            #expect(!model.isTabVisible(.mirror))
            let height = try render(OnboardingTabsStep(model: model), name: "onboarding-tabs")
            #expect(height < 600, "\(height): fits the wizard without scrolling")
        }
    }

    @Test
    func everyTabHasAOneLineDescription() {
        for tab in IslandTab.allCases {
            #expect(!OnboardingTabsStep.detail(for: tab).isEmpty)
        }
    }

    @Test
    func welcomeIntroducesVitalsAndGadgets() throws {
        let height = try render(OnboardingWelcomeStep(), name: "onboarding-welcome")
        #expect(height < 600, "\(height): fits the wizard without scrolling")
    }

    private func withTabDefaults(hidden: [String], _ body: () throws -> Void) rethrows {
        let defaults = UserDefaults.standard
        let savedOrder = defaults.object(forKey: Self.orderKey)
        let savedHidden = defaults.object(forKey: Self.hiddenKey)
        defer {
            for (key, saved) in [(Self.orderKey, savedOrder), (Self.hiddenKey, savedHidden)] {
                if let saved { defaults.set(saved, forKey: key) } else { defaults.removeObject(forKey: key) }
            }
        }
        defaults.removeObject(forKey: Self.orderKey)
        defaults.set(hidden, forKey: Self.hiddenKey)
        try body()
    }

    private func render<V: View>(_ view: V, name: String) throws -> CGFloat {
        let host = NSHostingView(rootView: view
            .frame(maxWidth: OnboardingTheme.contentWidth)
            .padding(.horizontal, 40)
            .padding(.vertical, 24)
            .frame(width: 760)
            .background(Color(red: 0.07, green: 0.07, blue: 0.08))
            .settingsTheme()
            .environment(\.colorScheme, .dark))
        host.appearance = NSAppearance(named: .darkAqua)
        let size = host.fittingSize
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        if let directory = ProcessInfo.processInfo.environment["NOTCHTUNE_ONBOARDING_RENDER_DIR"],
           let png = rep.representation(using: .png, properties: [:]) {
            try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
        }
        return size.height
    }
}
