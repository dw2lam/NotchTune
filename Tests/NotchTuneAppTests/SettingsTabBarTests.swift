import Testing
@testable import NotchTuneApp

/// The tab bar's sections now that About and Updates live on General.
struct SettingsTabBarTests {
    @Test
    func theTabBarListsSixSectionsInFourGroups() {
        #expect(SettingsTab.allCases == [.general, .setup, .appearance, .display, .sound, .fans])
        #expect(SettingsSection.app.tabs == [.general])
        #expect(SettingsSection.island.tabs == [.setup, .appearance, .display])
        #expect(SettingsSection.media.tabs == [.sound])
        #expect(SettingsSection.system.tabs == [.fans])
    }

    @Test
    func aboutAndUpdatesStillOpenSettingsOnGeneral() {
        #expect(SettingsTab.resolving("about") == .general)
        #expect(SettingsTab.resolving("updates") == .general)
        for tab in SettingsTab.allCases {
            #expect(SettingsTab.resolving(tab.rawValue) == tab)
        }
        #expect(SettingsTab.resolving("nowhere") == nil)
    }

    /// Music moved into Sound: an old link (or a remembered "music") lands
    /// on Sound, scrolled to the player card.
    @Test
    func musicNowOpensSoundAtThePlayerCard() {
        #expect(SettingsTab(rawValue: "music") == nil)
        #expect(SettingsTab.resolving("music") == .sound)
        #expect(SettingsTab.anchor(for: "music") == SettingsAnchor.music)
        #expect(SettingsTab.anchor(for: "sound") == nil)
    }
}
