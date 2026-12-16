import SwiftUI
import UniformTypeIdentifiers

/// Settings for the Vitals tab's widgets: one row per widget in the tab's
/// order (drag a row by its handle to move it, the switch shows or hides
/// it), each widget's few options inline, the display options (graphs,
/// temperature unit) under them, and Reset. Edits the same saved layout as
/// the notch's press-and-hold arrange mode (`VitalsLayoutStore`), so the
/// two always agree.
///
/// Self-contained: build it with `VitalsWidgetsSettingsCard(model:)` and
/// put it on a settings page; it brings its own card, title and Reset.
struct VitalsWidgetsSettingsCard: View {
    private let store: VitalsLayoutStore
    private let lang: LanguageManager

    @State private var dragged: VitalsWidget?
    @State private var showsNetworkLines: Bool

    init(model: AppModel) {
        self.init(store: model.vitalsLayout, lang: model.lang)
    }

    /// `showsNetworkLines` opens the Network row's line choices (for renders).
    init(store: VitalsLayoutStore, lang: LanguageManager = .shared, showsNetworkLines: Bool = false) {
        self.store = store
        self.lang = lang
        _showsNetworkLines = State(initialValue: showsNetworkLines)
    }

    private var layout: VitalsLayout { store.layout }

    var body: some View {
        SettingsCard(
            title: lang.t("vitals.widgets.settings.title"),
            subtitle: lang.t("vitals.widgets.settings.subtitle")
        ) {
            // The Figures card has its own Reset, so this one leaves the
            // figures be.
            if layout.withDefaultFigures != .default {
                Button(lang.t("vitals.widgets.settings.reset")) {
                    withAnimation(.smooth(duration: 0.25)) { store.resetKeepingFigures() }
                }
                .buttonStyle(SettingsCapsuleButtonStyle())
                .accessibilityIdentifier("vitals-widgets-reset")
            }
        } content: {
            ForEach(Array(layout.order.enumerated()), id: \.element) { index, widget in
                if index > 0 {
                    SettingsRowDivider(leadingInset: Self.labelInset)
                }
                widgetRow(widget)
            }
            SettingsRowDivider()
            SettingsToggleRow(
                lang.t("vitals.widgets.graphs"),
                subtitle: lang.t("vitals.widgets.graphs.detail"),
                isOn: binding(\.showsGraphs)
            )
            SettingsRowDivider()
            SettingsPickerRow(
                lang.t("vitals.widgets.temperature"),
                subtitle: lang.t("vitals.widgets.temperature.detail"),
                selection: binding(\.temperatureUnit),
                style: .segmented,
                segments: VitalsTemperatureUnit.allCases.map {
                    SettingsSegment($0, lang.t("vitals.widgets.temperature.\($0.rawValue)"))
                }
            )
        }
        .animation(.smooth(duration: 0.25), value: layout)
    }

    /// Where row text starts: past the handle and the glyph tile.
    private static let labelInset: CGFloat = 14 + 10 + 28 + 12

    // MARK: Widget rows

    private func widgetRow(_ widget: VitalsWidget) -> some View {
        let isShown = layout.isShown(widget)
        let isLastShown = isShown && !layout.canHide(widget)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 0) {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(SettingsTheme.paper.opacity(0.32))
                    .frame(width: 14)
                    .help(lang.t("vitals.widgets.settings.dragHelp"))
                    .padding(.trailing, 10)
                SettingsGlyphTile(systemName: widget.systemImage, size: 28, tint: isShown ? .graphite : nil)
                    .opacity(isShown ? 1 : 0.55)
                    .padding(.trailing, 12)
                SettingsRowLabel(title: lang.t(widget.titleKey), subtitle: lang.t("\(widget.titleKey).detail"))
                    .opacity(isShown ? 1 : 0.6)
                    .accessibilityHidden(true)
                HStack(spacing: 12) {
                    if isShown {
                        option(widget)
                    }
                    Toggle(lang.t(widget.titleKey), isOn: Binding(
                        get: { layout.isShown(widget) },
                        set: { isOn in store.update { $0.setShown(widget, isOn) } }
                    ))
                    .labelsHidden()
                    .toggleStyle(SettingsSwitchToggleStyle())
                    .disabled(isLastShown)
                    .help(isLastShown ? lang.t("vitals.widgets.settings.lastOn") : "")
                    .accessibilityIdentifier("vitals-widgets-toggle-\(widget.rawValue)")
                }
                .fixedSize()
                .padding(.leading, 12)
            }
            if widget == .network, isShown, showsNetworkLines {
                networkLines
                    .padding(.leading, Self.labelInset)
                    .transition(.opacity)
            }
        }
        .padding(.vertical, 11)
        .contentShape(Rectangle())
        .onDrag {
            dragged = widget
            return NSItemProvider(object: widget.rawValue as NSString)
        }
        .onDrop(of: [.text], delegate: VitalsRowDropDelegate(target: widget, store: store, dragged: $dragged))
        .contextMenu {
            Button(lang.t("vitals.widgets.settings.moveUp")) { move(widget, by: -1) }
                .disabled(widget == layout.order.first)
            Button(lang.t("vitals.widgets.settings.moveDown")) { move(widget, by: 1) }
                .disabled(widget == layout.order.last)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(lang.t(widget.titleKey))
        .accessibilityAction(named: lang.t("vitals.widgets.settings.moveUp")) { move(widget, by: -1) }
        .accessibilityAction(named: lang.t("vitals.widgets.settings.moveDown")) { move(widget, by: 1) }
        .accessibilityIdentifier("vitals-widgets-row-\(widget.rawValue)")
    }

    /// The one option a widget has, beside its switch.
    @ViewBuilder
    private func option(_ widget: VitalsWidget) -> some View {
        switch widget {
        case .storage:
            SettingsMenuPicker(
                lang.t("vitals.widgets.storage.volumes"),
                selection: binding(\.storageVolumes),
                segments: VitalsStorageVolumes.allCases.map {
                    SettingsSegment($0, lang.t("vitals.widgets.storage.\($0.rawValue)"))
                }
            )
        case .network:
            Button {
                withAnimation(.smooth(duration: 0.2)) { showsNetworkLines.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Text(lang.t("vitals.widgets.network.lines"))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .rotationEffect(.degrees(showsNetworkLines ? 180 : 0))
                }
            }
            .buttonStyle(SettingsCapsuleButtonStyle())
            .accessibilityValue(showsNetworkLines ? lang.t("vitals.widgets.settings.options") : "")
            .accessibilityIdentifier("vitals-widgets-network-lines")
        default:
            EmptyView()
        }
    }

    /// The Network card's lines as chips: click one to show or hide it.
    private var networkLines: some View {
        VStack(alignment: .leading, spacing: 8) {
            ChipFlowLayout(spacing: 6) {
                // The card's front lines, then its back's.
                ForEach(VitalsNetworkRow.allCases.filter { !$0.isOnBack } + VitalsNetworkRow.allCases.filter(\.isOnBack), id: \.self) { row in
                    lineChip(row)
                }
            }
            Text(lang.t("vitals.widgets.network.linesNote"))
                .font(SettingsMetrics.rowSubtitleFont)
                .foregroundStyle(.secondary)
        }
    }

    private func lineChip(_ row: VitalsNetworkRow) -> some View {
        let isOn = layout.showsNetworkRow(row)
        return Button {
            withAnimation(.smooth(duration: 0.2)) {
                store.update { $0.setNetworkRow(row, shown: !isOn) }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: isOn ? "checkmark" : "eye.slash")
                    .font(.system(size: 9.5, weight: .bold))
                Text(lang.t(Self.lineTitleKey(row)))
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .fixedSize()
            }
            .foregroundStyle(SettingsTheme.paper.opacity(isOn ? 0.9 : 0.4))
            .padding(.horizontal, 11)
            .frame(height: 26)
            .background(SettingsTheme.paper.opacity(isOn ? 0.08 : 0.03), in: Capsule())
            .overlay { Capsule().stroke(SettingsTheme.paper.opacity(0.1), lineWidth: 0.5) }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(lang.t(Self.lineTitleKey(row)))
        .accessibilityValue(isOn ? "" : lang.t("vitals.widgets.off"))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    /// The same words the card uses for its lines.
    static func lineTitleKey(_ row: VitalsNetworkRow) -> String {
        switch row {
        case .signal: "island.system.net.signal"
        case .ipv4: "island.system.net.ipv4"
        case .router: "island.system.net.router"
        case .ipv6: "island.system.net.ipv6"
        case .dns: "island.system.net.dns"
        case .publicIP: "island.system.net.publicIP"
        case .uptime: "island.system.uptime"
        case .speedTest: "island.system.net.speedTest.title"
        }
    }

    // MARK: Editing

    private func move(_ widget: VitalsWidget, by offset: Int) {
        withAnimation(.smooth(duration: 0.25)) {
            store.update { $0.move(widget, inOrderBy: offset) }
        }
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<VitalsLayout, Value>) -> Binding<Value> {
        Binding(
            get: { store.layout[keyPath: keyPath] },
            set: { value in store.update { $0[keyPath: keyPath] = value } }
        )
    }
}

/// Reorders as a dragged row passes over another, so the list shows the
/// result before the drop (as Notch Tabs' chips do).
private struct VitalsRowDropDelegate: DropDelegate {
    let target: VitalsWidget
    let store: VitalsLayoutStore
    @Binding var dragged: VitalsWidget?

    @MainActor
    func dropEntered(info: DropInfo) {
        guard let dragged, dragged != target, let index = store.layout.order.firstIndex(of: target) else { return }
        withAnimation(.smooth(duration: 0.25)) {
            store.update { $0.move(dragged, toOrderIndex: index) }
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        dragged = nil
        return true
    }
}
