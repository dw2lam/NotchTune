import CoreGraphics
import Foundation
import Testing
@testable import NotchTuneApp

/// The Vitals looks: how they're saved, where their figures go, what they
/// say, and the alerts each widget offers.
struct VitalsLookTests {
    // MARK: Saved

    @Test
    func theLookIsSavedOnlyOncePicked() throws {
        let untouched = try JSONEncoder().encode(VitalsLayout.default)
        #expect(!String(decoding: untouched, as: UTF8.self).contains("look"))
        for look in VitalsLook.allCases {
            let layout = VitalsLayout(hidden: [.gpu], look: look)
            #expect(try JSONDecoder().decode(VitalsLayout.self, from: JSONEncoder().encode(layout)) == layout)
        }
    }

    @Test
    func aLookFromANewerVersionFallsBackAndKeepsTheRest() throws {
        let saved = try JSONEncoder().encode(VitalsLayout(hidden: [.gpu], look: .list))
        let text = String(decoding: saved, as: UTF8.self).replacingOccurrences(of: #""look":"list""#, with: #""look":"hologram""#)
        let layout = try JSONDecoder().decode(VitalsLayout.self, from: Data(text.utf8))
        #expect(layout.look == .detailed && layout.hidden == [.gpu])
    }

    @Test @MainActor
    func resettingTheWidgetsKeepsTheLook() {
        let store = VitalsLayoutStore(layout: VitalsLayout(hidden: [.gpu], figureStyles: [.cpu: .value], look: .summary))
        #expect(store.layout.hasChangedWidgets)
        store.resetWidgets()
        #expect(store.layout == VitalsLayout(look: .summary) && !store.layout.hasChangedWidgets)
    }

    // MARK: Places

    @Test
    func rowsAreAsEvenAsTheyGo() {
        func sizes(_ count: Int, _ perRow: Int) -> [Int] {
            VitalsFigurePacking.balanced(Array(0..<count), perRow: perRow).map(\.count)
        }
        #expect(sizes(7, 4) == [4, 3] && sizes(5, 4) == [3, 2] && sizes(4, 4) == [4] && sizes(1, 4) == [1] && sizes(0, 4) == [])
    }

    @Test
    func theOverviewKeepsDisksAndNetworkUnderTheFigures() {
        let widgets: [VitalsWidget] = [.network, .cpu, .storage, .gpu]
        let (frames, height) = VitalsFigurePacking.frames(.overview, widgets, width: 588)
        #expect(frames[1].minY == 0 && frames[3].minY == 0 && frames[1].maxX < frames[3].minX)
        #expect(frames[0].minY == 75 && frames[2].minY == 75 && frames[0].maxX < frames[2].minX)
        #expect(height == 111)
    }

    @Test(arguments: [VitalsLook.overview, .list, .summary])
    func nothingOverlapsOrSticksOut(_ look: VitalsLook) {
        for count in 1...7 {
            let widgets = Array(VitalsLayout.defaultOrder.prefix(count))
            let (frames, height) = VitalsFigurePacking.frames(look, widgets, width: 588)
            let all = CGRect(x: -0.01, y: -0.01, width: 588.02, height: height + 0.02)
            for (index, frame) in frames.enumerated() {
                #expect(all.contains(frame) && frame.width > 80)
                for other in frames.dropFirst(index + 1) { #expect(!frame.intersects(other)) }
            }
        }
    }

    @Test
    func aDropTakesThePlaceItIsOver() {
        let shown = VitalsLayout.defaultOrder
        func drop(_ widget: VitalsWidget, on target: VitalsWidget, _ look: VitalsLook) -> Int? {
            let places = VitalsFigurePacking.frames(look, shown, width: 588).frames
            let place = places[shown.firstIndex(of: target)!]
            return VitalsFigurePacking.dropIndex(dragged: widget, at: CGPoint(x: place.midX, y: place.midY), look: look, shown: shown, width: 588)
        }
        #expect(drop(.cpu, on: .memory, .list) == 3)
        #expect(drop(.cpu, on: .cpu, .list) == nil)
        #expect(drop(.cpu, on: .storage, .summary) == 5)
        #expect(drop(.cpu, on: .storage, .overview) == nil, "a figure can't join the disks")
        #expect(drop(.storage, on: .network, .overview) == 6)
    }

    // MARK: Words

    private static let calm = VitalsSummary.Readings(
        cpuLoad: 0.2, cpuHistory: [0.2, 0.2],
        thermal: ThermalReading(cpuCelsius: 52, sensorNames: [], fans: [], thermalState: .nominal),
        memory: MemoryReading(totalBytes: 24 << 30, usedBytes: 12 << 30, pressure: .normal),
        battery: BatteryReading(percent: 61, isCharging: true, isPluggedIn: true, minutesRemaining: 76),
        volumes: [VolumeReading(name: "Macintosh HD", path: "/", totalBytes: 995_000_000_000, availableBytes: 415_000_000_000, isStartupDisk: true)],
        unit: .celsius
    )

    @Test
    func aCalmMacSaysSo() {
        var readings = Self.calm
        #expect(VitalsSummary(readings, shown: VitalsWidget.allCases) == .init(title: "All good", line: "Charging, full in 1h 16m."))
        readings.battery = BatteryReading(percent: 61, isCharging: false, isPluggedIn: false, minutesRemaining: nil)
        #expect(VitalsSummary(readings, shown: VitalsWidget.allCases).line == "Battery at 61%.")
        readings.battery = nil
        #expect(VitalsSummary(readings, shown: VitalsWidget.allCases).line.hasPrefix("CPU at 20%, 52"))
        #expect(VitalsSummary(.init(), shown: VitalsWidget.allCases).title == "Having a look")
    }

    @Test
    func whatNeedsALookIsNamedAndOnlyFromWidgetsOnTheTab() {
        var readings = Self.calm
        // One busy moment isn't busy.
        readings.cpuLoad = 1
        readings.cpuHistory = [0.2, 0.2, 0.2, 1]
        #expect(VitalsSummary(readings, shown: VitalsWidget.allCases).concern == .none)
        readings.cpuHistory = Array(repeating: 0.97, count: 8)
        #expect(VitalsSummary(readings, shown: VitalsWidget.allCases) == .init(title: "The CPU is busy", line: "CPU at 97%.", concern: .act))
        readings.battery = BatteryReading(percent: 12, isCharging: false, isPluggedIn: false, minutesRemaining: 38)
        #expect(VitalsSummary(readings, shown: VitalsWidget.allCases)
            == .init(title: "Your Mac is working hard", line: "CPU at 97%. Battery at 12%, 38m left.", concern: .act))
        #expect(VitalsSummary(readings, shown: [.battery]).title == "Battery is low")
        #expect(VitalsSummary(readings, shown: [.memory]).title == "All good")
    }

    @Test
    func aFigureAndItsUnitComeApart() {
        func split(_ text: String) -> [String] { [VitalsFigure.split(text).number, VitalsFigure.split(text).unit] }
        #expect(split("61%") == ["61", "%"] && split("2,894 rpm") == ["2,894", "rpm"])
        #expect(split("3d 4h") == ["3d 4h", ""] && split("—") == ["—", ""])
    }

    // MARK: Alerts

    @Test
    func everyAlertBelongsToOneWidget() {
        #expect(VitalsWidget.allCases.flatMap(\.alerts).count == SystemAlert.Kind.allCases.count)
        #expect(Set(VitalsWidget.allCases.flatMap(\.alerts)) == Set(SystemAlert.Kind.allCases))
    }

    @Test @MainActor
    func turningOneOnBringsNoneOfTheOthers() async {
        await withSystemContext { context in
            let module = SystemAlertsModule(context)
            let alerts = VitalsAlerts(store: context.store, module: module)
            // Off as a whole: they all read off, whatever is saved.
            #expect(!context.store.isEnabled(.systemAlerts) && module.settings.lowBattery)
            #expect(SystemAlert.Kind.allCases.allSatisfy { !alerts.isOn($0) })
            alerts.set(.heat, true)
            #expect(context.store.isEnabled(.systemAlerts) && module.chosen == [.heat])
            alerts.set(.disk, true)
            #expect(Set(module.chosen) == [.heat, .disk])
            alerts.limit(.disk)?.wrappedValue = SystemAlertSettings.diskChoices.last!
            #expect(module.settings.diskFreePercent == SystemAlertSettings.diskChoices.last)
            alerts.set(.heat, false)
            #expect(module.chosen == [.disk] && context.store.isEnabled(.systemAlerts))
            #expect(alerts.limit(.memory) == nil && alerts.limit(.charging) == nil)
        }
    }

    /// A Mac without fans has the heat on that widget, with or without a CPU
    /// beside it.
    @Test
    func aHotMacWithoutFansSaysSo() {
        var readings = Self.calm
        readings.thermal = ThermalReading(cpuCelsius: nil, sensorNames: [], fans: [], thermalState: .serious)
        #expect(VitalsSummary(readings, shown: [.fans]) == .init(title: "Your Mac is hot", line: "macOS is slowing it down.", concern: .watch))
        #expect(VitalsSummary(readings, shown: [.fans, .cpu]).title == "Your Mac is hot", "once")
        #expect(VitalsSummary(readings, shown: [.memory]).concern == .none)
    }

    /// The words and their colour are one judgement: nothing in a warning's
    /// colour says all is well.
    @Test
    func onlyAWorryHasAWorrysColour() {
        for state in [ThermalPressure.nominal, .serious, .critical] {
            for (load, pressure) in [(0.1, MemoryPressure.normal), (1, .critical)] {
                var readings = Self.calm
                readings.cpuLoad = load
                readings.thermal = ThermalReading(cpuCelsius: 60, sensorNames: [], fans: [], thermalState: state)
                readings.memory = MemoryReading(totalBytes: 24 << 30, usedBytes: 12 << 30, pressure: pressure)
                for widget in VitalsWidget.allCases {
                    let summary = VitalsSummary(readings, shown: [widget])
                    #expect((summary.concern == .none) == ["All good", "Having a look"].contains(summary.title), "\(widget): \(summary)")
                }
            }
        }
    }

    /// The options have the widget's details over them, its processes too.
    @Test @MainActor
    func theOptionsReadTheProcessesTheyShow() {
        @MainActor func listed(_ look: VitalsLook, tuned: VitalsWidget?, arranging: Bool = true, opened: VitalsWidget? = nil) -> TopProcessKind? {
            var layout = VitalsLayout.default
            layout.look = look
            return SystemPanelView(
                sampler: SystemMetricsSampler(), layoutStore: VitalsLayoutStore(layout: layout), isLive: false,
                arrange: VitalsArrangeControl(isArranging: arranging, setArranging: { _ in }, tuned: tuned), opened: opened
            ).listedProcesses
        }
        for look in [VitalsLook.overview, .list, .summary] {
            #expect(listed(look, tuned: .memory) == .memory && listed(look, tuned: .cpu) == .cpu)
            #expect(listed(look, tuned: .storage) == nil && listed(look, tuned: nil, opened: .cpu) == nil)
            #expect(listed(look, tuned: nil, arranging: false, opened: .cpu) == .cpu)
        }
    }

}
