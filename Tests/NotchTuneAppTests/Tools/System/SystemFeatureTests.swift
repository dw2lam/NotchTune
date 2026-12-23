import SwiftUI
import Testing
@testable import NotchTuneApp

@MainActor
struct BluetoothSleepTests {
    @MainActor
    private final class World {
        let sleep = FakeSignal(), wake = FakeSignal()
        var isOn = true, isAllowed = true, isOnBattery = false
        var changes: [Bool] = []
        /// The controller takes a moment: nothing changes until told to.
        var isSlow = false
        var system: BluetoothSleepModule.System {
            .init(
                isSupported: { true }, isAllowed: { self.isAllowed }, isOn: { self.isOn },
                setOn: { on in
                    if !self.isSlow { self.isOn = on }
                    self.changes.append(on)
                }, isOnBattery: { self.isOnBattery },
                willSleep: sleep.signal, didWake: wake.signal, confirmAfter: .milliseconds(20)
            )
        }
    }

    @Test
    func offAtSleepAndBackAtWake() async {
        await withSystemContext { context in
            let world = World()
            let module = BluetoothSleepModule(context, system: world.system)
            #expect(world.sleep.count == 0)
            module.start()
            module.start()
            #expect(world.changes.isEmpty && world.sleep.count == 1)
            world.sleep.fire()
            #expect(!world.isOn && module.owesRestore)
            world.wake.fire()
            await waitUntilTrue { !module.owesRestore }
            world.wake.fire()
            #expect(world.changes == [false, true] && world.isOn)
            module.stop()
            #expect(world.sleep.count == 0 && world.wake.count == 0)
        }
    }

    @Test
    func itOnlyPutsBackWhatItTook() async {
        await withSystemContext { context in
            let world = World()
            let module = BluetoothSleepModule(context, system: world.system)
            module.start()
            world.isOn = false
            world.sleep.fire()
            world.wake.fire()
            #expect(world.changes.isEmpty)
            // Turned back on by the user before we got to it.
            world.isOn = true
            world.sleep.fire()
            world.isOn = true
            world.wake.fire()
            await waitUntilTrue { !module.owesRestore }
            #expect(world.isOn)
            module.turnsBackOn = false
            world.sleep.fire()
            world.wake.fire()
            #expect(!world.isOn)
            module.stop()
            #expect(!world.isOn)
        }
    }

    /// Off is only on its way when the Mac wakes again: it still says on.
    @Test
    func aShortSleepStillGetsItsBluetoothBack() async {
        await withSystemContext { context in
            let world = World()
            let module = BluetoothSleepModule(context, system: world.system)
            module.start()
            world.isSlow = true
            world.sleep.fire()
            #expect(world.isOn)
            world.wake.fire()
            #expect(world.changes == [false, true] && module.owesRestore)
            // The first try was lost, so it's made once more.
            world.isOn = false
            world.isSlow = false
            await waitUntilTrue { !module.owesRestore }
            #expect(world.changes == [false, true, true] && world.isOn)
            // Asleep again before the check: the debt waits for the next wake.
            world.sleep.fire()
            world.isSlow = true
            world.wake.fire()
            world.sleep.fire()
            try? await Task.sleep(for: .milliseconds(80))
            #expect(module.owesRestore && !world.isOn)
            world.isSlow = false
            module.stop()
            #expect(world.isOn && !module.owesRestore)
        }
    }

    @Test
    func batteryAndPermissionAreRespected() async {
        await withSystemContext { context in
            let world = World()
            let module = BluetoothSleepModule(context, system: world.system)
            module.onlyOnBattery = true
            module.start()
            world.sleep.fire()
            #expect(world.isOn)
            world.isOnBattery = true
            world.isAllowed = false
            world.sleep.fire()
            #expect(world.isOn)
            world.isAllowed = true
            world.sleep.fire()
            #expect(!world.isOn)
        }
    }

    @Test
    func aShutdownWhileAsleepIsRepairedAtTheNextStart() async {
        await withSystemContext { context in
            let world = World()
            let before = BluetoothSleepModule(context, system: world.system)
            before.start()
            world.sleep.fire()
            #expect(!world.isOn)
            let after = BluetoothSleepModule(context, system: world.system)
            #expect(!world.isOn)
            after.start()
            #expect(world.isOn)
            world.sleep.fire()
            after.prepareForQuit()
            #expect(world.isOn)
        }
    }
}

struct SystemAlertRulesTests {
    private let now = Date(timeIntervalSinceReferenceDate: 0)

    private func battery(_ percent: Int, plugged: Bool = false) -> BatteryReading {
        BatteryReading(percent: percent, isCharging: plugged && percent < 100, isPluggedIn: plugged, minutesRemaining: plugged ? nil : 42)
    }

    @Test
    func aLowBatteryIsSaidOnce() {
        var rules = SystemAlertRules(settings: .init(charger: false))
        #expect(rules.battery(battery(21), now: now).isEmpty)
        #expect(rules.battery(battery(20), now: now).map(\.spoken) == ["Battery low. 20%. About 42m left"])
        #expect(rules.battery(battery(19), now: now).isEmpty)
        // Hovering around the limit doesn't repeat it; charging re-arms it.
        #expect(rules.battery(battery(21), now: now).isEmpty)
        #expect(rules.battery(battery(20), now: now).isEmpty)
        #expect(rules.battery(battery(20, plugged: true), now: now).isEmpty)
        #expect(rules.battery(battery(19), now: now).count == 1)
        #expect(rules.battery(nil, now: now).isEmpty)
    }

    @Test
    func aLowBatteryIsSaidWhenTheAlertIsTurnedOn() {
        var rules = SystemAlertRules(settings: .init(lowBattery: false, charger: true))
        #expect(rules.battery(battery(15), now: now).isEmpty)
        rules.settings.lowBattery = true
        #expect(rules.battery(battery(15), now: now).count == 1)
        // Off and on again on the same charge: said again, as it was asked for.
        rules.settings.lowBattery = false
        #expect(rules.battery(battery(14), now: now).isEmpty)
        rules.settings.lowBattery = true
        #expect(rules.battery(battery(14), now: now).count == 1)
    }

    @Test
    func chargerAndFullBattery() {
        var rules = SystemAlertRules(settings: .init(fullBattery: true, fullBatteryPercent: 80, charger: true))
        // Plugged in and past the limit before we looked: old news.
        #expect(rules.battery(battery(90, plugged: true), now: now).isEmpty)
        #expect(rules.battery(battery(60), now: now).isEmpty)
        #expect(rules.battery(battery(60, plugged: true), now: now).map(\.kind) == [.charging])
        #expect(rules.battery(battery(80, plugged: true), now: now).map(\.spoken) == ["Battery charged. 80%. You can unplug"])
        #expect(rules.battery(battery(79, plugged: true), now: now).isEmpty)
        #expect(rules.battery(battery(80, plugged: true), now: now).isEmpty)
        // Plugged in when it's already full: said once, by the charger's.
        #expect(rules.battery(battery(100), now: now).isEmpty)
        #expect(rules.battery(battery(60), now: now).isEmpty)
        #expect(rules.battery(battery(100, plugged: true), now: now).map(\.kind) == [.charging])
    }

    @Test
    func disksAreRememberedUntilThereIsRoom() {
        func disk(_ free: Int64, total: Int64 = 1000, _ path: String = "/") -> VolumeReading {
            VolumeReading(name: "Macintosh HD", path: path, totalBytes: total * 1_000_000_000, availableBytes: free * 1_000_000_000, isStartupDisk: true)
        }
        var rules = SystemAlertRules()
        #expect(rules.disks([disk(100)]).isEmpty)
        #expect(rules.disks([disk(99), disk(0, total: 5, "/Volumes/Installer")]).map(\.spoken) == ["Macintosh HD is nearly full. 90% used. 99.0 GB left of 1.0 TB"])
        #expect(rules.disks([disk(50)]).isEmpty)
        var relaunched = SystemAlertRules(warnedVolumes: rules.warnedVolumes)
        #expect(relaunched.disks([disk(50)]).isEmpty)
        #expect(relaunched.disks([disk(110)]).isEmpty)
        #expect(relaunched.disks([disk(90)]).isEmpty)
        #expect(relaunched.disks([disk(200)]).isEmpty)
        #expect(relaunched.disks([disk(90)]).count == 1)
    }

    @Test
    func pressureLoadAndHeatHaveAQuietTime() {
        var rules = SystemAlertRules(settings: .init(cpu: true, heat: true))
        let pressure: [(MemoryPressure, TimeInterval)] = [
            (.warning, 0), (.critical, 0), (.normal, 0), (.critical, 60), (.normal, 60), (.critical, 3600),
        ]
        let said = pressure.map { rules.memory($0.0, now: now.addingTimeInterval($0.1)) }
        #expect(said == [false, true, false, false, false, true])

        #expect(rules.processor(0.89, now: now).isEmpty)
        #expect(rules.processor(0.95, now: now).map(\.spoken) == ["Your Mac is working hard. 95% CPU. For a whole minute now"])
        #expect(rules.processor(0.95, now: now).isEmpty)

        var thermal = ThermalReading(cpuCelsius: 96, sensorNames: [], fans: [], thermalState: .nominal)
        #expect(rules.heat(thermal, now: now).map(\.spoken) == ["Your Mac is hot. 96°C CPU"])
        thermal.cpuCelsius = 60
        #expect(rules.heat(thermal, now: now).isEmpty)
        thermal.cpuCelsius = nil
        thermal.thermalState = .serious
        #expect(rules.heat(thermal, now: now.addingTimeInterval(7200)).map(\.spoken) == ["Your Mac is hot. It's slowing down to cool off"])
    }

    @Test
    func theTimerRunsOnlyForWhatNeedsIt() {
        #expect(SystemAlertSettings(disk: false).interval == nil)
        #expect(SystemAlertSettings().interval == 300)
        #expect(SystemAlertSettings(disk: false, heat: true).interval == 60)
    }
}

@MainActor
struct SystemAlertsModuleTests {
    @MainActor
    private final class World {
        let reader = FakeMetricsReader()
        let power = FakeSignal(), slept = FakeSignal(), woke = FakeSignal(), pressure = FakeSignal()
        var level = MemoryPressure.critical
        var now = Date(timeIntervalSinceReferenceDate: 0)
        var system: SystemAlertsModule.System {
            .init(
                reader: reader, powerSource: power.signal,
                memoryPressure: { fire in self.pressure.signal { fire(self.level) } },
                screensDidSleep: slept.signal, screensDidWake: woke.signal, now: { self.now },
                // For as long as a busy Mac could take.
                chargerLooks: (1...3000).map { Double($0) / 50 }
            )
        }
    }

    @Test
    func listensOnlyForChosenAlerts() async {
        await withSystemContext { context in
            let world = World()
            world.reader.battery = BatteryReading(percent: 10, isCharging: false, isPluggedIn: false)
            let module = SystemAlertsModule(context, system: world.system)
            #expect(world.power.count == 0 && module.timer == nil)
            module.start()
            #expect(world.power.count == 1 && world.pressure.count == 1 && module.timer?.timeInterval == 300)
            #expect((module.timer?.tolerance ?? 0) > 0)
            // With nowhere to show them, they wait.
            await waitUntilTrue { context.alerts.waiting.map(\.spoken) == ["Battery low. 10%"] }
            world.pressure.fire()
            await waitUntilTrue { context.alerts.waiting.map(\.kind) == [.lowBattery, .memory] }

            world.slept.fire()
            #expect(module.timer == nil)
            world.woke.fire()
            #expect(module.timer != nil)

            module.settings.lowBattery = false
            module.settings.charger = false
            module.settings.memory = false
            module.settings.disk = false
            #expect(world.power.count == 0 && world.pressure.count == 0 && module.timer == nil)
            module.settings.heat = true
            #expect(module.timer?.timeInterval == 60)
            module.stop()
            #expect(module.timer == nil && world.slept.count == 0 && world.woke.count == 0)
            #expect(SystemAlertsModule(context, system: world.system).settings == module.settings)
        }
    }

    @Test
    func aMinuteOfLoadCounts() async {
        await withSystemContext { context in
            let world = World()
            func sample(_ busy: UInt64, _ idle: UInt64, at time: TimeInterval) -> VitalsSample {
                VitalsSample(cpu: CPUTicks(user: busy, system: 0, idle: idle, nice: 0), memory: nil, network: nil, takenAt: time)
            }
            world.reader.vitals = [sample(0, 0, at: 0), sample(50, 50, at: 60), sample(150, 51, at: 120), sample(300, 51, at: 9000)]
            let module = SystemAlertsModule(context, system: world.system)
            module.settings = SystemAlertSettings(lowBattery: false, charger: false, disk: false, memory: false, cpu: true)
            module.start()
            await waitUntilTrue { world.reader.asked.count == 1 }
            await module.look()
            #expect(context.alerts.waiting.isEmpty)
            await module.look()
            #expect(context.alerts.waiting.map(\.kind) == [.cpu])
            module.stop()
            await module.look()
            #expect(world.reader.asked == [.cpu, .cpu, .cpu])
        }
    }

    /// What macOS says of a charger comes in bits.
    @Test
    func theChargerIsFollowed() async {
        await withSystemContext { context in
            let world = World()
            context.alerts.canShow = { _ in true }
            world.reader.battery = BatteryReading(percent: 50, isCharging: false, isPluggedIn: false)
            let module = SystemAlertsModule(context, system: world.system)
            module.start()
            // Looked at twice, so the first has been taken in.
            await waitUntilTrue { world.reader.asked.contains(.battery) }
            world.power.fire()
            await waitUntilTrue { world.reader.asked.count { $0 == .battery } >= 2 }

            var battery = BatteryReading(
                percent: 50, isCharging: false, isPluggedIn: true, health: BatteryHealth(designCapacity: 6249, condition: .normal)
            )
            world.reader.battery = battery
            world.power.fire()
            await waitUntilTrue { context.alerts.current?.spoken == "Charger connected. 50%" }
            // A busy Mac takes longer than it stays.
            context.alerts.hold(true)
            battery.isCharging = true
            battery.health?.adapterWatts = 100
            battery.minutesRemaining = 48
            world.reader.battery = battery
            // Nothing says so: it's looked at again by itself.
            await waitUntilTrue { context.alerts.current?.spoken == "Fast charging. 100 W 50%. Full in 48m" }
            #expect(context.alerts.count == 1, "it plays once")
            // And out again.
            world.reader.battery = BatteryReading(percent: 50, isCharging: false, isPluggedIn: false)
            world.power.fire()
            await waitUntilTrue { context.alerts.current == nil }
            #expect(context.alerts.count == 1)

            context.alerts.canShow = { _ in false }
            module.settings.charger = false
            #expect(module.chosen == [.lowBattery, .disk, .memory])
            module.preview()
            #expect(context.alerts.waiting.map(\.kind) == module.chosen)
            module.stop()
            #expect(context.alerts.waiting.isEmpty)
        }
    }

    @Test
    func badOptionsFallBack() async {
        await withSystemContext { context in
            context.defaults.set(77, forKey: "tools.systemAlerts.lowBatteryPercent")
            context.defaults.set("x", forKey: "tools.systemAlerts.disk")
            #expect(SystemAlertsModule(context, system: World().system).settings == SystemAlertSettings())
        }
    }
}

@MainActor
struct MenuBarReadoutsTests {
    @MainActor
    private final class FakeItem: MenuBarReadoutItem {
        var text = "", symbol: String?, removed = false, shows = 0
        func show(text: String, symbol: String?, name: String, widest: String) { self.text = text; self.symbol = symbol; shows += 1 }
        func remove() { removed = true }
    }

    @MainActor
    private final class World {
        let reader = FakeMetricsReader()
        let power = FakeSignal(), hide = FakeSignal(), show = FakeSignal()
        var made: [MenuBarReadout] = []
        var items: [MenuBarReadout: FakeItem] = [:]
        var system: MenuBarReadoutsModule.System {
            .init(
                reader: reader,
                makeItem: { readout, _ in
                    let item = FakeItem()
                    self.made.append(readout)
                    self.items[readout] = item
                    return item
                },
                powerSource: power.signal, hides: [hide.signal], shows: [show.signal]
            )
        }
    }

    @Test
    func onlyWhatIsChosenIsRead() async {
        await withSystemContext { context in
            let world = World()
            func sample(_ busy: UInt64, _ bytes: UInt64, at time: TimeInterval) -> VitalsSample {
                VitalsSample(
                    cpu: CPUTicks(user: busy, system: 0, idle: 100 - busy, nice: 0),
                    memory: MemoryReading(totalBytes: 100, usedBytes: 61, pressure: .normal),
                    network: NetworkCounters(bytesIn: bytes, bytesOut: 0), takenAt: time
                )
            }
            world.reader.vitals = [sample(0, 0, at: 0), VitalsSample(
                cpu: CPUTicks(user: 25, system: 0, idle: 175, nice: 0),
                memory: MemoryReading(totalBytes: 100, usedBytes: 61, pressure: .normal),
                network: NetworkCounters(bytesIn: 2_400_000, bytesOut: 0), takenAt: 2
            )]
            let module = MenuBarReadoutsModule(context, system: world.system)
            #expect(world.made.isEmpty && module.chosen == [.cpu])
            module.chosen = [.network, .cpu, .memory]
            #expect(world.made.isEmpty)
            module.start()
            #expect(world.made == [.network, .memory, .cpu])
            #expect(module.timer?.timeInterval == 3 && (module.timer?.tolerance ?? 0) > 0)
            #expect(world.power.count == 0)
            await waitUntilTrue { world.items[.memory]?.text == "61%" }
            #expect(world.items[.cpu]?.text == "–")
            // The first round may not be quite over.
            for _ in 0..<400 where world.items[.cpu]?.text == "–" {
                await module.read()
                try? await Task.sleep(for: .milliseconds(5))
            }
            #expect(world.items[.cpu]?.text == "25%")
            #expect(world.items[.network]?.text == "↓1.2 MB ↑0 B")
            #expect(world.reader.asked.allSatisfy { $0 == [.cpu, .memory, .traffic] })

            module.showsSymbols = false
            #expect(world.items[.cpu]?.symbol == nil)
            world.hide.fire()
            #expect(module.timer == nil)
            world.show.fire()
            #expect(module.timer != nil)
            module.stop()
            #expect(module.timer == nil && world.hide.count == 0 && world.show.count == 0)
            #expect(world.items.values.allSatisfy { $0.removed })
        }
    }

    @Test
    func theBatteryNeedsNoTimerAndNothingNeedsNothing() async {
        await withSystemContext { context in
            let world = World()
            world.reader.battery = BatteryReading(percent: 44, isCharging: false, isPluggedIn: false)
            let module = MenuBarReadoutsModule(context, system: world.system)
            module.chosen = []
            module.start()
            #expect(world.made.isEmpty && module.timer == nil && world.power.count == 0)
            module.chosen = [.battery]
            #expect(module.timer == nil && world.power.count == 1)
            await waitUntilTrue { world.items[.battery]?.text == "44%" }
            #expect(world.items[.battery]?.symbol == "battery.50percent")
            world.reader.battery?.percent = 9
            world.power.fire()
            await waitUntilTrue { world.items[.battery]?.text == "9%" }
            module.chosen = [.fan]
            #expect(world.power.count == 0 && world.items[.battery]!.removed)
            await waitUntilTrue { world.items[.fan]?.text == "None" }
            #expect(world.reader.asked.last == .fans)
            module.stop()
            #expect(MenuBarReadoutsModule(context, system: world.system).chosen == [.fan])
        }
    }

    /// macOS keeps the place under this name, and may drop it with the item.
    @Test
    func aReadoutKeepsItsPlace() async {
        await withSystemContext { context in
            let key = "NSStatusItem Preferred Position NotchTune.readout.cpu"
            context.defaults.set(412.5, forKey: key)
            MenuBarReadout.cpu.keepingPlace(in: context.defaults) { context.defaults.removeObject(forKey: key) }
            #expect(context.defaults.double(forKey: key) == 412.5)
            // Never dragged: nothing to keep.
            var removed = false
            MenuBarReadout.fan.keepingPlace(in: context.defaults) { removed = true }
            #expect(removed && context.defaults.object(forKey: "NSStatusItem Preferred Position NotchTune.readout.fan") == nil)
        }
    }

    @Test
    func everySymbolExists() {
        let symbols = MenuBarReadout.allCases.map(\.symbol)
            + [nil, 5, 30, 50, 80, 100].map { MenuBarReadout.symbol(battery: $0.map { .init(percent: $0, isCharging: false, isPluggedIn: false) }) }
            + [MenuBarReadout.symbol(battery: .init(percent: 50, isCharging: true, isPluggedIn: true))]
        for symbol in symbols { #expect(NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil, "\(symbol)") }
        #expect(MenuBarReadout.fan([]) == nil)
    }
}

@MainActor
struct SystemToolsTests {
    @Test
    func whatIsBuilt() async {
        await withSystemContext { context in
            let modules = SystemTools.modules(context, audio: AudioHub(hardware: FakeAudioHardware()))
            #expect(modules.map(\.id) == [.displays, .bluetoothSleep, .systemAlerts, .menuBarReadouts, .notificationFeed])
            #expect(modules.allSatisfy { !$0.id.info.defaultOn && $0.closedActivity == nil && $0.settingsView != nil })
        }
    }

    @Test
    func rendersSettings() async throws {
        try await withSystemContext { context in
            context.defaults.set(true, forKey: "tools.systemAlerts.cpu")
            for module in SystemTools.modules(context, audio: AudioHub(hardware: FakeAudioHardware())) where module.id != .displays {
                let size = try renderToolView(
                    VStack(alignment: .leading, spacing: 0) { module.settingsView! }, name: "\(module.id.rawValue)-settings", width: 600
                )
                #expect(size.height > 40)
            }
        }
    }
}
