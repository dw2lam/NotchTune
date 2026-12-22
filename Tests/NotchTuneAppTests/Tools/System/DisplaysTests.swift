import AppKit
import SwiftUI
import Testing
@testable import NotchTuneApp

final class FakeDisplays: DisplayHardware, @unchecked Sendable {
    private let lock = NSLock()
    private var _readings: [DisplayReading]
    private var _log: [String] = []
    init(_ readings: [DisplayReading]) { _readings = readings }

    var readings: [DisplayReading] { get { lock.withLock { _readings } } set { lock.withLock { _readings = newValue } } }
    var log: [String] { lock.withLock { _log } }
    private func note(_ text: String) { lock.withLock { _log.append(text) } }
    /// Set, a look takes until the test signals.
    var scanEnds: DispatchSemaphore? { get { lock.withLock { _scanEnds } } set { lock.withLock { _scanEnds = newValue } } }
    private var _scanEnds: DispatchSemaphore?

    func scan(names: [UInt32: String], dimsUnsupported: Bool, readsVolume: Bool) -> [DisplayReading] {
        note("scan")
        let readings = readings
        scanEnds?.wait()
        return readings.map {
            var reading = $0
            if !readsVolume { reading.volume = nil }
            if dimsUnsupported, reading.method == .unsupported { reading.method = .software; reading.level = 1 }
            return reading
        }
    }
    func level(of id: UInt32) -> Double? { note("read \(id)"); return readings.first { $0.id == id }?.level }
    /// The changes that were asked to glide.
    var glided: [UInt32] { lock.withLock { _glided } }
    private var _glided: [UInt32] = []
    func setLevel(_ level: Double, of id: UInt32, glides: Bool) -> Bool {
        if glides { lock.withLock { _glided.append(id) } }
        note("set \(id) \(Int((level * 100).rounded()))")
        return true
    }
    func setVolume(_ volume: Double, of id: UInt32) -> Bool { note("volume \(id) \(Int((volume * 100).rounded()))"); return true }
    func forgetConnections() { note("forget") }
    func reapplyDimming() { note("reapply") }
    func restoreDimming() { note("restore") }
    func sleepDisplays() { note("sleep") }
}

struct DisplayDDCTests {
    @Test
    func packetsMatchTheStandard() {
        // Set luminance to 50: the bytes ddcutil and MonitorControl send.
        #expect(DisplayDDC.writePacket(0x10, value: 50) == [0x84, 0x03, 0x10, 0x00, 0x32, 0x9A])
        #expect(DisplayDDC.readPacket(0x10) == [0x82, 0x01, 0x10, 0xAC])
        #expect(DisplayDDC.writePacket(0x62, value: 0x0102)[3...4] == [0x01, 0x02])
    }

    private func reply(code: UInt8 = 0x10, result: UInt8 = 0, maximum: UInt16 = 100, current: UInt16 = 42) -> [UInt8] {
        var bytes: [UInt8] = [0x6E, 0x88, 0x02, result, code, 0, UInt8(maximum >> 8), UInt8(maximum & 0xFF), UInt8(current >> 8), UInt8(current & 0xFF)]
        bytes.append(bytes.reduce(0x50) { $0 ^ $1 })
        return bytes
    }

    @Test
    func onlyAGoodReplyIsBelieved() throws {
        let good = try #require(DisplayDDC.parse(reply(), code: 0x10))
        #expect(good.current == 42 && good.maximum == 100)
        #expect(DisplayDDC.parse(reply(code: 0x62), code: 0x10) == nil)
        #expect(DisplayDDC.parse(reply(result: 1), code: 0x10) == nil)
        var broken = reply()
        broken[9] ^= 1
        #expect(DisplayDDC.parse(broken, code: 0x10) == nil)
        #expect(DisplayDDC.parse([1, 2, 3], code: 0x10) == nil)
        #expect(DisplayDDC.parse([UInt8](repeating: 0, count: 11), code: 0x10) == nil)
    }

    @Test
    func levelsScaleToTheMonitorsRange() {
        #expect(DisplayDDC.level(128, maximum: 255) > 0.5)
        #expect(DisplayDDC.level(300, maximum: 255) == 1)
        #expect(DisplayDDC.level(50, maximum: 0) == 0.5)
        #expect(DisplayDDC.value(0.5, maximum: 255) == 128)
        #expect(DisplayDDC.value(7, maximum: 100) == 100)
        #expect(DisplayDDC.value(.nan, maximum: 100) == 0)
    }

    @Test
    func commandsKeepTheirDistance() {
        #expect(DisplayDDC.commandDelay(now: 10, last: nil) == 0)
        #expect(abs(DisplayDDC.commandDelay(now: 10.02, last: 10) - 0.03) < 0.0001)
        #expect(DisplayDDC.commandDelay(now: 11, last: 10) == 0)
        #expect(DisplayDDC.commandDelay(now: 9, last: 10) == 0)
        #expect(DisplayDDC.address(providerClass: "AppleDCPMCDP29XX") == 0xB7)
        #expect(DisplayDDC.address(providerClass: nil) == 0x37)
    }

    @Test
    func eachMonitorGetsItsOwnService() {
        typealias D = DisplayDDC.DisplayIdentity
        typealias S = DisplayDDC.ServiceIdentity
        let dell = D(location: "a", productName: "Dell", serialNumber: 1), lg = D(location: "b", productName: "LG", serialNumber: 2)
        let dellService = S(location: "a", productName: "Dell", serialNumber: 1), lgService = S(location: "b", productName: "LG", serialNumber: 2)
        #expect(DisplayDDC.assign(displays: [dell, lg], services: [lgService, dellService]) == [0: 1, 1: 0])
        // One of each belongs together, unless the serials say otherwise.
        #expect(DisplayDDC.assign(displays: [D()], services: [S()]) == [0: 0])
        #expect(DisplayDDC.assign(displays: [D(serialNumber: 5)], services: [S(serialNumber: 6)]).isEmpty)
        // Two that can't be told apart are left alone.
        let twin = D(productName: "Twin"), twinService = S(productName: "Twin")
        #expect(DisplayDDC.assign(displays: [twin, twin], services: [twinService, twinService]).isEmpty)
        // A tie settles once the other display has claimed its own.
        #expect(DisplayDDC.assign(displays: [dell, D(productName: "Dell")], services: [dellService, S(productName: "Dell")]) == [0: 0, 1: 1])
        #expect(DisplayDDC.assign(displays: [], services: [dellService]).isEmpty)
    }

    @Test
    func theEDIDCarriesTheMakerAndProduct() {
        let service = DisplayDDC.ServiceIdentity(edidUUID: "10AC5EA0-0000-0000-0A1E-0104A5371F78")
        var display = DisplayDDC.DisplayIdentity(vendorID: 0x10AC, productID: 0xA05E)
        #expect(DisplayDDC.score(service, display) == 2)
        display.weekOfManufacture = 0x0A
        display.yearOfManufacture = 1990 + 0x1E
        #expect(DisplayDDC.score(service, display) == 3)
        #expect(DisplayDDC.score(service, .init(vendorID: 1, productID: 2), requiresIdentity: true) == 0)
    }
}

@MainActor
struct DisplaysModuleTests {
    static let panel = DisplayReading(id: 1, name: "Built-in Retina Display", isBuiltIn: true, method: .system, level: 0.5)
    static let monitor = DisplayReading(id: 2, name: "DELL U2723QE", method: .ddc, level: 0.8, volume: 0.3)
    private let television = DisplayReading(id: 3, name: "LG TV", method: .unsupported)

    @MainActor
    final class World {
        let hardware: FakeDisplays
        let changed = FakeSignal(), woke = FakeSignal(), returned = FakeSignal(), accessChanged = FakeSignal()
        /// Whether macOS hands the keys over, and whether they then arrive.
        var givesKeys = true, keysArrive = true
        var starts = 0
        /// What the keys are given to while they're watched.
        var gate: LevelKeyGate?
        var takesOrdinaryKeys = false
        var onKeysLost: (@MainActor () -> Void)?
        var ticks = 0
        var pointer: UInt32? = 1
        var uptime: TimeInterval = 100
        var names: [UInt32: String] = [1: "a", 2: "b", 3: "c"]
        /// Holds what's registered, without taking a key from anyone.
        let shortcuts = ToolShortcutCenter(registrar: .init(
            register: { _, number in OpaquePointer(bitPattern: Int(number) + 0x1000) }, unregister: { _ in }
        ))
        init(_ readings: [DisplayReading]) { hardware = FakeDisplays(readings) }

        /// A press and its release, as the keyboard sends them. True when
        /// NotchTune kept it.
        @discardableResult
        func press(_ key: LevelKey, _ flags: CGEventFlags = []) -> Bool {
            guard let gate else { return false }
            let kept = gate.swallows(LevelKeyEvent(key: key, isDown: true), flags)
            #expect(gate.swallows(LevelKeyEvent(key: key, isDown: false), flags) == kept)
            return kept
        }
    }

    func make(_ context: ToolContext, _ world: World, audio: AudioHub? = nil) -> DisplaysModule {
        DisplaysModule(context, audio: audio, system: .init(
            hardware: world.hardware, names: { world.names }, pointerDisplay: { world.pointer }, mainDisplay: { 1 },
            displaysChanged: world.changed.signal, didWake: world.woke.signal, shortcuts: { world.shortcuts }, uptime: { world.uptime },
            watchKeys: { gate, ordinaryKeys, onLost in
                world.starts += 1
                guard world.givesKeys else { return nil }
                world.gate = gate
                world.takesOrdinaryKeys = ordinaryKeys
                world.onKeysLost = onLost
                return InputWatch(stop: { world.gate = nil }, isWorking: { world.keysArrive })
            },
            access: .init(
                changed: world.accessChanged.signal, returned: world.returned.signal, switched: FakeSignal().signal,
                delays: [0.02, 0.02, 0.02]
            ),
            tick: { world.ticks += 1 }
        ))
    }

    @Test
    func nothingIsReadUntilTheCardShows() async {
        await withSystemContext { context in
            let world = World([Self.panel, Self.monitor, television])
            let module = make(context, world)
            await module.setLive(true)
            #expect(world.hardware.log.isEmpty && world.changed.count == 0)
            module.start()
            module.start()
            #expect(world.hardware.log.isEmpty && world.changed.count == 1 && world.woke.count == 1)
            await module.setLive(true)
            #expect(module.displays.map(\.id) == [1, 2, 3])
            #expect(world.hardware.log == ["scan"])
            module.stop()
            #expect(world.changed.count == 0 && world.woke.count == 0 && module.displays.isEmpty)
            await waitUntilTrue { world.hardware.log.suffix(2) == ["restore", "forget"] }
        }
    }

    /// The permission was there already, and the keys didn't come: it took
    /// switching it off and on in System Settings.
    @Test
    func theKeysAreTakenHoweverLateMacOSGivesThem() async {
        await withSystemContext(control: .allowed) { context in
            let world = World([Self.panel])
            world.givesKeys = false
            let module = make(context, world)
            module.start()
            #expect(!module.hasKeys && world.starts == 1)
            world.givesKeys = true
            await waitUntilTrue { module.hasKeys }
            #expect(context.permissions.stuck.isEmpty)
            // On, and nothing arrives any more: started afresh.
            let starts = world.starts
            world.keysArrive = false
            world.returned.fire()
            #expect(world.starts == starts + 1 && module.hasKeys)
            world.keysArrive = true
            // Word of the old one's end comes late.
            let lostLate = world.onKeysLost
            world.keysArrive = false
            world.returned.fire()
            world.keysArrive = true
            lostLate?()
            #expect(module.hasKeys && world.gate != nil)
            module.stop()
            #expect(world.gate == nil && world.returned.count == 0 && world.accessChanged.count == 0)
        }
    }

    @Test
    func whenMacOSNeverGivesTheKeysItAsksForARestart() async {
        await withSystemContext(control: .allowed) { context in
            let world = World([Self.panel])
            world.givesKeys = false
            var asked: [ToolFeatureID] = []
            context.permissions.onStuck = { asked.append($0) }
            let module = make(context, world)
            module.start()
            await waitUntilTrue { context.permissions.stuck == [.displays] }
            #expect(asked == [.displays])
            module.stop()
            #expect(context.permissions.stuck.isEmpty)
        }
    }

    @Test
    func aSliderMovesOneDisplayOrAll() async {
        await withSystemContext { context in
            let world = World([Self.panel, Self.monitor, television])
            let module = make(context, world)
            module.start()
            await module.setLive(true)
            module.setLevel(0.25, of: 2)
            #expect(module.displays[1].level == 0.25 && module.displays[0].level == 0.5)
            await waitUntilTrue { world.hardware.log.last == "set 2 25" }
            module.setLevel(0.9, of: 3)
            #expect(module.displays[2].level == nil)
            module.movesTogether = true
            module.setLevel(4, of: 1)
            #expect(module.displays.map(\.level) == [1, 1, nil])
            await waitUntilTrue { Set(world.hardware.log.suffix(2)) == ["set 1 100", "set 2 100"] }
            module.setVolume(0.6, of: 2)
            module.setVolume(0.6, of: 1)
            await waitUntilTrue { world.hardware.log.last == "volume 2 60" }
            module.stop()
            module.setLevel(0.1, of: 1)
            #expect(module.displays.isEmpty)
        }
    }

    @Test
    func stepsAddUpAndAskOnlyWhenStale() async {
        await withSystemContext { context in
            let world = World([Self.panel, Self.monitor])
            let module = make(context, world)
            module.step = 10
            module.start()
            for _ in 0..<3 { module.step(1) }
            await waitUntilTrue { module.displays.first?.level == 0.8 }
            await waitUntilTrue { context.gauge.reading?.level == 0.8 }
            #expect(context.gauge.reading?.name == Self.panel.name && context.gauge.reading?.display == 1)
            #expect(module.closedActivity == nil, "the gauge says it, not the pill")
            #expect(!world.hardware.log.contains("read 1"))
            // Later, the display may have been moved by its own buttons.
            await waitUntilTrue { world.hardware.log.last == "set 1 80" }
            world.uptime += 60
            world.hardware.readings[0].level = 0.3
            module.step(-1)
            await waitUntilTrue { module.displays.first?.level.map { abs($0 - 0.2) < 0.001 } ?? false }
            #expect(world.hardware.log.contains("read 1"))
            await waitUntilTrue { world.hardware.log.last == "set 1 20" }
            // On a display that takes no commands, the built-in one moves.
            world.pointer = 9
            module.step(1)
            await waitUntilTrue { module.displays.first?.level.map { abs($0 - 0.3) < 0.001 } ?? false }
            #expect(module.displays[1].level == 0.8)
            module.target = .all
            module.step(-1)
            await waitUntilTrue { module.displays[1].level.map { abs($0 - 0.7) < 0.001 } ?? false }
            await waitUntilTrue { context.gauge.reading?.name == "All displays" }
            #expect(context.gauge.reading?.display == nil)
            module.stop()
            #expect(context.gauge.reading == nil)
        }
    }

    @Test
    func optionsAreSavedAndBadOnesIgnored() async {
        await withSystemContext { context in
            context.defaults.set(99, forKey: "tools.displays.step")
            context.defaults.set("moon", forKey: "tools.displays.target")
            context.defaults.set("yes", forKey: "tools.displays.together")
            let world = World([])
            let module = make(context, world)
            #expect(module.step == 6 && module.target == .pointer && !module.movesTogether)
            module.step = 20
            module.target = .main
            module.movesTogether = true
            module.setShortcut(ToolShortcut(keyCode: 126, modifiers: [.control, .option]), for: .brighter)
            #expect(world.shortcuts.shortcut("displays.brighter") == nil)
            let again = make(context, world)
            #expect(again.step == 20 && again.target == .main && again.movesTogether)
            #expect(again.shortcuts[.brighter]?.keyCode == 126)
            again.start()
            #expect(world.shortcuts.shortcut("displays.brighter") != nil)
            again.stop()
            #expect(world.shortcuts.shortcut("displays.brighter") == nil)
        }
    }

    @Test
    func aNewMonitorIsLookedForOnlyWhileShown() async {
        await withSystemContext { context in
            let world = World([Self.panel])
            world.names = [1: "a"]
            let module = make(context, world)
            module.start()
            await module.setLive(true)
            world.hardware.readings.append(Self.monitor)
            world.names = [1: "a", 2: "b"]
            for _ in 0..<50 { world.changed.fire() }
            await waitUntilTrue { module.displays.count == 2 }
            #expect(world.hardware.log.filter { $0 == "scan" }.count == 2)
            #expect(world.hardware.log.contains("forget"))
            module.stop()
        }
    }

    /// Changing an option from Settings means a new look later; a monitor
    /// that slept before that still needs its connection made again.
    @Test
    func aWakeForgetsConnectionsEvenBeforeTheNextLook() async {
        await withSystemContext { context in
            let world = World([Self.monitor])
            let module = make(context, world)
            module.start()
            await module.setLive(true)
            await module.setLive(false)
            module.showsVolume = false
            #expect(!module.hasScanned)
            world.woke.fire()
            await waitUntilTrue { world.hardware.log == ["scan", "forget"] }
            module.stop()
        }
    }

    /// The look began before the click, so what it found is old news.
    @Test
    func aClickDuringALookStays() async {
        await withSystemContext { context in
            let world = World([Self.monitor])
            let module = make(context, world)
            module.start()
            await module.setLive(true)
            let ends = DispatchSemaphore(value: 0)
            world.hardware.scanEnds = ends
            let look = Task { await module.refresh() }
            await waitUntilTrue { world.hardware.log == ["scan", "scan"] }
            module.setLevel(0.2, of: 2)
            module.setVolume(0.9, of: 2)
            await turns(10)
            ends.signal()
            await look.value
            #expect(module.displays[0].level == 0.2 && module.displays[0].volume == 0.9)
            await waitUntilTrue { world.hardware.log.suffix(2) == ["set 2 20", "volume 2 90"] }
            // Once written, the next look is believed again.
            world.hardware.scanEnds = nil
            await turns(10)
            await module.refresh()
            #expect(module.displays[0].level == 0.8 && module.displays[0].volume == 0.3)
            module.stop()
        }
    }

    @Test
    func softwareDimmingComesAndGoesWithItsSwitch() async {
        await withSystemContext { context in
            let world = World([television])
            let module = make(context, world)
            module.start()
            await module.setLive(true)
            #expect(!module.displays[0].isAdjustable)
            module.dimsUnsupported = true
            await waitUntilTrue { module.displays[0].method == .software }
            #expect(!world.hardware.log.contains("reapply"))
            world.woke.fire()
            await waitUntilTrue { world.hardware.log.contains("reapply") }
            module.dimsUnsupported = false
            await waitUntilTrue { world.hardware.log.contains("restore") && !module.displays[0].isAdjustable }
            module.sleepDisplays()
            await waitUntilTrue { world.hardware.log.last == "sleep" }
            module.prepareForQuit()
        }
    }

    @Test
    func theSliderFollowsTheTrack() {
        #expect(SystemLevelSlider.level(at: 50, width: 200) == 0.25)
        #expect(SystemLevelSlider.level(at: -5, width: 200) == 0)
        #expect(SystemLevelSlider.level(at: 500, width: 200) == 1)
        #expect(SystemLevelSlider.level(at: 5, width: 0) == 0)
    }

    @Test
    func renders() async throws {
        try await withSystemContext { context in
            var silent = Self.monitor
            silent.name = "Studio Reference Monitor With A Long Name"
            silent.level = nil
            silent.volume = nil
            silent = DisplayReading(id: 4, name: silent.name, method: .ddc)
            let world = World([Self.panel, Self.monitor, silent, television])
            let module = make(context, world)
            module.start()
            try renderToolView(module.notchSection(isLive: false)!, name: "displays-loading")
            await module.setLive(true)
            let card = try renderToolView(DisplaysCard(module: module, isLive: false), name: "displays")
            #expect(card.height > 120)
            try renderToolView(VStack(alignment: .leading, spacing: 0) { module.settingsView! }, name: "displays-settings", width: 600)
            module.target = .all
            try renderToolView(
                VStack(alignment: .leading, spacing: 0) { DisplaysSettings(module: module, showsMore: true) },
                name: "displays-settings-more", width: 600
            )
            module.stop()
        }
    }
}
