import SwiftUI

// The Vitals looks that draw each widget as a figure (`VitalsLook`), with one
// widget's details in a card of their own.

extension VitalsLook {
    /// Numbers in `detailed` are set like a readout, elsewhere like the rest
    /// of the notch.
    var figures: Font.Design { self == .detailed ? .monospaced : .default }

    /// `detailed` colours how full or busy something is; the others only what
    /// needs a look.
    func tint(for percentage: Double) -> Color {
        guard self != .detailed else { return IslandDesignPalette.Usage.tint(for: percentage) }
        return (percentage >= 90 ? VitalsConcern.act : percentage >= 70 ? .watch : .none).tint
    }

    var good: Color { self == .detailed ? IslandDesignPalette.Status.completed : VitalsConcern.none.tint }
}

extension VitalsConcern {
    var tint: Color {
        switch self {
        case .none: V6Palette.paper.opacity(0.86)
        case .watch: IslandDesignPalette.Status.waitingAggregate
        case .act: Color(red: 0.95, green: 0.54, blue: 0.49)
        }
    }

    var ink: Color { self == .none ? .white.opacity(0.94) : tint }
}

extension EnvironmentValues {
    @Entry var vitalsLook = VitalsLook.detailed
}

/// A widget's name, or a line's.
struct VitalsLabel: View {
    let text: String
    let look: VitalsLook

    var body: some View {
        if look == .detailed {
            Text(text.uppercased())
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .tracking(0.6)
                .foregroundStyle(.white.opacity(0.42))
                .lineLimit(1)
        } else {
            Text(text)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.5))
                .lineLimit(1)
        }
    }
}

/// One widget as a figure.
struct VitalsFigure: Equatable {
    var name: String
    /// "11.8" and "GB": the unit is set smaller.
    var number: String
    var unit = ""
    /// A second one, where there's room.
    var note: String?
    /// 0…1 along a meter, or how it has been where there's no whole for it to
    /// be a part of.
    var level: Double?
    var history: [Double]?
    var concern = VitalsConcern.none
    var isCharging = false

    /// "61%" and "2,894 rpm" apart; "3d 4h" and "4.2 / 15 cores" whole.
    static func split(_ text: String) -> (number: String, unit: String) {
        if text.hasSuffix("%") { return (String(text.dropLast()), "%") }
        let parts = text.split(separator: " ")
        guard parts.count == 2, parts[1].first?.isNumber == false else { return (text, "") }
        return (String(parts[0]), String(parts[1]))
    }
}

struct VitalsFigureTile: View {
    let figure: VitalsFigure
    let look: VitalsLook
    /// A slim one, for the disks and the network under the overview's figures.
    var isStrip = false
    var isOpen = false
    var showsMeter = true
    var isArranging = false
    @State private var isHovered = false

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background {
                let shape = RoundedRectangle(cornerRadius: look == .list ? 10 : 12, style: .continuous)
                shape
                    .fill(.white.opacity(isOpen ? 0.13 : isHovered ? 0.075 : look == .list ? 0 : 0.045))
                    .overlay { shape.stroke(.white.opacity(look == .list ? 0 : isOpen ? 0.26 : 0.09), lineWidth: 0.5) }
            }
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
            .animation(.easeOut(duration: 0.12), value: isHovered)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(figure.name)
            .accessibilityValue([figure.number + (figure.unit.isEmpty ? "" : " \(figure.unit)"), figure.note].compactMap(\.self).joined(separator: ", "))
            .accessibilityAddTraits(isOpen ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder private var content: some View {
        if isStrip {
            HStack(spacing: 10) {
                name(11.5)
                Spacer(minLength: 0)
                number(13)
            }
            .padding(.horizontal, 12)
        } else {
            switch look {
            case .list:
                HStack(spacing: 10) {
                    name(12.5, opacity: isOpen ? 0.95 : 0.72).frame(width: 60, alignment: .leading)
                    Group {
                        if showsMeter { meter } else { Color.clear }
                    }
                    .frame(maxWidth: .infinity)
                    number(13).frame(minWidth: 84, alignment: .trailing)
                }
                .padding(.trailing, 10)
                // Clear of its minus.
                .padding(.leading, isArranging ? 18 : 10)
            case .summary:
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        name(11)
                        Spacer(minLength: 0)
                        if let note = figure.note {
                            Text(note)
                                .font(.system(size: 11, weight: .medium).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.5))
                        }
                    }
                    number(15)
                }
                .padding(.horizontal, 11)
            case .overview, .detailed:
                VStack(alignment: .leading, spacing: 0) {
                    name(11)
                    Spacer(minLength: 0)
                    number(18)
                    if showsMeter {
                        Spacer(minLength: 0)
                        meter.frame(height: 4)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 9)
            }
        }
    }

    private func name(_ size: CGFloat, opacity: Double = 0.55) -> some View {
        Text(figure.name)
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(.white.opacity(opacity))
            .lineLimit(1)
    }

    private func number(_ size: CGFloat) -> some View {
        (Text(figure.number).font(.system(size: size, weight: .semibold)).foregroundStyle(figure.concern.ink)
            + Text(figure.unit.isEmpty ? "" : figure.unit.hasPrefix("%") ? figure.unit : " \(figure.unit)").font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.55)))
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .contentTransition(.numericText())
    }

    @ViewBuilder private var meter: some View {
        if let level = figure.level {
            LevelMeter(level: level, tint: figure.isCharging ? IslandDesignPalette.Status.completed : figure.concern.tint, height: 4)
        } else if let history = figure.history {
            Sparkline(values: history, tint: VitalsConcern.none.tint.opacity(0.8), ceiling: max(1_000, history.max() ?? 0))
                .frame(height: 14)
        } else {
            Color.clear
        }
    }
}

extension SystemPanelView {
    // MARK: Figures

    func figureTile(_ widget: VitalsWidget) -> some View {
        VitalsFigureTile(
            figure: figure(widget), look: look, isStrip: look == .overview && widget.isFullWidth,
            isOpen: !isArranging && shownDetail == widget, showsMeter: showsGraphs, isArranging: isArranging
        )
        // The grid's gesture is out of VoiceOver's reach.
        .accessibilityAction { click(widget) }
        .contextMenu { figureMenuButton(widget) }
    }

    /// The widget whose details are on show: the list always has one.
    var shownDetail: VitalsWidget? {
        switch look {
        case .detailed: nil
        case .list: opened ?? layout.shown.first
        case .overview, .summary: opened
        }
    }

    func concern(_ widget: VitalsWidget) -> VitalsConcern {
        switch widget {
        case .cpu: .cpu(sampler.cpuLoad, celsius: sampler.thermal?.cpuCelsius, state: sampler.thermal?.thermalState)
        case .memory: .memory(sampler.memory?.pressure)
        case .battery: .battery(sampler.battery)
        case .storage: layout.storageVolumes.filter(sampler.volumes).map(VitalsConcern.volume).max() ?? .none
        case .fans: isBare(.fans) ? .heat(nil, state: sampler.thermal?.thermalState) : .none
        case .gpu, .network: .none
        }
    }

    func figure(_ widget: VitalsWidget) -> VitalsFigure {
        var figure = VitalsFigure(name: lang.t(widget.titleKey), number: Self.placeholder, concern: concern(widget))
        func set(_ text: String?) {
            if let text { (figure.number, figure.unit) = VitalsFigure.split(text) }
        }
        let degrees = { (celsius: Double?) in celsius.map { layout.temperatureUnit.format($0) } }
        switch widget {
        case .cpu:
            // The cores there are don't fit; the details say.
            set(sampler.cpuLoad.map {
                figureStyle(.cpu) == .value
                    ? String(format: "%.1f cores", $0 * Double(ProcessInfo.processInfo.activeProcessorCount)) : SystemMetricsFormat.percent($0)
            })
            figure.level = sampler.cpuLoad ?? 0
            figure.note = degrees(sampler.thermal?.cpuCelsius)
        case .gpu:
            set(sampler.gpu.map { SystemMetricsFormat.percent($0.utilization) })
            figure.level = sampler.gpu?.utilization ?? 0
            figure.note = degrees(sampler.thermal?.gpuCelsius)
        case .memory:
            set(sampler.memory.map {
                figureStyle(.memory) == .value ? "\(SystemMetricsFormat.gigabytes($0.usedBytes)) GB" : SystemMetricsFormat.percent($0.usedFraction)
            })
            figure.level = sampler.memory?.usedFraction ?? 0
        case .fans:
            if let thermal = sampler.thermal, thermal.fans.isEmpty {
                figure.name = lang.t("island.system.thermal")
                figure.number = SystemThermalCard.stateText(thermal.thermalState, lang: lang)
            } else if let fan = sampler.thermal?.fans.max(by: { $0.rpm < $1.rpm }) {
                set(fan.rpm < 1 ? lang.t("island.system.fan.off") : SystemMetricsFormat.fan(fan, style: figureStyle(.fans)))
                figure.level = fan.fraction
            }
        case .battery:
            if let battery = sampler.battery {
                set(figureStyle(.battery) == .value ? SystemMetricsFormat.batteryCharge(battery).map { "\($0.current.formatted()) mAh" } ?? "\(battery.percent)%"
                    : "\(battery.percent)%")
                figure.level = Double(battery.percent) / 100
                figure.isCharging = battery.isCharging
            } else if isBare(.battery) {
                figure.name = lang.t("island.system.uptime")
                figure.number = uptimeText
            }
        case .storage:
            let volumes = layout.storageVolumes.filter(sampler.volumes)
            // The one that needs a look, by name, or the startup disk.
            let full = volumes.filter { VitalsConcern.volume($0) > .none }.max { $0.usedFraction < $1.usedFraction }
            if let full { figure.name = full.name }
            if let disk = full ?? volumes.first(where: \.isStartupDisk) ?? volumes.first {
                let style = figureStyle(.storage)
                set(SystemMetricsFormat.volume(disk, style: style))
                figure.unit += style == .value ? " free" : " used"
                figure.level = disk.usedFraction
            }
        case .network:
            if sampler.network != nil, sampler.network?.interfaceName == nil {
                figure.number = "Offline"
            } else if let rates = sampler.networkRates {
                if look == .overview {
                    figure.number = "↓ \(SystemMetricsFormat.rate(rates.bytesInPerSecond))   ↑ \(SystemMetricsFormat.rate(rates.bytesOutPerSecond))"
                } else {
                    set(SystemMetricsFormat.rate(rates.bytesInPerSecond))
                }
                figure.history = sampler.downloadHistory
            }
        }
        return figure
    }

    // MARK: How it's doing

    func summary(of widgets: [VitalsWidget]) -> VitalsSummary {
        VitalsSummary(.init(
            cpuLoad: sampler.cpuLoad, cpuHistory: sampler.cpuHistory, thermal: sampler.thermal, memory: sampler.memory,
            battery: sampler.battery, volumes: layout.storageVolumes.filter(sampler.volumes), unit: layout.temperatureUnit
        ), shown: widgets)
    }

    /// Over the figures: how the Mac is doing, or one widget's details.
    var aboveFigures: some View {
        ZStack {
            if let shownDetail {
                detailCard(shownDetail).transition(.opacity)
            } else {
                sentence.transition(.opacity)
            }
        }
        .frame(height: VitalsFigurePacking.cardHeight)
    }

    private var sentence: some View {
        let summary = summary(of: layout.shown)
        return HStack(spacing: 22) {
            VStack(alignment: .leading, spacing: 5) {
                Text(summary.title)
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.95))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(summary.line)
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.62))
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            if showsGraphs, layout.isShown(.cpu) {
                Sparkline(values: sampler.cpuHistory, tint: concern(.cpu).tint, ceiling: 1)
                    .frame(width: 220, height: 54)
            }
        }
        .padding(.horizontal, 15)
        .frame(maxHeight: .infinity)
        .background { if look == .overview { VitalsCardBack() } }
    }

    // MARK: Details

    var besideList: some View {
        detailCard(shownDetail ?? .cpu)
            .id(shownDetail)
            .transition(.opacity)
            .frame(height: VitalsFigurePacking.listHeight)
    }

    /// Everything a widget's own card has, in the shape its look has room for.
    func detailCard(_ widget: VitalsWidget) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            if widget != .fans || isBare(.fans) { detailHeader(widget) }
            detailBody(widget)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity)
        .frame(minHeight: VitalsFigurePacking.cardHeight)
        .background { VitalsCardBack() }
        .contentShape(Rectangle())
        .onTapGesture { if widget == .network { toggleNetworkBack() } }
    }

    private func detailHeader(_ widget: VitalsWidget) -> some View {
        // One judge for the words and their colour.
        let summary = summary(of: [widget]), figure = figure(widget)
        return HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text(summary.concern == .none ? figure.name : summary.title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(summary.concern.ink)
                .accessibilityAddTraits(.isHeader)
            if widget != .network, widget != .storage {
                Text(headline(widget, figure))
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.7))
                    .contentTransition(.numericText())
            }
            Spacer(minLength: 6)
            Text(detailLine(widget))
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.white.opacity(0.55))
                .contentTransition(.numericText())
            if widget == .network || widget == .storage {
                SystemHeaderLink(help: lang.t(widget == .network ? "island.system.open.networkSettings" : "island.system.open.storageSettings")) {
                    SystemActions.open(widget == .network ? .networkSettings : .storageSettings)
                }
                .frame(height: 10)
            }
        }
        .lineLimit(1)
        .frame(height: 16)
    }

    /// The whole of what the tile had to shorten.
    private func headline(_ widget: VitalsWidget, _ figure: VitalsFigure) -> String {
        switch widget {
        case .cpu: sampler.cpuLoad.map {
            SystemMetricsFormat.cpu(load: $0, cores: ProcessInfo.processInfo.activeProcessorCount, style: figureStyle(.cpu))
        } ?? Self.placeholder
        case .memory: sampler.memory.map { SystemMetricsFormat.memory($0, style: figureStyle(.memory)) } ?? Self.placeholder
        case .battery where sampler.battery != nil: SystemMetricsFormat.battery(sampler.battery!, style: figureStyle(.battery))
        default: figure.unit == "%" ? figure.number + "%" : [figure.number, figure.unit].filter { !$0.isEmpty }.joined(separator: " ")
        }
    }

    private func detailLine(_ widget: VitalsWidget) -> String {
        let degrees = { (celsius: Double?) in celsius.map { layout.temperatureUnit.format($0) } }
        let parts: [String?] = switch widget {
        case .cpu: [degrees(sampler.thermal?.cpuCelsius), isNarrow ? nil : cpuFooter.text]
        case .gpu: [degrees(sampler.thermal?.gpuCelsius), sampler.gpu?.coreCount.map { lang.t("island.system.gpu.cores", $0) }]
        case .memory: [sampler.memory.map(isNarrow ? { pressureOnly($0) } : memoryFooter)]
        case .battery: sampler.battery.map { [batteryStateText($0), isNarrow && $0.isCharging ? nil : batteryTimeText($0)] } ?? []
        case .network: [sampler.network.flatMap { $0.interfaceName == nil ? nil : kindText($0.kind) },
                        !isNarrow && layout.showsNetworkRow(.signal) ? sampler.network.flatMap(signalText) : nil]
        case .storage, .fans: []
        }
        return parts.compactMap(\.self).joined(separator: " · ")
    }

    private func pressureOnly(_ memory: MemoryReading) -> String {
        memoryFooter(memory).components(separatedBy: " · ").first ?? ""
    }

    @ViewBuilder private func detailBody(_ widget: VitalsWidget) -> some View {
        switch widget {
        case .cpu:
            pair {
                if showsGraphs { Sparkline(values: sampler.cpuHistory, tint: concern(.cpu).tint, ceiling: 1) }
            } _: {
                SystemProcessList(rows: sampler.vitalsDetail.rows(for: .cpu), lang: lang).frame(maxHeight: 66)
            }
        case .gpu:
            pair {
                if showsGraphs { Sparkline(values: sampler.gpuHistory, tint: VitalsConcern.none.tint, ceiling: 1) }
            } _: {
                VStack(spacing: 7) {
                    if let name = sampler.gpu?.name { line("Chip", name) }
                    if let bytes = sampler.gpu?.memoryInUseBytes, bytes > 0 { line("Memory in use", SystemMetricsFormat.bytes(bytes)) }
                }
            }
        case .memory:
            pair(always: true) {
                memoryParts
            } _: {
                SystemProcessList(rows: sampler.vitalsDetail.rows(for: .memory), lang: lang).frame(maxHeight: 66)
            }
        case .fans:
            if let thermal = sampler.thermal, thermal.fans.isEmpty {
                meta(lang.t("island.system.thermal.passive"))
            } else {
                SystemThermalCard(thermal: sampler.thermal, figures: figureStyle(.fans), lang: lang, hasCard: false)
            }
        case .battery:
            if let battery = sampler.battery {
                batteryDetails(battery)
            } else {
                meta(sampler.bootTime.map {
                    lang.t("island.system.uptime.since", $0.formatted(.dateTime.weekday(.abbreviated).hour().minute()))
                } ?? Self.placeholder)
            }
        case .storage:
            volumes
        case .network:
            networkDetails
        }
    }

    /// Beside the list, rather than on its own over a widget's options.
    private var isNarrow: Bool { look == .list && arrange?.tuned == nil }

    /// Side by side, or one over the other beside the list.
    @ViewBuilder private func pair(always: Bool = false, @ViewBuilder _ first: () -> some View, @ViewBuilder _ second: () -> some View) -> some View {
        let first = first().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        let second = second().frame(maxWidth: .infinity, alignment: .topLeading)
        if isNarrow {
            VStack(alignment: .leading, spacing: 12) {
                if always || showsGraphs { first }
                second
            }
            .frame(maxHeight: .infinity, alignment: .top)
        } else {
            HStack(alignment: .top, spacing: 24) { first; second }
        }
    }

    private func line(_ name: String, _ value: String) -> some View {
        HStack(spacing: 10) {
            Text(name).foregroundStyle(.white.opacity(0.5))
            Spacer(minLength: 0)
            Text(value).fontWeight(.semibold).monospacedDigit().foregroundStyle(.white.opacity(0.86))
        }
        .font(.system(size: 11))
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var memoryParts: some View {
        if let memory = sampler.memory {
            let tint = concern(.memory).tint, style = figureStyle(.memory)
            VStack(alignment: .leading, spacing: 9) {
                StackedLevelMeter(parts: [
                    (memory.appFraction, tint), (memory.wiredFraction, wiredTint), (memory.compressedFraction, compressedTint),
                ], height: 6)
                .padding(.top, 3)
                HStack(spacing: 9) {
                    memoryLegend("island.system.memory.app", memory.appBytes, of: memory, style: style, tint: tint)
                    memoryLegend("island.system.memory.wired", memory.wiredBytes, of: memory, style: style, tint: wiredTint)
                    memoryLegend("island.system.memory.compressed", memory.compressedBytes, of: memory, style: style, tint: compressedTint)
                }
                if isNarrow, let swap = memory.swapUsedBytes {
                    meta(swap > 0 ? lang.t("island.system.memory.swap", SystemMetricsFormat.bytes(swap)) : lang.t("island.system.memory.noSwap"))
                }
            }
        }
    }

    private func batteryDetails(_ battery: BatteryReading) -> some View {
        VStack(alignment: .leading, spacing: isNarrow ? 11 : 6) {
            LevelMeter(
                level: Double(battery.percent) / 100,
                tint: battery.isCharging ? IslandDesignPalette.Status.completed : concern(.battery).tint, height: 5
            )
            batteryPowerRow(battery)
            // Wide enough, they're side by side.
            ForEach(isNarrow ? [.battery, .power] : [BatteryDetailPage.battery], id: \.self) { page in
                SystemBatteryDetails(battery: battery, power: sampler.batteryPower, page: page, showsDots: false, lang: lang)
                    .frame(height: 44)
            }
        }
    }

    private var volumes: some View {
        let volumes = Self.visibleVolumes(layout.storageVolumes.filter(sampler.volumes))
        let column = GridItem(.flexible(), spacing: 22, alignment: .top)
        return LazyVGrid(columns: isNarrow || volumes.shown.count + volumes.hidden < 2 ? [column] : [column, column], alignment: .leading, spacing: 11) {
            if volumes.shown.isEmpty { meta(sampler.hasReadSlowMetrics ? lang.t("island.system.storage.empty") : Self.placeholder) }
            ForEach(volumes.shown) { volumeRow($0) }
            if volumes.hidden > 0 { meta(lang.t("island.system.storage.more", volumes.hidden)) }
        }
        .padding(.top, 2)
    }

    @ViewBuilder private var networkDetails: some View {
        if let network = sampler.network, network.interfaceName != nil {
            if sampler.networkShowsBack, !networkBackRows.isEmpty {
                networkBack(network).transition(.opacity)
            } else {
                networkFace(network)
                    .help(networkBackRows.isEmpty ? "" : lang.t("island.system.net.frontHelp"))
                    .transition(.opacity)
            }
        } else if sampler.network == nil {
            meta(Self.placeholder)
        } else {
            offlineState
        }
    }

    @ViewBuilder private func networkFace(_ network: NetworkDetails) -> some View {
        let cells = networkFrontCells
        if isNarrow {
            VStack(alignment: .leading, spacing: 5) {
                if showsGraphs { trafficGraph.padding(.bottom, 5) }
                ForEach(cells, id: \.self) { networkCell($0, network) }
                if layout.showsNetworkRow(.speedTest) { speedTestLine(wide: false) }
            }
        } else {
            HStack(alignment: .top, spacing: 18) {
                if showsGraphs { trafficGraph.frame(width: 150) }
                VStack(alignment: .leading, spacing: 9) {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible())], alignment: .leading, spacing: 9) {
                        ForEach(cells, id: \.self) { networkCell($0, network) }
                    }
                    if layout.showsNetworkRow(.speedTest) { speedTestLine(wide: true) }
                }
            }
        }
    }
}

private struct VitalsCardBack: View {
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        shape.fill(.white.opacity(0.045)).overlay { shape.stroke(.white.opacity(0.09), lineWidth: 0.5) }
    }
}
