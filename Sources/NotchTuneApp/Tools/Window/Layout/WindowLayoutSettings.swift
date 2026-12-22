import SwiftUI

/// Window Layout's options: a small screen to try the edges on, the
/// shortcuts as pictures, and the rest behind one line.
struct WindowLayoutSettings: View {
    var module: WindowLayoutModule
    @Bindable var options: OptionBox<WindowLayoutOptions>
    var systemAlsoSnaps = false
    @State var showsMore = false

    var body: some View {
        SettingsPickerRow(
            "Snap when dragged to an edge", selection: $options.value.snap, style: .segmented,
            segments: [
                SettingsSegment(.always, "Always"), SettingsSegment(.withOption, "Holding ⌥"), SettingsSegment(.off, "Off"),
            ]
        )
        if options.value.snap != .off {
            if systemAlsoSnaps {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(IslandDesignPalette.Status.waitingAggregate)
                        .accessibilityHidden(true)
                    Text("macOS snaps windows at the edges too. Turn off its tiling in Desktop & Dock to use this instead.")
                        .font(SettingsMetrics.rowSubtitleFont)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("Open…") { NSWorkspace.shared.open(SystemTiling.settingsURL) }
                        .accessibilityLabel("Open Desktop & Dock settings")
                }
                .padding(.bottom, 10)
            }
            SnapMap(edges: $options.value.edges, gaps: options.value.gaps)
                .padding(.bottom, 14)
        }
        SettingsRowDivider()
        LayoutShortcutGrid(module: module)
        SettingsRowDivider()
        SettingsToggleRow(
            "Drag windows from anywhere",
            subtitle: "Hold \(options.value.modifiers.symbols) and drag to move. Add ⇧, or use the right button, to resize.",
            isOn: $options.value.gesture
        )
        if options.value.gesture {
            SettingsPickerRow("Hold", selection: $options.value.modifiers, style: .segmented, segments:
                GestureModifiers.allCases.map { SettingsSegment($0, $0.symbols) })
            SettingsToggleRow("Bring the window to the front", isOn: $options.value.gestureRaises)
        }
        SettingsRowDivider()
        gapRow("Space between windows", subtitle: nil, Binding(
            get: { options.value.gaps.inner },
            set: { gap in
                // Even all round, until the edges are given their own.
                let isEven = options.value.gaps.inner == options.value.gaps.outer
                options.value.gaps = LayoutGaps(inner: gap, outer: isEven ? gap : options.value.gaps.outer)
            }
        ))
        SettingsRowDivider()
        SettingsMoreRow("Fine tuning and exceptions", isOpen: $showsMore) {
            gapRow("Space at the screen's edges", subtitle: nil, $options.value.gaps.outer)
            SettingsPickerRow("Same shortcut again", subtitle: "For the halves.", selection: $options.value.repeats, segments: [
                SettingsSegment(.resize, "½, ⅔, ⅓"), SettingsSegment(.nextDisplay, "Next display"),
                SettingsSegment(.nothing, "Does nothing"),
            ])
            SettingsToggleRow("Give back the old size when dragged away", isOn: $options.value.restoresSize)
            SettingsToggleRow("Tap the trackpad as a window finds its place", isOn: $options.value.taps)
            WindowAppListRow(title: "Except", subtitle: "These apps' windows stay where they are.", apps: $options.value.excluded)
            ToolShortcutRow(
                title: "Show the picker", subtitle: "The same as Arrange in the Tools tab.",
                name: "windowLayout.\(WindowLayoutModule.pickerAction)", shortcut: module.shortcuts[WindowLayoutModule.pickerAction]
            ) { module.setShortcut($0, for: WindowLayoutModule.pickerAction) }
        }
    }

    private func gapRow(_ title: String, subtitle: String?, _ gap: Binding<CGFloat>) -> some View {
        SettingsPickerRow(title, subtitle: subtitle, selection: Binding(
            get: { WindowLayoutOptions.gapChoices.min { abs($0 - gap.wrappedValue) < abs($1 - gap.wrappedValue) } ?? 0 },
            set: { gap.wrappedValue = $0 }
        ), segments: WindowLayoutOptions.gapChoices.map { SettingsSegment($0, $0 == 0 ? "None" : "\(Int($0)) pt") })
    }
}
