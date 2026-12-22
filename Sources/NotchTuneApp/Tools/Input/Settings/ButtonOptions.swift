import SwiftUI

struct SideButtonsOptions: View {
    @Bindable var hub: InputHub

    var body: some View {
        InputNote("Presses the app's own Back or Forward. Browsers that already know the buttons keep them, and so does a button with a shortcut of its own.",
                  isWarning: false)
        SettingsRowDivider()
        MouseAppsRow(hub: hub)
    }
}

struct MouseButtonsOptions: View {
    @Bindable var hub: InputHub
    /// Picked, but without a shortcut yet.
    @State private var added: Set<Int64> = []

    var body: some View {
        let inputs = Set(hub.settings.buttonShortcuts.keys).union(added).sorted { order($0) < order($1) }
        ForEach(inputs, id: \.self) { input in
            ToolShortcutRow(title: MouseInput.name(input), name: "mouseButtons.\(input)",
                            shortcut: hub.settings.buttonShortcuts[input]) { shortcut in
                added.remove(input)
                hub.settings.assign(shortcut, to: input)
            }
            SettingsRowDivider()
        }
        SettingsRow("Add a button", subtitle: hub.isCapturing
            ? "Press it now, or push the side wheel." : "Any button past the middle one, or a side wheel.") {
            Button(hub.isCapturing ? "Cancel" : "Add…") {
                if hub.isCapturing { hub.endCapture() } else { hub.beginCapture { added.insert($0) } }
            }
            .disabled(!hub.canCapture)
            .accessibilityLabel(hub.isCapturing ? "Cancel adding a button" : "Add a mouse button")
        }
        .onDisappear { hub.endCapture() }
        SettingsRowDivider()
        SettingsPickerRow("Drag to move around",
                          subtitle: "Hold it and drag: sideways changes space, up opens Mission Control, down shows the app's windows. A click stays a click.",
                          selection: $hub.settings.dragButton, segments: dragChoices)
        if hub.settings.dragButton != nil {
            SettingsRowDivider()
            SettingsPickerRow("Dragging left goes to", selection: $hub.settings.dragMovesDesktop, segments: [
                SettingsSegment(false, "The space on the left"), SettingsSegment(true, "The space on the right"),
            ])
            if hub.isMissingDesktopShortcuts {
                InputNote("Some of these are off in System Settings › Keyboard › Keyboard Shortcuts › Mission Control, and a drag can't do them.")
            }
        }
        SettingsRowDivider()
        MouseAppsRow(hub: hub)
    }

    /// Side wheels after the buttons.
    private func order(_ input: Int64) -> Int64 { input < 0 ? 100 + input : input }

    private var dragChoices: [SettingsSegment<Int64?>] {
        let usual: Set<Int64> = [MouseInput.middle, 3, 4, 5, 6, 7]
        let buttons = usual.union(hub.settings.dragButton.map { [$0] } ?? [])
            .filter { hub.settings.buttonShortcuts[$0] == nil }
        return [SettingsSegment(nil, "Off")] + buttons.sorted().map { SettingsSegment($0, MouseInput.name($0)) }
    }
}

struct MiddleClickOptions: View {
    @Bindable var hub: InputHub

    var body: some View {
        if hub.isThreeFingerDragOn {
            InputNote("Three-finger drag is on in macOS, so press with four fingers.", isWarning: false)
            SettingsRowDivider()
        }
        SettingsPickerRow("Also click with a tap",
                          subtitle: "If macOS looks words up with a three-finger tap, choose four fingers.",
                          selection: $hub.settings.tapFingers, style: .segmented, segments: [
                              SettingsSegment(0, "Off"), SettingsSegment(3, "Three"), SettingsSegment(4, "Four"),
                          ])
        SettingsRowDivider()
        MouseAppsRow(hub: hub)
    }
}

struct ClickFilterOptions: View {
    @Bindable var hub: InputHub

    var body: some View {
        InputSliderRow(title: "Ignore clicks within",
                       subtitle: "Counted from the last release. Raise it until the extra clicks stop. Too high loses real double clicks.",
                       value: $hub.settings.clickWindow, range: InputSettings.clickWindowRange, step: 5) { "\($0) ms" }
        SettingsRowDivider()
        MouseAppsRow(hub: hub)
    }
}
