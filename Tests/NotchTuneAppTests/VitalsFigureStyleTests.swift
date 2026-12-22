import Foundation
import Testing
@testable import NotchTuneApp

/// Each Vitals widget's Value / Percentage choice: the defaults keep the
/// old look, the choice saves and reloads, and each figure formats from real
/// readings (falling back to the percentage where there's no value).
struct VitalsFigureStyleTests {
    // MARK: - The choice

    @Test
    func theDefaultsAreTheOldLook() {
        let layout = VitalsLayout.default
        #expect(layout.figureStyle(for: .cpu) == .percent)
        #expect(layout.figureStyle(for: .battery) == .percent)
        #expect(layout.figureStyle(for: .memory) == .value)
        #expect(layout.figureStyle(for: .storage) == .value)
        #expect(layout.figureStyle(for: .fans) == .value)
        #expect(layout.figureStyles.isEmpty)
        #expect(layout.withDefaultFigures == layout)
    }

    @Test
    func gpuAndNetworkHaveNoChoice() {
        #expect(VitalsWidget.withFigureChoice == [.cpu, .fans, .memory, .battery, .storage])
        var layout = VitalsLayout.default
        layout.setFigureStyle(.value, for: .gpu)
        layout.setFigureStyle(.percent, for: .network)
        layout.toggleFigureStyle(for: .gpu)
        #expect(layout == .default)
        #expect(layout.figureStyle(for: .gpu) == .percent)
        #expect(layout.figureStyle(for: .network) == .value)
    }

    @Test
    func eachWidgetIsSetOnItsOwnAndTheDefaultIsNotStored() {
        var layout = VitalsLayout.default
        layout.setFigureStyle(.percent, for: .memory)
        layout.toggleFigureStyle(for: .cpu)
        #expect(layout.figureStyle(for: .memory) == .percent)
        #expect(layout.figureStyle(for: .cpu) == .value)
        #expect(layout.figureStyle(for: .storage) == .value)
        #expect(layout.figureStyles == [.memory: .percent, .cpu: .value])
        #expect(layout != .default)
        #expect(layout.withDefaultFigures == .default)

        // Back to the default: nothing left stored, equal to the default.
        layout.setFigureStyle(.value, for: .memory)
        layout.toggleFigureStyle(for: .cpu)
        #expect(layout.figureStyles.isEmpty)
        #expect(layout == .default)
    }

    @Test
    func theInitializerDropsDefaultsAndWidgetsWithoutTheChoice() {
        let layout = VitalsLayout(figureStyles: [.memory: .value, .gpu: .value, .network: .percent, .fans: .percent])
        #expect(layout.figureStyles == [.fans: .percent])
    }

    // MARK: - Saved form

    @Test
    func anUntouchedLayoutSavesNoFigures() throws {
        let data = try JSONEncoder().encode(VitalsLayout.default)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["figureStyles"] == nil)
    }

    @Test
    func figuresRoundTrip() throws {
        var layout = VitalsLayout(hidden: [.gpu])
        layout.setFigureStyle(.percent, for: .memory)
        layout.setFigureStyle(.percent, for: .storage)
        layout.setFigureStyle(.value, for: .battery)
        let data = try JSONEncoder().encode(layout)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["figureStyles"] as? [String: String] == ["memory": "percent", "storage": "percent", "battery": "value"])
        #expect(try JSONDecoder().decode(VitalsLayout.self, from: data) == layout)
    }

    @Test
    func unknownFiguresAreSkippedNotFatal() throws {
        let saved = #"{"version":2,"order":["cpu"],"figureStyles":{"memory":"percent","warp":"value","cpu":"fraction","gpu":"value"}}"#
        let layout = try JSONDecoder().decode(VitalsLayout.self, from: Data(saved.utf8))
        #expect(layout.figureStyles == [.memory: .percent])
        #expect(layout.shown.first == .cpu)

        // An older file, without the key: the defaults.
        let old = try JSONDecoder().decode(VitalsLayout.self, from: Data(#"{"version":2}"#.utf8))
        #expect(old == .default)
    }

    // MARK: - Formatting

    private static let gib: UInt64 = 1_073_741_824

    @Test
    func memoryReadsAsGigabytesOrAShare() {
        let memory = MemoryReading(
            totalBytes: 24 * Self.gib, usedBytes: 12 * Self.gib, pressure: .normal,
            appBytes: 8 * Self.gib, wiredBytes: 3 * Self.gib, compressedBytes: Self.gib
        )
        #expect(SystemMetricsFormat.memory(memory, style: .value) == "12 / 24 GB")
        #expect(SystemMetricsFormat.memory(memory, style: .percent) == "50%")
        #expect(SystemMetricsFormat.memoryPart(memory.appBytes, of: memory, style: .value) == "8")
        #expect(SystemMetricsFormat.memoryPart(memory.appBytes, of: memory, style: .percent) == "33%")
        #expect(SystemMetricsFormat.memoryPart(memory.compressedBytes, of: memory, style: .percent) == "4%")
        let empty = MemoryReading(totalBytes: 0, usedBytes: 0, pressure: .normal)
        #expect(SystemMetricsFormat.memoryPart(0, of: empty, style: .percent) == "0%")
    }

    @Test
    func cpuReadsAsALoadOrCoresInUse() {
        #expect(SystemMetricsFormat.cpu(load: 0.374, cores: 14, style: .percent) == "37%")
        #expect(SystemMetricsFormat.cpu(load: 0.374, cores: 14, style: .value) == "5.2 / 14 cores")
        #expect(SystemMetricsFormat.cpu(load: 1.3, cores: 8, style: .value) == "8.0 / 8 cores")
        // No core count to work with: the percentage.
        #expect(SystemMetricsFormat.cpu(load: 0.5, cores: 0, style: .value) == "50%")
    }

    @Test
    func fansReadAsRPMOrAShareOfTopSpeed() {
        let fan = FanReading(index: 0, rpm: 2894, minRPM: 2317, maxRPM: 7826)
        #expect(SystemMetricsFormat.fan(fan, style: .value) == SystemMetricsFormat.rpm(2894))
        // Of the top speed, not of the span between floor and top.
        #expect(SystemMetricsFormat.fan(fan, style: .percent) == "37%")
        let unknownTop = FanReading(index: 0, rpm: 1200, minRPM: 0, maxRPM: 0)
        #expect(SystemMetricsFormat.fan(unknownTop, style: .percent) == SystemMetricsFormat.rpm(1200))
    }

    @Test
    func theBatteryReadsAsAPercentageOrItsMilliampHours() {
        let health = BatteryHealth(
            capacityPercent: 94, fullChargeCapacity: 5_844, designCapacity: 6_249, cycleCount: 175,
            condition: .normal, adapterWatts: 96, currentCapacity: 3_565
        )
        let battery = BatteryReading(percent: 61, isCharging: false, isPluggedIn: false, minutesRemaining: 300, health: health)
        #expect(SystemMetricsFormat.battery(battery, style: .percent) == "61%")
        let value = SystemMetricsFormat.battery(battery, style: .value)
        #expect(value.hasSuffix(" mAh"))
        #expect(value.filter(\.isNumber) == "35655844")
        let charge = SystemMetricsFormat.batteryCharge(battery)
        #expect(charge?.current == 3_565 && charge?.full == 5_844)

        // Without both mAh figures there is no value: the percentage stays.
        var bare = battery
        bare.health = nil
        #expect(SystemMetricsFormat.battery(bare, style: .value) == "61%")
        #expect(SystemMetricsFormat.batteryCharge(bare) == nil)
    }

    @Test
    func aVolumeReadsAsFreeSpaceOrTheShareUsed() {
        let gb: Int64 = 1_000_000_000
        let volume = VolumeReading(name: "Macintosh HD", path: "/", totalBytes: 995 * gb, availableBytes: 415 * gb, isStartupDisk: true)
        #expect(SystemMetricsFormat.volume(volume, style: .value) == "415 GB")
        #expect(SystemMetricsFormat.volume(volume, style: .percent) == "58%")
    }
}

/// The choice through the store: saved, reloaded, and kept by the widget
/// list's Reset (the Figures card resets it on its own).
@MainActor
struct VitalsFigureStyleStoreTests {
    @Test
    func theChoicePersistsAndEachResetDoesItsOwnPart() {
        let name = "VitalsFigureStyleStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: scratchSuite(name))!
        defer { defaults.removePersistentDomain(forName: scratchSuite(name)) }

        let store = VitalsLayoutStore(defaults: defaults)
        #expect(store.layout.figureStyle(for: .memory) == .value)
        store.update {
            $0.setFigureStyle(.percent, for: .memory)
            $0.setFigureStyle(.percent, for: .fans)
            $0.hide(.gpu)
        }
        let reloaded = VitalsLayoutStore(defaults: defaults)
        #expect(reloaded.layout == store.layout)
        #expect(reloaded.layout.figureStyle(for: .memory) == .percent)
        #expect(reloaded.layout.figureStyle(for: .fans) == .percent)

        // The widget list's Reset: arrangement back, figures kept.
        reloaded.resetKeepingFigures()
        #expect(reloaded.layout.isShown(.gpu))
        #expect(reloaded.layout.figureStyle(for: .memory) == .percent)
        #expect(VitalsLayoutStore(defaults: defaults).layout == reloaded.layout)

        // The Figures card's Reset: the defaults, nothing else to save.
        reloaded.update { $0.resetFigureStyles() }
        #expect(VitalsLayoutStore(defaults: defaults).layout == .default)
    }
}
