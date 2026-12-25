import CoreGraphics
import Foundation

/// One widget on the Vitals tab.
enum VitalsWidget: String, CaseIterable, Codable, Identifiable, Sendable {
    case cpu
    case gpu
    /// The fan controls, or a passive Thermal tile on fanless Macs.
    case fans
    case memory
    /// Charge and health, or the uptime on Macs without a battery.
    case battery
    case storage
    case network

    var id: String { rawValue }

    /// Storage and Network are full-width cards; the rest are half-width
    /// tiles that pair up two to a row.
    var isFullWidth: Bool {
        self == .storage || self == .network
    }

    var systemImage: String {
        switch self {
        case .cpu: "cpu"
        case .gpu: "square.stack.3d.up"
        case .fans: "fan"
        case .memory: "memorychip"
        case .battery: "battery.75percent"
        case .storage: "internaldrive"
        case .network: "network"
        }
    }

    /// What the widget needs read while it's on screen.
    var demand: SystemMetricsDemand {
        switch self {
        case .cpu: [.cpu, .cpuTemperature]
        case .gpu: [.gpu, .gpuTemperature]
        case .fans: [.fans]
        case .memory: [.memory]
        case .battery: [.battery, .batteryPower]
        case .storage: [.volumes]
        // Live traffic is the card's headline; details and signal below.
        case .network: [.traffic, .networkDetails, .wifiSignal]
        }
    }
}

/// The parts of a sampling round the Vitals tab can skip. Each widget asks
/// for what it shows (`VitalsWidget.demand`); a hidden widget asks for
/// nothing, so nothing is read for it.
struct SystemMetricsDemand: OptionSet, Hashable, Sendable {
    let rawValue: Int

    /// CPU ticks (`host_processor_info`).
    static let cpu = SystemMetricsDemand(rawValue: 1 << 0)
    /// The GPU's `IOAccelerator` counters (an IORegistry walk).
    static let gpu = SystemMetricsDemand(rawValue: 1 << 1)
    static let memory = SystemMetricsDemand(rawValue: 1 << 2)
    /// Interface byte counters, for the throughput.
    static let traffic = SystemMetricsDemand(rawValue: 1 << 3)
    /// SMC / HID CPU temperature sensors.
    static let cpuTemperature = SystemMetricsDemand(rawValue: 1 << 4)
    static let gpuTemperature = SystemMetricsDemand(rawValue: 1 << 5)
    /// Fan speeds from the SMC.
    static let fans = SystemMetricsDemand(rawValue: 1 << 6)
    /// Primary interface, addresses, router and DNS (SystemConfiguration).
    static let networkDetails = SystemMetricsDemand(rawValue: 1 << 7)
    /// Wi-Fi signal and rate (CoreWLAN), only with `networkDetails`.
    static let wifiSignal = SystemMetricsDemand(rawValue: 1 << 8)
    static let volumes = SystemMetricsDemand(rawValue: 1 << 9)
    static let battery = SystemMetricsDemand(rawValue: 1 << 10)
    /// Live watts and the battery's temperature (registry + HID sensors).
    static let batteryPower = SystemMetricsDemand(rawValue: 1 << 11)

    static let all: SystemMetricsDemand = [
        .cpu, .gpu, .memory, .traffic, .cpuTemperature, .gpuTemperature, .fans,
        .networkDetails, .wifiSignal, .volumes, .battery, .batteryPower,
    ]
    /// Read together in one `readVitals` call every second.
    static let vitals: SystemMetricsDemand = [.cpu, .gpu, .memory, .traffic]
    /// Read together in one `readThermal` call every two seconds.
    static let thermal: SystemMetricsDemand = [.cpuTemperature, .gpuTemperature, .fans]
}

/// °C, °F, or whatever macOS's Language & Region setting says.
enum VitalsTemperatureUnit: String, CaseIterable, Codable, Sendable {
    case system
    case celsius
    case fahrenheit

    /// `.system` resolved against `locale` (which carries the user's
    /// Temperature choice from Language & Region).
    func usesFahrenheit(locale: Locale = .current) -> Bool {
        switch self {
        case .celsius: false
        case .fahrenheit: true
        case .system: UnitTemperature(forLocale: locale).symbol == UnitTemperature.fahrenheit.symbol
        }
    }

    /// "52°C" / "126°F", or an em dash when unknown.
    func format(_ celsius: Double?, locale: Locale = .current) -> String {
        guard let celsius else { return "—" }
        if usesFahrenheit(locale: locale) {
            return "\(Int((celsius * 9 / 5 + 32).rounded()))°F"
        }
        return "\(Int(celsius.rounded()))°C"
    }
}

/// How a widget's figures read: the measured amount ("11.8 / 24 GB",
/// "2,894 rpm") or its share of the whole ("49%"). Chosen per widget
/// (`VitalsLayout.figureStyle(for:)`), from the tile's context menu or the
/// Vitals page in Settings. Bars and gauges draw the same either way.
enum VitalsFigureStyle: String, CaseIterable, Codable, Sendable {
    case value
    case percent

    var toggled: VitalsFigureStyle {
        self == .value ? .percent : .value
    }
}

extension VitalsWidget {
    /// The look each widget had before the choice existed, so nothing
    /// changes until someone picks. Nil where there's only one honest form:
    /// GPU load is a busy share with no unit behind it (its memory in use
    /// is already the footer), and network speeds have no ceiling to be a
    /// percentage of.
    var defaultFigureStyle: VitalsFigureStyle? {
        switch self {
        // Load as a share; cores in use as the value.
        case .cpu: .percent
        // Charge as a share; mAh left of the full charge as the value.
        case .battery: .percent
        // GB used; or the share of RAM.
        case .memory: .value
        // Free space; or the share used.
        case .storage: .value
        // rpm; or the share of each fan's top speed.
        case .fans: .value
        case .gpu, .network: nil
        }
    }

    /// Offers Value / Percentage.
    var hasFigureChoice: Bool { defaultFigureStyle != nil }

    /// The widgets with the choice, in the default order.
    static let withFigureChoice: [VitalsWidget] = VitalsLayout.defaultOrder.filter(\.hasFigureChoice)
}

/// Which volumes the Storage card lists.
enum VitalsStorageVolumes: String, CaseIterable, Codable, Sendable {
    case all
    /// Leaves out ejectable and removable media (SD cards, USB sticks,
    /// disk images).
    case hideEjectable
    case startupOnly

    func filter(_ volumes: [VolumeReading]) -> [VolumeReading] {
        switch self {
        case .all: volumes
        case .hideEjectable: volumes.filter { $0.isStartupDisk || !$0.isEjectable }
        case .startupOnly: volumes.filter(\.isStartupDisk)
        }
    }
}

/// A line of the Network card that can be turned off. The interface line
/// always shows. IPv6, DNS and Uptime sit on the card's back (click it).
enum VitalsNetworkRow: String, CaseIterable, Codable, Sendable {
    case signal
    case ipv4
    case router
    case ipv6
    case dns
    case publicIP
    case uptime
    case speedTest

    /// On the card's detail face rather than its front.
    var isOnBack: Bool {
        self == .ipv6 || self == .dns || self == .uptime
    }
}

/// The Vitals tab's layout: which widgets show, in what order, and the few
/// display options. One value, saved as versioned JSON (`VitalsLayoutStore`).
/// Edited from the notch (press and hold a widget) and from Settings; both
/// go through the rules here.
struct VitalsLayout: Equatable, Sendable {
    /// Bumped when the saved shape changes in a way decoding must handle.
    /// 2: the Traffic tile merged into Network (see `init(from:)`).
    static let currentVersion = 2

    static let defaultOrder: [VitalsWidget] = [.cpu, .gpu, .fans, .memory, .battery, .storage, .network]
    static let `default` = VitalsLayout()

    /// Every widget once, shown or not.
    private(set) var order: [VitalsWidget]
    /// Never every widget: the tab always keeps at least one.
    private(set) var hidden: Set<VitalsWidget>
    var look: VitalsLook
    /// Sparklines and bars on the tiles. Off is the compact look: shorter
    /// tiles with just the figure and its footer.
    var showsGraphs: Bool
    var temperatureUnit: VitalsTemperatureUnit
    var storageVolumes: VitalsStorageVolumes
    var hiddenNetworkRows: Set<VitalsNetworkRow>
    /// Only the choices that differ from a widget's default
    /// (`VitalsWidget.defaultFigureStyle`), so an untouched layout saves
    /// what it always did.
    private(set) var figureStyles: [VitalsWidget: VitalsFigureStyle]

    init(
        order: [VitalsWidget] = Self.defaultOrder,
        hidden: Set<VitalsWidget> = [],
        showsGraphs: Bool = true,
        temperatureUnit: VitalsTemperatureUnit = .system,
        storageVolumes: VitalsStorageVolumes = .all,
        hiddenNetworkRows: Set<VitalsNetworkRow> = [],
        figureStyles: [VitalsWidget: VitalsFigureStyle] = [:],
        look: VitalsLook = .detailed
    ) {
        self.look = look
        self.order = Self.normalizedOrder(order)
        self.hidden = Self.normalizedHidden(hidden, order: self.order)
        self.showsGraphs = showsGraphs
        self.temperatureUnit = temperatureUnit
        self.storageVolumes = storageVolumes
        self.hiddenNetworkRows = hiddenNetworkRows
        self.figureStyles = Self.normalizedFigureStyles(figureStyles)
    }

    /// Drops choices a widget doesn't offer and ones equal to its default.
    static func normalizedFigureStyles(_ styles: [VitalsWidget: VitalsFigureStyle]) -> [VitalsWidget: VitalsFigureStyle] {
        styles.filter { widget, style in
            widget.defaultFigureStyle.map { $0 != style } ?? false
        }
    }

    /// Each known widget once, in the given order; any missing (a widget
    /// added in a later version) go at the end.
    static func normalizedOrder(_ order: [VitalsWidget]) -> [VitalsWidget] {
        var seen = Set<VitalsWidget>()
        var result = order.filter { seen.insert($0).inserted }
        result += VitalsWidget.allCases.filter { !seen.contains($0) }
        return result
    }

    /// Everything hidden would leave an empty tab: the first widget in the
    /// order comes back.
    static func normalizedHidden(_ hidden: Set<VitalsWidget>, order: [VitalsWidget]) -> Set<VitalsWidget> {
        guard order.allSatisfy(hidden.contains), let first = order.first else { return hidden }
        return hidden.subtracting([first])
    }

    // MARK: Shown and hidden

    /// The widgets on the tab, in order. Never empty.
    var shown: [VitalsWidget] {
        order.filter { !hidden.contains($0) }
    }

    /// The hidden widgets, in their saved order. Arrange mode lists them,
    /// dimmed, under the shown ones.
    var off: [VitalsWidget] {
        order.filter(hidden.contains)
    }

    func isShown(_ widget: VitalsWidget) -> Bool {
        !hidden.contains(widget)
    }

    /// The last widget on the tab can't go.
    func canHide(_ widget: VitalsWidget) -> Bool {
        isShown(widget) && shown.count > 1
    }

    mutating func hide(_ widget: VitalsWidget) {
        guard canHide(widget) else { return }
        hidden.insert(widget)
    }

    /// Back on. From the notch it lands at the end of the shown widgets
    /// (where its dimmed tile sat in arrange mode); from Settings, where it
    /// already sits in the list.
    mutating func show(_ widget: VitalsWidget, atEnd: Bool = true) {
        guard hidden.contains(widget) else { return }
        hidden.remove(widget)
        guard atEnd else { return }
        var rest = order.filter { $0 != widget }
        let lastShown = rest.lastIndex { !hidden.contains($0) }
        rest.insert(widget, at: (lastShown ?? -1) + 1)
        order = rest
    }

    /// Settings' switch: on in place, off unless it's the last one.
    mutating func setShown(_ widget: VitalsWidget, _ isShown: Bool) {
        if isShown {
            show(widget, atEnd: false)
        } else {
            hide(widget)
        }
    }

    // MARK: Moving

    func canMove(_ widget: VitalsWidget, by offset: Int) -> Bool {
        guard let index = shown.firstIndex(of: widget) else { return false }
        return shown.indices.contains(index + offset)
    }

    /// `widget` moved `offset` places among the shown widgets, stopping at
    /// the ends. Hidden widgets keep their places in the saved order.
    mutating func move(_ widget: VitalsWidget, by offset: Int) {
        guard let index = shown.firstIndex(of: widget) else { return }
        move(widget, toShownIndex: index + offset)
    }

    /// `widget` put at `index` among the shown widgets (clamped).
    mutating func move(_ widget: VitalsWidget, toShownIndex index: Int) {
        var shown = shown
        guard let from = shown.firstIndex(of: widget) else { return }
        let to = min(max(index, 0), shown.count - 1)
        guard to != from else { return }
        shown.remove(at: from)
        shown.insert(widget, at: to)
        // Shown widgets take the shown slots of the saved order in their new
        // order; hidden ones stay where they were.
        var next = shown.makeIterator()
        order = order.map { hidden.contains($0) ? $0 : next.next()! }
    }

    /// Settings' list: the whole saved order, hidden widgets included.
    mutating func move(_ widget: VitalsWidget, toOrderIndex index: Int) {
        guard let from = order.firstIndex(of: widget) else { return }
        let to = min(max(index, 0), order.count - 1)
        guard to != from else { return }
        order.remove(at: from)
        order.insert(widget, at: to)
    }

    /// Settings' list, one place up or down the saved order.
    mutating func move(_ widget: VitalsWidget, inOrderBy offset: Int) {
        guard let from = order.firstIndex(of: widget) else { return }
        move(widget, toOrderIndex: from + offset)
    }

    // MARK: Options

    func showsNetworkRow(_ row: VitalsNetworkRow) -> Bool {
        !hiddenNetworkRows.contains(row)
    }

    mutating func setNetworkRow(_ row: VitalsNetworkRow, shown: Bool) {
        if shown {
            hiddenNetworkRows.remove(row)
        } else {
            hiddenNetworkRows.insert(row)
        }
    }

    // MARK: Figures

    /// How `widget`'s figures read. Widgets without the choice report the
    /// one form they have.
    func figureStyle(for widget: VitalsWidget) -> VitalsFigureStyle {
        figureStyles[widget] ?? widget.defaultFigureStyle ?? (widget == .gpu ? .percent : .value)
    }

    mutating func setFigureStyle(_ style: VitalsFigureStyle, for widget: VitalsWidget) {
        guard let fallback = widget.defaultFigureStyle else { return }
        figureStyles[widget] = style == fallback ? nil : style
    }

    /// The tile's context menu: Value ⇄ Percentage.
    mutating func toggleFigureStyle(for widget: VitalsWidget) {
        setFigureStyle(figureStyle(for: widget).toggled, for: widget)
    }

    /// Every widget back to its default figures.
    mutating func resetFigureStyles() {
        figureStyles = [:]
    }

    /// This layout with the default figures and look, which have their own
    /// cards in Settings: what its widget list compares to decide whether it
    /// has anything to reset.
    var withDefaultFigures: VitalsLayout {
        var layout = self
        layout.resetFigureStyles()
        layout.look = .detailed
        return layout
    }

    // MARK: Sampling

    /// What the shown widgets need read: everything else is skipped.
    var demand: SystemMetricsDemand {
        var demand = shown.reduce(into: SystemMetricsDemand()) { $0.formUnion($1.demand) }
        if !isShown(.network) || hiddenNetworkRows.contains(.signal) {
            demand.remove(.wifiSignal)
        }
        return demand
    }
}

// MARK: - Saved form

extension VitalsLayout: Codable {
    private enum CodingKeys: String, CodingKey {
        case version
        case order
        case hidden
        case showsGraphs
        case temperatureUnit
        case storageVolumes
        case hiddenNetworkRows
        case figureStyles
        case look
    }

    /// Lenient on purpose: ids this build doesn't know are dropped, widgets
    /// it knows but the data lacks are appended, and an unknown option value
    /// falls back to its default, so a downgrade or a newer file never
    /// loses the whole layout.
    ///
    /// Version 1 had a separate Traffic tile (`"traffic"`), now the Network
    /// card's headline: it leaves the order, and if it was on while Network
    /// was hidden, Network comes on so the live rates stay on the tab.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let order = (try? container.decode([String].self, forKey: .order)) ?? []
        var hidden = (try? container.decode([String].self, forKey: .hidden)) ?? []
        if order.contains(Self.legacyTrafficID), !hidden.contains(Self.legacyTrafficID) {
            hidden.removeAll { $0 == VitalsWidget.network.rawValue }
        }
        let rows = (try? container.decode([String].self, forKey: .hiddenNetworkRows)) ?? []
        // {"memory": "percent"}: unknown widgets or styles are skipped.
        let savedFigures = (try? container.decode([String: String].self, forKey: .figureStyles)) ?? [:]
        var figures: [VitalsWidget: VitalsFigureStyle] = [:]
        for (widget, style) in savedFigures {
            guard let widget = VitalsWidget(rawValue: widget), let style = VitalsFigureStyle(rawValue: style) else { continue }
            figures[widget] = style
        }
        func option<T: RawRepresentable>(_ key: CodingKeys, _ fallback: T) -> T where T.RawValue == String {
            (try? container.decode(String.self, forKey: key)).flatMap(T.init(rawValue:)) ?? fallback
        }
        self.init(
            order: order.compactMap(VitalsWidget.init(rawValue:)),
            hidden: Set(hidden.compactMap(VitalsWidget.init(rawValue:))),
            showsGraphs: (try? container.decode(Bool.self, forKey: .showsGraphs)) ?? true,
            temperatureUnit: option(.temperatureUnit, VitalsTemperatureUnit.system),
            storageVolumes: option(.storageVolumes, VitalsStorageVolumes.all),
            hiddenNetworkRows: Set(rows.compactMap(VitalsNetworkRow.init(rawValue:))),
            figureStyles: figures,
            look: option(.look, VitalsLook.detailed)
        )
    }

    /// The Traffic tile's saved id (version 1).
    static let legacyTrafficID = "traffic"

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.currentVersion, forKey: .version)
        try container.encode(order.map(\.rawValue), forKey: .order)
        // Sorted, so the same layout always saves the same bytes.
        try container.encode(off.map(\.rawValue), forKey: .hidden)
        try container.encode(showsGraphs, forKey: .showsGraphs)
        try container.encode(temperatureUnit.rawValue, forKey: .temperatureUnit)
        try container.encode(storageVolumes.rawValue, forKey: .storageVolumes)
        try container.encode(
            VitalsNetworkRow.allCases.filter(hiddenNetworkRows.contains).map(\.rawValue),
            forKey: .hiddenNetworkRows
        )
        // Left out until someone picks, so an untouched layout saves the
        // same bytes it did before the choice existed.
        if !figureStyles.isEmpty {
            try container.encode(
                Dictionary(uniqueKeysWithValues: figureStyles.map { ($0.key.rawValue, $0.value.rawValue) }),
                forKey: .figureStyles
            )
        }
        if look != .detailed { try container.encode(look.rawValue, forKey: .look) }
    }
}

// MARK: - Grid

/// How the Vitals grid packs widgets into rows, and where a dragged widget
/// drops. Pure, so the reflow can be tested without drawing.
enum VitalsGridPacking {
    enum Span: Equatable, Sendable {
        case half
        case full
    }

    /// Rows of indices into `spans`, top to bottom, keeping the order: two
    /// half tiles in a row, a full-width card alone. A half tile with no
    /// half tile right after it (before a card, or at the end) gets a row
    /// to itself and spans it, so every row fills the panel's width.
    static func rows(_ spans: [Span]) -> [[Int]] {
        var rows: [[Int]] = []
        var index = 0
        while index < spans.count {
            if spans[index] == .half, index + 1 < spans.count, spans[index + 1] == .half {
                rows.append([index, index + 1])
                index += 2
            } else {
                rows.append([index])
                index += 1
            }
        }
        return rows
    }

    static func rows(of widgets: [VitalsWidget]) -> [[VitalsWidget]] {
        rows(widgets.map { $0.isFullWidth ? .full : .half }).map { $0.map { widgets[$0] } }
    }

    /// Where `dragged` goes when the pointer is at `point`, as an index
    /// among the shown widgets, or nil to leave it where it is. Only a
    /// pointer over another shown widget moves it: before that widget if
    /// over its leading half (left half of a paired tile, top half of a
    /// full-width one), after it otherwise. The gaps between widgets do
    /// nothing, and so does the dragged widget's own empty slot, so the
    /// grid settles instead of swapping back and forth.
    static func dropIndex(
        dragged: VitalsWidget,
        at point: CGPoint,
        shown: [VitalsWidget],
        frames: [VitalsWidget: CGRect],
        gridWidth: CGFloat
    ) -> Int? {
        guard let from = shown.firstIndex(of: dragged) else { return nil }
        let others = shown.filter { $0 != dragged }
        for (position, widget) in others.enumerated() {
            guard let frame = frames[widget], frame.contains(point) else { continue }
            // A row to itself reads top to bottom; a pair, left to right.
            let isWide = frame.width > gridWidth * 0.75
            let trailing = isWide ? point.y > frame.midY : point.x > frame.midX
            let to = position + (trailing ? 1 : 0)
            return to == from ? nil : to
        }
        return nil
    }
}
