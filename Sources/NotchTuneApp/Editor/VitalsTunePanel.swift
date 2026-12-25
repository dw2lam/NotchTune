import SwiftUI

/// One Vitals widget's options, under the widget itself, which shows every
/// change as it's made. The same saved layout as Settings › Vitals.
struct VitalsTunePanel: View {
    let widget: VitalsWidget
    var store: VitalsLayoutStore
    var lang: LanguageManager
    var alerts: VitalsAlerts? = nil
    /// This Mac hasn't got what it shows (fans, a battery), so none of its
    /// options would change anything.
    var isBare = false
    var back: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if isBare {
                Text("There's nothing to change here on this Mac.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.5))
                    .frame(maxWidth: .infinity, minHeight: 32)
            } else {
                options
            }
        }
        .padding(.top, 2)
    }

    private var options: some View {
        VStack(spacing: 8) {
            if widget.hasFigureChoice {
                row(lang.t("vitals.figures.title"), dial(
                    VitalsFigureStyle.allCases.map { ($0, lang.t("vitals.figures.\($0.rawValue)")) },
                    Binding(
                        get: { store.layout.figureStyle(for: widget) },
                        set: { style in store.update { $0.setFigureStyle(style, for: widget) } }
                    ), title: lang.t("vitals.figures.title")
                ))
            }
            if widget == .storage {
                row(lang.t("vitals.widgets.storage.volumes"), dial(
                    [(.all, "All"), (.hideEjectable, "Fixed"), (.startupOnly, "Startup")],
                    binding(\.storageVolumes), title: lang.t("vitals.widgets.storage.volumes")
                ))
            }
            if widget.showsTemperature {
                row(lang.t("vitals.widgets.temperature"), note: "Every widget", dial(
                    VitalsTemperatureUnit.allCases.map { ($0, lang.t("vitals.widgets.temperature.\($0.rawValue)")) },
                    binding(\.temperatureUnit), title: lang.t("vitals.widgets.temperature")
                ))
            }
            if widget.hasGraph {
                row(lang.t("vitals.widgets.graphs"), note: "Every widget", dial(
                    [(false, "Off"), (true, "On")], binding(\.showsGraphs), title: lang.t("vitals.widgets.graphs")
                ))
            }
            if let alerts {
                ForEach(widget.alerts, id: \.self) { kind in
                    row(kind.settingsTitle, note: "Alert", alertDial(kind, alerts))
                }
            }
            if widget == .network { lines }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Button(action: back) {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 10, weight: .bold))
                    Text("All Widgets")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .foregroundStyle(.white.opacity(0.7))
                .padding(.vertical, 5)
                .contentShape(Rectangle())
            }
            .buttonStyle(NotchPlainButtonStyle())
            Spacer(minLength: 0)
            if store.layout.canHide(widget) {
                LibraryPill("Remove", isProminent: false) {
                    NotchHaptics.play(.decline)
                    withAnimation(.smooth(duration: 0.3)) {
                        store.update { $0.hide(widget) }
                        back()
                    }
                }
            }
        }
    }

    private func row(_ title: String, note: String? = nil, _ dial: some View) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.85))
            if let note {
                Text(note)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.38))
            }
            Spacer(minLength: 8)
            dial
        }
        .frame(minHeight: 32)
    }

    /// Off, or what it speaks up at.
    private func alertDial(_ kind: SystemAlert.Kind, _ alerts: VitalsAlerts) -> some View {
        let limit = alerts.limit(kind)
        let choices: [(Int?, String)] = kind.limit.map { limit in limit.choices.map { ($0, "\($0)\(limit.unit)") } } ?? [(1, "On")]
        return dial([(nil, "Off")] + choices, Binding<Int?>(
            get: { alerts.isOn(kind) ? limit?.wrappedValue ?? 1 : nil },
            set: { value in
                if let value { limit?.wrappedValue = value }
                alerts.set(kind, value != nil)
            }
        ), title: kind.settingsTitle)
    }

    private func dial<Value: Hashable>(
        _ options: [(Value, String)], _ selection: Binding<Value>, title: String
    ) -> some View {
        RollDial(title, options: options.map { (value: $0.0, label: $0.1) }, selection: selection)
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<VitalsLayout, Value>) -> Binding<Value> {
        Binding(
            get: { store.layout[keyPath: keyPath] },
            set: { value in store.update { $0[keyPath: keyPath] = value } }
        )
    }

    /// The Network card's lines: click one to show or hide it.
    private var lines: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(lang.t("vitals.widgets.network.lines"))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.85))
            ChipFlowLayout(spacing: 6) {
                ForEach(VitalsNetworkRow.allCases.filter { !$0.isOnBack } + VitalsNetworkRow.allCases.filter(\.isOnBack), id: \.self) { row in
                    let isOn = store.layout.showsNetworkRow(row)
                    Button {
                        withAnimation(.smooth(duration: 0.2)) { store.update { $0.setNetworkRow(row, shown: !isOn) } }
                    } label: {
                        Text(lang.t(VitalsWidgetsSettingsCard.lineTitleKey(row)))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(isOn ? Color.black : .white.opacity(0.6))
                            .padding(.horizontal, 11)
                            .frame(height: 24)
                            .background(Color.white.opacity(isOn ? 0.9 : 0.09), in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(NotchPlainButtonStyle(haptic: .switches))
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension VitalsWidget {
    /// Shows a temperature, in the unit every widget shares.
    var showsTemperature: Bool { self == .cpu || self == .gpu || self == .fans || self == .battery }
    /// Draws a graph or bar that Graphs turns off.
    var hasGraph: Bool { self == .cpu || self == .gpu || self == .memory || self == .battery || self == .network }
}
