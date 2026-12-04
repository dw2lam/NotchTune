import CoreGraphics
import Foundation
import Testing
@testable import NotchTuneApp

/// The Vitals tab's layout rules: show / hide / reorder, the row packing,
/// the drop target while dragging, what gets sampled, and the saved form.
struct VitalsLayoutTests {
    // MARK: - Show and hide

    @Test
    func theDefaultShowsEverythingInTheClassicOrder() {
        let layout = VitalsLayout.default
        #expect(layout.shown == [.cpu, .gpu, .fans, .memory, .traffic, .battery, .storage, .network])
        #expect(layout.off.isEmpty)
        #expect(layout.showsGraphs)
        #expect(layout.temperatureUnit == .system)
        #expect(layout.storageVolumes == .all)
        #expect(layout.hiddenNetworkRows.isEmpty)
    }

    @Test
    func hidingKeepsTheOrderAndListsTheWidgetAfterTheShownOnes() {
        var layout = VitalsLayout.default
        layout.hide(.gpu)
        layout.hide(.traffic)
        #expect(layout.shown == [.cpu, .fans, .memory, .battery, .storage, .network])
        #expect(layout.off == [.gpu, .traffic])
        #expect(layout.arranged == [.cpu, .fans, .memory, .battery, .storage, .network, .gpu, .traffic])
        #expect(layout.order == VitalsLayout.defaultOrder)
    }

    @Test
    func theLastWidgetCannotBeHidden() {
        var layout = VitalsLayout.default
        for widget in VitalsWidget.allCases {
            layout.hide(widget)
        }
        #expect(layout.shown == [.network])
        #expect(!layout.canHide(.network))
        layout.setShown(.network, false)
        #expect(layout.shown == [.network])
    }

    @Test
    func anAllHiddenLayoutKeepsItsFirstWidget() {
        let layout = VitalsLayout(order: [.memory, .cpu], hidden: Set(VitalsWidget.allCases))
        #expect(layout.shown == [.memory])
    }

    @Test
    func showingFromTheNotchAppendsButSettingsShowsInPlace() {
        var notch = VitalsLayout(hidden: [.gpu])
        notch.show(.gpu)
        #expect(notch.shown.last == .gpu)

        var settings = VitalsLayout(hidden: [.gpu])
        settings.setShown(.gpu, true)
        #expect(settings.shown == VitalsLayout.defaultOrder)
    }

    // MARK: - Reorder

    @Test
    func movingAmongShownWidgetsSkipsHiddenOnes() {
        var layout = VitalsLayout(hidden: [.gpu])
        layout.move(.cpu, by: 1)
        // CPU passes Fans, the next widget on screen, not the hidden GPU.
        #expect(layout.shown.prefix(2) == [.fans, .cpu])
        #expect(layout.isShown(.cpu))
        #expect(!layout.isShown(.gpu))
        // The hidden widget keeps its slot in the saved order.
        #expect(layout.order[1] == .gpu)

        layout.move(.network, toShownIndex: 0)
        #expect(layout.shown.first == .network)
        layout.move(.network, toShownIndex: 99)
        #expect(layout.shown.last == .network)
        #expect(!layout.canMove(.network, by: 1))
        #expect(layout.canMove(.network, by: -1))
        #expect(!layout.canMove(.gpu, by: 1))
    }

    @Test
    func settingsMovesThroughTheWholeOrder() {
        var layout = VitalsLayout(hidden: [.gpu])
        layout.move(.cpu, inOrderBy: 1)
        #expect(layout.order.prefix(3) == [.gpu, .cpu, .fans])
        layout.move(.network, toOrderIndex: 0)
        #expect(layout.order.first == .network)
    }

    // MARK: - Packing

    @Test
    func halfTilesPairAndCardsTakeTheirOwnRow() {
        #expect(VitalsGridPacking.rows(of: VitalsLayout.defaultOrder) == [
            [.cpu, .gpu], [.fans, .memory], [.traffic, .battery], [.storage], [.network],
        ])
        // An odd tile before a card, and at the end, spans its own row.
        #expect(VitalsGridPacking.rows(of: [.cpu, .storage, .gpu, .memory, .traffic]) == [
            [.cpu], [.storage], [.gpu, .memory], [.traffic],
        ])
        #expect(VitalsGridPacking.rows(of: [.network]) == [[.network]])
        #expect(VitalsGridPacking.rows(of: [.memory]) == [[.memory]])
        #expect(VitalsGridPacking.rows(of: []) == [])
    }

    // MARK: - Drop target

    /// Two rows of tiles over a card, 400 wide.
    private static let frames: [VitalsWidget: CGRect] = [
        .cpu: CGRect(x: 0, y: 0, width: 196, height: 80),
        .gpu: CGRect(x: 204, y: 0, width: 196, height: 80),
        .fans: CGRect(x: 0, y: 88, width: 196, height: 80),
        .memory: CGRect(x: 204, y: 88, width: 196, height: 80),
        .storage: CGRect(x: 0, y: 176, width: 400, height: 70),
    ]
    private static let shown: [VitalsWidget] = [.cpu, .gpu, .fans, .memory, .storage]

    private func drop(_ widget: VitalsWidget, _ x: CGFloat, _ y: CGFloat) -> Int? {
        VitalsGridPacking.dropIndex(dragged: widget, at: CGPoint(x: x, y: y), shown: Self.shown, frames: Self.frames, gridWidth: 400)
    }

    @Test
    func aDragOverAnotherWidgetDropsBeforeOrAfterIt() {
        // CPU over GPU's right half: after GPU.
        #expect(drop(.cpu, 350, 40) == 1)
        // Over GPU's left half: before GPU, where CPU already is.
        #expect(drop(.cpu, 230, 40) == nil)
        // Over the bottom half of the Storage card: after it, at the end.
        #expect(drop(.cpu, 100, 230) == 4)
        // Over its top half: before it.
        #expect(drop(.cpu, 100, 190) == 3)
        // Storage over CPU's left half: first.
        #expect(drop(.storage, 20, 40) == 0)
    }

    @Test
    func gapsAndTheOwnSlotDoNothing() {
        #expect(drop(.cpu, 200, 40) == nil)
        #expect(drop(.cpu, 100, 84) == nil)
        #expect(drop(.cpu, 100, 40) == nil)
        #expect(drop(.cpu, 100, 999) == nil)
    }

    // MARK: - Sampling demand

    @Test
    func hiddenWidgetsAreNotSampled() {
        #expect(VitalsLayout.default.demand == .all)

        let cpuOnly = VitalsLayout(hidden: Set(VitalsWidget.allCases).subtracting([.cpu]))
        #expect(cpuOnly.demand == [.cpu, .cpuTemperature])

        let noGPU = VitalsLayout(hidden: [.gpu])
        #expect(!noGPU.demand.contains(.gpu))
        #expect(!noGPU.demand.contains(.gpuTemperature))

        // Network details stay while Traffic names the interface; the
        // Wi-Fi signal goes with the Network card (or its Signal line).
        let trafficOnly = VitalsLayout(hidden: [.network])
        #expect(trafficOnly.demand.contains(.networkDetails))
        #expect(!trafficOnly.demand.contains(.wifiSignal))
        var noSignal = VitalsLayout.default
        noSignal.setNetworkRow(.signal, shown: false)
        #expect(!noSignal.demand.contains(.wifiSignal))
        let neither = VitalsLayout(hidden: [.network, .traffic])
        #expect(!neither.demand.contains(.networkDetails))
        #expect(!neither.demand.contains(.traffic))

        let noDisks = VitalsLayout(hidden: [.storage, .battery, .fans])
        #expect(noDisks.demand.isDisjoint(with: [.volumes, .battery, .fans]))
    }

    // MARK: - Options

    @Test
    func temperaturesFollowTheChosenUnit() {
        #expect(VitalsTemperatureUnit.celsius.format(56.4) == "56°C")
        #expect(VitalsTemperatureUnit.fahrenheit.format(56.4) == "134°F")
        #expect(VitalsTemperatureUnit.fahrenheit.format(nil) == "—")
        #expect(VitalsTemperatureUnit.system.format(20, locale: Locale(identifier: "en_US")) == "68°F")
        #expect(VitalsTemperatureUnit.system.format(20, locale: Locale(identifier: "en_GB")) == "20°C")
        // Language & Region's Temperature choice rides on the locale.
        #expect(VitalsTemperatureUnit.system.format(20, locale: Locale(identifier: "en_CA@mu=fahrenhe")) == "68°F")
    }

    @Test
    func storageFiltersVolumes() {
        let volumes = [
            VolumeReading(name: "Macintosh HD", path: "/", totalBytes: 10, availableBytes: 5, isStartupDisk: true),
            VolumeReading(name: "Backup", path: "/Volumes/B", totalBytes: 10, availableBytes: 5, isStartupDisk: false, isInternal: false),
            VolumeReading(name: "SD", path: "/Volumes/SD", totalBytes: 10, availableBytes: 5, isStartupDisk: false, isEjectable: true),
        ]
        #expect(VitalsStorageVolumes.all.filter(volumes).count == 3)
        #expect(VitalsStorageVolumes.hideEjectable.filter(volumes).map(\.name) == ["Macintosh HD", "Backup"])
        #expect(VitalsStorageVolumes.startupOnly.filter(volumes).map(\.name) == ["Macintosh HD"])
    }

    // MARK: - Saved form

    @Test
    func theLayoutRoundTripsThroughJSON() throws {
        var layout = VitalsLayout(order: [.network, .cpu, .memory], hidden: [.gpu, .storage])
        layout.showsGraphs = false
        layout.temperatureUnit = .fahrenheit
        layout.storageVolumes = .startupOnly
        layout.setNetworkRow(.ipv6, shown: false)
        layout.setNetworkRow(.publicIP, shown: false)
        let data = try JSONEncoder().encode(layout)
        let decoded = try JSONDecoder().decode(VitalsLayout.self, from: data)
        #expect(decoded == layout)
        #expect(decoded.order.prefix(3) == [.network, .cpu, .memory])

        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["version"] as? Int == VitalsLayout.currentVersion)
    }

    @Test
    func unknownIdsAreDroppedAndNewWidgetsAppended() throws {
        // A file from a newer build (a "disk" widget, an unknown option) or
        // an older one (no GPU yet, no options).
        let json = """
        {"version": 7, "order": ["memory", "disk", "cpu", "memory"], "hidden": ["cpu", "disk"],
         "temperatureUnit": "kelvin", "storageVolumes": "startupOnly", "hiddenNetworkRows": ["dns", "mac"]}
        """
        let layout = try JSONDecoder().decode(VitalsLayout.self, from: Data(json.utf8))
        #expect(layout.order == [.memory, .cpu, .gpu, .fans, .traffic, .battery, .storage, .network])
        #expect(layout.hidden == [.cpu])
        #expect(layout.temperatureUnit == .system)
        #expect(layout.storageVolumes == .startupOnly)
        #expect(layout.hiddenNetworkRows == [.dns])
        #expect(layout.showsGraphs)
    }

    @Test
    func anEmptyObjectIsTheDefault() throws {
        let layout = try JSONDecoder().decode(VitalsLayout.self, from: Data("{}".utf8))
        #expect(layout == .default)
    }
}

/// The saved layout in UserDefaults (each test its own suite).
@MainActor
struct VitalsLayoutStoreTests {
    private func withSuite(_ body: (UserDefaults) throws -> Void) rethrows {
        let name = "VitalsLayoutStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        try body(defaults)
    }

    @Test
    func editsPersistAndReload() {
        withSuite { defaults in
            let store = VitalsLayoutStore(defaults: defaults)
            #expect(store.layout == .default)
            #expect(defaults.data(forKey: VitalsLayoutStore.defaultsKey) == nil)

            store.update {
                $0.hide(.gpu)
                $0.move(.network, toShownIndex: 0)
                $0.showsGraphs = false
            }
            #expect(defaults.data(forKey: VitalsLayoutStore.defaultsKey) != nil)

            let reloaded = VitalsLayoutStore(defaults: defaults)
            #expect(reloaded.layout == store.layout)
            #expect(reloaded.layout.shown.first == .network)
            #expect(!reloaded.layout.isShown(.gpu))
            #expect(!reloaded.layout.showsGraphs)

            reloaded.reset()
            #expect(VitalsLayoutStore(defaults: defaults).layout == .default)
        }
    }

    @Test
    func unreadableDataFallsBackToTheDefault() {
        withSuite { defaults in
            defaults.set(Data("not json".utf8), forKey: VitalsLayoutStore.defaultsKey)
            #expect(VitalsLayoutStore(defaults: defaults).layout == .default)
            defaults.set("a string", forKey: VitalsLayoutStore.defaultsKey)
            #expect(VitalsLayoutStore(defaults: defaults).layout == .default)
        }
    }

    @Test
    func anInMemoryStoreWritesNothing() {
        let store = VitalsLayoutStore(layout: VitalsLayout(hidden: [.gpu]))
        store.update { $0.hide(.cpu) }
        #expect(store.layout.off == [.cpu, .gpu])
    }
}

/// The sampler reads only what the shown widgets need.
@MainActor
struct VitalsSamplingDemandTests {
    @Test
    func hiddenWidgetsAreNeverReadAndAWidgetShownAgainIsReadAtOnce() async throws {
        let reader = FakeSystemMetricsReader()
        let sampler = SystemMetricsSampler(reader: reader, interval: .milliseconds(20))
        var layout = VitalsLayout(hidden: [.gpu, .fans, .storage, .battery, .network, .traffic])
        sampler.demand = layout.demand
        let owner = UUID()
        sampler.start(owner: owner)
        defer { sampler.stop(owner: owner) }
        try await waitUntil { reader.vitalsReads >= 3 }

        #expect(reader.lastDemand?.contains(.gpu) == false)
        #expect(reader.lastDemand?.contains(.fans) == false)
        #expect(!reader.calls.contains("volumes"))
        #expect(!reader.calls.contains("battery"))
        #expect(!reader.calls.contains("network"))
        #expect(sampler.cpuLoad != nil)
        #expect(sampler.gpu == nil)

        // Storage back on: its volumes are read on the next round, not
        // at the next 30 s slot.
        layout.show(.storage)
        sampler.demand = layout.demand
        try await waitUntil { reader.calls.contains("volumes") }
        #expect(sampler.volumes.count == 1)

        // CPU off: its figures go, so a later return starts a fresh graph.
        layout.hide(.cpu)
        sampler.demand = layout.demand
        #expect(sampler.cpuLoad == nil)
        #expect(sampler.cpuHistory.isEmpty)
    }

    private func waitUntil(_ condition: @escaping () -> Bool) async throws {
        for _ in 0..<200 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition())
    }
}
