import AppKit
import SwiftUI
import Testing
@testable import NotchTuneApp

struct LevelKeyTests {
    /// Collects what a gate acts on.
    private final class Presses: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [String] = []
        private var _now: TimeInterval = 10
        var all: [String] { lock.withLock { list } }
        var now: TimeInterval { get { lock.withLock { _now } } set { lock.withLock { _now = newValue } } }
        func add(_ text: String) { lock.withLock { list.append(text) } }
    }

    private func gate(_ keys: Set<LevelKey>) -> (LevelKeyGate, Presses) {
        let presses = Presses()
        let gate = LevelKeyGate(clock: { presses.now }) { key, isFine, isRepeat in
            presses.add("\(key)\(isFine ? " fine" : "")\(isRepeat ? " again" : "")")
        }
        gate.keys = keys
        return (gate, presses)
    }

    @Test
    func readsTheKeysAKeyboardSends() {
        // NX_KEYTYPE_BRIGHTNESS_UP is 2; 0xA is down, 0xB up, the last bit a repeat.
        #expect(LevelKeyEvent(media: 2 << 16 | 0xA00) == LevelKeyEvent(key: .brightnessUp, isDown: true))
        #expect(LevelKeyEvent(media: 3 << 16 | 0xB00) == LevelKeyEvent(key: .brightnessDown, isDown: false))
        #expect(LevelKeyEvent(media: 0 << 16 | 0xA01) == LevelKeyEvent(key: .volumeUp, isDown: true, isRepeat: true))
        #expect(LevelKeyEvent(media: 7 << 16 | 0xA00)?.key == .mute)
        // Play belongs to the music player.
        #expect(LevelKeyEvent(media: 16 << 16 | 0xA00) == nil)

        func typed(_ code: CGKeyCode) -> LevelKeyEvent? {
            LevelKeyEvent(.keyDown, CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)!)
        }
        #expect(typed(144) == LevelKeyEvent(key: .brightnessUp, isDown: true, isMedia: false))
        #expect(typed(145)?.key == .brightnessDown)
        #expect(typed(0) == nil && typed(122) == nil, "a letter, and F1 itself")
        #expect(LevelKeyEvent(.leftMouseDown, CGEvent(source: nil)!) == nil)

        // Through the real event, as the tap gets it.
        let media = NSEvent.otherEvent(
            with: .systemDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            subtype: 8, data1: 2 << 16 | 0xA00, data2: -1
        )?.cgEvent
        #expect(media.flatMap { LevelKeyEvent(CleaningInput.systemDefined, $0) } == LevelKeyEvent(key: .brightnessUp, isDown: true))
        let mouse = NSEvent.otherEvent(
            with: .systemDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            subtype: 7, data1: 2 << 16 | 0xA00, data2: -1
        )?.cgEvent
        #expect(mouse.flatMap { LevelKeyEvent(CleaningInput.systemDefined, $0) } == nil)
    }

    @Test
    func keepsOnlyTheKeysItAnswers() {
        let (gate, presses) = gate(LevelKey.brightness)
        #expect(gate.swallows(LevelKeyEvent(key: .brightnessUp, isDown: true), []))
        #expect(gate.swallows(LevelKeyEvent(key: .brightnessUp, isDown: true, isRepeat: true), []))
        #expect(gate.swallows(LevelKeyEvent(key: .brightnessUp, isDown: false), []))
        #expect(!gate.swallows(LevelKeyEvent(key: .volumeUp, isDown: true), []))
        #expect(!gate.swallows(LevelKeyEvent(key: .volumeUp, isDown: false), []))
        #expect(presses.all == ["brightnessUp", "brightnessUp again"])
    }

    /// ⌥ opens System Settings, ⌃ and ⌘ do things with displays.
    @Test
    func leavesMacOSItsOwnCombinations() {
        let (gate, presses) = gate(LevelKey.brightness)
        for flags: CGEventFlags in [.maskAlternate, .maskCommand, .maskControl, [.maskControl, .maskShift]] {
            #expect(!gate.swallows(LevelKeyEvent(key: .brightnessUp, isDown: true), flags))
            #expect(!gate.swallows(LevelKeyEvent(key: .brightnessUp, isDown: false), flags))
        }
        #expect(gate.swallows(LevelKeyEvent(key: .brightnessUp, isDown: true), [.maskAlternate, .maskShift]))
        // The fn key's own flag comes with every press of these.
        #expect(gate.swallows(LevelKeyEvent(key: .brightnessDown, isDown: true), .maskSecondaryFn))
        #expect(presses.all == ["brightnessUp fine", "brightnessDown"])
    }

    /// A release without its press would leave the key stuck for an app, and
    /// a press without its release for us.
    @Test
    func aReleaseGoesWhereItsPressWent() {
        let (gate, _) = gate(LevelKey.brightness)
        #expect(gate.swallows(LevelKeyEvent(key: .brightnessUp, isDown: true), []))
        gate.keys = []
        #expect(gate.swallows(LevelKeyEvent(key: .brightnessUp, isDown: false), []))
        #expect(!gate.swallows(LevelKeyEvent(key: .brightnessUp, isDown: true), []))
        gate.keys = LevelKey.brightness
        #expect(!gate.swallows(LevelKeyEvent(key: .brightnessUp, isDown: false), []))
    }

    @Test
    func aKeyboardThatSendsAPressTwiceMovesOneStep() {
        let (gate, presses) = gate(LevelKey.brightness)
        #expect(gate.swallows(LevelKeyEvent(key: .brightnessUp, isDown: true, isMedia: false), []))
        presses.now += 0.004
        #expect(gate.swallows(LevelKeyEvent(key: .brightnessUp, isDown: true, isMedia: true), []))
        #expect(presses.all.count == 1)
        // Two real presses of the same kind, however fast, are two.
        presses.now += 0.004
        #expect(gate.swallows(LevelKeyEvent(key: .brightnessUp, isDown: true, isMedia: true), []))
        #expect(presses.all.count == 2)
    }

    @Test
    func stepsLandOnFixedStopsAndReachTheEnds() {
        func step(_ level: Double, _ quarters: Int, _ size: Int = DisplaysModule.systemStep) -> Double {
            DisplaysModule.stepped(level, by: quarters, step: size)
        }
        // Sixteen from dark to bright, as macOS has them.
        var level = 0.0, count = 0
        while level < 1, count < 40 { level = step(level, 4); count += 1 }
        #expect(count == 16 && level == 1)
        #expect(step(1, 4) == 1 && step(0, -4) == 0)
        #expect(abs(step(0.5, 4) - 0.5625) < 0.0001 && abs(step(0.5, -4) - 0.4375) < 0.0001)
        // In between, the next stop in that direction.
        #expect(abs(step(0.52, 4) - 0.5625) < 0.0001 && abs(step(0.55, -4) - 0.5) < 0.0001)
        // What a monitor rounded away from a stop is still that stop.
        #expect(abs(step(0.56, 4) - 0.625) < 0.0001 && abs(step(0.5588, -4) - 0.5) < 0.0001)
        #expect(abs(step(0.5, 1) - 0.515625) < 0.0001, "a quarter step")
        #expect(abs(step(0.5, 12) - 0.6875) < 0.0001, "three presses at once")
        #expect(abs(step(0.5, 4, 10) - 0.6) < 0.0001 && abs(step(0.47, 4, 10) - 0.5) < 0.0001)
        #expect(step(0.5, 0) == 0.5)
    }
}

@MainActor
struct LevelKeyModuleTests {
    private let kit = DisplaysModuleTests()
    private typealias World = DisplaysModuleTests.World

    /// A context in which control of other apps is what `status` says.
    private func withKeys(
        _ status: LockedBox<PermissionStatus> = LockedBox(.allowed), _ body: @MainActor (ToolContext) async throws -> Void
    ) async rethrows {
        let defaults = UserDefaults(suiteName: scratchSuite("notchtune.tests.\(UUID().uuidString)"))!
        let probe = PermissionProbe(status: { $0 == .accessibility ? status.withLock { $0 } : .denied }, notifications: { .denied })
        try await body(ToolContext(store: ToolFeatureStore(defaults: defaults), permissions: PermissionCenter(probe: probe)))
    }

    @Test
    func theBrightnessKeysMoveTheDisplayUnderThePointer() async {
        await withKeys { context in
            let world = World([DisplaysModuleTests.panel, DisplaysModuleTests.monitor])
            let module = kit.make(context, world)
            module.start()
            #expect(module.hasKeys && world.takesOrdinaryKeys)
            // Until it knows there's something to move, macOS keeps the keys.
            #expect(!world.press(.brightnessUp) || module.hasScanned)
            await waitUntilTrue { world.gate?.keys == LevelKey.brightness }
            #expect(world.press(.brightnessUp))
            await waitUntilTrue { module.displays[0].level == 0.5625 }
            await waitUntilTrue { world.hardware.log.last == "set 1 56" && world.hardware.glided == [1] }
            #expect(context.gauge.isShown && context.gauge.reading?.kind == .brightness)
            world.pointer = 2
            #expect(world.press(.brightnessDown, [.maskAlternate, .maskShift]))
            await waitUntilTrue { context.gauge.reading?.display == 2 }
            #expect(world.ticks == 0, "brightness is silent")
            #expect(!world.press(.volumeUp), "no sound output known")
            module.stop()
            #expect(world.gate == nil && !module.hasKeys)
        }
    }

    @Test
    func theEndOfTheRangePushesBack() async {
        await withKeys { context in
            var bright = DisplaysModuleTests.panel
            bright.level = 1
            let world = World([bright])
            let module = kit.make(context, world)
            module.start()
            await waitUntilTrue { world.gate?.keys == LevelKey.brightness }
            world.press(.brightnessUp)
            await waitUntilTrue { context.gauge.push.count == 1 }
            #expect(context.gauge.push.isAtTop && context.gauge.reading?.level == 1)
            #expect(context.gauge.reading?.name == nil, "one display needs no name")
            module.stop()
        }
    }

    /// With nothing here to move, or nothing asked for, macOS keeps its keys.
    @Test
    func keysNothingCouldAnswerStayWithMacOS() async {
        await withKeys { context in
            let world = World([DisplayReading(id: 3, name: "LG TV", method: .unsupported)])
            let module = kit.make(context, world)
            module.start()
            await waitUntilTrue { module.hasScanned }
            #expect(module.hasKeys && !world.press(.brightnessUp))
            module.takesVolumeKeys = false
            #expect(module.hasKeys && world.gate != nil)
            module.takesBrightnessKeys = false
            #expect(!module.hasKeys && world.gate == nil)
            module.stop()
        }
    }

    @Test
    func theKeysWorkOnceTheyAreAllowed() async {
        let status = LockedBox(PermissionStatus.denied)
        await withKeys(status) { context in
            let world = World([DisplaysModuleTests.panel])
            let module = kit.make(context, world)
            module.start()
            #expect(!module.hasKeys && world.gate == nil)
            #expect(world.hardware.log.isEmpty, "nothing is read for keys it can't have")
            // For chosen apps only: better there than nowhere.
            status.withLock { $0 = .limited }
            world.returned.fire()
            #expect(module.hasKeys && world.starts == 1)
            // For every app now, which takes a new start.
            status.withLock { $0 = .allowed }
            world.returned.fire()
            #expect(module.hasKeys && world.starts == 2)
            world.returned.fire()
            #expect(world.starts == 2)
            // Taken away again.
            world.onKeysLost?()
            #expect(!module.hasKeys && world.gate == nil)
            module.stop()
            #expect(world.returned.count == 0)
        }
    }

    @Test
    func theVolumeKeysMoveTheMacsOutput() async {
        await withKeys { context in
            let world = World([DisplaysModuleTests.panel]), hardware = FakeAudioHardware()
            let hub = AudioHub(hardware: hardware)
            hub.levelHold = .milliseconds(1)
            let module = kit.make(context, world, audio: hub)
            module.start()
            await waitUntilTrue { world.gate?.keys == LevelKey.brightness.union([.volumeUp, .volumeDown, .mute]) }
            #expect(world.press(.volumeUp))
            await waitUntilTrue { hardware[\.volumes]["speakers"] == 0.625 }
            await waitUntilTrue { context.gauge.reading?.kind == .volume }
            #expect(context.gauge.reading?.level == 0.625 && context.gauge.reading?.name == nil && world.ticks == 1)
            #expect(world.press(.mute))
            await waitUntilTrue { hardware[\.mutes]["speakers"] == true && context.gauge.reading?.isMuted == true }
            // Moved in Control Center since: the next press starts from there.
            await waitUntilTrue { hub.state.outputLevel.isMuted == true }
            hardware.world.withLock { $0.volumes["speakers"] = 0.25; $0.mutes["speakers"] = false }
            world.uptime += 5
            #expect(world.press(.volumeDown))
            await waitUntilTrue { hardware[\.volumes]["speakers"] == 0.1875 }
            #expect(world.ticks == 2)
            module.stop()
            #expect(!hub.isWatching)
        }
    }

    /// macOS has no volume for speakers on the far end of a display cable.
    @Test
    func aMonitorsOwnSpeakersAreMovedOverItsCable() async {
        await withKeys { context in
            var monitor = DisplaysModuleTests.monitor
            monitor.volume = 0.5
            let world = World([DisplaysModuleTests.panel, monitor]), hardware = FakeAudioHardware()
            let output = AudioDevice(uid: "dell", object: 9, name: monitor.name, transport: .display)
            hardware.world.withLock { $0.outputs.append(output); $0.outputUID = "dell" }
            let module = kit.make(context, world, audio: AudioHub(hardware: hardware))
            module.start()
            await waitUntilTrue { world.gate?.keys.contains(.mute) == true }
            #expect(world.press(.volumeUp))
            await waitUntilTrue { world.hardware.log.last == "volume 2 56" }
            await waitUntilTrue { context.gauge.reading?.name == monitor.name }
            #expect(context.gauge.reading?.display == 2 && context.gauge.reading?.kind == .volume)
            #expect(world.press(.mute))
            await waitUntilTrue { world.hardware.log.last == "volume 2 0" }
            #expect(context.gauge.reading?.isOff == true)
            #expect(world.press(.mute))
            await waitUntilTrue { world.hardware.log.last == "volume 2 56" }
            module.stop()
        }
    }
}

@MainActor
struct NotchGaugeTests {
    private func reading(_ level: Double, name: String? = nil, display: UInt32? = nil) -> NotchGauge.Reading {
        NotchGauge.Reading(kind: .brightness, level: level, name: name, display: display)
    }

    @Test
    func showsOnceAndGoesByItself() async {
        let gauge = NotchGauge()
        gauge.linger = .milliseconds(60)
        var shown = 0, gone = 0
        gauge.onPresent = { _ in shown += 1 }
        gauge.onDismiss = { gone += 1 }
        gauge.show(reading(0.4))
        gauge.show(reading(0.5))
        #expect(gauge.isShown && gauge.reading?.level == 0.5 && shown == 1 && gone == 0)
        await waitUntilTrue { !gauge.isShown }
        #expect(gauge.reading != nil, "it's still sliding back")
        // A press while it does brings it back without starting over.
        gauge.show(reading(0.6))
        #expect(gauge.isShown && shown == 1)
        await waitUntilTrue { gone == 1 }
        #expect(gauge.reading == nil)
        gauge.show(reading(0.6))
        #expect(shown == 2)
        gauge.show(reading(0.6, display: 2))
        #expect(shown == 3, "another display")
        gauge.hide()
        #expect(gone == 2 && gauge.reading == nil && !gauge.isShown)
        gauge.hide()
        #expect(gone == 2)
    }

    @Test
    func aPressAtTheEndPushes() {
        let gauge = NotchGauge()
        gauge.show(reading(1))
        #expect(gauge.push.count == 0)
        gauge.show(reading(1), isAtLimit: true)
        #expect(gauge.push == NotchGauge.Push(count: 1, isAtTop: true))
        gauge.show(reading(0), isAtLimit: true)
        #expect(gauge.push == NotchGauge.Push(count: 2, isAtTop: false))
        gauge.hide()
    }

    @Test
    func growsFromWhateverIsAtTheTop() {
        let bare = NotchGaugeLayout(cutout: 200, closedHeight: 32, pill: 0, isNamed: false)
        #expect(bare.rest.width < 200 && bare.rest.height < 32, "nothing peeks out beside the cutout")
        #expect(bare.top == 32 && bare.grown == CGSize(width: 256, height: 68))
        let pill = NotchGaugeLayout(cutout: 200, closedHeight: 32, pill: 330, isNamed: true)
        #expect(pill.rest == CGSize(width: 330, height: 32) && pill.grown == CGSize(width: 330, height: 82))
        // A monitor with no notch, and none of ours on it.
        let plain = NotchGaugeLayout(cutout: 0, closedHeight: 32, pill: 0, isNamed: true)
        #expect(plain.top == 0 && plain.rest.height == 0 && plain.grown == CGSize(width: 256, height: 50))
        let wide = NotchGaugeLayout(cutout: 230, closedHeight: 38, pill: 0, isNamed: false)
        #expect(wide.grown.width == 286)
    }

    @Test
    func everySymbolExists() {
        for reading in [
            reading(0.5), NotchGauge.Reading(kind: .volume, level: 0.5), NotchGauge.Reading(kind: .volume, level: 0.5, isMuted: true),
            NotchGauge.Reading(kind: .volume, level: 0),
        ] {
            #expect(NSImage(systemSymbolName: reading.symbol, accessibilityDescription: nil) != nil)
        }
        #expect(NotchGauge.Reading(kind: .volume, level: 0).isOff && !reading(0).isOff)
        #expect(reading(0.5, name: "Dell").label == "Dell brightness")
    }

    @Test
    func renders() throws {
        func surface(_ reading: NotchGauge.Reading, cutout: CGFloat, pill: CGFloat) -> some View {
            let gauge = NotchGauge()
            gauge.linger = .seconds(60)
            gauge.show(reading)
            return NotchGaugeSurface(
                gauge: gauge, layout: NotchGaugeLayout(cutout: cutout, closedHeight: 32, pill: pill, isNamed: reading.name != nil),
                earRadius: 6, isGrown: true
            )
        }
        let all = VStack(spacing: 18) {
            surface(reading(0.62), cutout: 200, pill: 0)
            surface(reading(0.31, name: "DELL U2723QE"), cutout: 0, pill: 0)
            surface(NotchGauge.Reading(kind: .volume, level: 0.45), cutout: 200, pill: 320)
            surface(NotchGauge.Reading(kind: .volume, level: 0.45, isMuted: true), cutout: 200, pill: 0)
            NotchGaugeBar(reading: reading(0.8), isCompact: true).frame(width: 150).padding(6).background(.black)
        }
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity)
        .background(LinearGradient(colors: [.teal, .indigo], startPoint: .top, endPoint: .bottom))
        try renderToolView(all, name: "gauge", width: 400)
    }
}
