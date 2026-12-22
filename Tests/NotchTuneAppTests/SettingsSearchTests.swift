import Foundation
import Testing
@testable import NotchTuneApp

/// Where features live in Settings, and the search that finds them.
@MainActor
struct SettingsSearchTests {
    private let lang = LanguageManager.shared

    private func results(_ query: String) -> SettingsSearch.Results {
        SettingsSearch.results(for: query, available: ToolFeatureID.allCases, lang: lang)
    }

    private func found(_ query: String) -> [ToolFeatureID] { results(query).features.flatMap(\.features) }

    // MARK: Pages

    @Test
    func everyFeatureIsOnExactlyOnePage() {
        let placed = SettingsTab.allCases.flatMap { $0.featureSections.flatMap(\.features) }
        #expect(placed.count == Set(placed).count, "a feature is on two pages")
        #expect(Set(placed) == Set(ToolFeatureID.allCases))
        for id in ToolFeatureID.allCases {
            #expect(id.settingsPage != .features, "\(id)")
            #expect(id.settingsPage.featureSections.contains { $0.features.contains(id) })
        }
        for page in SettingsTab.areaPages {
            #expect(!page.featureSections.isEmpty && !page.areaSummary.isEmpty)
        }
    }

    /// What shows in a tab is on that tab's page, but for two tools that
    /// belong with their kind.
    @Test
    func aTabsFeaturesAreOnItsPage() {
        for id in ToolFeatureID.allCases where ![.colorPicker, .portManager].contains(id) {
            guard let tab = id.home.islandTab else { continue }
            #expect(id.settingsPage == SettingsTab(islandTab: tab), "\(id)")
        }
    }

    @Test
    func linksToAFeatureOpenItsPageAtIt() {
        for id in ToolFeatureID.allCases {
            // How links read before the features moved to their own pages.
            let old = SettingsTab.route("features#\(id.rawValue)")
            #expect(old?.tab == id.settingsPage)
            #expect(old?.anchor == id.rawValue)
        }
        #expect(SettingsTab.route("features")?.tab == .features)
        #expect(SettingsTab.route("features#gone")?.tab == .features)
    }

    // MARK: Search

    @Test
    func everyFeatureAndPageIsFoundByItsName() {
        for id in ToolFeatureID.allCases {
            #expect(found(id.title).contains(id), "\(id.title)")
        }
        for page in SettingsTab.allCases {
            #expect(results(page.label(lang)).entries.contains { $0.page == page && $0.title == page.label(lang) })
        }
    }

    @Test(arguments: [
        ("caffeine", ToolFeatureID.keepAwake), ("lid", .keepAwake), ("pomodoro", .timers), ("ocr", .textRecognition),
        ("dmg", .diskImageInstaller), ("alt tab", .appSwitcher), ("karaoke", .lyrics), ("hyper", .superKey),
        ("Natural", .scrollDirection), ("tokens", .agentUsage), ("snap", .windowLayout), ("colour", .colorPicker),
    ])
    func otherNamesFindIt(query: String, id: ToolFeatureID) {
        #expect(found(query).contains(id))
    }

    @Test
    func closestMatchesComeFirst() {
        #expect(found("screen").first == .screenshot || found("screen").first == .screenRecording)
        #expect(results("clipboard").features.first?.page == .shelf)
        #expect(found("clipboard").first == .clipboardHistory)
        // Words match from their start only.
        #expect(!SettingsSearch.matches("cut", "Shortcut"))
        #expect(SettingsSearch.matches("cafe", "Café"))
    }

    @Test
    func settingsAreFoundWhereTheyAre() {
        #expect(results("fan").entries.contains { $0.page == .vitals && $0.anchor == SettingsAnchor.fanControl })
        #expect(results("launch at login").entries.contains { $0.page == .general })
        #expect(results("haptic").entries.contains { $0.page == .appearance && $0.anchor == "haptics" })
        #expect(results("tab bar").entries.contains { $0.page == .tabBar })
        for entry in SettingsSearch.entries(lang) {
            #expect(!entry.title.isEmpty && !entry.title.hasPrefix("settings."), "\(entry.title)")
            #expect(!entry.title.hasPrefix("setup.") && !entry.title.hasPrefix("vitals."), "\(entry.title)")
        }
        let ids = SettingsSearch.entries(lang).map(\.id)
        #expect(Set(ids).count == ids.count)
    }

    @Test
    func nothingToLookForFindsNothing() {
        #expect(!SettingsSearch.isQuery("  "))
        #expect(!SettingsSearch.isQuery("…"))
        #expect(results(" ").isEmpty)
        #expect(results("zebra").isEmpty)
        #expect(SettingsSearchPane.summary(results("zebra")) == "No results")
        #expect(SettingsSearchPane.summary(.init(features: [.init(page: .tools, features: [.timers])])) == "1 feature")
    }

    // MARK: Features page

    @Test
    func theOverviewListsWhatIsOnInPageOrder() {
        withScratchDefaults { defaults in
            let modules = [ToolFeatureID.windowLayout, .timers, .notes, .lyrics].map(FakeToolModule.init)
            let host = ToolHost(
                defaults: defaults,
                permissions: PermissionCenter(probe: PermissionProbe(status: { _ in .denied }, notifications: { .allowed }))
            ) { _ in modules }
            #expect(FeaturesSettingsPane.turnedOn(host) == [.notes, .timers])
            host.store.setEnabled(.windowLayout, true)
            host.store.setEnabled(.lyrics, true)
            #expect(FeaturesSettingsPane.turnedOn(host) == [.lyrics, .notes, .timers, .windowLayout])
            // One that can't work on this Mac isn't in use.
            modules[3].unavailableReason = "No"
            #expect(FeaturesSettingsPane.turnedOn(host) == [.notes, .timers, .windowLayout])
        }
        #expect(FeaturesSettingsPane.preview([.agentUsage]) == "Usage & Limits")
        #expect(FeaturesSettingsPane.preview(Array(ToolFeatureID.allCases.prefix(5))).hasSuffix("and 2 more"))
    }
}
