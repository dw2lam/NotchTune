import SwiftUI

/// Settings → Fans: the helper (install, update, remove), what the fans do,
/// Boost, and the presets with their curve editor.
struct FanSettingsPane: View {
    var model: AppModel

    private var lang: LanguageManager { model.lang }

    var body: some View {
        SettingsPane(
            title: lang.t("settings.tab.fans"),
            subtitle: lang.t("settings.fans.hero"),
            systemImage: "fan"
        ) {
            FanSettingsContent(fans: model.fans, lang: lang)
        }
        .onAppear { Task { await model.fans.refreshHelperStatus() } }
        .readsFansWhileSeen(model.fans)
    }
}

extension View {
    /// Keeps the fans' readings coming (`FanController.observe`) only while
    /// this can be seen: a view in a minimized or covered Settings window
    /// never disappears.
    func readsFansWhileSeen(_ fans: FanController) -> some View {
        modifier(FanReadingsWhileSeen(fans: fans))
    }
}

private struct FanReadingsWhileSeen: ViewModifier {
    let fans: FanController

    @Environment(\.settingsWindowIsOnScreen) private var isOnScreen
    @State private var observer = UUID()

    func body(content: Content) -> some View {
        content
            .onAppear { if isOnScreen { fans.observe(observer) } }
            .onChange(of: isOnScreen) { _, isOnScreen in
                if isOnScreen { fans.observe(observer) } else { fans.stopObserving(observer) }
            }
            .onDisappear { fans.stopObserving(observer) }
    }
}

/// The pane's cards, apart from the pane scaffold so a test can render them.
struct FanSettingsContent: View {
    var fans: FanController
    var lang: LanguageManager = .shared

    @State private var editingID: UUID?

    init(fans: FanController, lang: LanguageManager = .shared, editing: UUID? = nil) {
        self.fans = fans
        self.lang = lang
        _editingID = State(initialValue: editing)
    }

    private var isFanless: Bool {
        fans.reading != nil && fans.fans.isEmpty
    }

    private var isReady: Bool {
        fans.helperState == .ready && fans.canControl
    }

    /// The first fan's range, for showing levels in rpm.
    private var range: (min: Double, max: Double)? {
        guard let fan = fans.fans.first, fan.maxRPM > fan.minRPM, fan.minRPM > 0 else { return nil }
        return (fan.minRPM, fan.maxRPM)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsMetrics.sectionSpacing) {
            if isFanless {
                SettingsCard(title: lang.t("settings.fans.fanless.title"), footer: lang.t("settings.fans.fanless.footer")) {
                    SettingsRow(lang.t("settings.fans.temperature"), subtitle: lang.t("settings.fans.fanless.detail")) {
                        Text(SystemMetricsFormat.celsius(fans.reading?.cpuCelsius))
                            .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    }
                }
            } else {
                helperCard
                modeCard
                presetsCard
                if let editingID, let preset = fans.presets.first(where: { $0.id == editingID }) {
                    editorCard(preset)
                }
            }
        }
    }

    // MARK: Helper

    private var helperCard: some View {
        SettingsCard(title: lang.t("settings.fans.helper.title"), footer: lang.t("settings.fans.helper.footer")) {
            SettingsRow(helperTitle, subtitle: helperSubtitle) {
                helperAccessory
            }
        }
    }

    private var helperTitle: String {
        switch fans.helperState {
        case .ready: lang.t("settings.fans.helper.ready")
        case .notInstalled: lang.t("settings.fans.helper.notInstalled")
        case .notBundled: lang.t("settings.fans.helper.notBundled")
        case .outdated: lang.t("settings.fans.helper.outdated")
        case .notResponding: lang.t("settings.fans.helper.notResponding")
        case .installing: lang.t("settings.fans.helper.installing")
        case .unknown: lang.t("settings.fans.helper.checking")
        }
    }

    private var helperSubtitle: String {
        switch fans.helperState {
        case .ready: lang.t("settings.fans.helper.ready.detail")
        case .notBundled: lang.t("settings.fans.helper.notBundled.detail")
        case .outdated(let installed): lang.t("settings.fans.helper.outdated.detail", installed)
        case .notResponding: lang.t("settings.fans.helper.notResponding.detail")
        default: lang.t("settings.fans.helper.notInstalled.detail")
        }
    }

    @ViewBuilder
    private var helperAccessory: some View {
        switch fans.helperState {
        case .ready:
            HStack(spacing: 10) {
                SettingsStatusBadge(text: lang.t("settings.fans.helper.badge.installed"))
                Button(lang.t("settings.fans.helper.uninstall"), role: .destructive) {
                    Task { await fans.uninstallHelper() }
                }
            }
        case .notInstalled:
            Button(lang.t("settings.fans.helper.install")) {
                Task { await fans.installHelper() }
            }
            .buttonStyle(SettingsAccentButtonStyle())
        case .outdated:
            Button(lang.t("settings.fans.helper.update")) {
                Task { await fans.installHelper() }
            }
            .buttonStyle(SettingsAccentButtonStyle())
        case .notResponding:
            HStack(spacing: 10) {
                Button(lang.t("settings.fans.helper.uninstall"), role: .destructive) {
                    Task { await fans.uninstallHelper() }
                }
                Button(lang.t("settings.fans.helper.reinstall")) {
                    Task { await fans.installHelper() }
                }
                .buttonStyle(SettingsAccentButtonStyle())
            }
        case .installing, .unknown:
            ProgressView().controlSize(.small)
        case .notBundled:
            SettingsStatusBadge(
                text: lang.t("settings.fans.helper.badge.unavailable"),
                systemImage: "exclamationmark.triangle.fill",
                color: SettingsTheme.caution
            )
        }
    }

    // MARK: Mode

    private var modeCard: some View {
        SettingsCard(title: lang.t("settings.fans.mode.title"), footer: safetyFooter) {
            SettingsRow {
                SettingsRowLabel(title: lang.t("settings.fans.mode"), subtitle: liveSummary)
                    .accessibilityHidden(true)
            } accessory: {
                SettingsMenuPicker(
                    lang.t("settings.fans.mode"),
                    selection: Binding(get: { fans.selection }, set: { fans.select($0) }),
                    sections: modeSections
                )
                .accessibilityHint(liveSummary)
            }
            .disabled(!isReady)
            SettingsRowDivider()
            SettingsRow(lang.t("settings.fans.boost"), subtitle: lang.t("settings.fans.boost.detail")) {
                boostControls
            }
            .disabled(!isReady)
            if let status = statusText {
                SettingsRowDivider()
                SettingsRow(status.title, subtitle: status.detail) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(SettingsTheme.caution)
                }
            }
        }
    }

    /// macOS's own control and full speed, then a line, then the presets
    /// under their own header.
    var modeSections: [(title: String?, segments: [SettingsSegment<FanSelection>])] {
        let builtIn = [
            SettingsSegment(FanSelection.automatic, lang.t("settings.fans.mode.automatic")),
            SettingsSegment(FanSelection.fullSpeed, lang.t("settings.fans.mode.fullSpeed")),
        ]
        let presets = fans.presets.map { SettingsSegment(FanSelection.preset($0.id), $0.name) }
        return presets.isEmpty
            ? [(nil, builtIn)]
            : [(nil, builtIn), (lang.t("settings.fans.mode.presets"), presets)]
    }

    /// "CPU 56°C · Fan 1 2,894 rpm · Fan 2 3,130 rpm".
    private var liveSummary: String {
        var parts = ["\(lang.t("island.system.temperature")) \(SystemMetricsFormat.celsius(fans.reading?.cpuCelsius))"]
        for fan in fans.fans {
            var text = "\(lang.t("island.system.fan", fan.index + 1)) \(SystemMetricsFormat.rpm(fan.rpm))"
            if fans.isControlling, let target = fans.targets[fan.index] {
                text += " → \(SystemMetricsFormat.rpm(target))"
            }
            parts.append(text)
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var boostControls: some View {
        if let boost = fans.boost {
            HStack(spacing: 10) {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(lang.t("settings.fans.boost.left", FanBoost.countdown(boost.remaining(at: context.date))))
                        .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Button(lang.t("settings.fans.boost.stop")) { fans.cancelBoost() }
            }
        } else {
            HStack(spacing: 6) {
                ForEach(FanBoost.durations, id: \.self) { minutes in
                    Button(lang.t("settings.fans.boost.minutes", minutes)) {
                        fans.startBoost(minutes: minutes)
                    }
                }
            }
        }
    }

    private var safetyFooter: String {
        lang.t(
            "settings.fans.safety.footer",
            SystemMetricsFormat.celsius(FanThermalSafety.engageCelsius),
            SystemMetricsFormat.celsius(FanThermalSafety.releaseCelsius)
        )
    }

    private var statusText: (title: String, detail: String)? {
        if fans.isSafetyEngaged {
            return (lang.t("settings.fans.safety.engaged"), lang.t("settings.fans.safety.engaged.detail", SystemMetricsFormat.celsius(FanThermalSafety.releaseCelsius)))
        }
        if let error = fans.lastError {
            return (lang.t("settings.fans.error"), error)
        }
        if fans.helperState == .ready, !fans.canControl {
            return (lang.t("fans.unsupported"), lang.t("settings.fans.unsupported.detail"))
        }
        return nil
    }

    // MARK: Presets

    private var presetsCard: some View {
        SettingsCard(title: lang.t("settings.fans.presets.title"), subtitle: lang.t("settings.fans.presets.subtitle")) {
            HStack(spacing: 8) {
                Button(lang.t("settings.fans.presets.newCurve")) {
                    let preset = fans.addPreset(name: lang.t("settings.fans.presets.newCurveName"), kind: .curve(.balanced))
                    editingID = preset.id
                }
                Button(lang.t("settings.fans.presets.newFixed")) {
                    let preset = fans.addPreset(name: lang.t("settings.fans.presets.newFixedName"), kind: .fixed(level: 0.5))
                    editingID = preset.id
                }
            }
        } content: {
            if fans.presets.isEmpty {
                SettingsRow(lang.t("settings.fans.presets.empty")) { EmptyView() }
            }
            ForEach(Array(fans.presets.enumerated()), id: \.element.id) { index, preset in
                if index > 0 { SettingsRowDivider() }
                presetRow(preset)
            }
        }
    }

    private func presetRow(_ preset: FanPreset) -> some View {
        let isActive = fans.selection == .preset(preset.id)
        return SettingsRow(preset.name, subtitle: summary(preset)) {
            HStack(spacing: 8) {
                if isActive {
                    SettingsStatusBadge(text: lang.t("settings.fans.presets.active"))
                } else {
                    Button(lang.t("settings.fans.presets.use")) { fans.select(.preset(preset.id)) }
                        .disabled(!isReady)
                }
                SettingsIconButton(
                    systemName: editingID == preset.id ? "pencil.circle.fill" : "pencil",
                    help: lang.t("settings.fans.presets.edit")
                ) {
                    editingID = editingID == preset.id ? nil : preset.id
                }
                SettingsIconButton(
                    systemName: "trash",
                    help: lang.t("settings.fans.presets.delete"),
                    tint: SettingsTheme.critical.opacity(0.9)
                ) {
                    if editingID == preset.id { editingID = nil }
                    fans.deletePreset(preset.id)
                }
            }
        }
    }

    private func summary(_ preset: FanPreset) -> String {
        let kind: String = switch preset.kind {
        case .curve(let curve): lang.t("settings.fans.presets.curveSummary", curve.points.count)
        case .fixed(let level): lang.t("settings.fans.presets.fixedSummary", speedText(level))
        }
        guard let scope = preset.fans, fans.fans.count > 1 else { return kind }
        let names = scope.sorted().map { lang.t("island.system.fan", $0 + 1) }.joined(separator: ", ")
        return "\(kind) · \(names)"
    }

    private func speedText(_ level: Double) -> String {
        guard let range else { return SystemMetricsFormat.percent(level) }
        return SystemMetricsFormat.rpm((FanLevel.rpm(level, minRPM: range.min, maxRPM: range.max) / 10).rounded() * 10)
    }

    // MARK: Editor

    private func editorCard(_ preset: FanPreset) -> some View {
        SettingsCard(title: lang.t("settings.fans.editor.title", preset.name)) {
            Button(lang.t("settings.fans.editor.done")) { editingID = nil }
        } content: {
            SettingsRow(lang.t("settings.fans.editor.name")) {
                TextField(
                    lang.t("settings.fans.editor.name"),
                    text: Binding(get: { preset.name }, set: { name in
                        var edited = preset
                        edited.name = String(name.prefix(24))
                        fans.updatePreset(edited)
                    })
                )
                .textFieldStyle(.roundedBorder)
                .frame(width: 180)
            }
            SettingsRowDivider()
            SettingsPickerRow(
                lang.t("settings.fans.editor.kind"),
                selection: Binding(get: { preset.kind.isCurve }, set: { isCurve in
                    var edited = preset
                    edited.kind = isCurve ? .curve(.balanced) : .fixed(level: 0.5)
                    if edited.kind.isCurve != preset.kind.isCurve { fans.updatePreset(edited) }
                }),
                style: .segmented,
                segments: [
                    SettingsSegment(true, lang.t("settings.fans.editor.kind.curve")),
                    SettingsSegment(false, lang.t("settings.fans.editor.kind.fixed")),
                ]
            )
            if fans.fans.count > 1 {
                SettingsRowDivider()
                SettingsPickerRow(
                    lang.t("settings.fans.editor.fans"),
                    selection: Binding(get: { preset.fans?.first ?? -1 }, set: { fan in
                        var edited = preset
                        edited.fans = fan < 0 ? nil : [fan]
                        fans.updatePreset(edited)
                    }),
                    segments: [SettingsSegment(-1, lang.t("settings.fans.editor.fans.all"))]
                        + fans.fans.map { SettingsSegment($0.index, lang.t("island.system.fan", $0.index + 1)) }
                )
            }
            SettingsRowDivider()
            switch preset.kind {
            case .curve(let curve):
                SettingsStackedRow(lang.t("settings.fans.editor.curve"), subtitle: lang.t("settings.fans.editor.curve.detail")) {
                    FanCurveEditor(
                        curve: curve,
                        minRPM: range?.min,
                        maxRPM: range?.max,
                        currentCelsius: fans.reading?.cpuCelsius,
                        lang: lang
                    ) { edited in
                        var updated = preset
                        updated.kind = .curve(edited)
                        fans.updatePreset(updated)
                    }
                }
            case .fixed(let level):
                FanFixedSpeedRow(
                    level: level,
                    title: lang.t("settings.fans.editor.speed"),
                    speedText: speedText
                ) { edited in
                    var updated = preset
                    updated.kind = .fixed(level: edited)
                    fans.updatePreset(updated)
                }
            }
        }
    }
}

/// The fixed speed's slider: moves freely, saves when let go.
private struct FanFixedSpeedRow: View {
    var level: Double
    var title: String
    var speedText: (Double) -> String
    var onCommit: (Double) -> Void

    @State private var live: Double?

    var body: some View {
        SettingsStackedRow(title) {
            HStack(spacing: 12) {
                Slider(
                    value: Binding(get: { live ?? level }, set: { live = $0 }),
                    in: 0...1,
                    onEditingChanged: { editing in
                        if !editing, let live {
                            onCommit(live)
                            self.live = nil
                        }
                    }
                )
                Text(speedText(live ?? level))
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .frame(minWidth: 86, alignment: .trailing)
            }
        }
    }
}

extension FanPresetKind {
    var isCurve: Bool {
        if case .curve = self { return true }
        return false
    }
}
