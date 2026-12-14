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

/// The battery tile's back, two pages (a click moves from one to the
/// next, like Stats' battery menu split in two): the battery itself
/// (health, cycles, charge, temperature, time, source), then the power
/// flowing (current, voltage, battery and system watts, the charger's load
/// and its live voltage and current). Each figure has a small gauge when it
/// has a scale, an icon when it doesn't. Three rows, so it fits where the
/// bar and footer were.
struct SystemBatteryDetails: View {
    var battery: BatteryReading
    var power: BatteryPower?
    var page: BatteryDetailPage = .battery
    var lang: LanguageManager = .shared
    /// Told whether the tile is wide enough for both pages at once.
    var onLayout: (Bool) -> Void = { _ in }

    /// From this width (a tile with its row to itself) both pages show
    /// side by side, battery on the left, power on the right.
    static let bothPagesWidth: CGFloat = 440

    enum Glyph {
        /// A ring filled to `fraction` (0...1).
        case gauge(Double, Color)
        case symbol(String, Color)
    }

    struct Item: Identifiable {
        var key: String
        var value: String?
        var glyph: Glyph
        var help: String = ""
        var tint: Color? = nil
        var id: String { key }
    }

    var body: some View {
        GeometryReader { proxy in
            let both = proxy.size.width >= Self.bothPagesWidth
            Group {
                if both {
                    HStack(spacing: 18) {
                        grid(batteryItems, spacing: 14)
                        Rectangle().fill(.white.opacity(0.08)).frame(width: 1)
                        grid(powerItems, spacing: 14)
                    }
                } else {
                    HStack(alignment: .center, spacing: 8) {
                        grid(page == .battery ? batteryItems : powerItems)
                        pageDots
                    }
                    .id(page)
                    .transition(.opacity)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .onAppear { onLayout(both) }
            .onChange(of: both) { _, wide in onLayout(wide) }
        }
    }

    private func grid(_ items: [Item], spacing: CGFloat = 10) -> some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: spacing, verticalSpacing: 0) {
            ForEach(0..<3, id: \.self) { row in
                GridRow {
                    ForEach(items.dropFirst(row * 2).prefix(2)) { item in
                        cell(item)
                    }
                }
                .frame(maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: Pages

    private var batteryItems: [Item] {
        let health = battery.health
        let needsService = health?.condition == .serviceRecommended
        let warn = Color.orange.opacity(0.9)
        let good = IslandDesignPalette.Status.completed

        let capacity = health?.capacityPercent
        let capacityTint = needsService ? warn : IslandDesignPalette.Usage.tint(for: Double(100 - (capacity ?? 100)) * 2.5)

        let cycles = health?.cycleCount
        let rated = health?.designCycleCount ?? 1000
        let cyclesFraction = cycles.map { min(1, Double($0) / Double(rated)) } ?? 0

        let charge = health?.currentCapacity
        let full = health?.fullChargeCapacity

        let celsius = power?.celsius
        let heatTint: Color = (celsius ?? 0) >= 40 ? warn : ((celsius ?? 0) >= 35 ? .yellow.opacity(0.85) : good)

        let timeKey = battery.isCharging ? "island.system.battery.detail.toFull" : "island.system.battery.detail.left"
        let time: String? = battery.minutesRemaining.map(SystemMetricsFormat.duration)
            ?? (battery.isPluggedIn && !battery.isCharging ? lang.t("island.system.battery.detail.notCharging") : nil)

        return [
            Item(
                key: "island.system.battery.capacity",
                value: needsService ? capacity.map { "\($0)% · " + lang.t("island.system.battery.condition.service") } : capacity.map { "\($0)%" },
                glyph: .gauge(Double(capacity ?? 0) / 100, capacityTint),
                help: needsService ? lang.t("island.system.battery.serviceRecommended") : capacityHelp(health),
                tint: needsService ? warn : nil
            ),
            Item(
                key: "island.system.battery.cycles",
                value: cycles.map { $0.formatted(.number.grouping(.automatic)) },
                glyph: .gauge(cyclesFraction, IslandDesignPalette.Usage.tint(for: cyclesFraction * 100)),
                help: cycles.map { lang.t("island.system.battery.cyclesHelp", $0.formatted(), rated.formatted()) } ?? ""
            ),
            Item(
                key: "island.system.battery.detail.charge",
                value: charge.map { lang.t("island.system.battery.mAh", $0.formatted(.number.grouping(.automatic))) },
                glyph: .gauge(Double(battery.percent) / 100, battery.isPluggedIn ? good : IslandDesignPalette.Usage.tint(for: Double(100 - battery.percent))),
                help: (charge != nil && full != nil)
                    ? lang.t("island.system.battery.chargeHelp", charge!.formatted(), full!.formatted())
                    : ""
            ),
            Item(
                key: "island.system.battery.detail.temperature",
                value: celsius.map(SystemMetricsFormat.celsius),
                glyph: .gauge(min(1, max(0, (celsius ?? 0) / 50)), heatTint),
                help: lang.t("island.system.battery.temperatureHelp")
            ),
            Item(
                key: timeKey,
                value: time,
                glyph: .symbol(battery.isCharging ? "hourglass.bottomhalf.filled" : "hourglass", .white.opacity(0.55)),
                help: lang.t(battery.isCharging ? "island.system.battery.toFullHelp" : "island.system.battery.leftHelp")
            ),
            Item(
                key: "island.system.battery.detail.source",
                value: lang.t(battery.isPluggedIn ? "island.system.battery.detail.source.adapter" : "island.system.battery.detail.source.battery"),
                glyph: .symbol(battery.isPluggedIn ? "powerplug.fill" : "battery.75percent", battery.isPluggedIn ? good : .white.opacity(0.55))
            ),
        ]
    }

    private var powerItems: [Item] {
        let good = IslandDesignPalette.Status.completed
        let warn = Color.orange.opacity(0.9)
        let milliamps = power?.milliamps
        let into = (milliamps ?? 0) > 0
        let idle = milliamps.map { abs($0) < 5 } ?? true
        let health = battery.health

        let batteryWatts = power?.batteryWatts
        let flowTint: Color = idle ? .white.opacity(0.55) : (into ? good : warn)

        let rated = health?.adapterWatts
        let input = battery.isPluggedIn ? power?.inputWatts : nil
        let load = (input != nil && rated != nil) ? min(1, input! / Double(rated!)) : 0
        let chargerValue: String? = {
            guard battery.isPluggedIn else { return nil }
            switch (input, rated) {
            case let (input?, rated?): return SystemMetricsFormat.watts(input) + " / " + lang.t("island.system.battery.watts", rated)
            case let (input?, nil): return SystemMetricsFormat.watts(input)
            case let (nil, rated?): return lang.t("island.system.battery.watts", rated)
            default: return nil
            }
        }()

        let liveAdapter = (power?.inputVolts).flatMap { volts in (power?.inputAmps).map { (volts, $0) } }
        let ratedAdapter = (health?.adapterVolts).flatMap { volts in (health?.adapterAmps).map { (volts, $0) } }
        let adapter = battery.isPluggedIn ? (liveAdapter ?? ratedAdapter) : nil

        return [
            Item(
                key: "island.system.battery.detail.current",
                value: milliamps.map { Self.milliamps($0) },
                glyph: .symbol(idle ? "minus" : (into ? "arrow.down.to.line" : "arrow.up.right"), flowTint),
                help: lang.t(idle ? "island.system.battery.currentIdleHelp" : (into ? "island.system.battery.currentInHelp" : "island.system.battery.currentOutHelp")),
                tint: idle ? nil : flowTint
            ),
            Item(
                key: "island.system.battery.detail.voltage",
                value: power?.volts.map { Self.volts($0) },
                glyph: .symbol("bolt.fill", .white.opacity(0.55)),
                help: lang.t("island.system.battery.voltageHelp")
            ),
            Item(
                key: "island.system.battery.power.battery",
                value: batteryWatts.map { ($0 > 0.05 ? "+" : ($0 < -0.05 ? "−" : "")) + SystemMetricsFormat.watts(abs($0)) },
                glyph: .symbol(into ? "battery.100percent.bolt" : "battery.50percent", flowTint),
                help: lang.t(into ? "island.system.battery.intoHelp" : "island.system.battery.outOfHelp"),
                tint: idle ? nil : flowTint
            ),
            Item(
                key: "island.system.battery.detail.system",
                value: power?.systemWatts.map(SystemMetricsFormat.watts),
                glyph: .symbol("laptopcomputer", .white.opacity(0.55)),
                help: lang.t("island.system.battery.usingHelp")
            ),
            Item(
                key: "island.system.battery.adapter",
                value: battery.isPluggedIn ? chargerValue : lang.t("island.system.battery.detail.unplugged"),
                glyph: battery.isPluggedIn && input != nil && rated != nil
                    ? .gauge(load, load > 0.9 ? warn : good)
                    : .symbol("powerplug", .white.opacity(0.4)),
                help: (input != nil && rated != nil)
                    ? lang.t("island.system.battery.chargerLoadHelp", SystemMetricsFormat.watts(input!), rated!)
                    : lang.t("island.system.battery.ratedHelp")
            ),
            Item(
                key: "island.system.battery.detail.adapter",
                value: adapter.map { Self.adapterVolts($0.0) + " · " + Self.amps($0.1) },
                glyph: .symbol("cable.connector", .white.opacity(0.55)),
                help: lang.t(liveAdapter != nil ? "island.system.battery.adapterLiveHelp" : "island.system.battery.adapterRatedHelp")
            ),
        ]
    }

    // MARK: Pieces

    private var pageDots: some View {
        VStack(spacing: 4) {
            ForEach([BatteryDetailPage.battery, .power], id: \.self) { dot in
                Circle()
                    .fill(.white.opacity(dot == page ? 0.7 : 0.18))
                    .frame(width: 4, height: 4)
            }
        }
        .accessibilityElement()
        .accessibilityLabel(lang.t("island.system.battery.detail.page", page == .battery ? 1 : 2, 2))
    }

    @ViewBuilder
    private func glyph(_ glyph: Glyph) -> some View {
        switch glyph {
        case let .gauge(fraction, tint):
            ZStack {
                Circle().stroke(.white.opacity(0.12), lineWidth: 2)
                Circle()
                    .trim(from: 0, to: max(0.001, min(1, fraction)))
                    .stroke(tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 9, height: 9)
            .frame(width: 11, height: 11)
        case let .symbol(name, tint):
            Image(systemName: name)
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 11, height: 11)
        }
    }

    private func cell(_ item: Item) -> some View {
        HStack(alignment: .center, spacing: 5) {
            glyph(item.glyph)
            Text(lang.t(item.key).uppercased())
                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                .tracking(0.4)
                .foregroundStyle(.white.opacity(0.4))
                .lineLimit(1)
                .fixedSize()
            Spacer(minLength: 2)
            Text(item.value ?? "—")
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(item.tint ?? .white.opacity(item.value == nil ? 0.3 : 0.86))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .contentTransition(.numericText())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(item.help)
        .accessibilityElement(children: .combine)
    }

    private func capacityHelp(_ health: BatteryHealth?) -> String {
        guard let full = health?.fullChargeCapacity, let design = health?.designCapacity else { return "" }
        return lang.t(
            "island.system.battery.capacityHelp",
            full.formatted(.number.grouping(.automatic)),
            design.formatted(.number.grouping(.automatic))
        )
    }

    static func milliamps(_ value: Int) -> String {
        let sign = value > 4 ? "+" : (value < -4 ? "−" : "")
        return sign + abs(value).formatted(.number.grouping(.automatic)) + " mA"
    }

    /// The battery's voltage, to the hundredth (as Stats shows it).
    static func volts(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(2))) + " V"
    }

    /// The adapter's, short enough to share a cell with the current.
    static func adapterVolts(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0))) + " V"
    }

    static func amps(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(1))) + " A"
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
