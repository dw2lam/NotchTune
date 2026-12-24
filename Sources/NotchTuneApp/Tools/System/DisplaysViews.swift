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
    @GestureState private var isHeld = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 10.5))
                .foregroundStyle(V6Palette.paper.opacity(0.5))
                .frame(width: 16)
            GeometryReader { geometry in
                let width = geometry.size.width
                LevelMeter(level: level ?? 0, height: 8, isHeld: isHovered || isHeld, springs: !isHeld)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .updating($isHeld) { _, isHeld, _ in isHeld = true }
                            .onChanged { drag in
                                guard width > 0 else { return }
                                let next = Self.level(at: drag.location.x, width: width)
                                NotchHaptics.turn(from: level ?? next, to: next)
                                onChange(next)
                            }
                    )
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
    @State var showsMore = false
    @Environment(\.levelLook) private var look
    @Environment(\.settingsNavigate) private var navigate

    /// The pictures: which displays a key moves.
    enum Reach: CaseIterable {
        case pointer, main, all

        var title: String {
            switch self {
            case .pointer: "Where the pointer is"
            case .main: "The main one"
            case .all: "All of them"
            }
        }
    }

    private var reach: Reach {
        if module.movesTogether { return .all }
        return switch module.target {
        case .pointer: .pointer
        case .main: .main
        case .all: .all
        }
    }

    private func choose(_ reach: Reach) {
        switch reach {
        case .pointer: module.target = .pointer
        case .main: module.target = .main
        case .all: module.target = .all
        }
        if reach != .all { module.movesTogether = false }
    }

    var body: some View {
        SettingsToggleRow(
            "Brightness keys", subtitle: "Your keyboard's brightness keys work on every monitor. The notch shows how bright, and you can drag it there.",
            isOn: $module.takesBrightnessKeys
        )
        SettingsRowDivider()
        SettingsToggleRow(
            "Volume keys", subtitle: "The notch shows the volume, and you can drag it there. A monitor's own speakers follow the keys too.",
            isOn: $module.takesVolumeKeys
        )
        if module.takesBrightnessKeys || module.takesVolumeKeys {
            SettingsRowDivider()
            SettingsLinkRow(
                title: "Dial or plush bar", subtitle: "How the level looks as it comes out of the notch.", detail: look.title,
                systemImage: "dial.medium", tint: SettingsTab.appearance.tint
            ) { navigate(.appearance, SettingsAnchor.levels) }
        }
        SettingsRowDivider()
        SettingsTileRow(title: "Brightness changes on") {
            ForEach(Reach.allCases, id: \.self) { reach in
                SettingsTile(title: reach.title, isSelected: self.reach == reach, background: .neutral) {
                    choose(reach)
                } thumbnail: {
                    DisplayReachGlyph(reach: reach)
                }
            }
        }
        if reach == .all {
            SettingsToggleRow(
                "Same level on every display", subtitle: "Off, each one moves from where it is.", isOn: $module.movesTogether
            )
        }
        SettingsRowDivider()
        SettingsPickerRow(
            "Each press", subtitle: "Hold ⌥⇧ for a quarter of it.", selection: $module.step, style: .segmented,
            segments: DisplaysModule.steps.map { .init($0, $0 == DisplaysModule.systemStep ? "Like macOS" : "\($0)%") }
        )
        SettingsRowDivider()
        SettingsMoreRow("Shortcuts and older monitors", isOpen: $showsMore) {
            ForEach(DisplaysModule.Action.allCases, id: \.self) { action in
                ToolShortcutRow(
                    title: action.title, name: "displays.\(action.rawValue)", shortcut: module.shortcuts[action]
                ) { module.setShortcut($0, for: action) }
            }
            SettingsRowDivider()
            SettingsToggleRow(
                "Monitor speakers", subtitle: "Control the volume of monitors with speakers of their own.",
                isOn: $module.showsVolume
            )
            SettingsToggleRow(
                "Darken monitors that take no commands",
                subtitle: "Dims the picture instead of the backlight, for older monitors, TVs and some adapters.",
                isOn: $module.dimsUnsupported
            )
        }
    }
}

/// Two displays, lit where a key reaches.
private struct DisplayReachGlyph: View {
    let reach: DisplaysSettings.Reach

    var body: some View {
        HStack(alignment: .bottom, spacing: 7) {
            screen(width: 44, height: 28, isLit: reach != .pointer, hasMenuBar: true)
            screen(width: 52, height: 34, isLit: reach != .main, hasMenuBar: false)
                .overlay {
                    if reach == .pointer {
                        Image(systemName: "cursorarrow")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.black)
                            .shadow(color: .white.opacity(0.8), radius: 1)
                    }
                }
        }
        .accessibilityHidden(true)
    }

    private func screen(width: CGFloat, height: CGFloat, isLit: Bool, hasMenuBar: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        return shape
            .fill(isLit ? AnyShapeStyle(SettingsTheme.accent.gradient) : AnyShapeStyle(SettingsTheme.paper.opacity(0.08)))
            .overlay(alignment: .top) {
                if hasMenuBar { Rectangle().fill(.white.opacity(isLit ? 0.55 : 0.25)).frame(height: 3.5) }
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(SettingsTheme.paper.opacity(isLit ? 0.5 : 0.25), lineWidth: 1))
            .frame(width: width, height: height)
    }
}
