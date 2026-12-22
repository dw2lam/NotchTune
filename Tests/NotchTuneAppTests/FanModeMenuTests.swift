import AppKit
import Testing
@testable import NotchTuneApp

/// The fan Mode menu (built, never shown): the selected mode appears once,
/// with a check, and a line plus a Presets header splits macOS's own modes
/// from the presets.
@MainActor
struct FanModeMenuTests {
    @Test
    func theChoiceAppearsOnceAndPresetsSitUnderTheirOwnHeader() throws {
        let fans = FanController(
            store: FanSettingsStore(defaults: UserDefaults(suiteName: scratchSuite("fan-menu-\(UUID().uuidString)"))!),
            helper: HandlerBackedHelper(smc: FakeSMC.appleSilicon()),
            installer: FakeInstaller(),
            thermal: FakeThermal(),
            startsLoop: false
        )
        let content = FanSettingsContent(fans: fans, editing: FanSettings.defaultPresets[0].id)
        let menu = SettingsPopUpMenu<FanSelection>.menu(
            title: "Automatic",
            selection: .automatic,
            sections: content.modeSections,
            inlineSections: .max,
            target: SettingsPopUpMenu<FanSelection>.Coordinator()
        )

        // The pull-down's own title row is hidden, so "Automatic" isn't doubled.
        #expect(menu.items.first?.isHidden == true)
        let shown = menu.items.filter { !$0.isHidden }
        #expect(shown.filter { $0.title == "Automatic" }.count == 1)
        #expect(shown.filter { $0.state == .on }.map(\.title) == ["Automatic"])

        let index = shown.firstIndex { $0.isSeparatorItem }
        let separator = try #require(index)
        #expect(shown[..<separator].map(\.title) == ["Automatic", "Full speed"])
        #expect(shown[separator + 1].isSectionHeader)
        #expect(shown[separator + 1].title == "Presets")
        #expect(shown[(separator + 2)...].map(\.title) == FanSettings.defaultPresets.map(\.name))
    }
}
