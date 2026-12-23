import Foundation
import SwiftUI
import Testing
@testable import NotchTuneApp

/// The Settings sidebar: General and Features, a page per notch tab in the
/// notch's order, a page per area, the app's pages; and the routing that
/// still lands old links and names.
@MainActor
struct SettingsSidebarTests {
    private static let orderKey = "island.tabOrder"
    private static let hiddenKey = "island.hiddenTabs.v2"

    /// Runs `body` with a fresh model, then puts back the tab defaults it
    /// may have written. Synchronous on the main actor, so no other test's
    /// model reads the defaults in between.
    private func withModel(_ body: (AppModel) -> Void) {
        let defaults = UserDefaults.standard
        let savedOrder = defaults.object(forKey: Self.orderKey)
        let savedHidden = defaults.object(forKey: Self.hiddenKey)
        let savedAdded = defaults.object(forKey: "island.addedTabs")
        defaults.removeObject(forKey: "island.addedTabs")
        defer {
            for (key, saved) in [(Self.orderKey, savedOrder), (Self.hiddenKey, savedHidden), ("island.addedTabs", savedAdded)] {
                if let saved { defaults.set(saved, forKey: key) } else { defaults.removeObject(forKey: key) }
            }
        }
        defaults.removeObject(forKey: Self.orderKey)
        defaults.removeObject(forKey: Self.hiddenKey)
        body(AppModel())
    }

    // MARK: - Pages

    @Test
    func theSidebarListsEveryPageOnce() {
        // Arrange Tabs is the Your Notch heading's button, not a row.
        let rows = SettingsTab.topPages + SettingsSidebar.notchTabPages(order: IslandTab.allCases)
            + SettingsTab.areaPages + SettingsTab.appPages
        #expect(Set(rows).count == rows.count)
        #expect(Set(rows) == Set(SettingsTab.allCases).subtracting([.tabBar]))
        // Every notch tab has exactly one page, and back.
        for tab in IslandTab.allCases {
            #expect(SettingsTab(islandTab: tab).islandTab == tab)
        }
        #expect(SettingsTab.vitals.islandTab == .system)
        #expect(SettingsTab.vitals.label(LanguageManager.shared) == "Vitals")
        // The default notch order: Agents, Music, Mirror, Vitals, Shelf, Audio, Tools.
        #expect(SettingsSidebar.notchTabPages(order: IslandTab.allCases)
            == [.agents, .music, .mirror, .vitals, .shelf, .gadgets, .tools, .dotStudio])
    }

    @Test
    func notchTabRowsUseTheTabsOwnGlyph() {
        for tab in IslandTab.allCases {
            #expect(SettingsTab(islandTab: tab).icon == tab.systemImage)
        }
    }

    // MARK: - Routing

    @Test
    func everyPageNameResolvesToItself() {
        for tab in SettingsTab.allCases {
            #expect(SettingsTab.resolving(tab.rawValue) == tab)
            #expect(SettingsTab.route(tab.rawValue)?.tab == tab)
            #expect(SettingsTab.route(tab.rawValue)?.anchor == nil)
        }
        #expect(SettingsTab.resolving("nowhere") == nil)
        #expect(SettingsTab.route("nowhere#music") == nil)
    }

    @Test
    func retiredNamesLandWhereTheirSettingsLiveNow() {
        #expect(SettingsTab.resolving("about") == .general)
        #expect(SettingsTab.resolving("updates") == .general)
        #expect(SettingsTab.resolving("personalization") == .appearance)
        #expect(SettingsTab.resolving("appearance") == .appearance)
        #expect(SettingsTab.resolving("music") == .music)
        #expect(SettingsTab.resolving("fans") == .vitals)
        #expect(SettingsTab.resolving("system") == .vitals)
    }

    /// Fans is now the Fan control section of Vitals: an old "fans" lands
    /// there, scrolled to it.
    @Test
    func fansOpensVitalsAtFanControl() {
        #expect(SettingsTab.anchor(for: "fans") == SettingsAnchor.fanControl)
        #expect(SettingsTab.anchor(for: "vitals") == nil)
        #expect(SettingsTab.route("fans")?.tab == .vitals)
        #expect(SettingsTab.route("fans")?.anchor == SettingsAnchor.fanControl)
        #expect(SettingsTab.route("vitals#fans")?.tab == .vitals)
        #expect(SettingsTab.route("vitals#fans")?.anchor == SettingsAnchor.fanControl)
    }

    /// Music left Sound for its own page: "music" and the old
    /// "sound#music" both open the Music page.
    @Test
    func musicOpensTheMusicPage() {
        #expect(SettingsTab.route("music")?.tab == .music)
        #expect(SettingsTab.route("music")?.anchor == nil)
        #expect(SettingsTab.route("sound#music")?.tab == .music)
        #expect(SettingsTab.route("sound")?.tab == .sound)
    }

    /// The tabs card left Appearance: its old link opens Arrange Tabs at the
    /// tabs' order.
    @Test
    func theOldTabsCardLinkOpensArrangeTabs() {
        #expect(SettingsTab.route("appearance#tabs")?.tab == .tabBar)
        #expect(SettingsTab.route("personalization#tabs")?.tab == .tabBar)
        #expect(SettingsTab.route("tabBar#tab-layout")?.anchor == SettingsAnchor.tabLayout)
        #expect(SettingsTab.route("appearance#tabs")?.anchor == SettingsAnchor.notchTabs)
        #expect(SettingsTab.route("appearance#character")?.tab == .appearance)
        #expect(SettingsTab.route("appearance#character")?.anchor == "character")
        #expect(SettingsTab.route("general#whats-new")?.anchor == SettingsAnchor.whatsNew)
    }

    @Test
    func whatsNewButtonsOpenTheNewPages() {
        let actions = WhatsNew.entries.flatMap(\.pages).compactMap(\.button).map(\.action)
        for case let .openSettings(tab, anchor) in actions {
            // Each button's target round-trips through the router.
            let target = anchor.map { "\(tab.rawValue)#\($0)" } ?? tab.rawValue
            #expect(SettingsTab.route(target)?.tab == tab)
            #expect(SettingsTab.route(target)?.anchor == anchor)
        }
        #expect(actions.contains(.openSettings(.vitals, anchor: SettingsAnchor.fanControl)))
        #expect(actions.contains(.openSettings(.tabBar, anchor: SettingsAnchor.notchTabs)))
        #expect(actions.contains(.openSettings(.tabBar, anchor: SettingsAnchor.tabLayout)))
    }

    // MARK: - Notch tab order and on/off

    @Test
    func theNotchTabRowsFollowTheNotchsOrder() {
        withModel { model in
            #expect(SettingsSidebar.notchTabPages(order: model.islandTabOrder)
                == [.agents, .music, .mirror, .vitals, .shelf, .gadgets, .tools, .dotStudio])
            // Arranged in the notch (press and hold): the sidebar follows.
            model.arrangeIslandTabs { $0.move(.gadgets, toShownIndex: 0) }
            #expect(SettingsSidebar.notchTabPages(order: model.islandTabOrder).first == .gadgets)
            model.islandTabOrder = [.system, .music, .agents, .mirror, .shelf, .gadgets]
            #expect(SettingsSidebar.notchTabPages(order: model.islandTabOrder)
                == [.vitals, .music, .agents, .mirror, .shelf, .gadgets])
            #expect(SettingsSidebar.isArrangementCustomized(order: model.islandTabOrder, hidden: model.islandHiddenTabs))
        }
    }

    @Test
    func aPagesSwitchTurnsItsTabOffAndOnInTheNotch() {
        withModel { model in
            let music = NotchTabSettings.showInNotch(.music, model: model)
            #expect(music.wrappedValue)
            music.wrappedValue = false
            #expect(model.islandHiddenTabs == IslandTab.optIn.union([.music]))
            #expect(!model.isTabVisible(.music))
            #expect(!model.islandVisibleTabs.contains(.music))
            // Off keeps its place in the order (the sidebar dims it there).
            #expect(model.islandTabOrder == IslandTab.allCases)
            #expect(SettingsSidebar.isArrangementCustomized(order: model.islandTabOrder, hidden: model.islandHiddenTabs))

            // Turned back on from the notch's arranging: the switch agrees.
            model.arrangeIslandTabs { $0.show(.music) }
            #expect(music.wrappedValue)
            #expect(model.islandHiddenTabs == IslandTab.optIn)

            NotchTabSettings.showInNotch(.mirror, model: model).wrappedValue = false
            NotchTabSettings.showInNotch(.mirror, model: model).wrappedValue = true
            #expect(model.islandHiddenTabs == IslandTab.optIn)
        }
    }

    @Test
    func theAgentsSwitchIsFixedOn() {
        withModel { model in
            let agents = NotchTabSettings.showInNotch(.agents, model: model)
            #expect(agents.wrappedValue)
            agents.wrappedValue = false
            #expect(agents.wrappedValue)
            #expect(model.islandHiddenTabs == IslandTab.optIn)
            #expect(model.isTabVisible(.agents))
            NotchTabSettings.setShown(.agents, false, in: model)
            #expect(model.islandHiddenTabs == IslandTab.optIn)
        }
    }

    @Test
    func resetIsOfferedOnlyOnceSomethingMoved() {
        #expect(!SettingsSidebar.isArrangementCustomized(order: IslandTab.allCases, hidden: []))
        // A stray Agents mark is ignored everywhere, so it isn't a change.
        #expect(!SettingsSidebar.isArrangementCustomized(order: IslandTab.allCases, hidden: [.agents]))
        #expect(SettingsSidebar.isArrangementCustomized(order: IslandTab.allCases, hidden: [.mirror]))
        #expect(SettingsSidebar.isArrangementCustomized(
            order: IslandTab.order(IslandTab.allCases, moving: .music, by: 1), hidden: []
        ))
    }
}
