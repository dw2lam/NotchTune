import SwiftUI

struct SystemContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// The System tab: live vitals (CPU, memory, traffic, battery or uptime),
/// then thermal and storage side by side, then network details. Sampling
/// runs only while this view is on screen in the open notch.
struct SystemPanelView: View {
    var sampler: SystemMetricsSampler
    /// The notch is open on this tab; the sampler runs only then.
    var isLive: Bool
    var horizontalPadding: CGFloat = 16
    var lang: LanguageManager = .shared

    /// This view's claim on the sampler (see `SystemMetricsSampler.start(owner:)`).
    @State private var samplerOwner = UUID()
    /// The Vitals tile under the pointer (its outline brightens).
    @State private var hoveredTile: VitalsFocus?
    /// The volume being ejected, and the one that refused (by path).
    @State private var ejectingVolume: String?
    @State private var ejectFailedVolume: String?
    @State private var ejectFailureReset: Task<Void, Never>?

    /// Rows the storage card has room for. Past that the last row becomes
    /// "+N more", so a desk full of drives can't push the panel past its
    /// height cap.
    static let maxVolumeRows = 3

    /// The volumes to list, and how many fold into "+N more".
    static func visibleVolumes(_ volumes: [VolumeReading]) -> (shown: [VolumeReading], hidden: Int) {
        guard volumes.count > maxVolumeRows else { return (volumes, 0) }
        let shown = Array(volumes.prefix(maxVolumeRows - 1))
        return (shown, volumes.count - shown.count)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("island.system.section.vitals", opens: .activityMonitor, help: "island.system.open.activityMonitor")
            vitalsGrid
            // Side by side to save height; both cards stretch to the taller.
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 6) {
                    sectionHeader("island.system.section.thermal")
                    thermalCard
                        .frame(maxHeight: .infinity, alignment: .top)
                }
                VStack(alignment: .leading, spacing: 6) {
                    sectionHeader("island.system.section.storage", opens: .storageSettings, help: "island.system.open.storageSettings")
                    storageCard
                        .frame(maxHeight: .infinity, alignment: .top)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 6) {
                sectionHeader("island.system.section.network", opens: .networkSettings, help: "island.system.open.networkSettings")
                networkCard
            }
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.top, 2)
        .padding(.bottom, 14)
        .fixedSize(horizontal: false, vertical: true)
        .background {
            GeometryReader { geometry in
                Color.clear.preference(key: SystemContentHeightKey.self, value: geometry.size.height)
            }
        }
        .task(id: isLive) {
            if isLive {
                sampler.start(owner: samplerOwner)
            } else {
                sampler.stop(owner: samplerOwner)
            }
        }
        // The process list samples only while it shows in the open notch.
        .task(id: ProcessSamplingKey(isLive: isLive, kind: sampler.vitalsDetail.focus?.processKind)) {
            guard isLive, let kind = sampler.vitalsDetail.focus?.processKind else { return }
            await sampler.vitalsDetail.run(kind)
        }
        .onChange(of: isLive) { _, live in
            // Reopening the notch shows the graphs again.
            if !live { sampler.vitalsDetail.focus = nil }
        }
        .onDisappear {
            sampler.stop(owner: samplerOwner)
            ejectFailureReset?.cancel()
        }
    }

    private struct ProcessSamplingKey: Equatable {
        var isLive: Bool
        var kind: TopProcessKind?
    }

    // MARK: Chrome

    /// Same as Myspace's day headers: tracked monospaced caps and a hairline,
    /// optionally ending in an arrow that opens the full tool.
    private func sectionHeader(_ key: String, opens tool: SystemActions.Tool? = nil, help: String? = nil) -> some View {
        HStack(spacing: 7) {
            Text(lang.t(key).uppercased())
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .tracking(0.8)
                .foregroundStyle(.white.opacity(0.46))
                .fixedSize()
                .accessibilityAddTraits(.isHeader)
            Rectangle()
                .fill(.white.opacity(0.09))
                .frame(height: 0.5)
            if let tool {
                SystemHeaderLink(help: help.map { lang.t($0) } ?? "") {
                    SystemActions.open(tool)
                }
                // Keep the header's height whether or not it has a link.
                .frame(height: 10)
            }
        }
        .padding(.vertical, 2)
    }

    private func card<Content: View>(
        highlighted: Bool = false,
        @ViewBuilder _ content: () -> Content
    ) -> some View {
        content()
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(.white.opacity(0.035))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(.white.opacity(highlighted ? 0.18 : 0.08), lineWidth: 0.5)
                    )
            )
            .animation(.easeOut(duration: 0.12), value: highlighted)
    }

    private func label(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 9, weight: .bold, design: .monospaced))
            .tracking(0.6)
            .foregroundStyle(.white.opacity(0.42))
            .lineLimit(1)
    }

    private func value(_ text: String, tint: Color = .white.opacity(0.9), size: CGFloat = 13) -> some View {
        Text(text)
            .font(.system(size: size, weight: .bold, design: .monospaced))
            .foregroundStyle(tint)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .contentTransition(.numericText())
    }

    private func meta(_ text: String, tint: Color = .white.opacity(0.4)) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(tint)
            .lineLimit(1)
            .truncationMode(.tail)
    }

    private static let placeholder = "—"

    // MARK: Vitals

    private var vitalsGrid: some View {
        Grid(horizontalSpacing: 8, verticalSpacing: 8) {
            GridRow {
                cpuTile
                memoryTile
            }
            GridRow {
                trafficTile
                if let battery = sampler.battery {
                    batteryTile(battery)
                } else {
                    uptimeTile
                }
            }
        }
    }

    private func tile<Body: View>(
        _ titleKey: String,
        value text: String,
        tint: Color = .white.opacity(0.9),
        @ViewBuilder graphic: () -> Body,
        footer: String
    ) -> some View {
        tileCard(titleKey, value: text, tint: tint, showsDetail: false, highlighted: false, graphic: graphic, footer: footer) {
            EmptyView()
        }
    }

    /// A tile that flips to a detail face on click (top processes, battery
    /// health). The face lays over the graph and footer, which keep their
    /// space, so the panel's height never changes.
    @ViewBuilder
    private func focusableTile<Body: View, Detail: View>(
        _ focus: VitalsFocus,
        _ titleKey: String,
        value text: String,
        tint: Color = .white.opacity(0.9),
        help: String,
        menu: [(title: String, action: () -> Void)],
        @ViewBuilder graphic: () -> Body,
        footer: String,
        footerTint: Color = .white.opacity(0.4),
        @ViewBuilder detail: () -> Detail
    ) -> some View {
        let detailModel = sampler.vitalsDetail
        let showsDetail = detailModel.focus == focus
        Button {
            withAnimation(.easeInOut(duration: 0.18)) { detailModel.toggle(focus) }
        } label: {
            tileCard(
                titleKey,
                value: text,
                tint: tint,
                showsDetail: showsDetail,
                highlighted: hoveredTile == focus,
                graphic: graphic,
                footer: footer,
                footerTint: footerTint,
                detail: detail
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(NotchPlainButtonStyle())
        .onHover { inside in
            if inside {
                hoveredTile = focus
            } else if hoveredTile == focus {
                hoveredTile = nil
            }
        }
        .help(help)
        .contextMenu {
            ForEach(Array(menu.enumerated()), id: \.offset) { _, item in
                Button(item.title, action: item.action)
            }
        }
    }

    private func tileCard<Body: View, Detail: View>(
        _ titleKey: String,
        value text: String,
        tint: Color,
        showsDetail: Bool,
        highlighted: Bool,
        @ViewBuilder graphic: () -> Body,
        footer: String,
        footerTint: Color = .white.opacity(0.4),
        @ViewBuilder detail: () -> Detail
    ) -> some View {
        card(highlighted: highlighted) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    label(lang.t(titleKey))
                    Spacer(minLength: 4)
                    value(text, tint: tint)
                }
                VStack(alignment: .leading, spacing: 6) {
                    graphic()
                        .frame(height: 22)
                    meta(footer, tint: footerTint)
                }
                .opacity(showsDetail ? 0 : 1)
                .accessibilityHidden(showsDetail)
                .overlay(alignment: .topLeading) {
                    if showsDetail {
                        detail()
                            .transition(.opacity)
                    }
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// Context menu entries for a tile: flip it, and open the full tool.
    private func tileMenu(
        _ focus: VitalsFocus,
        show showKey: String,
        hide hideKey: String,
        open tool: SystemActions.Tool,
        openKey: String
    ) -> [(title: String, action: () -> Void)] {
        let detailModel = sampler.vitalsDetail
        return [
            (lang.t(detailModel.focus == focus ? hideKey : showKey), {
                withAnimation(.easeInOut(duration: 0.18)) { detailModel.toggle(focus) }
            }),
            (lang.t(openKey), { SystemActions.open(tool) }),
        ]
    }

    private var cpuTile: some View {
        let load = sampler.cpuLoad
        let tint = load.map { IslandDesignPalette.Usage.tint(for: $0 * 100) } ?? .white.opacity(0.6)
        return focusableTile(
            .cpu,
            "island.system.cpu",
            value: load.map(SystemMetricsFormat.percent) ?? Self.placeholder,
            tint: load == nil ? .white.opacity(0.4) : tint,
            help: lang.t("island.system.cpu.topHelp"),
            menu: tileMenu(.cpu, show: "island.system.processes.show", hide: "island.system.processes.hide",
                           open: .activityMonitor, openKey: "island.system.open.activityMonitor"),
            graphic: {
                Sparkline(values: sampler.cpuHistory, tint: tint.opacity(0.85), ceiling: 1)
            },
            footer: lang.t("island.system.cpu.cores", ProcessInfo.processInfo.activeProcessorCount),
            detail: {
                SystemProcessList(rows: sampler.vitalsDetail.rows(for: .cpu), lang: lang)
            }
        )
    }

    private var memoryTile: some View {
        let memory = sampler.memory
        let fraction = memory?.usedFraction ?? 0
        let text = memory.map {
            "\(SystemMetricsFormat.gigabytes($0.usedBytes)) / \(SystemMetricsFormat.gigabytes($0.totalBytes)) GB"
        } ?? Self.placeholder
        return focusableTile(
            .memory,
            "island.system.memory",
            value: text,
            help: lang.t("island.system.memory.topHelp"),
            menu: tileMenu(.memory, show: "island.system.processes.show", hide: "island.system.processes.hide",
                           open: .activityMonitor, openKey: "island.system.open.activityMonitor"),
            graphic: {
                VStack {
                    Spacer(minLength: 0)
                    MetricBar(fraction: fraction, tint: pressureTint(memory?.pressure ?? .normal, fraction: fraction), height: 5)
                    Spacer(minLength: 0)
                }
            },
            footer: memory.map { pressureText($0.pressure) } ?? Self.placeholder,
            // Pressure is the real worry, so its footer takes the bar's colour
            // once it's above normal.
            footerTint: memory.map { $0.pressure == .normal ? .white.opacity(0.4) : pressureTint($0.pressure, fraction: fraction) }
                ?? .white.opacity(0.4),
            detail: {
                SystemProcessList(rows: sampler.vitalsDetail.rows(for: .memory), lang: lang)
            }
        )
    }

    private func pressureTint(_ pressure: MemoryPressure, fraction: Double) -> Color {
        switch pressure {
        case .normal: IslandDesignPalette.Usage.tint(for: min(fraction * 100, 69))
        case .warning: .orange.opacity(0.95)
        case .critical: .red.opacity(0.95)
        }
    }

    private func pressureText(_ pressure: MemoryPressure) -> String {
        switch pressure {
        case .normal: lang.t("island.system.memory.pressure.normal")
        case .warning: lang.t("island.system.memory.pressure.warning")
        case .critical: lang.t("island.system.memory.pressure.critical")
        }
    }

    private static let downloadTint = Color.white.opacity(0.78)
    private static let uploadTint = IslandDesignPalette.Status.running.opacity(0.9)

    private var trafficTile: some View {
        let rates = sampler.networkRates
        // One scale for both lines, never below 1 KB/s so an idle link
        // stays a flat line instead of magnifying noise.
        let ceiling = max(1_000, (sampler.downloadHistory + sampler.uploadHistory).max() ?? 0)
        return card {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    label(lang.t("island.system.traffic"))
                    Spacer(minLength: 4)
                    HStack(spacing: 8) {
                        rateText("arrow.down", rates.map { SystemMetricsFormat.rate($0.bytesInPerSecond) }, tint: Self.downloadTint)
                        rateText("arrow.up", rates.map { SystemMetricsFormat.rate($0.bytesOutPerSecond) }, tint: Self.uploadTint)
                    }
                }
                ZStack {
                    Sparkline(values: sampler.downloadHistory, tint: Self.downloadTint, ceiling: ceiling)
                    Sparkline(values: sampler.uploadHistory, tint: Self.uploadTint, ceiling: ceiling)
                }
                .frame(height: 22)
                meta(interfaceSummary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(lang.t(
            "island.system.traffic.accessibility",
            rates.map { SystemMetricsFormat.rate($0.bytesInPerSecond) } ?? Self.placeholder,
            rates.map { SystemMetricsFormat.rate($0.bytesOutPerSecond) } ?? Self.placeholder
        ))
    }

    private func rateText(_ symbol: String, _ text: String?, tint: Color) -> some View {
        HStack(spacing: 2) {
            Image(systemName: symbol)
                .font(.system(size: 8, weight: .heavy))
                .foregroundStyle(tint)
            Text(text ?? Self.placeholder)
                .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                .foregroundStyle(.white.opacity(text == nil ? 0.4 : 0.9))
                .lineLimit(1)
                .contentTransition(.numericText())
        }
    }

    private var interfaceSummary: String {
        guard let network = sampler.network, let name = network.interfaceName else {
            return lang.t("island.system.net.offline.title")
        }
        return "\(kindText(network.kind)) · \(name)"
    }

    private func batteryTile(_ battery: BatteryReading) -> some View {
        let fraction = Double(battery.percent) / 100
        // Low charge is the worry here, so the scale runs the other way.
        let tint: Color = battery.isCharging || battery.isPluggedIn
            ? IslandDesignPalette.Status.completed
            : IslandDesignPalette.Usage.tint(for: (1 - fraction) * 100 + (battery.percent <= 20 ? 30 : 0))
        let needsService = battery.health?.condition == .serviceRecommended
        return focusableTile(
            .battery,
            "island.system.battery",
            value: "\(battery.percent)%",
            help: lang.t("island.system.battery.detailsHelp"),
            menu: tileMenu(.battery, show: "island.system.battery.showDetails", hide: "island.system.battery.hideDetails",
                           open: .batterySettings, openKey: "island.system.open.batterySettings"),
            graphic: {
                HStack(spacing: 6) {
                    MetricBar(fraction: fraction, tint: tint, height: 5)
                    if battery.isCharging {
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(tint)
                    }
                    if battery.isPluggedIn, let watts = battery.health?.adapterWatts {
                        Text(lang.t("island.system.battery.watts", watts))
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.55))
                            .fixedSize()
                    }
                }
                .frame(maxHeight: .infinity)
            },
            footer: needsService ? lang.t("island.system.battery.serviceRecommended") : batteryFooter(battery),
            footerTint: needsService ? .orange.opacity(0.9) : .white.opacity(0.4),
            detail: {
                SystemBatteryDetails(battery: battery, lang: lang)
            }
        )
    }

    private func batteryFooter(_ battery: BatteryReading) -> String {
        let state = battery.isCharging
            ? lang.t("island.system.battery.charging")
            : lang.t(battery.isPluggedIn ? "island.system.battery.pluggedIn" : "island.system.battery.onBattery")
        guard let minutes = battery.minutesRemaining else { return state }
        let time = SystemMetricsFormat.minutes(minutes)
        let countdown = battery.isCharging
            ? lang.t("island.system.battery.toFull", time)
            : lang.t("island.system.battery.left", time)
        return "\(state) · \(countdown)"
    }

    private var uptimeTile: some View {
        tile(
            "island.system.uptime",
            value: uptimeText,
            graphic: {
                Image(systemName: "power")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.24))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            },
            footer: sampler.bootTime.map {
                lang.t("island.system.uptime.since", $0.formatted(.dateTime.weekday(.abbreviated).hour().minute()))
            } ?? Self.placeholder
        )
    }

    private var uptimeText: String {
        sampler.bootTime.map { SystemMetricsFormat.uptime(Date().timeIntervalSince($0)) } ?? Self.placeholder
    }

    // MARK: Thermal

    private var thermalCard: some View {
        let thermal = sampler.thermal
        let celsius = thermal?.cpuCelsius
        return card {
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "thermometer.medium")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.46))
                    label(lang.t("island.system.temperature"))
                    Spacer(minLength: 4)
                    value(SystemMetricsFormat.celsius(celsius), tint: temperatureTint(celsius))
                }
                .help(thermal?.sensorNames.joined(separator: ", ") ?? "")
                if let thermal {
                    if celsius == nil {
                        meta("\(lang.t("island.system.temperature.unavailable")) · \(thermalStateText(thermal.thermalState))")
                    } else if thermal.thermalState != .nominal {
                        meta(thermalStateText(thermal.thermalState))
                    }
                    ForEach(thermal.fans) { fan in
                        fanRow(fan)
                    }
                }
            }
        }
    }

    private func temperatureTint(_ celsius: Double?) -> Color {
        guard let celsius else { return .white.opacity(0.4) }
        switch celsius {
        case 95...: return .red.opacity(0.95)
        case 80..<95: return .orange.opacity(0.95)
        default: return .white.opacity(0.9)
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

    private func fanRow(_ fan: FanReading) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "fan")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.white.opacity(0.4))
            Text(lang.t("island.system.fan", fan.index + 1))
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.62))
                .fixedSize()
            MetricBar(fraction: fan.fraction, tint: .white.opacity(0.55), height: 3)
            Text(SystemMetricsFormat.rpm(fan.rpm))
                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.86))
                .fixedSize()
                .contentTransition(.numericText())
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Storage

    private var storageCard: some View {
        let volumes = Self.visibleVolumes(sampler.volumes)
        return card {
            VStack(alignment: .leading, spacing: 8) {
                if volumes.shown.isEmpty {
                    meta(sampler.hasReadSlowMetrics ? lang.t("island.system.storage.empty") : Self.placeholder)
                }
                ForEach(volumes.shown) { volume in
                    volumeRow(volume)
                }
                if volumes.hidden > 0 {
                    meta(lang.t("island.system.storage.more", volumes.hidden))
                }
            }
        }
        .contextMenu {
            Button(lang.t("island.system.open.storageSettings")) { SystemActions.open(.storageSettings) }
            Button(lang.t("island.system.open.diskUtility")) { SystemActions.open(.diskUtility) }
        }
    }

    /// Click shows the volume in Finder; external and ejectable volumes get
    /// an eject button. A refused eject says so in place of the free space
    /// for a few seconds (no extra line, so the card keeps its height).
    private func volumeRow(_ volume: VolumeReading) -> some View {
        let isEjecting = ejectingVolume == volume.path
        let ejectFailed = ejectFailedVolume == volume.path
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: volume.isStartupDisk ? "internaldrive" : "externaldrive")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.4))
                Text(volume.name)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.86))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Group {
                    if ejectFailed {
                        Text(lang.t("island.system.storage.ejectFailed"))
                            .foregroundStyle(.orange.opacity(0.9))
                    } else if isEjecting {
                        Text(lang.t("island.system.storage.ejecting"))
                            .foregroundStyle(.white.opacity(0.45))
                    } else {
                        Text(lang.t("island.system.storage.free", SystemMetricsFormat.bytes(volume.availableBytes)))
                            .foregroundStyle(.white.opacity(0.72))
                    }
                }
                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                .fixedSize()
                if volume.canEject {
                    ejectButton(volume, isEjecting: isEjecting)
                }
            }
            MetricBar(
                fraction: volume.usedFraction,
                tint: IslandDesignPalette.Usage.tint(for: volume.usedFraction * 100).opacity(0.85),
                height: 3
            )
        }
        .contentShape(Rectangle())
        // A tap rather than a Button, so the eject button inside keeps its
        // own clicks.
        .onTapGesture { SystemActions.reveal(volume) }
        .help(ejectFailed
            ? lang.t("island.system.storage.ejectFailedHelp", volume.name)
            : "\(lang.t("island.system.storage.usedOf", SystemMetricsFormat.bytes(volume.usedBytes), SystemMetricsFormat.bytes(volume.totalBytes))) · \(lang.t("island.system.storage.clickToReveal"))")
        .contextMenu {
            Button(lang.t("island.system.storage.reveal")) { SystemActions.reveal(volume) }
            if volume.canEject {
                Button(lang.t("island.system.storage.eject")) { eject(volume) }
                    .disabled(isEjecting)
            }
            Divider()
            Button(lang.t("island.system.open.storageSettings")) { SystemActions.open(.storageSettings) }
            Button(lang.t("island.system.open.diskUtility")) { SystemActions.open(.diskUtility) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: lang.t("island.system.storage.reveal")) { SystemActions.reveal(volume) }
    }

    private func ejectButton(_ volume: VolumeReading, isEjecting: Bool) -> some View {
        Button {
            eject(volume)
        } label: {
            Image(systemName: "eject.fill")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(.white.opacity(isEjecting ? 0.25 : 0.5))
                .frame(width: 14, height: 12)
                .contentShape(Rectangle())
        }
        .buttonStyle(NotchPlainButtonStyle())
        .disabled(isEjecting)
        .help(lang.t("island.system.storage.ejectHelp", volume.name))
        .accessibilityLabel(lang.t("island.system.storage.ejectHelp", volume.name))
    }

    private func eject(_ volume: VolumeReading) {
        guard volume.canEject, ejectingVolume == nil else { return }
        ejectingVolume = volume.path
        ejectFailedVolume = nil
        Task { @MainActor in
            do {
                try await SystemActions.eject(volume)
                ejectingVolume = nil
                await sampler.refreshVolumes()
            } catch {
                ejectingVolume = nil
                ejectFailedVolume = volume.path
                ejectFailureReset?.cancel()
                ejectFailureReset = Task { @MainActor in
                    try? await Task.sleep(for: .seconds(4))
                    guard !Task.isCancelled, ejectFailedVolume == volume.path else { return }
                    ejectFailedVolume = nil
                }
            }
        }
    }

    // MARK: Network

    @ViewBuilder
    private var networkCard: some View {
        if let network = sampler.network, network.interfaceName != nil {
            card {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                    GridRow {
                        detail("island.system.net.interface", interfaceSummary, copy: network.interfaceName)
                        detail("island.system.net.signal", signalText(network))
                    }
                    GridRow {
                        detail("island.system.net.ipv4", network.ipv4, copy: network.ipv4)
                        detail("island.system.net.router", network.router, copy: network.router)
                    }
                    GridRow {
                        detail("island.system.net.ipv6", network.ipv6, copy: network.ipv6)
                        detail("island.system.net.dns", network.dnsServers.isEmpty
                            ? nil
                            : network.dnsServers.prefix(2).joined(separator: ", "),
                            copy: SystemCopyFormat.dnsServers(network.dnsServers))
                    }
                    GridRow {
                        publicIPDetail
                        detail("island.system.uptime", sampler.bootTime == nil ? nil : uptimeText)
                    }
                }
            }
            .contextMenu {
                Button(lang.t("island.system.net.copyAll")) {
                    SystemActions.copy(networkSummary(network))
                }
                Button(lang.t("island.system.open.networkSettings")) { SystemActions.open(.networkSettings) }
            }
        } else if sampler.network == nil {
            card {
                meta(Self.placeholder)
            }
        } else {
            offlineState
        }
    }

    private func signalText(_ network: NetworkDetails) -> String? {
        var parts: [String] = []
        if let rssi = network.rssi { parts.append("\(rssi) dBm") }
        if let rate = network.transmitRateMbps { parts.append(SystemMetricsFormat.linkRate(rate)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func kindText(_ kind: NetworkInterfaceKind) -> String {
        switch kind {
        case .wifi: lang.t("island.system.net.kind.wifi")
        case .ethernet: lang.t("island.system.net.kind.ethernet")
        case .vpn: lang.t("island.system.net.kind.vpn")
        case .other: lang.t("island.system.net.kind.other")
        }
    }

    /// One "LABEL value" cell. A missing value shows a dash, so the grid
    /// keeps its shape instead of rows jumping around. With `copy`, a click
    /// on the value puts that on the clipboard.
    @ViewBuilder
    private func detail(_ key: String, _ text: String?, copy: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            label(lang.t(key))
                .frame(width: 58, alignment: .leading)
            if let text, let copy {
                SystemCopyableValue(text: text, copyText: copy == text ? nil : copy, lang: lang)
            } else {
                Text(text ?? Self.placeholder)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.white.opacity(text == nil ? 0.3 : 0.86))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(text ?? "")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// Everything the card shows, as "Label: value" lines.
    private func networkSummary(_ network: NetworkDetails) -> String {
        var publicAddress: String?
        if case .shown(let address) = sampler.publicIP.state { publicAddress = address }
        return SystemCopyFormat.summary([
            (lang.t("island.system.net.interface"), SystemCopyFormat.interface(kind: kindText(network.kind), name: network.interfaceName)),
            (lang.t("island.system.net.signal"), signalText(network)),
            (lang.t("island.system.net.ipv4"), network.ipv4),
            (lang.t("island.system.net.ipv6"), network.ipv6),
            (lang.t("island.system.net.router"), network.router),
            (lang.t("island.system.net.dns"), SystemCopyFormat.dnsServers(network.dnsServers)),
            (lang.t("island.system.net.publicIP"), publicAddress),
        ])
    }

    private var publicIPDetail: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            label(lang.t("island.system.net.publicIP"))
                .frame(width: 58, alignment: .leading)
            switch sampler.publicIP.state {
            case .hidden:
                pillButton(lang.t("island.system.net.show"), help: lang.t("island.system.net.showHelp")) {
                    sampler.publicIP.show()
                }
            case .loading:
                Text(lang.t("island.system.net.loading"))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.4))
            case .shown(let address):
                SystemCopyableValue(text: address, lang: lang)
                pillButton(lang.t("island.system.net.hide"), help: nil) {
                    sampler.publicIP.clear()
                }
            case .failed:
                Text(lang.t("island.system.net.failed"))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.orange.opacity(0.85))
                    .lineLimit(1)
                pillButton(lang.t("island.system.net.retry"), help: lang.t("island.system.net.showHelp")) {
                    sampler.publicIP.show()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.easeInOut(duration: 0.15), value: sampler.publicIP.state)
    }

    private func pillButton(_ title: String, help: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.82))
                .padding(.horizontal, 7)
                .padding(.vertical, 1.5)
                .background(Capsule().fill(.white.opacity(0.09)))
                .overlay(Capsule().stroke(.white.opacity(0.1), lineWidth: 0.5))
        }
        .buttonStyle(NotchPlainButtonStyle())
        .help(help ?? "")
    }

    /// Styled like Myspace's empty states.
    private var offlineState: some View {
        VStack(spacing: 6) {
            Image(systemName: "wifi.slash")
                .font(.system(size: 20, weight: .light))
                .foregroundStyle(.white.opacity(0.24))
            Text(lang.t("island.system.net.offline.title"))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.56))
            Text(lang.t("island.system.net.offline.detail"))
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.3))
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, minHeight: 76)
    }
}
