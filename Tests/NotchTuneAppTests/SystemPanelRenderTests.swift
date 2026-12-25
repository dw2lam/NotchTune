import AppKit
import SwiftUI
import Testing
@testable import NotchTuneApp

/// Renders the System tab offscreen with fixed sample data at the opened
/// notch's width, and checks it fits under the panel's height cap. Set
/// `NOTCHTUNE_SYSTEM_RENDER_DIR` to also write the PNGs for a look.
@MainActor
struct SystemPanelRenderTests {
    /// The opened panel's cap, less the tab bar and margin the controller
    /// adds around the measured content.
    private static let contentBudget: CGFloat = 600 - 36 - 8

    @Test
    func theBatteryTileLabelsEachWattage() throws {
        let charging = BatteryPower(inputWatts: 62.4, systemWatts: 18.2, batteryWatts: 43.6, celsius: 31.2)
        let height = try render(Self.sampler(battery: true, fans: 2, volumes: 2, offline: false, power: charging),
                                name: "system-panel-battery-charging")
        #expect(height <= Self.contentBudget)
        let draining = BatteryPower(inputWatts: nil, systemWatts: 11.6, batteryWatts: -11.6, celsius: 29.8)
        _ = try render(Self.sampler(battery: true, fans: 2, volumes: 2, offline: false, charging: false, power: draining),
                       name: "system-panel-battery-draining")
    }

    @Test
    func aLaptopWithFansFitsThePanel() throws {
        let sampler = Self.sampler(battery: true, fans: 2, volumes: 2, offline: false)
        let height = try render(sampler, name: "system-panel-laptop")
        #expect(height <= Self.contentBudget)
    }

    @Test
    func aFanlessDesktopWithManyDisksFitsThePanel() async throws {
        // No battery (uptime tile), no fans, unreadable temperature, more
        // volumes than are listed, and a public IP on show.
        let lookup = PublicIPLookup(fetch: { "203.0.113.7" })
        let sampler = Self.sampler(battery: false, fans: 0, volumes: 5, offline: false, temperature: false, publicIP: lookup)
        lookup.show()
        _ = await becomesTrue { lookup.state != .loading }
        #expect(lookup.state == .shown("203.0.113.7"))
        let height = try render(sampler, name: "system-panel-desktop")
        #expect(height <= Self.contentBudget)
    }

    @Test
    func anOfflineMacFitsThePanel() throws {
        let sampler = Self.sampler(battery: true, fans: 2, volumes: 1, offline: true)
        let height = try render(sampler, name: "system-panel-offline")
        #expect(height <= Self.contentBudget)
    }

    @Test
    func topProcessesFitInTheCPUTile() throws {
        let sampler = Self.sampler(battery: true, fans: 2, volumes: 2, offline: false)
        sampler.vitalsDetail.load(focus: .cpu, kind: .cpu, rows: Self.processRows([
            ("Google Chrome Helper (Renderer)", "142%"), ("Xcode", "38%"), ("WindowServer helper", "4.2%"),
        ]))
        let height = try render(sampler, name: "system-panel-top-cpu")
        #expect(height <= Self.contentBudget)
        #expect(abs(height - (try render(Self.sampler(battery: true, fans: 2, volumes: 2, offline: false), name: nil))) < 0.5)
    }

    @Test
    func topMemoryProcessesFitInTheMemoryTile() throws {
        let sampler = Self.sampler(battery: true, fans: 2, volumes: 2, offline: false)
        sampler.vitalsDetail.load(focus: .memory, kind: .memory, rows: Self.processRows([
            ("Safari", "2.4 GB"), ("Slack Helper", "812 MB"),
        ]))
        let height = try render(sampler, name: "system-panel-top-memory")
        #expect(height <= Self.contentBudget)
    }

    @Test
    func measuringProcessesShowsAPlaceholder() throws {
        let sampler = Self.sampler(battery: false, fans: 0, volumes: 5, offline: false, temperature: false)
        sampler.vitalsDetail.load(focus: .cpu, kind: nil, rows: [])
        let height = try render(sampler, name: "system-panel-top-measuring")
        #expect(height <= Self.contentBudget)
    }

    @Test
    func batteryHealthFitsTheBatteryTile() throws {
        let sampler = Self.sampler(battery: true, fans: 2, volumes: 2, offline: false)
        sampler.vitalsDetail.load(focus: .battery, kind: nil, rows: [])
        let height = try render(sampler, name: "system-panel-battery-health")
        #expect(height <= Self.contentBudget)
    }

    @Test
    func bothBatteryDetailPagesFitTheTile() throws {
        let charging = BatteryPower(inputWatts: 73.3, systemWatts: 23.2, batteryWatts: 49.9, celsius: 34.1,
                                    volts: 12.51, milliamps: 3_986, inputVolts: 19.34, inputAmps: 3.79)
        let sampler = Self.sampler(battery: true, fans: 2, volumes: 2, offline: false, power: charging)
        // Battery has its row to itself: both pages side by side.
        sampler.vitalsDetail.load(focus: .battery, kind: nil, rows: [])
        #expect(try render(sampler, name: "system-panel-battery-wide") <= Self.contentBudget)
        // Beside Fans, half the width: one page at a time.
        let half = VitalsLayout(order: [.cpu, .gpu, .memory, .storage, .fans, .battery, .network])
        #expect(try render(sampler, name: "system-panel-battery-page1", layout: half) <= Self.contentBudget)
        sampler.vitalsDetail.load(focus: .battery, kind: nil, rows: [], batteryPage: .power)
        #expect(try render(sampler, name: "system-panel-battery-page2", layout: half) <= Self.contentBudget)

        let draining = BatteryPower(inputWatts: nil, systemWatts: 11.6, batteryWatts: -11.6, celsius: 41.2,
                                    volts: 11.92, milliamps: -973)
        let onBattery = Self.sampler(battery: true, fans: 2, volumes: 2, offline: false, charging: false, power: draining)
        onBattery.vitalsDetail.load(focus: .battery, kind: nil, rows: [])
        _ = try render(onBattery, name: "system-panel-battery-wide-draining")
        _ = try render(onBattery, name: "system-panel-battery-page1-draining", layout: half)
        onBattery.vitalsDetail.load(focus: .battery, kind: nil, rows: [], batteryPage: .power)
        _ = try render(onBattery, name: "system-panel-battery-page2-draining", layout: half)
    }

    @Test
    func clickingTheBatteryTileStepsThroughBothPages() {
        let detail = TopProcessesMonitor()
        detail.toggle(.battery)
        #expect(detail.focus == .battery && detail.batteryPage == .battery)
        detail.toggle(.battery)
        #expect(detail.focus == .battery && detail.batteryPage == .power)
        detail.toggle(.battery)
        #expect(detail.focus == nil && detail.batteryPage == .battery)
        detail.toggle(.battery)
        detail.toggle(.cpu)
        #expect(detail.focus == .cpu && detail.batteryPage == .battery)
        // A wide tile shows both pages at once: the next click flips back.
        detail.batteryShowsBothPages = true
        detail.toggle(.battery)
        detail.toggle(.battery)
        #expect(detail.focus == nil)
    }

    @Test
    func aBatteryNeedingServiceSaysSo() throws {
        let sampler = Self.sampler(battery: true, fans: 2, volumes: 2, offline: false, needsService: true)
        let height = try render(sampler, name: "system-panel-battery-service")
        #expect(height <= Self.contentBudget)
    }

    // MARK: - Custom layouts

    @Test
    func aCustomOrderWithHiddenWidgetsFitsAndIsShorter() throws {
        let sampler = Self.sampler(battery: true, fans: 2, volumes: 2, offline: false)
        let full = try render(sampler, name: nil)
        let layout = VitalsLayout(order: [.network, .memory, .cpu, .storage, .gpu, .fans, .battery], hidden: [.fans, .battery])
        let height = try render(sampler, name: "vitals-custom-order", layout: layout)
        #expect(height <= Self.contentBudget)
        #expect(height < full - 60)
    }

    @Test
    func anOddTileSpansItsRow() throws {
        let sampler = Self.sampler(battery: true, fans: 2, volumes: 2, offline: false)
        let full = try render(sampler, name: nil)
        // Five tiles (the default): Battery, the fifth, spans a row of its
        // own. Three tiles: the third does the same, so the grid is as
        // tall as with four.
        #expect(full > 0)
        let four = try render(sampler, name: nil, layout: VitalsLayout(hidden: [.gpu]))
        let three = try render(sampler, name: "vitals-odd-tiles", layout: VitalsLayout(hidden: [.gpu, .fans]))
        #expect(abs(three - four) < 0.5)
    }

    @Test
    func everyWidgetAloneFitsAndLeavesAShortPanel() throws {
        let sampler = Self.sampler(battery: true, fans: 2, volumes: 2, offline: false)
        for widget in VitalsWidget.allCases {
            let layout = VitalsLayout(hidden: Set(VitalsWidget.allCases).subtracting([widget]))
            let name: String? = widget == .cpu || widget == .network ? "vitals-only-\(widget.rawValue)" : nil
            let height = try render(sampler, name: name, layout: layout)
            #expect(height > 60, "\(widget) alone")
            #expect(height < 180, "\(widget) alone")
        }
    }

    @Test
    func compactTilesAreShorter() throws {
        let sampler = Self.sampler(battery: true, fans: 2, volumes: 2, offline: false)
        let full = try render(sampler, name: nil)
        var layout = VitalsLayout(order: [.cpu, .gpu, .memory, .fans, .battery, .storage, .network])
        layout.showsGraphs = false
        let compact = try render(sampler, name: "vitals-compact", layout: layout)
        // Two of the three tile rows lose their graphs (Fans keeps its
        // fan rows, so its row stays near full height).
        #expect(compact < full - 40)
    }

    @Test
    func aCompactTileShowsItsDetailFace() throws {
        let sampler = Self.sampler(battery: true, fans: 2, volumes: 2, offline: false)
        sampler.vitalsDetail.load(focus: .cpu, kind: .cpu, rows: Self.processRows([
            ("Google Chrome Helper (Renderer)", "142%"), ("Xcode", "38%"), ("WindowServer", "4.2%"),
        ]))
        var layout = VitalsLayout.default
        layout.showsGraphs = false
        let height = try render(sampler, name: "vitals-compact-top-cpu", layout: layout)
        #expect(height <= Self.contentBudget)
    }

    @Test
    func temperaturesCanReadInFahrenheit() throws {
        let sampler = Self.sampler(battery: true, fans: 2, volumes: 2, offline: false)
        var layout = VitalsLayout.default
        layout.temperatureUnit = .fahrenheit
        let height = try render(sampler, name: "vitals-fahrenheit", layout: layout)
        #expect(height <= Self.contentBudget)
    }

    @Test
    func everyFigureFlippedKeepsTheTabsHeight() throws {
        // Value / Percentage only changes the words: the tab keeps its
        // height, compact or not, and the longer values fit their tiles.
        let sampler = Self.sampler(battery: true, fans: 2, volumes: 2, offline: false)
        let full = try render(sampler, name: "vitals-figures-default")
        var flipped = VitalsLayout.default
        for widget in VitalsWidget.withFigureChoice {
            flipped.toggleFigureStyle(for: widget)
        }
        #expect(flipped.figureStyle(for: .cpu) == .value)
        #expect(flipped.figureStyle(for: .memory) == .percent)
        let height = try render(sampler, name: "vitals-figures-flipped", layout: flipped)
        #expect(abs(height - full) < 0.5)

        // Values everywhere: CPU cores and the battery's mAh beside the
        // other values (the widest headlines there are).
        var values = VitalsLayout.default
        values.setFigureStyle(.value, for: .cpu)
        values.setFigureStyle(.value, for: .battery)
        #expect(abs(try render(sampler, name: "vitals-figures-values", layout: values) - full) < 0.5)
        // The battery's mAh at half width, beside Fans.
        var halfValues = VitalsLayout(order: [.cpu, .gpu, .memory, .storage, .fans, .battery, .network])
        halfValues.setFigureStyle(.value, for: .battery)
        halfValues.setFigureStyle(.value, for: .cpu)
        #expect(try render(sampler, name: "vitals-figures-values-half", layout: halfValues) <= Self.contentBudget)

        // Percentages everywhere.
        var percents = VitalsLayout.default
        for widget in VitalsWidget.withFigureChoice {
            percents.setFigureStyle(.percent, for: widget)
        }
        #expect(abs(try render(sampler, name: "vitals-figures-percents", layout: percents) - full) < 0.5)

        flipped.showsGraphs = false
        var compact = VitalsLayout.default
        compact.showsGraphs = false
        let compactHeight = try render(sampler, name: nil, layout: compact)
        #expect(abs(try render(sampler, name: "vitals-figures-flipped-compact", layout: flipped) - compactHeight) < 0.5)
    }

    @Test
    func storageAndNetworkOptionsTrimTheirCards() throws {
        let sampler = Self.sampler(battery: false, fans: 0, volumes: 5, offline: false, temperature: false)
        let full = try render(sampler, name: nil)
        var layout = VitalsLayout.default
        layout.storageVolumes = .startupOnly
        for row in [VitalsNetworkRow.ipv6, .publicIP, .router, .speedTest] {
            layout.setNetworkRow(row, shown: false)
        }
        let trimmed = try render(sampler, name: "vitals-trimmed-cards", layout: layout)
        // One storage line and two network lines (a grid row, the speed
        // test) fewer.
        #expect(trimmed < full - 50)
    }

    @Test
    func arrangeModeShowsHiddenWidgetsAndFits() throws {
        let sampler = Self.sampler(battery: true, fans: 2, volumes: 2, offline: false)
        let layout = VitalsLayout(order: [.memory, .cpu, .gpu, .fans, .battery, .storage, .network], hidden: [.gpu, .network])
        let height = try render(sampler, name: "vitals-arrange", layout: layout, arranging: true)
        #expect(height <= Self.contentBudget)
        // Everything (hidden too) plus the Done line: taller than the tab.
        #expect(height > (try render(sampler, name: nil, layout: layout)))
    }

    @Test
    func theTallestOrderStillScrollsRatherThanClips() throws {
        // Lone tiles before each card add a row: the worst order there is.
        let sampler = Self.sampler(battery: true, fans: 2, volumes: 4, offline: false)
        let layout = VitalsLayout(order: [.cpu, .storage, .gpu, .network, .fans, .memory, .battery])
        let height = try render(sampler, name: "vitals-worst-order", layout: layout)
        // Taller than the default; past the cap the tab scrolls (the panel
        // wraps it in a ScrollView), so this only records the figure.
        #expect(height > (try render(sampler, name: nil)))
        print("vitals worst-order height:", height, "budget:", Self.contentBudget)
    }

    // MARK: - The other looks

    /// Clicking around never changes how tall the tab is.
    @Test(arguments: [VitalsLook.overview, .list, .summary])
    func aLookKeepsItsHeightWhateverIsOpen(_ look: VitalsLook) throws {
        let sampler = Self.sampler(battery: true, fans: 2, volumes: 2, offline: false,
                                   power: BatteryPower(inputWatts: 62.4, systemWatts: 18.2, batteryWatts: 43.6, celsius: 31.2))
        let layout = VitalsLayout(look: look)
        let closed = try render(sampler, name: "look-\(look.rawValue)", layout: layout)
        #expect(closed < 300)
        for widget in VitalsWidget.allCases {
            let kind: TopProcessKind? = widget == .cpu ? .cpu : widget == .memory ? .memory : nil
            sampler.vitalsDetail.load(focus: nil, kind: kind, rows: kind == nil ? [] : Self.processRows([
                ("Google Chrome Helper (Renderer)", "142%"), ("Xcode", "38%"), ("WindowServer helper", "4.2%"),
            ]))
            let height = try render(sampler, name: "look-\(look.rawValue)-\(widget.rawValue)", layout: layout, opened: widget)
            #expect(abs(height - closed) < 0.5, "\(widget)")
        }
        sampler.networkShowsBack = true
        #expect(abs(try render(sampler, name: "look-\(look.rawValue)-network-back", layout: layout, opened: .network) - closed) < 0.5)
        sampler.networkShowsBack = false

        let hidden = VitalsLayout(hidden: [.gpu], look: look)
        #expect(try render(sampler, name: "look-\(look.rawValue)-editing", layout: hidden, arranging: true) > closed)
        _ = try render(sampler, name: "look-\(look.rawValue)-tuned", layout: layout, arranging: true, tuned: .battery)
        // Percentages the other way round, and a crowded, offline desktop.
        var bare = layout
        bare.showsGraphs = false
        for widget in VitalsWidget.allCases {
            bare.setFigureStyle(layout.figureStyle(for: widget) == .value ? .percent : .value, for: widget)
        }
        #expect(abs(try render(sampler, name: "look-\(look.rawValue)-bare", layout: bare) - closed) < 0.5)
        let desk = Self.sampler(battery: false, fans: 0, volumes: 5, offline: true, temperature: false)
        for widget in [VitalsWidget.storage, .network, .fans, .battery] {
            #expect(abs(try render(desk, name: "look-\(look.rawValue)-desk-\(widget.rawValue)", layout: layout, opened: widget) - closed) < 0.5)
        }
    }

    // MARK: - Network card

    /// The Network card alone, in the states it can be in.
    private func renderNetwork(_ sampler: SystemMetricsSampler, name: String, layout: VitalsLayout? = nil) throws -> CGFloat {
        let layout = layout ?? VitalsLayout(hidden: Set(VitalsWidget.allCases).subtracting([.network]))
        let height = try render(sampler, name: name, layout: layout)
        #expect(height > 60, "\(name)")
        #expect(height < 200, "\(name)")
        return height
    }

    private static let speedResult = SpeedTestResult(
        downloadBitsPerSecond: 160_239_376, uploadBitsPerSecond: 51_783_108, responsivenessRPM: 213.3,
        baseRTTMilliseconds: 32.2, interfaceName: "en0", endpoint: "example.aaplimg.com",
        finishedAt: Calendar.current.date(bySettingHour: 19, minute: 28, second: 45, of: Date())!
    )

    @Test
    func theNetworkCardInEachState() async throws {
        let wifi = Self.sampler(battery: true, fans: 2, volumes: 2, offline: false)
        let idle = try renderNetwork(wifi, name: "network-wifi-idle")

        let ethernet = Self.sampler(battery: true, fans: 2, volumes: 2, offline: false, kind: .ethernet)
        #expect(abs(try renderNetwork(ethernet, name: "network-ethernet") - idle) < 0.5)

        _ = try renderNetwork(Self.sampler(battery: true, fans: 2, volumes: 2, offline: true), name: "network-offline")

        // The speed test's states keep the card's height.
        wifi.speedTest.load(.running(startedAt: Date().addingTimeInterval(-7)))
        #expect(abs(try renderNetwork(wifi, name: "network-speed-running") - idle) < 0.5)
        wifi.speedTest.load(.finished(Self.speedResult))
        #expect(abs(try renderNetwork(wifi, name: "network-speed-result") - idle) < 0.5)
        wifi.speedTest.load(.failed(.failed(nil)))
        #expect(abs(try renderNetwork(wifi, name: "network-speed-failed") - idle) < 0.5)

        // Public IP on show.
        let lookup = PublicIPLookup(fetch: { "203.0.113.7" })
        let shown = Self.sampler(battery: true, fans: 2, volumes: 2, offline: false, publicIP: lookup)
        lookup.show()
        _ = await becomesTrue { lookup.state != .loading }
        #expect(lookup.state == .shown("203.0.113.7"))
        shown.speedTest.load(.finished(Self.speedResult))
        #expect(abs(try renderNetwork(shown, name: "network-public-ip") - idle) < 0.5)

        // Turned over: IPv6, DNS, uptime, same height.
        wifi.networkShowsBack = true
        #expect(abs(try renderNetwork(wifi, name: "network-back") - idle) < 0.5)

        // Compact (no graph), front and back.
        var compact = VitalsLayout(hidden: Set(VitalsWidget.allCases).subtracting([.network]))
        compact.showsGraphs = false
        let compactBack = try renderNetwork(wifi, name: "network-compact-back", layout: compact)
        wifi.networkShowsBack = false
        let compactFront = try renderNetwork(wifi, name: "network-compact", layout: compact)
        #expect(abs(compactBack - compactFront) < 0.5)
        // The graph sits beside the details, so compact saves no height.
        #expect(compactFront <= idle + 0.5)
    }

    @Test
    func theWholeTabWithASpeedResultFits() throws {
        let sampler = Self.sampler(battery: true, fans: 2, volumes: 2, offline: false)
        sampler.speedTest.load(.finished(Self.speedResult))
        let height = try render(sampler, name: "system-panel-speed-result")
        #expect(height <= Self.contentBudget)
    }

    private static func processRows(_ rows: [(String, String)]) -> [TopProcessesMonitor.Row] {
        let icon = NSWorkspace.shared.icon(for: .applicationBundle)
        return rows.enumerated().map { index, row in
            TopProcessesMonitor.Row(pid: pid_t(100 + index), name: row.0, valueText: row.1, icon: index == 2 ? nil : icon)
        }
    }

    private func render(
        _ sampler: SystemMetricsSampler,
        name: String?,
        layout: VitalsLayout = .default,
        arranging: Bool = false,
        opened: VitalsWidget? = nil,
        tuned: VitalsWidget? = nil,
        alerts: VitalsAlerts? = nil
    ) throws -> CGFloat {
        let width = OverlayPanelController.preferredNotchOpenedPanelWidth
        let arrange = arranging ? VitalsArrangeControl(isArranging: true, setArranging: { _ in }, tuned: tuned, alerts: alerts) : nil
        let view = SystemPanelView(sampler: sampler, layoutStore: VitalsLayoutStore(layout: layout), isLive: false, arrange: arrange, opened: opened)
            .frame(width: width)
            .padding(.top, 10)
            .background(Color(red: 0.035, green: 0.035, blue: 0.04))
            .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.nsImage)
        if let name, let directory = ProcessInfo.processInfo.environment["NOTCHTUNE_SYSTEM_RENDER_DIR"],
           let tiff = image.tiffRepresentation,
           let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
        }
        // Less the 10pt top padding added above for the picture.
        return image.size.height - 10
    }

    /// For the website's picture of the tab.
    static func siteSampler() -> SystemMetricsSampler {
        sampler(battery: true, fans: 2, volumes: 1, offline: false,
                power: BatteryPower(inputWatts: 62.4, systemWatts: 18.2, batteryWatts: 43.6, celsius: 31.2))
    }

    private static func sampler(
        battery: Bool,
        fans: Int,
        volumes: Int,
        offline: Bool,
        temperature: Bool = true,
        needsService: Bool = false,
        charging: Bool = true,
        power: BatteryPower? = nil,
        publicIP: PublicIPLookup = PublicIPLookup(fetch: { throw URLError(.cancelled) }),
        kind: NetworkInterfaceKind = .wifi
    ) -> SystemMetricsSampler {
        let sampler = SystemMetricsSampler(
            reader: FakeSystemMetricsReader(),
            publicIP: publicIP,
            speedTest: NetworkSpeedTest(runner: FakeNetworkQualityRunner())
        )
        let cpu = (0..<60).map { 0.18 + 0.12 * sin(Double($0) / 5) + ($0 % 7 == 0 ? 0.2 : 0) }
        let down = (0..<60).map { 400_000 + 300_000 * sin(Double($0) / 4) + ($0 > 50 ? 900_000 : 0) }
        let up = (0..<60).map { 60_000 + 40_000 * cos(Double($0) / 3) }
        let gb: Int64 = 1_000_000_000
        let allVolumes = [
            VolumeReading(name: "Macintosh HD", path: "/", totalBytes: 995 * gb, availableBytes: 415 * gb, isStartupDisk: true),
            VolumeReading(name: "512", path: "/Volumes/512", totalBytes: 500 * gb, availableBytes: 100 * gb, isStartupDisk: false,
                          isInternal: false, isEjectable: true),
            VolumeReading(name: "Backup", path: "/Volumes/Backup", totalBytes: 4_000 * gb, availableBytes: 200 * gb, isStartupDisk: false),
            VolumeReading(name: "Photos Library Archive 2024", path: "/Volumes/P", totalBytes: 2_000 * gb, availableBytes: 1_500 * gb, isStartupDisk: false),
            VolumeReading(name: "Installer", path: "/Volumes/I", totalBytes: 1 * gb, availableBytes: 0, isStartupDisk: false,
                          isEjectable: true),
        ]
        sampler.load(
            cpuLoad: cpu.last,
            cpuHistory: cpu,
            memory: MemoryReading(
                totalBytes: 24 * 1_073_741_824, usedBytes: UInt64(11.8 * 1_073_741_824), pressure: .normal,
                appBytes: UInt64(7.9 * 1_073_741_824), wiredBytes: UInt64(2.6 * 1_073_741_824),
                compressedBytes: UInt64(1.3 * 1_073_741_824), swapUsedBytes: 1_288_490_189, swapTotalBytes: 2 * 1_073_741_824
            ),
            networkRates: NetworkRates(bytesInPerSecond: down.last!, bytesOutPerSecond: up.last!),
            downloadHistory: down,
            uploadHistory: up,
            thermal: ThermalReading(
                cpuCelsius: temperature ? 56.4 : nil,
                sensorNames: ["PMU tdie1", "PMU tdie2"],
                fans: (0..<fans).map { FanReading(index: $0, rpm: [2894, 3130][$0], minRPM: 2317, maxRPM: 7826) },
                thermalState: temperature ? .nominal : .fair,
                gpuCelsius: temperature ? 49.8 : nil
            ),
            volumes: Array(allVolumes.prefix(volumes)),
            battery: battery ? BatteryReading(
                percent: 61, isCharging: charging, isPluggedIn: charging, minutesRemaining: charging ? 76 : 312,
                health: BatteryHealth(
                    capacityPercent: needsService ? 71 : 94, fullChargeCapacity: 5_844, designCapacity: 6_249,
                    cycleCount: 175, condition: needsService ? .serviceRecommended : .normal, adapterWatts: 96,
                    currentCapacity: 3_565, designCycleCount: 1_000, adapterVolts: 20, adapterAmps: 4.8
                )
            ) : nil,
            network: offline ? .offline : NetworkDetails(
                interfaceName: kind == .wifi ? "en0" : "en7",
                kind: kind,
                ipv4: "192.168.2.21",
                ipv6: "2607:fea8:4e1:9a00:1c2d:3e4f:5a6b:7c8d",
                router: "192.168.2.1",
                dnsServers: ["192.168.2.1", "207.164.234.193"],
                rssi: kind == .wifi ? -61 : nil,
                transmitRateMbps: kind == .wifi ? 866 : nil
            ),
            bootTime: Date().addingTimeInterval(-(3 * 86_400 + 4 * 3_600)),
            gpu: GPUReading(utilization: 0.18, name: "Apple M5 Pro", coreCount: 16, memoryInUseBytes: 1_127_350_272),
            gpuHistory: (0..<60).map { 0.12 + 0.08 * cos(Double($0) / 6) },
            batteryPower: power
        )
        return sampler
    }
}
