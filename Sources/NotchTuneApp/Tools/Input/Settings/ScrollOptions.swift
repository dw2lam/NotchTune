import SwiftUI

struct SmoothScrollOptions: View {
    @Bindable var hub: InputHub

    var body: some View {
        InputSliderRow(title: "Distance", subtitle: "How far one notch of the wheel goes.",
                       value: $hub.settings.smooth.step, range: SmoothScroll.stepRange, step: 5) { "\($0) px" }
        SettingsRowDivider()
        InputSliderRow(title: "Response", subtitle: "Higher follows the wheel sooner.",
                       value: $hub.settings.smooth.response, range: 0...100, step: 5) { "\($0)%" }
        SettingsRowDivider()
        InputSliderRow(title: "Coasting", subtitle: "Lets the end of a scroll run on for longer.",
                       value: $hub.settings.smooth.coast, range: 0...100, step: 5) { $0 == 0 ? "Off" : "\($0)%" }
        SettingsRowDivider()
        if hub.isOn(.linearScroll) {
            InputNote("Linear Scrolling is on too. Smooth Scrolling takes its place while both are.", isWarning: false)
            SettingsRowDivider()
        }
        MouseAppsRow(hub: hub)
    }
}

struct LinearScrollOptions: View {
    @Bindable var hub: InputHub

    var body: some View {
        if hub.isOn(.smoothScroll) {
            InputNote("Smooth Scrolling is on and takes its place. Turn that off to use this.")
            SettingsRowDivider()
        }
        InputSliderRow(title: "Lines per notch", subtitle: "However fast you turn the wheel.",
                       value: $hub.settings.linesPerNotch, range: InputSettings.linesRange) { "\($0)" }
        SettingsRowDivider()
        MouseAppsRow(hub: hub)
    }
}

struct ScrollDirectionOptions: View {
    @Bindable var hub: InputHub

    var body: some View {
        SettingsToggleRow("Reverse up and down", isOn: $hub.settings.reverseVertical)
        SettingsRowDivider()
        SettingsToggleRow("Reverse left and right", subtitle: "For a wheel that tilts or a second, sideways wheel.",
                          isOn: $hub.settings.reverseHorizontal)
        SettingsRowDivider()
        MouseAppsRow(hub: hub)
    }
}

struct SidewaysScrollOptions: View {
    @Bindable var hub: InputHub

    var body: some View {
        SettingsPickerRow("Hold", subtitle: note, selection: $hub.settings.sidewaysKey,
                          segments: HoldKey.allCases.map { SettingsSegment($0, "\($0.symbol) \($0.title)") })
        SettingsRowDivider()
        MouseAppsRow(hub: hub)
    }

    private var note: String {
        switch hub.settings.sidewaysKey {
        case .shift: "Works in apps that ignore Shift by themselves too."
        case .option: "Apps that use ⌥ with the wheel won't see it."
        case .control: "Takes the place of zooming the screen with ⌃ and the wheel."
        case .command: "Takes the place of zooming with ⌘ and the wheel."
        }
    }
}
