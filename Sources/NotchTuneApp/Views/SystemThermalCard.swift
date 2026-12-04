import SwiftUI

/// The System tab's Thermal card: the CPU temperature, each fan's speed
/// (with the speed NotchTune asked for marked on its bar), and the fan
/// controls: Automatic, full speed, a timed Boost and the user's presets.
/// Fanless Macs show the temperature only.
///
/// The controller comes from the environment (`IslandPanelView` puts
/// `AppModel.fans` there); without one, the card is read-only.
struct SystemThermalCard: View {
    var thermal: ThermalReading?
    var lang: LanguageManager = .shared

    @Environment(FanController.self) private var fans: FanController?
    @State private var picker: Picker?

    /// The chip row swaps in place for a short choice, so the card never
    /// grows a line.
    enum Picker {
        case boost
        case preset
    }

    init(thermal: ThermalReading?, lang: LanguageManager = .shared, picker: Picker? = nil) {
        self.thermal = thermal
        self.lang = lang
        _picker = State(initialValue: picker)
    }

    var body: some View {
        let celsius = thermal?.cpuCelsius
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "thermometer.medium")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.46))
                label(lang.t("island.system.temperature"))
                if let thermal, celsius != nil, thermal.thermalState != .nominal {
                    // Inline, not a line of its own: the card is the tallest
                    // in its row and the panel has a height cap.
                    Text(thermalStateText(thermal.thermalState))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Self.stateTint(thermal.thermalState))
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Text(SystemMetricsFormat.celsius(celsius))
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .foregroundStyle(Self.temperatureTint(celsius))
                    .lineLimit(1)
                    .contentTransition(.numericText())
            }
            .help(thermal?.sensorNames.joined(separator: ", ") ?? "")
            if let thermal {
                if celsius == nil {
                    meta("\(lang.t("island.system.temperature.unavailable")) · \(thermalStateText(thermal.thermalState))")
                }
                ForEach(thermal.fans) { fan in
                    fanRow(fan)
                }
                if !thermal.fans.isEmpty, let fans {
                    controls(fans)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(.white.opacity(0.035))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(.white.opacity(0.08), lineWidth: 0.5)
                )
        )
        .task(id: fans == nil) {
            // Only asks the installed helper its version (a stat when none
            // is installed); nothing runs while the card sits on screen.
            if let fans, fans.helperState == .unknown {
                await fans.refreshHelperStatus()
            }
        }
    }

    // MARK: Fans

    private func fanRow(_ fan: FanReading) -> some View {
        let target = fans.flatMap { $0.isControlling ? $0.targets[fan.index] : nil }
        return HStack(spacing: 8) {
            Image(systemName: "fan")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.white.opacity(0.4))
            Text(lang.t("island.system.fan", fan.index + 1))
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.62))
                .fixedSize()
            MetricBar(fraction: fan.fraction, tint: .white.opacity(0.55), height: 3)
                .overlay {
                    if let target {
                        targetMarker(FanLevel.level(rpm: target, minRPM: fan.minRPM, maxRPM: fan.maxRPM))
                    }
                }
            Text(SystemMetricsFormat.rpm(fan.rpm))
                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.86))
                .fixedSize()
                .contentTransition(.numericText())
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(target.map { lang.t("fans.target.accessibility", SystemMetricsFormat.rpm($0)) } ?? "")
    }

    /// A short tick where the fan is headed.
    private func targetMarker(_ fraction: Double) -> some View {
        GeometryReader { geometry in
            Capsule()
                .fill(IslandDesignPalette.Status.running)
                .frame(width: 2, height: 9)
                .position(x: max(1, min(geometry.size.width - 1, geometry.size.width * fraction)), y: geometry.size.height / 2)
        }
        .accessibilityHidden(true)
    }

    // MARK: Controls

    @ViewBuilder
    private func controls(_ fans: FanController) -> some View {
        switch fans.helperState {
        case .ready, .installing:
            Group {
                switch picker {
                case .boost: boostPicker(fans)
                case .preset: presetPicker(fans)
                case nil: chips(fans)
                }
            }
            .frame(height: Self.chipHeight)
        case .unknown:
            EmptyView()
        case .notInstalled, .notBundled, .outdated, .notResponding:
            setupRow(fans)
                .frame(height: Self.chipHeight)
        }
    }

    private static let chipHeight: CGFloat = 18

    /// Auto · Max · Boost · the preset in use (or "Presets"), then a
    /// status glyph when something needs saying.
    private func chips(_ fans: FanController) -> some View {
        let boosting = fans.boost != nil
        let active = fans.activePreset
        return HStack(spacing: 4) {
            chip(lang.t("fans.mode.auto"), selected: fans.selection == .automatic && !boosting) {
                fans.cancelBoost()
                fans.select(.automatic)
            }
            chip(lang.t("fans.mode.max"), selected: fans.selection == .fullSpeed && !boosting) {
                fans.cancelBoost()
                fans.select(.fullSpeed)
            }
            boostChip(fans)
            if !fans.presets.isEmpty {
                chip(
                    active?.name ?? lang.t("fans.presets"),
                    trailingImage: "chevron.down",
                    selected: active != nil && !boosting,
                    help: lang.t("fans.presets.help")
                ) {
                    withAnimation(.easeInOut(duration: 0.15)) { picker = .preset }
                }
                .layoutPriority(-1)
            }
            Spacer(minLength: 0)
            statusGlyph(fans)
        }
        .disabled(!canCommand(fans))
    }

    @ViewBuilder
    private func boostChip(_ fans: FanController) -> some View {
        if let boost = fans.boost {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                chip(
                    FanBoost.countdown(boost.remaining(at: context.date)),
                    systemImage: "bolt.fill",
                    selected: true,
                    help: lang.t("fans.boost.cancelHelp")
                ) {
                    fans.cancelBoost()
                }
            }
            .fixedSize()
        } else {
            chip(lang.t("fans.boost"), systemImage: "bolt", selected: false, help: lang.t("fans.boost.help")) {
                withAnimation(.easeInOut(duration: 0.15)) { picker = .boost }
            }
        }
    }

    private func boostPicker(_ fans: FanController) -> some View {
        HStack(spacing: 4) {
            Text(lang.t("fans.boost.for"))
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.5))
                .fixedSize()
            ForEach(FanBoost.durations, id: \.self) { minutes in
                chip(lang.t("fans.boost.minutes", minutes), selected: false) {
                    fans.startBoost(minutes: minutes)
                    withAnimation(.easeInOut(duration: 0.15)) { picker = nil }
                }
            }
            Spacer(minLength: 0)
            closeButton
        }
    }

    /// Every preset that fits, then "More…" (Settings) for the rest.
    private func presetPicker(_ fans: FanController) -> some View {
        let presets = fans.presets
        return HStack(spacing: 4) {
            ViewThatFits(in: .horizontal) {
                ForEach((1...max(1, presets.count)).reversed(), id: \.self) { count in
                    HStack(spacing: 4) {
                        ForEach(presets.prefix(count)) { preset in
                            chip(preset.name, selected: fans.selection == .preset(preset.id) && fans.boost == nil) {
                                fans.cancelBoost()
                                fans.select(.preset(preset.id))
                                withAnimation(.easeInOut(duration: 0.15)) { picker = nil }
                            }
                        }
                        if count < presets.count {
                            chip(lang.t("fans.presets.more"), selected: false, help: lang.t("fans.setup.help")) {
                                picker = nil
                                fans.openSettings?()
                            }
                        }
                    }
                }
            }
            Spacer(minLength: 0)
            closeButton
        }
    }

    private var closeButton: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.15)) { picker = nil }
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(.white.opacity(0.5))
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(NotchPlainButtonStyle())
        .accessibilityLabel(lang.t("fans.picker.close"))
    }

    /// Hot (the safety override is on), a failed write, or fans this Mac
    /// won't let anyone drive: a glyph with the detail on hover.
    @ViewBuilder
    private func statusGlyph(_ fans: FanController) -> some View {
        if fans.isSafetyEngaged {
            statusLabel("flame.fill", lang.t("fans.safety.short"), tint: .orange, help: lang.t("fans.safety.engaged"))
        } else if let error = fans.lastError {
            statusLabel("exclamationmark.triangle.fill", nil, tint: .orange, help: error)
        } else if !fans.canControl {
            statusLabel("lock.fill", nil, tint: .white.opacity(0.4), help: lang.t("fans.unsupported"))
        }
    }

    private func statusLabel(_ systemImage: String, _ text: String?, tint: Color, help: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: systemImage)
                .font(.system(size: 9, weight: .bold))
            if let text {
                Text(text)
                    .font(.system(size: 10, weight: .semibold))
                    .lineLimit(1)
            }
        }
        .foregroundStyle(tint)
        .fixedSize()
        .help(help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(help)
    }

    private func setupRow(_ fans: FanController) -> some View {
        let (message, action): (String, String) = switch fans.helperState {
        case .outdated: (lang.t("fans.setup.outdated"), lang.t("fans.setup.update"))
        case .notResponding: (lang.t("fans.setup.notResponding"), lang.t("fans.setup.fix"))
        default: (lang.t("fans.setup.notInstalled"), lang.t("fans.setup.install"))
        }
        return HStack(spacing: 6) {
            Text(message)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.42))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            chip(action, systemImage: "gearshape", selected: false, help: lang.t("fans.setup.help")) {
                fans.openSettings?()
            }
        }
    }

    private func canCommand(_ fans: FanController) -> Bool {
        fans.helperState == .ready && fans.canControl
    }

    private func chip(
        _ title: String,
        systemImage: String? = nil,
        trailingImage: String? = nil,
        selected: Bool,
        help: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 8, weight: .bold))
                }
                Text(title)
                    .font(.system(size: 10, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                if let trailingImage {
                    Image(systemName: trailingImage)
                        .font(.system(size: 7, weight: .bold))
                        .opacity(0.7)
                }
            }
            .foregroundStyle(selected ? Color.black.opacity(0.85) : .white.opacity(0.78))
            .padding(.horizontal, 7)
            .frame(height: Self.chipHeight)
            .background(Capsule().fill(selected ? Color.white.opacity(0.88) : .white.opacity(0.07)))
            .overlay(Capsule().stroke(.white.opacity(selected ? 0 : 0.09), lineWidth: 0.5))
            .contentShape(Capsule())
            .fixedSize(horizontal: trailingImage == nil, vertical: true)
        }
        .buttonStyle(NotchPlainButtonStyle())
        .help(help ?? "")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: Chrome

    private func label(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 9, weight: .bold, design: .monospaced))
            .tracking(0.6)
            .foregroundStyle(.white.opacity(0.42))
            .lineLimit(1)
    }

    private func meta(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(.white.opacity(0.4))
            .lineLimit(1)
            .truncationMode(.tail)
    }

    static func temperatureTint(_ celsius: Double?) -> Color {
        guard let celsius else { return .white.opacity(0.4) }
        switch celsius {
        case 95...: return .red.opacity(0.95)
        case 80..<95: return .orange.opacity(0.95)
        default: return .white.opacity(0.9)
        }
    }

    static func stateTint(_ state: ThermalPressure) -> Color {
        switch state {
        case .nominal, .fair: .white.opacity(0.5)
        case .serious: .orange.opacity(0.95)
        case .critical: .red.opacity(0.95)
        }
    }

    private func thermalStateText(_ state: ThermalPressure) -> String {
        switch state {
        case .nominal: lang.t("island.system.thermal.nominal")
        case .fair: lang.t("island.system.thermal.fair")
        case .serious: lang.t("island.system.thermal.serious")
        case .critical: lang.t("island.system.thermal.critical")
        }
    }
}
