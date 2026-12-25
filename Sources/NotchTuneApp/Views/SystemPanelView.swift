import SwiftUI

struct SystemContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// The Vitals tab: the widgets the user keeps (`VitalsLayout`), in their
/// order: half-width tiles (CPU, GPU, Fans, Memory, Battery) two to a row,
/// Storage and Network (live traffic, addresses, speed test) as full-width
/// cards. Press and hold a
/// widget to arrange them (`VitalsWidgetGrid`). Sampling runs only while
/// this view is on screen in the open notch, and only for the widgets shown.
struct SystemPanelView: View {
    var sampler: SystemMetricsSampler
    /// Which widgets show, in what order, and their options.
    var layoutStore: VitalsLayoutStore
    /// The notch is open on this tab; the sampler runs only then.
    var isLive: Bool
    var horizontalPadding: CGFloat = 16
    var lang: LanguageManager = .shared
    /// Arrange mode; nil where widgets can't be arranged (renders).
    var arrange: VitalsArrangeControl? = nil
    /// Draws just this widget, to look at: it reads nothing itself (the
    /// library's cards).
    var preview: VitalsWidget? = nil

    /// This view's claim on the sampler (see `SystemMetricsSampler.start(owner:)`).
    @State private var samplerOwner = UUID()
    /// The Vitals tile under the pointer (its outline brightens).
    @State private var hoveredTile: VitalsFocus?
    /// The volume being ejected, and the one that refused (by path).
    @State private var ejectingVolume: String?
    @State private var ejectFailedVolume: String?
    @State private var ejectFailureReset: Task<Void, Never>?
    @State private var isNetworkHovered = false
    /// The widget whose details are open, in the looks that draw figures.
    @State var opened: VitalsWidget?

    /// Rows the storage card has room for. Past that the last row becomes
    /// "+N more", so a desk full of drives can't push the panel past its
    /// height cap.
    static let maxVolumeRows = 4

    /// The volumes to list, and how many fold into "+N more".
    static func visibleVolumes(_ volumes: [VolumeReading]) -> (shown: [VolumeReading], hidden: Int) {
        guard volumes.count > maxVolumeRows else { return (volumes, 0) }
        let shown = Array(volumes.prefix(maxVolumeRows - 1))
        return (shown, volumes.count - shown.count)
    }

    var layout: VitalsLayout { layoutStore.layout }
    var isArranging: Bool { arrange?.isArranging == true }
    var showsGraphs: Bool { layout.showsGraphs }
    /// The library shows a widget as its own card.
    var look: VitalsLook { preview == nil ? layout.look : .detailed }

    /// Arrange mode shows the hidden widgets too (dimmed), so it reads
    /// everything while it lasts; otherwise only what's on screen.
    private var demand: SystemMetricsDemand {
        isArranging ? .all : layout.demand
    }

    var body: some View {
        if let preview {
            widgetView(preview)
        } else {
            tab
        }
    }

    private var tab: some View {
        VStack(alignment: .leading, spacing: 10) {
            VitalsWidgetGrid(
                store: layoutStore, arrange: arrange, lang: lang, isBare: isBare, onClick: click,
                above: look == .overview || look == .summary ? AnyView(aboveFigures) : nil,
                beside: look == .list ? AnyView(besideList) : nil,
                alone: look == .detailed ? nil : { AnyView(detailCard($0)) }
            ) { widget in
                if look == .detailed { widgetView(widget) } else { figureTile(widget) }
            }
        }
        .environment(\.vitalsLook, look)
        .padding(.horizontal, horizontalPadding)
        .padding(.top, 2)
        .padding(.bottom, NotchCardMetrics.edge)
        .fixedSize(horizontal: false, vertical: true)
        .background {
            // In arrange mode a click on empty space leaves it.
            if isArranging {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { setArranging(false) }
            }
        }
        .background {
            GeometryReader { geometry in
                Color.clear.preference(key: SystemContentHeightKey.self, value: geometry.size.height)
            }
        }
        .animation(.smooth(duration: 0.25), value: isArranging)
        .onChange(of: demand, initial: true) { _, demand in
            sampler.demand = demand
        }
        .task(id: isLive) {
            if isLive {
                sampler.start(owner: samplerOwner)
            } else {
                sampler.stop(owner: samplerOwner)
            }
        }
        // The process list samples only while it shows in the open notch.
        .task(id: ProcessSamplingKey(isLive: isLive, kind: listedProcesses)) {
            guard isLive, let kind = listedProcesses else { return }
            await sampler.vitalsDetail.run(kind)
        }
        .onChange(of: isLive) { _, live in
            // Reopening the notch shows the graphs again.
            if !live {
                sampler.vitalsDetail.hide()
                sampler.networkShowsBack = false
                opened = nil
                setArranging(false)
                // A speed test outlives a quick close, not a long one.
                sampler.speedTest.viewWentAway()
            } else {
                sampler.speedTest.viewCameBack()
            }
        }
        .onChange(of: isArranging) { _, arranging in
            // Arranging moves widgets, not their faces.
            if arranging {
                sampler.vitalsDetail.hide()
                sampler.networkShowsBack = false
            }
        }
        .onChange(of: layout.look) { _, _ in
            sampler.vitalsDetail.hide()
            sampler.networkShowsBack = false
            opened = nil
        }
        .onChange(of: layout.hidden) { _, hidden in
            if let widget = opened, hidden.contains(widget) { opened = nil }
            // A hidden tile's detail face (and its process sampling) goes too.
            if let focus = sampler.vitalsDetail.focus, hidden.contains(focus.widget) {
                sampler.vitalsDetail.hide()
            }
            if hidden.contains(.network) {
                sampler.networkShowsBack = false
                sampler.speedTest.cancel()
            }
        }
        .onDisappear {
            sampler.stop(owner: samplerOwner)
            sampler.speedTest.viewWentAway()
            ejectFailureReset?.cancel()
        }
    }

    private func setArranging(_ arranging: Bool) {
        guard let arrange, arrange.isArranging != arranging else { return }
        withAnimation(.smooth(duration: 0.25)) { arrange.setArranging(arranging) }
    }

    /// A click on a widget outside arrange mode: CPU, Memory and Battery
    /// flip to their detail face, Network to its back.
    func click(_ widget: VitalsWidget) {
        guard look == .detailed else {
            withAnimation(.easeInOut(duration: 0.18)) {
                opened = opened == widget && look != .list ? nil : widget
                sampler.networkShowsBack = false
            }
            return
        }
        if widget == .network {
            toggleNetworkBack()
            return
        }
        let focus: VitalsFocus? = switch widget {
        case .cpu: .cpu
        case .memory: .memory
        case .battery: sampler.battery == nil ? nil : .battery
        default: nil
        }
        guard let focus else { return }
        withAnimation(.easeInOut(duration: 0.18)) { sampler.vitalsDetail.toggle(focus) }
    }

    /// Its tile stands in for what this Mac hasn't got: no fans, or no
    /// battery (known once it's been looked for).
    func isBare(_ widget: VitalsWidget) -> Bool {
        switch widget {
        case .fans: sampler.thermal?.fans.isEmpty == true
        case .battery: sampler.hasReadSlowMetrics && sampler.battery == nil
        default: false
        }
    }

    @ViewBuilder
    private func widgetView(_ widget: VitalsWidget) -> some View {
        switch widget {
        case .cpu:
            cpuTile
        case .gpu:
            gpuTile
        case .fans:
            if let thermal = sampler.thermal, thermal.fans.isEmpty {
                passiveThermalTile(thermal)
            } else {
                SystemThermalCard(thermal: sampler.thermal, figures: figureStyle(.fans), lang: lang)
                    .contextMenu { figureMenuButton(.fans) }
            }
        case .memory:
            memoryTile
        case .battery:
            if let battery = sampler.battery {
                batteryTile(battery)
            } else {
                uptimeTile
            }
        case .storage:
            storageCard
        case .network:
            networkCard
        }
    }

    /// The process list on show, if any.
    var listedProcesses: TopProcessKind? {
        guard look != .detailed else { return sampler.vitalsDetail.focus?.processKind }
        // Its options have its details over them.
        return switch arrange?.tuned ?? (isArranging ? nil : shownDetail) {
        case .cpu: .cpu
        case .memory: .memory
        default: nil
        }
    }

    private struct ProcessSamplingKey: Equatable {
        var isLive: Bool
        var kind: TopProcessKind?
    }

    // MARK: Chrome

    /// A full-width card's title line, like a tile's label: the card names
    /// itself wherever it sits in the user's order (there are no section
    /// headers to lean on). Ends in an arrow that opens the full tool.
    private func cardHeader(_ key: String, opens tool: SystemActions.Tool, help: String) -> some View {
        HStack(spacing: 6) {
            label(lang.t(key))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 4)
            SystemHeaderLink(help: lang.t(help)) {
                SystemActions.open(tool)
            }
            .frame(height: 10)
        }
    }

    private func card<Content: View>(
        highlighted: Bool = false,
        @ViewBuilder _ content: () -> Content
    ) -> some View {
        content()
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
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
        VitalsLabel(text: text, look: look)
    }

    private func value(_ text: String, tint: Color = .white.opacity(0.9), size: CGFloat = 13) -> some View {
        Text(text)
            .font(.system(size: size, weight: .bold, design: look.figures).monospacedDigit())
            .foregroundStyle(tint)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .contentTransition(.numericText())
    }

    func meta(_ text: String, tint: Color = .white.opacity(0.4)) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(tint)
            .lineLimit(1)
            .truncationMode(.tail)
    }

    /// A tile's footer: plain, or with its own emphasis (`styled`, whose
    /// runs carry their own colours over the dim base).
    @ViewBuilder
    private func footerView(_ text: String, tint: Color, styled: Text?) -> some View {
        if let styled {
            styled
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(tint)
                .lineLimit(1)
                .truncationMode(.tail)
                .accessibilityLabel(text)
        } else {
            meta(text, tint: tint)
        }
    }

    static let placeholder = "—"

    // MARK: Vitals

    private func tile<Body: View>(
        _ titleKey: String,
        value text: String,
        tint: Color = .white.opacity(0.9),
        temperature: TileTemperature? = nil,
        @ViewBuilder graphic: () -> Body,
        footer: String,
        footerTint: Color = .white.opacity(0.4)
    ) -> some View {
        tileCard(titleKey, value: text, tint: tint, temperature: temperature, showsDetail: false, highlighted: false,
                 graphic: graphic, footer: footer, footerTint: footerTint) {
            EmptyView()
        }
    }

    /// A tile that flips to a detail face on click (top processes, battery
    /// health; the click comes from `VitalsWidgetGrid`). With graphs on, the
    /// face lays over the graph and footer, which keep their space, so the
    /// panel's height never changes; compact tiles grow to the full tile's
    /// height while the face shows.
    @ViewBuilder
    private func focusableTile<Body: View, Detail: View>(
        _ focus: VitalsFocus,
        _ titleKey: String,
        value text: String,
        tint: Color = .white.opacity(0.9),
        temperature: TileTemperature? = nil,
        help: String,
        menu: [(title: String, action: () -> Void)],
        @ViewBuilder graphic: () -> Body,
        footer: String,
        footerTint: Color = .white.opacity(0.4),
        styledFooter: Text? = nil,
        @ViewBuilder detail: () -> Detail
    ) -> some View {
        let detailModel = sampler.vitalsDetail
        let showsDetail = detailModel.focus == focus
        tileCard(
            titleKey,
            value: text,
            tint: tint,
            temperature: temperature,
            showsDetail: showsDetail,
            highlighted: hoveredTile == focus && !isArranging,
            graphic: graphic,
            footer: footer,
            footerTint: footerTint,
            styledFooter: styledFooter,
            detail: detail
        )
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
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
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            withAnimation(.easeInOut(duration: 0.18)) { detailModel.toggle(focus) }
        }
    }

    private func tileCard<Body: View, Detail: View>(
        _ titleKey: String,
        value text: String,
        tint: Color,
        temperature: TileTemperature? = nil,
        showsDetail: Bool,
        highlighted: Bool,
        @ViewBuilder graphic: () -> Body,
        footer: String,
        footerTint: Color = .white.opacity(0.4),
        styledFooter: Text? = nil,
        @ViewBuilder detail: () -> Detail
    ) -> some View {
        card(highlighted: highlighted) {
            VStack(alignment: .leading, spacing: showsGraphs || showsDetail ? 6 : 0) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    label(lang.t(titleKey))
                    if let temperature {
                        temperatureBadge(temperature)
                    }
                    Spacer(minLength: 4)
                    value(text, tint: tint)
                }
                if showsGraphs {
                    VStack(alignment: .leading, spacing: 6) {
                        graphic()
                            .frame(height: Self.graphHeight)
                        footerView(footer, tint: footerTint, styled: styledFooter)
                    }
                    .opacity(showsDetail ? 0 : 1)
                    .accessibilityHidden(showsDetail)
                    .overlay(alignment: .topLeading) {
                        if showsDetail {
                            detail()
                                .transition(.opacity)
                        }
                    }
                } else if showsDetail {
                    detail()
                        .frame(height: Self.graphHeight + 6 + Self.footerHeight)
                        .transition(.opacity)
                } else {
                    // Compact: the figure and its footer. A tile stretched
                    // to a taller neighbour keeps its footer at the bottom.
                    Spacer(minLength: 5)
                    footerView(footer, tint: footerTint, styled: styledFooter)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private static let graphHeight: CGFloat = 20
    /// One `meta` line.
    private static let footerHeight: CGFloat = 13

    /// Context menu entries for a tile: flip it, switch its figures
    /// between value and percentage (`figures`, when it has the choice),
    /// and open the full tool.
    private func tileMenu(
        _ focus: VitalsFocus,
        show showKey: String,
        hide hideKey: String,
        figures widget: VitalsWidget? = nil,
        open tool: SystemActions.Tool,
        openKey: String
    ) -> [(title: String, action: () -> Void)] {
        let detailModel = sampler.vitalsDetail
        var items: [(title: String, action: () -> Void)] = [
            (lang.t(detailModel.focus == focus ? hideKey : showKey), {
                withAnimation(.easeInOut(duration: 0.18)) {
                    if detailModel.focus == focus { detailModel.hide() } else { detailModel.toggle(focus) }
                }
            }),
        ]
        if let widget, let figure = figureMenuItem(widget) {
            items.append(figure)
        }
        items.append((lang.t(openKey), { SystemActions.open(tool) }))
        return items
    }

    // MARK: Figures

    func figureStyle(_ widget: VitalsWidget) -> VitalsFigureStyle {
        layout.figureStyle(for: widget)
    }

    /// "Show as Percentage" / "Show as Value": the context menu's switch
    /// for a widget's figures (Settings' Vitals page has the same choice).
    /// A right-click rather than a click, since a click on CPU, Memory or
    /// Battery already flips the tile and a volume's opens it in Finder.
    private func figureMenuItem(_ widget: VitalsWidget) -> (title: String, action: () -> Void)? {
        guard widget.hasFigureChoice else { return nil }
        let next = figureStyle(widget).toggled
        let store = layoutStore
        return (lang.t(Self.figureMenuKey(next)), {
            withAnimation(.smooth(duration: 0.2)) {
                store.update { $0.setFigureStyle(next, for: widget) }
            }
        })
    }

    static func figureMenuKey(_ style: VitalsFigureStyle) -> String {
        "vitals.figures.showAs.\(style.rawValue)"
    }

    @ViewBuilder
    func figureMenuButton(_ widget: VitalsWidget) -> some View {
        if let item = figureMenuItem(widget) {
            Button(item.title, action: item.action)
        }
    }

    /// A temperature shown beside a tile's label ("CPU  54°C"), so load
    /// and heat read together.
    struct TileTemperature {
        var celsius: Double?
        var help: String
    }

    private func temperatureBadge(_ temperature: TileTemperature) -> some View {
        Text(layout.temperatureUnit.format(temperature.celsius))
            .font(.system(size: 10, weight: .semibold, design: look.figures).monospacedDigit())
            .foregroundStyle(SystemThermalCard.temperatureTint(temperature.celsius).opacity(temperature.celsius == nil ? 1 : 0.9))
            .lineLimit(1)
            .fixedSize()
            .contentTransition(.numericText())
            .help(temperature.help)
    }

    private var cpuTemperature: TileTemperature? {
        guard let thermal = sampler.thermal else { return nil }
        return TileTemperature(
            celsius: thermal.cpuCelsius,
            help: thermal.cpuCelsius == nil
                ? lang.t("island.system.temperature.unavailable")
                : lang.t("island.system.temperature.help", thermal.sensorNames.joined(separator: ", "))
        )
    }

    /// "15 cores", or the thermal state when macOS is throttling.
    var cpuFooter: (text: String, tint: Color) {
        let cores = lang.t("island.system.cpu.cores", ProcessInfo.processInfo.activeProcessorCount)
        guard let state = sampler.thermal?.thermalState, state != .nominal, state != .fair else {
            return (cores, .white.opacity(0.4))
        }
        return ("\(cores) · \(SystemThermalCard.stateText(state, lang: lang))", SystemThermalCard.stateTint(state))
    }

    private var gpuTile: some View {
        let gpu = sampler.gpu
        let tint = gpu.map { look.tint(for: $0.utilization * 100) } ?? .white.opacity(0.6)
        var footer: [String] = []
        if let cores = gpu?.coreCount { footer.append(lang.t("island.system.gpu.cores", cores)) }
        if let bytes = gpu?.memoryInUseBytes, bytes > 0 {
            footer.append(lang.t("island.system.gpu.memory", SystemMetricsFormat.bytes(bytes)))
        }
        return tile(
            "island.system.gpu",
            value: gpu.map { SystemMetricsFormat.percent($0.utilization) } ?? Self.placeholder,
            tint: gpu == nil ? .white.opacity(0.4) : tint,
            temperature: sampler.thermal.map {
                TileTemperature(celsius: $0.gpuCelsius, help: $0.gpuCelsius == nil
                    ? lang.t("island.system.temperature.unavailable") : (gpu?.name ?? lang.t("island.system.gpu")))
            },
            graphic: {
                Sparkline(values: sampler.gpuHistory, tint: tint.opacity(0.85), ceiling: 1)
            },
            footer: footer.isEmpty ? (gpu?.name ?? Self.placeholder) : footer.joined(separator: " · ")
        )
        .help(lang.t("island.system.gpu.help"))
        .contextMenu {
            Button(lang.t("island.system.open.activityMonitor")) { SystemActions.open(.activityMonitor) }
        }
    }

    /// Fanless Macs: macOS's thermal state where the fans would be.
    private func passiveThermalTile(_ thermal: ThermalReading) -> some View {
        tile(
            "island.system.thermal",
            value: SystemThermalCard.stateText(thermal.thermalState, lang: lang),
            tint: SystemThermalCard.stateTint(thermal.thermalState),
            graphic: {
                Image(systemName: "leaf")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.24))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            },
            footer: lang.t("island.system.thermal.passive")
        )
    }

    private var cpuTile: some View {
        let load = sampler.cpuLoad
        let tint = load.map { look.tint(for: $0 * 100) } ?? .white.opacity(0.6)
        return focusableTile(
            .cpu,
            "island.system.cpu",
            value: load.map {
                SystemMetricsFormat.cpu(load: $0, cores: ProcessInfo.processInfo.activeProcessorCount, style: figureStyle(.cpu))
            } ?? Self.placeholder,
            tint: load == nil ? .white.opacity(0.4) : tint,
            temperature: cpuTemperature,
            help: lang.t("island.system.cpu.topHelp"),
            menu: tileMenu(.cpu, show: "island.system.processes.show", hide: "island.system.processes.hide",
                           figures: .cpu, open: .activityMonitor, openKey: "island.system.open.activityMonitor"),
            graphic: {
                Sparkline(values: sampler.cpuHistory, tint: tint.opacity(0.85), ceiling: 1)
            },
            footer: cpuFooter.text,
            footerTint: cpuFooter.tint,
            detail: {
                SystemProcessList(rows: sampler.vitalsDetail.rows(for: .cpu), lang: lang)
            }
        )
    }

    private var memoryTile: some View {
        let memory = sampler.memory
        let fraction = memory?.usedFraction ?? 0
        let style = figureStyle(.memory)
        let text = memory.map { SystemMetricsFormat.memory($0, style: style) } ?? Self.placeholder
        return focusableTile(
            .memory,
            "island.system.memory",
            value: text,
            help: lang.t("island.system.memory.topHelp"),
            menu: tileMenu(.memory, show: "island.system.processes.show", hide: "island.system.processes.hide",
                           figures: .memory, open: .activityMonitor, openKey: "island.system.open.activityMonitor"),
            graphic: {
                VStack(alignment: .leading, spacing: 5) {
                    Spacer(minLength: 0)
                    if let memory, memory.appBytes + memory.wiredBytes + memory.compressedBytes > 0 {
                        StackedLevelMeter(parts: [
                            (memory.appFraction, pressureTint(memory.pressure, fraction: fraction)),
                            (memory.wiredFraction, wiredTint),
                            (memory.compressedFraction, compressedTint),
                        ], height: 5)
                        HStack(spacing: 9) {
                            memoryLegend("island.system.memory.app", memory.appBytes, of: memory, style: style,
                                         tint: pressureTint(memory.pressure, fraction: fraction))
                            memoryLegend("island.system.memory.wired", memory.wiredBytes, of: memory, style: style, tint: wiredTint)
                            memoryLegend("island.system.memory.compressed", memory.compressedBytes, of: memory, style: style,
                                         tint: compressedTint)
                        }
                    } else {
                        LevelMeter(level: fraction, tint: pressureTint(memory?.pressure ?? .normal, fraction: fraction), height: 5)
                    }
                    Spacer(minLength: 0)
                }
            },
            footer: memory.map(memoryFooter) ?? Self.placeholder,
            // Pressure is the real worry, so its footer takes the bar's colour
            // once it's above normal.
            footerTint: memory.map { $0.pressure == .normal ? .white.opacity(0.4) : pressureTint($0.pressure, fraction: fraction) }
                ?? .white.opacity(0.4),
            detail: {
                SystemProcessList(rows: sampler.vitalsDetail.rows(for: .memory), lang: lang)
            }
        )
    }

    var wiredTint: Color { .white.opacity(look == .detailed ? 0.55 : 0.5) }
    var compressedTint: Color {
        look == .detailed ? Color(red: 0.62, green: 0.55, blue: 0.98).opacity(0.9) : .white.opacity(0.3)
    }

    /// A part of the memory under the bar, in the tile's figures (GB, or
    /// its share of the RAM).
    func memoryLegend(
        _ key: String,
        _ bytes: UInt64,
        of memory: MemoryReading,
        style: VitalsFigureStyle,
        tint: Color
    ) -> some View {
        HStack(spacing: 3) {
            Circle().fill(tint).frame(width: 5, height: 5)
            Text(lang.t(key))
                .foregroundStyle(.white.opacity(0.4))
            Text(SystemMetricsFormat.memoryPart(bytes, of: memory, style: style))
                .font(.system(size: 9, weight: .semibold, design: look.figures).monospacedDigit())
                .foregroundStyle(.white.opacity(0.62))
        }
        .font(.system(size: 9, weight: .medium))
        .lineLimit(1)
        .fixedSize()
    }

    /// "Pressure normal · Swap 0 MB": swap is the other half of the story,
    /// since memory spills to disk before pressure turns red.
    func memoryFooter(_ memory: MemoryReading) -> String {
        let pressure = pressureText(memory.pressure)
        guard let swap = memory.swapUsedBytes else { return pressure }
        guard swap > 0 else { return "\(pressure) · \(lang.t("island.system.memory.noSwap"))" }
        return "\(pressure) · \(lang.t("island.system.memory.swap", SystemMetricsFormat.bytes(swap)))"
    }

    func pressureTint(_ pressure: MemoryPressure, fraction: Double) -> Color {
        switch pressure {
        case .normal: look.tint(for: min(fraction * 100, 69))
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

    private func rateText(_ symbol: String, _ text: String?, tint: Color) -> some View {
        HStack(spacing: 2) {
            Image(systemName: symbol)
                .font(.system(size: 8, weight: .heavy))
                .foregroundStyle(tint)
            Text(text ?? Self.placeholder)
                .font(.system(size: 11.5, weight: .bold, design: look.figures).monospacedDigit())
                .foregroundStyle(.white.opacity(text == nil ? 0.4 : 0.9))
                .lineLimit(1)
                .contentTransition(.numericText())
        }
    }

    private func batteryTile(_ battery: BatteryReading) -> some View {
        let fraction = Double(battery.percent) / 100
        // Low charge is the worry here, so the scale runs the other way.
        let tint: Color = battery.isCharging || battery.isPluggedIn
            ? look.good
            : look.tint(for: (1 - fraction) * 100 + (battery.percent <= 20 ? 30 : 0))
        let needsService = battery.health?.condition == .serviceRecommended
        return focusableTile(
            .battery,
            "island.system.battery",
            value: SystemMetricsFormat.battery(battery, style: figureStyle(.battery)),
            help: lang.t("island.system.battery.detailsHelp"),
            // The switch only where the battery reports its mAh.
            menu: tileMenu(.battery, show: "island.system.battery.showDetails", hide: "island.system.battery.hideDetails",
                           figures: SystemMetricsFormat.batteryCharge(battery) == nil ? nil : .battery,
                           open: .batterySettings, openKey: "island.system.open.batterySettings"),
            graphic: {
                // The bar spans the tile; under it, each wattage says what it is.
                VStack(alignment: .leading, spacing: 5) {
                    LevelMeter(level: fraction, tint: tint, height: 5)
                    batteryPowerRow(battery)
                }
                .frame(maxHeight: .infinity, alignment: .top)
            },
            footer: needsService ? lang.t("island.system.battery.serviceRecommended") : batteryFooter(battery),
            footerTint: needsService ? .orange.opacity(0.9) : .white.opacity(0.4),
            styledFooter: needsService ? nil : batteryFooterText(battery),
            detail: {
                SystemBatteryDetails(
                    battery: battery,
                    power: sampler.batteryPower,
                    page: sampler.vitalsDetail.batteryPage,
                    lang: lang,
                    onLayout: { [detail = sampler.vitalsDetail] wide in
                        if detail.batteryShowsBothPages != wide { detail.batteryShowsBothPages = wide }
                    }
                )
            }
        )
    }

    /// Where the power goes, each figure with its own label: in from the
    /// charger, what the Mac is using, and into (+) or out of (−) the
    /// battery. Without live readings, the charger's rating.
    @ViewBuilder
    func batteryPowerRow(_ battery: BatteryReading) -> some View {
        let readings = batteryPowerReadings(battery)
        if readings.isEmpty {
            Color.clear.frame(height: 12)
        } else {
            ViewThatFits(in: .horizontal) {
                powerReadings(readings, spacing: 12)
                powerReadings(readings, spacing: 7)
                powerReadings(Array(readings.prefix(2)), spacing: 7)
            }
        }
    }

    private struct PowerReading: Identifiable {
        let label: String
        let value: String
        let help: String
        var tint: Color = .white.opacity(0.88)
        var id: String { label }
    }

    private func batteryPowerReadings(_ battery: BatteryReading) -> [PowerReading] {
        guard let power = sampler.batteryPower else {
            guard battery.isPluggedIn, let rated = battery.health?.adapterWatts else { return [] }
            return [PowerReading(
                label: lang.t("island.system.battery.power.charger"),
                value: lang.t("island.system.battery.power.rated", rated),
                help: lang.t("island.system.battery.ratedHelp")
            )]
        }
        var readings: [PowerReading] = []
        if battery.isPluggedIn, let input = power.inputWatts {
            readings.append(PowerReading(
                label: lang.t("island.system.battery.power.charger"),
                value: SystemMetricsFormat.watts(input),
                help: lang.t("island.system.battery.inHelp")
            ))
        }
        if let system = power.systemWatts {
            readings.append(PowerReading(
                label: lang.t("island.system.battery.power.mac"),
                value: SystemMetricsFormat.watts(system),
                help: lang.t("island.system.battery.usingHelp")
            ))
        }
        // Into or out of the battery, signed. On battery alone it's the
        // same figure as the Mac's, so it only shows while plugged in.
        if battery.isPluggedIn, let flow = power.batteryWatts, abs(flow) >= 0.5 {
            let charging = flow > 0
            readings.append(PowerReading(
                label: lang.t("island.system.battery.power.battery"),
                value: (charging ? "+" : "−") + SystemMetricsFormat.watts(abs(flow)),
                help: lang.t(charging ? "island.system.battery.intoHelp" : "island.system.battery.outOfHelp"),
                tint: charging ? IslandDesignPalette.Status.completed : .orange.opacity(0.9)
            ))
        }
        return readings
    }

    private func powerReadings(_ readings: [PowerReading], spacing: CGFloat) -> some View {
        HStack(spacing: spacing) {
            ForEach(readings) { reading in
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(reading.label)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.42))
                    Text(reading.value)
                        .font(.system(size: 10.5, weight: .bold, design: look.figures).monospacedDigit())
                        .foregroundStyle(reading.tint)
                        .contentTransition(.numericText())
                }
                .fixedSize()
                .help(reading.help)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(reading.help): \(reading.value)")
            }
        }
    }

    /// Plain, for accessibility and the context of other tiles:
    /// "Charging · Full in 1h 16m · 34 °C".
    private func batteryFooter(_ battery: BatteryReading) -> String {
        var parts = [batteryStateText(battery)]
        if let time = batteryTimeText(battery) { parts.append(time) }
        if let celsius = sampler.batteryPower?.celsius {
            parts.append(SystemMetricsFormat.celsius(celsius))
        }
        return parts.joined(separator: " · ")
    }

    /// The same line with a hierarchy: the state in its colour (green while
    /// charging), the time bright and bold, the temperature dim.
    private func batteryFooterText(_ battery: BatteryReading) -> Text {
        let dot = Text("  ·  ").foregroundStyle(.white.opacity(0.22))
        var line = Text(batteryStateText(battery))
            .foregroundStyle(battery.isCharging ? IslandDesignPalette.Status.completed : .white.opacity(0.55))
            .fontWeight(.semibold)
        if let minutes = battery.minutesRemaining {
            // "Full in 1h 16m" / "5h 12m left": the time is the figure.
            let time = Text(SystemMetricsFormat.duration(minutes))
                .font(.system(size: 10.5, weight: .bold, design: look.figures).monospacedDigit())
                .foregroundStyle(.white.opacity(0.92))
            line = line + dot + (battery.isCharging
                ? Text(lang.t("island.system.battery.fullIn") + " ").foregroundStyle(.white.opacity(0.45)) + time
                : time + Text(" " + lang.t("island.system.battery.timeLeft")).foregroundStyle(.white.opacity(0.45)))
        }
        if let celsius = sampler.batteryPower?.celsius {
            line = line + dot + Text(SystemMetricsFormat.celsius(celsius)).foregroundStyle(.white.opacity(0.4))
        }
        return line
    }

    func batteryStateText(_ battery: BatteryReading) -> String {
        battery.isCharging
            ? lang.t("island.system.battery.charging")
            : lang.t(battery.isPluggedIn ? "island.system.battery.pluggedIn" : "island.system.battery.onBattery")
    }

    func batteryTimeText(_ battery: BatteryReading) -> String? {
        battery.minutesRemaining.map {
            battery.isCharging
                ? lang.t("island.system.battery.fullIn") + " " + SystemMetricsFormat.duration($0)
                : SystemMetricsFormat.duration($0) + " " + lang.t("island.system.battery.timeLeft")
        }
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

    var uptimeText: String {
        sampler.bootTime.map { SystemMetricsFormat.uptime(Date().timeIntervalSince($0)) } ?? Self.placeholder
    }

    // MARK: Thermal

    // `SystemThermalCard` (its own file): temperature, fans, fan control.

    // MARK: Storage

    private var storageCard: some View {
        let volumes = Self.visibleVolumes(layout.storageVolumes.filter(sampler.volumes))
        // Two drives a line; a lone drive (the startup disk only, say) gets
        // the whole line.
        let columns = volumes.shown.count + (volumes.hidden > 0 ? 1 : 0) > 1
            ? [GridItem(.flexible(), spacing: 18), GridItem(.flexible())]
            : [GridItem(.flexible())]
        return card {
            VStack(alignment: .leading, spacing: 8) {
                cardHeader("island.system.section.storage", opens: .storageSettings, help: "island.system.open.storageSettings")
                LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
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
        }
        .contextMenu {
            figureMenuButton(.storage)
            Divider()
            Button(lang.t("island.system.open.storageSettings")) { SystemActions.open(.storageSettings) }
            Button(lang.t("island.system.open.diskUtility")) { SystemActions.open(.diskUtility) }
        }
    }

    /// Click shows the volume in Finder; external and ejectable volumes get
    /// an eject button. A refused eject says so in place of the free space
    /// for a few seconds (no extra line, so the card keeps its height).
    func volumeRow(_ volume: VolumeReading) -> some View {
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
                        // Free space, or the share used (what the bar shows).
                        let style = figureStyle(.storage)
                        Text(lang.t(style == .value ? "island.system.storage.free" : "island.system.storage.usedShare",
                                    SystemMetricsFormat.volume(volume, style: style)))
                            .foregroundStyle(.white.opacity(0.72))
                    }
                }
                .font(.system(size: 10.5, weight: .bold, design: look.figures).monospacedDigit())
                .fixedSize()
                if volume.canEject {
                    ejectButton(volume, isEjecting: isEjecting)
                }
            }
            LevelMeter(
                level: volume.usedFraction,
                tint: look == .detailed
                    ? look.tint(for: volume.usedFraction * 100).opacity(0.85) : VitalsConcern.volume(volume).tint,
                height: 4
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
            figureMenuButton(.storage)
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

    /// One card: live traffic as the headline (rates in the title line, the
    /// graph under it), then the few details people look up: the interface
    /// with its signal, Public IP, IPv4, Router, and the speed test. A click
    /// turns it over to IPv6, DNS and uptime. Both faces always lay out, so
    /// turning it over never changes the panel's height.
    private var networkCard: some View {
        let network = sampler.network
        let isUp = network?.interfaceName != nil
        let canFlip = isUp && !networkBackRows.isEmpty
        let flipped = sampler.networkShowsBack && canFlip
        return card(highlighted: isNetworkHovered && canFlip && !isArranging) {
            VStack(alignment: .leading, spacing: 8) {
                networkHeader
                if let network, isUp {
                    ZStack(alignment: .topLeading) {
                        networkFront(network)
                            .opacity(flipped ? 0 : 1)
                            .allowsHitTesting(!flipped)
                            .accessibilityHidden(flipped)
                        networkBack(network)
                            .opacity(flipped ? 1 : 0)
                            .allowsHitTesting(flipped)
                            .accessibilityHidden(!flipped)
                    }
                } else if network == nil {
                    meta(Self.placeholder)
                } else {
                    offlineState
                }
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onHover { isNetworkHovered = $0 }
        .help(canFlip ? lang.t(flipped ? "island.system.net.backHelp" : "island.system.net.frontHelp") : "")
        .contextMenu {
            if canFlip {
                Button(lang.t(flipped ? "island.system.net.hideMore" : "island.system.net.showMore")) {
                    toggleNetworkBack()
                }
            }
            if isUp, layout.showsNetworkRow(.speedTest) {
                if sampler.speedTest.isRunning {
                    Button(lang.t("island.system.net.speedTest.cancel")) { sampler.speedTest.cancel() }
                } else {
                    Button(lang.t("island.system.net.speedTest.runMenu")) { sampler.speedTest.start() }
                }
            }
            if let network, isUp {
                Button(lang.t("island.system.net.copyAll")) {
                    SystemActions.copy(networkSummary(network))
                }
            }
            Divider()
            Button(lang.t("island.system.open.networkSettings")) { SystemActions.open(.networkSettings) }
        }
    }

    func toggleNetworkBack() {
        guard sampler.network?.interfaceName != nil, !networkBackRows.isEmpty else { return }
        withAnimation(.easeInOut(duration: 0.18)) { sampler.networkShowsBack.toggle() }
    }

    /// "NETWORK   ↓ 1.6 MB/s  ↑ 72 KB/s  ↗"
    private var networkHeader: some View {
        let rates = sampler.networkRates
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            label(lang.t("island.system.section.network"))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 4)
            HStack(spacing: 8) {
                rateText("arrow.down", rates.map { SystemMetricsFormat.rate($0.bytesInPerSecond) }, tint: Self.downloadTint)
                rateText("arrow.up", rates.map { SystemMetricsFormat.rate($0.bytesOutPerSecond) }, tint: Self.uploadTint)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(lang.t(
                "island.system.net.rates.accessibility",
                rates.map { SystemMetricsFormat.rate($0.bytesInPerSecond) } ?? Self.placeholder,
                rates.map { SystemMetricsFormat.rate($0.bytesOutPerSecond) } ?? Self.placeholder
            ))
            SystemHeaderLink(help: lang.t("island.system.open.networkSettings")) {
                SystemActions.open(.networkSettings)
            }
            .frame(height: 10)
        }
    }

    /// Download and upload on one scale, never below 1 KB/s so an idle
    /// link stays a flat line instead of magnifying noise. Fills whatever
    /// height it's given.
    var trafficGraph: some View {
        let ceiling = max(1_000, (sampler.downloadHistory + sampler.uploadHistory).max() ?? 0)
        return ZStack {
            Sparkline(values: sampler.downloadHistory, tint: Self.downloadTint, ceiling: ceiling)
            Sparkline(values: sampler.uploadHistory, tint: look == .detailed ? Self.uploadTint : .white.opacity(0.4), ceiling: ceiling)
        }
        .padding(.top, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(.white.opacity(0.025))
        )
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .accessibilityHidden(true)
    }

    /// With graphs on: details stacked on the left half, the traffic graph
    /// filling the right half at their height. Without: the details two to
    /// a row across the card.
    @ViewBuilder
    private func networkFront(_ network: NetworkDetails) -> some View {
        let cells = networkFrontCells
        if showsGraphs {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(cells, id: \.self) { cell in
                        networkCell(cell, network)
                    }
                    if layout.showsNetworkRow(.speedTest) {
                        speedTestLine(wide: false)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                trafficGraph
            }
            .fixedSize(horizontal: false, vertical: true)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                    ForEach(Array(stride(from: 0, to: cells.count, by: 2)), id: \.self) { start in
                        GridRow {
                            networkCell(cells[start], network)
                            if start + 1 < cells.count {
                                networkCell(cells[start + 1], network)
                            } else {
                                Color.clear.frame(height: 1)
                            }
                        }
                    }
                }
                if layout.showsNetworkRow(.speedTest) {
                    speedTestLine(wide: true)
                }
            }
        }
    }

    /// IPv6, DNS and uptime, one to a line.
    func networkBack(_ network: NetworkDetails) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(networkBackRows, id: \.self) { row in
                switch row {
                case .ipv6:
                    detail("island.system.net.ipv6", network.ipv6, copy: network.ipv6)
                case .dns:
                    detail("island.system.net.dns", SystemCopyFormat.dnsServers(network.dnsServers),
                           copy: SystemCopyFormat.dnsServers(network.dnsServers))
                default:
                    detail("island.system.uptime", sampler.bootTime.map { boot in
                        "\(uptimeText) · \(lang.t("island.system.uptime.since", boot.formatted(.dateTime.weekday(.abbreviated).hour().minute())))"
                    })
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    /// The front's lines, two to a row in reading order, less the ones the
    /// user turned off (the interface always shows).
    var networkFrontCells: [NetworkCell] {
        NetworkCell.allCases.filter { cell in
            cell.row.map(layout.showsNetworkRow) ?? true
        }
    }

    /// The back's lines the user kept.
    var networkBackRows: [VitalsNetworkRow] {
        VitalsNetworkRow.allCases.filter { $0.isOnBack && layout.showsNetworkRow($0) }
    }

    enum NetworkCell: CaseIterable {
        case interface, publicIP, ipv4, router

        var row: VitalsNetworkRow? {
            switch self {
            case .interface: nil
            case .publicIP: .publicIP
            case .ipv4: .ipv4
            case .router: .router
            }
        }
    }

    @ViewBuilder
    func networkCell(_ cell: NetworkCell, _ network: NetworkDetails) -> some View {
        switch cell {
        case .interface:
            interfaceDetail(network)
        case .publicIP:
            publicIPDetail
        case .ipv4:
            detail("island.system.net.ipv4", network.ipv4, copy: network.ipv4)
        case .router:
            detail("island.system.net.router", network.router, copy: network.router)
        }
    }

    /// "WI-FI  en0 · -61 dBm · 866 Mbps": the kind is the label, the BSD
    /// name copies on click, and the signal follows (when its line is on).
    private func interfaceDetail(_ network: NetworkDetails) -> some View {
        // The other looks say it beside the card's name.
        let signal = look == .detailed && layout.showsNetworkRow(.signal) ? signalText(network) : nil
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            label(kindText(network.kind))
                .frame(width: 58, alignment: .leading)
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                if let name = network.interfaceName {
                    SystemCopyableValue(text: name, lang: lang)
                        .fixedSize()
                }
                if let signal {
                    Text(" · \(signal)")
                        .font(.system(size: 10.5, weight: .medium, design: look.figures).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.5))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(lang.t("island.system.net.signalHelp"))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    func signalText(_ network: NetworkDetails) -> String? {
        var parts: [String] = []
        if let rssi = network.rssi { parts.append("\(rssi) dBm") }
        if let rate = network.transmitRateMbps { parts.append(SystemMetricsFormat.linkRate(rate)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    func kindText(_ kind: NetworkInterfaceKind) -> String {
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
                    .font(.system(size: 10.5, weight: .medium, design: look.figures).monospacedDigit())
                    .foregroundStyle(.white.opacity(text == nil ? 0.3 : 0.86))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(text ?? "")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// Everything the card shows, front and back, as "Label: value" lines.
    private func networkSummary(_ network: NetworkDetails) -> String {
        var publicAddress: String?
        if case .shown(let address) = sampler.publicIP.state { publicAddress = address }
        let lines: [(row: VitalsNetworkRow?, label: String, value: String?)] = [
            (nil, lang.t("island.system.net.interface"), SystemCopyFormat.interface(kind: kindText(network.kind), name: network.interfaceName)),
            (.signal, lang.t("island.system.net.signal"), signalText(network)),
            (.ipv4, lang.t("island.system.net.ipv4"), network.ipv4),
            (.ipv6, lang.t("island.system.net.ipv6"), network.ipv6),
            (.router, lang.t("island.system.net.router"), network.router),
            (.dns, lang.t("island.system.net.dns"), SystemCopyFormat.dnsServers(network.dnsServers)),
            (.publicIP, lang.t("island.system.net.publicIP"), publicAddress),
            (.speedTest, lang.t("island.system.net.speedTest.title"), sampler.speedTest.lastResult.map(speedTestSummary)),
        ]
        return SystemCopyFormat.summary(lines
            .filter { $0.row.map(layout.showsNetworkRow) ?? true }
            .map { ($0.label, $0.value) })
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

    // MARK: Speed test

    /// "SPEED  [Run test]  Apple's networkQuality · about 20 s", then a
    /// progress bar with Cancel, then "↓ 160 Mbps  ↑ 51.8 Mbps  213 RPM".
    /// `wide`: the line has the card's full width, room for the
    /// responsiveness and the time it ran (otherwise they're in the help).
    func speedTestLine(wide: Bool) -> some View {
        let speedTest = sampler.speedTest
        return HStack(alignment: .center, spacing: 8) {
            label(lang.t("island.system.net.speed"))
                .frame(width: 58, alignment: .leading)
            switch speedTest.state {
            case .idle:
                pillButton(lang.t("island.system.net.speedTest.run"), help: lang.t("island.system.net.speedTest.runHelp")) {
                    speedTest.start()
                }
                if wide {
                    speedNote(lang.t("island.system.net.speedTest.idleNote"))
                }
                Spacer(minLength: 0)
            case .running(let startedAt):
                speedTestProgress(startedAt)
                pillButton(lang.t("island.system.net.speedTest.cancel"), help: nil) {
                    speedTest.cancel()
                }
            case .finished(let result):
                speedTestFigures(result, showsResponsiveness: wide)
                Spacer(minLength: 4)
                if wide {
                    speedNote(result.finishedAt.formatted(date: .omitted, time: .shortened))
                }
                pillButton(lang.t("island.system.net.speedTest.again"), help: lang.t("island.system.net.speedTest.runHelp")) {
                    speedTest.start()
                }
            case .failed(let failure):
                Text(lang.t(Self.failureKey(failure)))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.orange.opacity(0.85))
                    .lineLimit(1)
                Spacer(minLength: 4)
                pillButton(lang.t("island.system.net.retry"), help: lang.t("island.system.net.speedTest.runHelp")) {
                    speedTest.start()
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 15, alignment: .leading)
        .animation(.easeInOut(duration: 0.15), value: speedTest.state)
    }

    private static func failureKey(_ failure: SpeedTestFailure) -> String {
        switch failure {
        case .unavailable: "island.system.net.speedTest.unavailable"
        case .failed: "island.system.net.speedTest.failed"
        case .unreadable: "island.system.net.speedTest.unreadable"
        }
    }

    private func speedNote(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .medium))
            .foregroundStyle(.white.opacity(0.36))
            .lineLimit(1)
            .truncationMode(.tail)
    }

    /// A bar that fills over the usual run time (never quite full until it
    /// ends), and the seconds so far.
    private func speedTestProgress(_ startedAt: Date) -> some View {
        TimelineView(.periodic(from: startedAt, by: 0.5)) { context in
            let elapsed = max(0, context.date.timeIntervalSince(startedAt))
            HStack(spacing: 8) {
                LevelMeter(
                    level: min(0.95, elapsed / NetworkSpeedTest.expectedDuration),
                    tint: IslandDesignPalette.Status.running.opacity(0.85),
                    height: 4
                )
                .frame(maxWidth: .infinity)
                Text(lang.t("island.system.net.speedTest.running", Int(elapsed)))
                    .font(.system(size: 10, weight: .medium, design: look.figures).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.5))
                    .lineLimit(1)
                    .fixedSize()
                    .contentTransition(.numericText())
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(lang.t("island.system.net.speedTest.runningAccessibility"))
    }

    private func speedTestFigures(_ result: SpeedTestResult, showsResponsiveness: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            speedFigure("arrow.down", SpeedTestFormat.bitrate(result.downloadBitsPerSecond), tint: Self.downloadTint)
            speedFigure("arrow.up", SpeedTestFormat.bitrate(result.uploadBitsPerSecond), tint: Self.uploadTint)
            if showsResponsiveness, let rpm = SpeedTestFormat.responsiveness(result.responsivenessRPM) {
                Text(rpm)
                    .font(.system(size: 10.5, weight: .medium, design: look.figures).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .help(speedTestHelp(result))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(speedTestSummary(result))
    }

    private func speedFigure(_ symbol: String, _ text: String?, tint: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 2) {
            Image(systemName: symbol)
                .font(.system(size: 8, weight: .heavy))
                .foregroundStyle(tint)
            Text(text ?? Self.placeholder)
                .font(.system(size: 10.5, weight: .bold, design: look.figures).monospacedDigit())
                .foregroundStyle(.white.opacity(text == nil ? 0.4 : 0.9))
                .lineLimit(1)
        }
        .fixedSize()
    }

    /// "↓ 160 Mbps, ↑ 51.8 Mbps, 213 RPM, 32 ms idle"
    private func speedTestSummary(_ result: SpeedTestResult) -> String {
        [
            SpeedTestFormat.bitrate(result.downloadBitsPerSecond).map { "↓ \($0)" },
            SpeedTestFormat.bitrate(result.uploadBitsPerSecond).map { "↑ \($0)" },
            SpeedTestFormat.responsiveness(result.responsivenessRPM),
            SpeedTestFormat.latency(result.baseRTTMilliseconds).map { lang.t("island.system.net.speedTest.idleLatency", $0) },
        ]
        .compactMap { $0 }
        .joined(separator: ", ")
    }

    private func speedTestHelp(_ result: SpeedTestResult) -> String {
        var lines = [speedTestSummary(result), lang.t("island.system.net.speedTest.rpmHelp")]
        if let latency = SpeedTestFormat.latency(result.baseRTTMilliseconds) {
            lines.append(lang.t("island.system.net.speedTest.idleLatency", latency))
        }
        let when = result.finishedAt.formatted(date: .abbreviated, time: .shortened)
        if let interface = result.interfaceName {
            lines.append(lang.t("island.system.net.speedTest.ranOver", when, interface))
        } else {
            lines.append(lang.t("island.system.net.speedTest.ranAt", when))
        }
        return lines.joined(separator: "\n")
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
        .fixedSize()
    }

    var offlineState: some View {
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
        .frame(maxWidth: .infinity, minHeight: 60)
    }
}

extension VitalsFocus {
    /// The widget whose detail face this is.
    var widget: VitalsWidget {
        switch self {
        case .cpu: .cpu
        case .memory: .memory
        case .battery: .battery
        }
    }
}
