import AppKit
import SwiftUI

/// A value that copies itself on click: a faint highlight on hover, a
/// brief "Copied" in its place after. The tooltip carries the full value
/// (handy when an IPv6 address is cut short).
struct SystemCopyableValue: View {
    var text: String
    /// What goes on the clipboard, when it differs from what's shown.
    var copyText: String?
    var lang: LanguageManager = .shared

    @State private var isHovered = false
    @State private var showsCopied = false
    @State private var resetTask: Task<Void, Never>?

    var body: some View {
        Button(action: copy) {
            Text(text)
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(isHovered ? 1 : 0.86))
                .lineLimit(1)
                .truncationMode(.middle)
                .opacity(showsCopied ? 0 : 1)
                .overlay(alignment: .leading) {
                    if showsCopied {
                        HStack(spacing: 3) {
                            Image(systemName: "checkmark")
                                .font(.system(size: 8, weight: .heavy))
                            Text(lang.t("island.system.copied"))
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .foregroundStyle(IslandDesignPalette.Status.completed)
                        .fixedSize()
                        .transition(.opacity)
                    }
                }
                .padding(.horizontal, 3)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(.white.opacity(isHovered ? 0.08 : 0))
                )
                .padding(.horizontal, -3)
                .contentShape(Rectangle())
        }
        .buttonStyle(NotchPlainButtonStyle())
        .onHover { isHovered = $0 }
        .help(lang.t("island.system.copyHelp", copyText ?? text))
        .accessibilityLabel(text)
        .accessibilityHint(lang.t("island.system.copyHint"))
        .onDisappear { resetTask?.cancel() }
    }

    private func copy() {
        SystemActions.copy(copyText ?? text)
        withAnimation(.easeOut(duration: 0.12)) { showsCopied = true }
        resetTask?.cancel()
        resetTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.2)) { showsCopied = false }
        }
    }
}

/// The top three processes, filling the space a tile's graph and footer
/// normally take (so flipping a tile never changes the panel's height).
struct SystemProcessList: View {
    /// Nil while the first figures are measured.
    var rows: [TopProcessesMonitor.Row]?
    var lang: LanguageManager = .shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let rows, !rows.isEmpty {
                ForEach(rows) { row in
                    rowView(row)
                        .frame(maxHeight: .infinity)
                }
                // Keep rows the same height when fewer than three show.
                ForEach(0..<max(0, TopProcessesMonitor.rowLimit - rows.count), id: \.self) { _ in
                    Color.clear.frame(maxHeight: .infinity)
                }
            } else {
                Text(lang.t(rows == nil ? "island.system.processes.measuring" : "island.system.processes.none"))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white.opacity(0.4))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .help(lang.t("island.system.processes.scope"))
        .animation(.easeInOut(duration: 0.2), value: rows?.map(\.pid))
    }

    private func rowView(_ row: TopProcessesMonitor.Row) -> some View {
        HStack(spacing: 6) {
            Group {
                if let icon = row.icon {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                } else {
                    Image(systemName: "gearshape")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.36))
                }
            }
            .frame(width: 12, height: 12)
            Text(row.name)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.74))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            Text(row.valueText)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.86))
                .fixedSize()
                .contentTransition(.numericText())
        }
        .accessibilityElement(children: .combine)
    }
}

/// The battery tile's detail face: health, cycles, condition and charger,
/// in two rows that fit where the bar and footer were.
struct SystemBatteryDetails: View {
    var battery: BatteryReading
    var lang: LanguageManager = .shared

    var body: some View {
        let health = battery.health
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 6, verticalSpacing: 0) {
            GridRow {
                cell("island.system.battery.capacity", health?.capacityPercent.map { "\($0)%" })
                    .help(capacityHelp(health))
                cell("island.system.battery.cycles", health?.cycleCount.map(String.init))
            }
            .frame(maxHeight: .infinity)
            GridRow {
                cell(
                    "island.system.battery.condition",
                    health.map { conditionText($0.condition) } ?? lang.t("island.system.battery.condition.normal"),
                    tint: health?.condition == .serviceRecommended ? .orange.opacity(0.9) : nil
                )
                cell("island.system.battery.adapter", adapterText)
            }
            .frame(maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var adapterText: String {
        guard battery.isPluggedIn else { return lang.t("island.system.battery.noAdapter") }
        return battery.health?.adapterWatts.map { lang.t("island.system.battery.watts", $0) } ?? "—"
    }

    private func conditionText(_ condition: BatteryHealth.Condition) -> String {
        switch condition {
        case .normal: lang.t("island.system.battery.condition.normal")
        case .serviceRecommended: lang.t("island.system.battery.condition.service")
        }
    }

    private func capacityHelp(_ health: BatteryHealth?) -> String {
        guard let full = health?.fullChargeCapacity, let design = health?.designCapacity else { return "" }
        return lang.t(
            "island.system.battery.capacityHelp",
            full.formatted(.number.grouping(.automatic)),
            design.formatted(.number.grouping(.automatic))
        )
    }

    private func cell(_ key: String, _ text: String?, tint: Color? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(lang.t(key).uppercased())
                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                .tracking(0.5)
                .foregroundStyle(.white.opacity(0.4))
                .lineLimit(1)
                .fixedSize()
            Text(text ?? "—")
                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                .foregroundStyle(tint ?? .white.opacity(text == nil ? 0.3 : 0.86))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// A small "open the full tool" arrow at the end of a section header.
struct SystemHeaderLink: View {
    var help: String
    var action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.up.forward.app")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(.white.opacity(isHovered ? 0.8 : 0.34))
                .frame(width: 16, height: 14)
                .contentShape(Rectangle())
        }
        .buttonStyle(NotchPlainButtonStyle())
        .onHover { isHovered = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}
