import SwiftUI

struct DisplaysCard: View {
    var module: DisplaysModule
    var isLive: Bool

    var body: some View {
        ToolCard("Displays", symbol: "display.2") {
            Button { module.sleepDisplays() } label: {
                Label("Sleep", systemImage: "moon.fill")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(V6Palette.paper.opacity(0.7))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(V6Palette.paper.opacity(0.09)))
            }
            .buttonStyle(NotchPlainButtonStyle())
            .help("Turn the displays off now")
            .accessibilityLabel("Sleep displays")
        } content: {
            if module.displays.isEmpty {
                Text(module.hasScanned ? "No displays found." : "Looking for displays…")
                    .font(.system(size: 11.5))
                    .foregroundStyle(V6Palette.paper.opacity(0.5))
                    .frame(minHeight: 24)
            } else {
                VStack(spacing: 8) {
                    ForEach(module.displays) { DisplayRow(module: module, display: $0) }
                }
            }
        }
        .task(id: isLive) { await module.setLive(isLive) }
        .onDisappear { Task { await module.setLive(false) } }
    }
}

private struct DisplayRow: View {
    var module: DisplaysModule
    let display: DisplayReading

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 7) {
                Image(systemName: display.isBuiltIn ? "laptopcomputer" : "display")
                    .font(.system(size: 11))
                    .foregroundStyle(V6Palette.paper.opacity(0.5))
                    .frame(width: 18)
                    .accessibilityHidden(true)
                Text(display.name)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(V6Palette.paper.opacity(0.85))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(width: 168, alignment: .leading)
            if display.isAdjustable {
                SystemLevelSlider(
                    symbol: "sun.max.fill", label: "\(display.name) brightness", level: display.level
                ) { module.setLevel($0, of: display.id) }
                if let volume = display.volume {
                    SystemLevelSlider(
                        symbol: volume > 0 ? "speaker.wave.2.fill" : "speaker.slash.fill",
                        label: "\(display.name) volume", level: volume
                    ) { module.setVolume($0, of: display.id) }
                }
            } else {
                Text("Not supported on this connection")
                    .font(.system(size: 11))
                    .foregroundStyle(V6Palette.paper.opacity(0.42))
                Spacer(minLength: 0)
            }
        }
        .frame(minHeight: 24)
    }
}

/// A quiet capsule slider: the symbol sits before it, the figure after. A
/// display that doesn't say its level shows a dash until it's moved.
struct SystemLevelSlider: View {
    let symbol: String
    let label: String
    let level: Double?
    let onChange: (Double) -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 10.5))
                .foregroundStyle(V6Palette.paper.opacity(0.5))
                .frame(width: 16)
            GeometryReader { geometry in
                let width = geometry.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(V6Palette.paper.opacity(0.13))
                    Capsule()
                        .fill(V6Palette.paper.opacity(isHovered ? 1 : 0.85))
                        .frame(width: max(6, width * (level ?? 0)))
                        .opacity((level ?? 0) > 0 ? 1 : 0)
                }
                .frame(height: 6)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    if width > 0 { onChange(Self.level(at: drag.location.x, width: width)) }
                })
            }
            .frame(height: 20)
            Text(level.map(SystemMetricsFormat.percent) ?? "–")
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(V6Palette.paper.opacity(0.6))
                .frame(width: 34, alignment: .trailing)
        }
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(level.map(SystemMetricsFormat.percent) ?? "Unknown")
        .accessibilityAdjustableAction { direction in
            let step = direction == .increment ? 0.05 : -0.05
            onChange(min(max((level ?? 0.5) + step, 0), 1))
        }
    }

    static func level(at x: CGFloat, width: CGFloat) -> Double {
        width > 0 ? min(max(Double(x / width), 0), 1) : 0
    }
}

struct DisplaysSettings: View {
    @Bindable var module: DisplaysModule

    var body: some View {
        SettingsToggleRow(
            "Move all displays together", subtitle: "Changing one sets every display to the same level.",
            isOn: $module.movesTogether
        )
        SettingsRowDivider()
        SettingsToggleRow(
            "Monitor volume", subtitle: "Show a volume slider for monitors with speakers of their own.",
            isOn: $module.showsVolume
        )
        SettingsRowDivider()
        SettingsToggleRow(
            "Dim other displays in software",
            subtitle: "For a monitor or TV that takes no commands: darkens its picture instead of its backlight.",
            isOn: $module.dimsUnsupported
        )
        SettingsRowDivider()
        ForEach(DisplaysModule.Action.allCases, id: \.self) { action in
            ToolShortcutRow(
                title: action.title, name: "displays.\(action.rawValue)", shortcut: module.shortcuts[action]
            ) { module.setShortcut($0, for: action) }
            SettingsRowDivider()
        }
        SettingsPickerRow(
            "Shortcuts change", selection: $module.target,
            segments: [.init(.pointer, "Display with the pointer"), .init(.main, "Main display"), .init(.all, "All displays")]
        )
        .disabled(module.movesTogether)
        SettingsRowDivider()
        SettingsPickerRow(
            "Step", selection: $module.step, style: .segmented,
            segments: DisplaysModule.steps.map { .init($0, "\($0)%") }
        )
    }
}
