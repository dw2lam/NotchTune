import SwiftUI
import Testing
@testable import NotchTuneApp

/// Draws every feature's options off screen.
@MainActor
struct InputSettingsViewTests {
    private func card(_ rows: some View) -> some View {
        SettingsCard { rows }
            .buttonStyle(SettingsCapsuleButtonStyle())
            .toggleStyle(SettingsSwitchToggleStyle())
            .tint(SettingsTheme.accent)
            .foregroundStyle(SettingsTheme.paper)
    }

    private func render(_ rig: InputRig, _ feature: ToolFeatureID, _ name: String) throws {
        let module = try #require(InputTools.modules(rig.hub).first { $0.id == feature })
        let options = try #require(module.settingsView)
        let size = try renderToolView(card(VStack(alignment: .leading, spacing: 0) { options }), name: name, width: 616)
        #expect(size.height > 60)
    }

    @Test
    func everyFeatureDraws() throws {
        try withScratchDefaults { defaults in
            let rig = InputRig(defaults)
            for feature in InputTools.features where feature != .pointerAcceleration {
                try render(rig, feature, "input-\(feature.rawValue)")
            }
            #expect(InputTools.modules(rig.hub).first { $0.id == .pointerAcceleration }?.settingsView == nil)
        }
    }

    @Test
    func filledInAndWithProblems() async throws {
        let name = "input-views-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: scratchSuite(name)))
        defer { defaults.removePersistentDomain(forName: scratchSuite(name)) }
        let taken = KeyMapping(source: SuperKey.Source.capsLock.usage, destination: 0x7_0000_0029)
        let rig = InputRig(defaults, keyboards: [1: [taken]])
        rig.isThreeFingerDragOn = true
        rig.hub.settings.assign(ToolShortcut(keyCode: 8, modifiers: [.command, .shift]), to: 3)
        rig.hub.settings.assign(ToolShortcut(keyCode: 40, modifiers: [.command]), to: 6)
        rig.hub.settings.assign(ToolShortcut(keyCode: 123, modifiers: [.control]), to: MouseInput.sideWheelLeft)
        rig.hub.settings.dragButton = MouseInput.middle
        rig.hub.settings.mouseLeavesAlone = [AppIdentity(rawValue: "com.apple.finder"), AppIdentity(rawValue: "com.example.gone")]
        rig.hub.settings.superKeyLeavesAlone = [AppIdentity(rawValue: "com.apple.Terminal")]
        rig.hub.settings.superKey.modifiers = [.maskControl, .maskAlternate, .maskCommand]
        rig.hub.settings.keyDebounce.keyWindows = [14: 60, 49: 0]
        for feature in InputTools.features { rig.hub.start(feature) }
        await rig.settle()
        for feature: ToolFeatureID in [.smoothScroll, .linearScroll, .mouseButtons, .middleClick, .keyDebounce, .superKey] {
            try render(rig, feature, "input-\(feature.rawValue)-filled")
        }
        for feature in InputTools.features { rig.hub.stop(feature) }
        await rig.settle()
    }
}
