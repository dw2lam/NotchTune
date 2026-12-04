import Testing
@testable import NotchTuneApp

/// The tab bar's sections now that About and Updates live on General.
struct SettingsTabBarTests {
    @Test
    func theTabBarListsSevenSectionsInFourGroups() {
        #expect(SettingsTab.allCases == [.general, .setup, .appearance, .display, .sound, .music, .fans])
        #expect(SettingsSection.app.tabs == [.general])
        #expect(SettingsSection.island.tabs == [.setup, .appearance, .display])
        #expect(SettingsSection.media.tabs == [.sound, .music])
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
}
