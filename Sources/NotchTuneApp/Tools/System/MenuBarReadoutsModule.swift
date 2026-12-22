import AppKit
import SwiftUI

/// What can sit in the menu bar.
enum MenuBarReadout: String, CaseIterable, Identifiable, Sendable {
    case cpu, memory, network, battery, fan

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cpu: "CPU"
        case .memory: "Memory"
        case .network: "Network speed"
        case .battery: "Battery"
        case .fan: "Fan speed"
        }
    }

    /// The part of the Vitals reader it needs; the battery reports itself.
    var demand: SystemMetricsDemand {
        switch self {
        case .cpu: .cpu
        case .memory: .memory
        case .network: .traffic
        case .fan: .fans
        case .battery: []
        }
    }

    /// The widest it gets, so its neighbours don't shift as it changes.
    var widest: String {
        switch self {
        case .cpu, .memory, .battery: "100%"
        case .network: "↓88.8 MB ↑88.8 MB"
        case .fan: "8,888 rpm"
        }
    }

    static func symbol(battery: BatteryReading?) -> String {
        guard let battery else { return "battery.0percent" }
        if battery.isCharging { return "battery.100percent.bolt" }
        return switch battery.percent {
        case ..<13: "battery.0percent"
        case ..<38: "battery.25percent"
        case ..<63: "battery.50percent"
        case ..<88: "battery.75percent"
        default: "battery.100percent"
        }
    }

    var symbol: String {
        switch self {
        case .cpu: "cpu"
        case .memory: "memorychip"
        case .network: "arrow.up.arrow.down"
        case .battery: "battery.100percent"
        case .fan: "fan"
        }
    }

    static func network(_ rates: NetworkRates) -> String {
        "↓\(SystemMetricsFormat.bytes(rates.bytesInPerSecond)) ↑\(SystemMetricsFormat.bytes(rates.bytesOutPerSecond))"
    }

    /// The name macOS keeps its place in the menu bar under.
    var itemName: String { "NotchTune.readout.\(rawValue)" }

    /// macOS may forget where the user dragged an item once it's removed, as
    /// at every quit, so its place is put back.
    func keepingPlace(in defaults: UserDefaults, _ remove: () -> Void) {
        let key = "NSStatusItem Preferred Position \(itemName)"
        let place = defaults.object(forKey: key)
        remove()
        if let place { defaults.set(place, forKey: key) }
    }

    /// The fastest fan: the one you hear.
    static func fan(_ fans: [FanReading]) -> String? {
        fans.map(\.rpm).max().map(SystemMetricsFormat.rpm)
    }
}

/// One item in the menu bar; a fake in tests.
@MainActor
protocol MenuBarReadoutItem: AnyObject {
    func show(text: String, symbol: String?, name: String, widest: String)
    func remove()
}

@MainActor
@Observable
final class MenuBarReadoutsModule: ToolModule {
    @MainActor
    struct System {
        var reader: any SystemMetricsReading = SystemMetricsReader()
        var makeItem: @MainActor (MenuBarReadout, @escaping @MainActor () -> Void) -> any MenuBarReadoutItem = {
            LiveMenuBarReadoutItem($0, onClick: $1)
        }
        var powerSource: SystemSignal = SystemSignals.powerSource
        /// Nobody can see the menu bar.
        var hides: [SystemSignal] = [SystemSignals.screensDidSleep, SystemSignals.didLock]
        var shows: [SystemSignal] = [SystemSignals.screensDidWake, SystemSignals.didUnlock]
    }

    static let intervals = [2, 3, 5, 10]

    let id = ToolFeatureID.menuBarReadouts

    var chosen: Set<MenuBarReadout> {
        didSet {
            options.set(MenuBarReadout.allCases.filter(chosen.contains).map(\.rawValue), "chosen")
            apply()
        }
    }
    var interval: Int { didSet { options.set(interval, "interval"); apply() } }
    var showsSymbols: Bool { didSet { options.set(showsSymbols, "symbols"); redraw() } }

    @ObservationIgnored private let context: ToolContext
    @ObservationIgnored private let system: System
    @ObservationIgnored private let options: SystemOptions
    @ObservationIgnored private var items: [MenuBarReadout: any MenuBarReadoutItem] = [:]
    @ObservationIgnored private var texts: [MenuBarReadout: String] = [:]
    @ObservationIgnored private var battery: BatteryReading?
    @ObservationIgnored private var tokens: [SystemSignalToken] = []
    @ObservationIgnored private var powerToken: SystemSignalToken?
    @ObservationIgnored private(set) var timer: Timer?
    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private var isHidden = false
    @ObservationIgnored private var isReading = false
    @ObservationIgnored private var lastVitals: VitalsSample?

    init(_ context: ToolContext, system: System? = nil) {
        self.context = context
        self.system = system ?? System()
        let options = SystemOptions(.menuBarReadouts, in: context.defaults)
        self.options = options
        chosen = options.strings("chosen").map { Set($0.compactMap(MenuBarReadout.init)) } ?? [.cpu]
        interval = options.int("interval", oneOf: Self.intervals, default: 3)
        showsSymbols = options.bool("symbols", default: true)
    }

    // MARK: Lifecycle

    func start() {
        guard !isRunning else { return }
        isRunning = true
        tokens = system.hides.map { $0 { [weak self] in self?.setHidden(true) } }
            + system.shows.map { $0 { [weak self] in self?.setHidden(false) } }
        apply()
    }

    func stop() {
        isRunning = false
        isHidden = false
        tokens.forEach { $0.cancel() }
        tokens = []
        apply()
    }

    private func setHidden(_ hidden: Bool) {
        guard hidden != isHidden else { return }
        isHidden = hidden
        apply()
    }

    private var demand: SystemMetricsDemand { chosen.reduce(into: []) { $0.formUnion($1.demand) } }

    /// Items, listener and timer for exactly what's chosen.
    private func apply() {
        let wanted = isRunning ? chosen : []
        for (readout, item) in items where !wanted.contains(readout) {
            item.remove()
            items[readout] = nil
            texts[readout] = nil
        }
        // Each new item goes to the left of the last, so add them backwards.
        for readout in MenuBarReadout.allCases.reversed() where wanted.contains(readout) && items[readout] == nil {
            items[readout] = system.makeItem(readout) { [weak self] in self?.context.openNotch(.system) }
            draw(readout)
        }

        if wanted.contains(.battery), powerToken == nil {
            powerToken = system.powerSource { [weak self] in self?.batteryChanged() }
            batteryChanged()
        } else if !wanted.contains(.battery) {
            powerToken?.cancel()
            powerToken = nil
            battery = nil
        }

        let every: TimeInterval? = isRunning && !isHidden && !demand.isEmpty ? TimeInterval(interval) : nil
        if every == nil { lastVitals = nil }
        guard timer?.timeInterval != every else { return }
        timer?.invalidate()
        timer = nil
        guard let every else { return }
        let next = Timer(timeInterval: every, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                Task { await self.read() }
            }
        }
        next.tolerance = every / 5
        RunLoop.main.add(next, forMode: .default)
        timer = next
        Task { await read() }
    }

    // MARK: Reading

    private func batteryChanged() { Task { await readBattery() } }

    func readBattery() async {
        let reader = system.reader
        let reading = await systemOffMain { reader.readBattery() }
        guard isRunning, chosen.contains(.battery) else { return }
        battery = reading
        texts[.battery] = reading.map { "\($0.percent)%" } ?? "None"
        draw(.battery)
    }

    /// One round: only the chosen parts, through the Vitals tab's reader.
    func read() async {
        guard isRunning, !isHidden, !isReading else { return }
        isReading = true
        defer { isReading = false }
        let reader = system.reader, demand = demand
        if !demand.isDisjoint(with: .vitals) {
            let vitals = await systemOffMain { reader.readVitals(demand) }
            guard isRunning, !isHidden else { return }
            if let last = lastVitals {
                if let old = last.cpu, let new = vitals.cpu, let load = SystemMetricsMath.cpuLoad(previous: old, current: new) {
                    texts[.cpu] = SystemMetricsFormat.percent(load)
                }
                if let old = last.network, let new = vitals.network, vitals.takenAt > last.takenAt {
                    texts[.network] = MenuBarReadout.network(SystemMetricsMath.networkRates(
                        previous: old, current: new, seconds: vitals.takenAt - last.takenAt
                    ))
                }
            }
            lastVitals = vitals
            if let memory = vitals.memory { texts[.memory] = SystemMetricsFormat.percent(memory.usedFraction) }
        }
        if demand.contains(.fans) {
            let thermal = await systemOffMain { reader.readThermal(.fans) }
            guard isRunning, !isHidden else { return }
            texts[.fan] = MenuBarReadout.fan(thermal.fans) ?? "None"
        }
        redraw()
    }

    private func redraw() {
        for readout in items.keys { draw(readout) }
    }

    private func draw(_ readout: MenuBarReadout) {
        let symbol = readout == .battery ? MenuBarReadout.symbol(battery: battery) : readout.symbol
        items[readout]?.show(
            text: texts[readout] ?? "–", symbol: showsSymbols ? symbol : nil, name: readout.title, widest: readout.widest
        )
    }

    var settingsView: AnyView? { AnyView(MenuBarReadoutsSettings(module: self)) }
}

@MainActor
private final class LiveMenuBarReadoutItem: NSObject, MenuBarReadoutItem {
    private static let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize(for: .small), weight: .medium)
    private let readout: MenuBarReadout
    private let item: NSStatusItem
    private let onClick: @MainActor () -> Void
    private var shown: (text: String, symbol: String?)?

    init(_ readout: MenuBarReadout, onClick: @escaping @MainActor () -> Void) {
        self.readout = readout
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.onClick = onClick
        super.init()
        // macOS remembers where the user drags it, by this name.
        item.autosaveName = readout.itemName
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.font = Self.font
        item.button?.imagePosition = .imageLeading
    }

    func show(text: String, symbol: String?, name: String, widest: String) {
        // Setting even the same title makes the menu bar draw again.
        guard shown?.text != text || shown?.symbol != symbol, let button = item.button else { return }
        if shown == nil || shown?.symbol != symbol {
            button.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }?
                .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
            button.toolTip = name
        }
        shown = (text, symbol)
        button.title = symbol == nil ? text : " \(text)"
        let width = (" \(text.count > widest.count ? text : widest)" as NSString).size(withAttributes: [.font: Self.font]).width
        let length = ceil(width + (button.image?.size.width ?? 0) + 12)
        if item.length != length { item.length = length }
        button.setAccessibilityLabel("\(name), \(text)")
    }

    func remove() { readout.keepingPlace(in: .standard) { NSStatusBar.system.removeStatusItem(item) } }

    @objc private func clicked() { onClick() }
}

private struct MenuBarReadoutsSettings: View {
    @Bindable var module: MenuBarReadoutsModule

    var body: some View {
        ForEach(MenuBarReadout.allCases) { readout in
            SettingsToggleRow(readout.title, isOn: Binding(
                get: { module.chosen.contains(readout) },
                set: { if $0 { module.chosen.insert(readout) } else { module.chosen.remove(readout) } }
            ))
            SettingsRowDivider()
        }
        SettingsToggleRow("Show symbols", isOn: $module.showsSymbols)
        SettingsRowDivider()
        SettingsPickerRow(
            "Update every", selection: $module.interval, style: .segmented,
            segments: MenuBarReadoutsModule.intervals.map { .init($0, "\($0) s") }
        )
        SettingsRowDivider()
        SettingsFooterText(Self.footer)
            .padding(.vertical, 10)
    }

    private static var footer: String {
        let click = "Click a reading to open Vitals."
        guard #available(macOS 26, *) else { return click }
        return click + " If none shows up, allow NotchTune in System Settings › Menu Bar."
    }
}
