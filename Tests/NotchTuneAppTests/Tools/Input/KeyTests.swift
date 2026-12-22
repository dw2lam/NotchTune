import AppKit
import Carbon.HIToolbox
import Foundation
import Testing
@testable import NotchTuneApp

private let ms: UInt64 = 1_000_000

struct KeyDebounceTests {
    private func drops(_ debounce: inout KeyDebounce, _ key: UInt16, _ down: Bool, _ time: UInt64, isRepeat: Bool = false,
                       _ options: KeyDebounce.Options = .init()) -> Bool {
        debounce.drops(key, isDown: down, isRepeat: isRepeat, at: time * ms, options)
    }

    @Test
    func anEchoIsDroppedAndTypingIsNot() {
        var debounce = KeyDebounce()
        #expect(!drops(&debounce, 14, true, 100))
        #expect(!drops(&debounce, 14, false, 160))
        #expect(drops(&debounce, 14, true, 170))
        // Its release goes through all the same.
        #expect(!drops(&debounce, 14, false, 180))
        // The same letter twice, at the speed of a finger.
        #expect(!drops(&debounce, 14, true, 260))
        #expect(!drops(&debounce, 14, false, 300))
        #expect(!drops(&debounce, 14, true, 340))
    }

    @Test
    func anotherKeyInBetweenMeansItWasMeant() {
        var debounce = KeyDebounce()
        #expect(!drops(&debounce, 14, true, 100))
        #expect(!drops(&debounce, 14, false, 150))
        #expect(!drops(&debounce, 15, true, 155))
        #expect(!drops(&debounce, 14, true, 160))
    }

    @Test
    func holdingRepeatsAndKeysWithTheirOwnTime() {
        var debounce = KeyDebounce()
        let options = KeyDebounce.Options(window: 20, keyWindows: [14: 0, 15: 100])
        #expect(!drops(&debounce, 13, true, 100))
        for time: UInt64 in 101...110 { #expect(!drops(&debounce, 13, true, time, isRepeat: true)) }
        #expect(!drops(&debounce, 14, true, 200, options))
        #expect(!drops(&debounce, 14, false, 201, options))
        #expect(!drops(&debounce, 14, true, 202, options))
        #expect(!drops(&debounce, 15, true, 300, options))
        #expect(!drops(&debounce, 15, false, 350, options))
        #expect(drops(&debounce, 15, true, 440, options))
        #expect(!drops(&debounce, 15, true, 460, options))
    }

    @Test
    func aLostReleaseNeverMakesADeadKey() {
        var debounce = KeyDebounce()
        #expect(!drops(&debounce, 14, true, 100))
        #expect(!drops(&debounce, 14, true, 200))
        #expect(!drops(&debounce, 14, true, 100))
        #expect(!drops(&debounce, 14, true, 9_000))
        #expect(!drops(&debounce, 400, true, 9_001))
    }

    @Test
    func perKeyTimesAreSavedAsText() {
        #expect(KeyDebounce.Options.decode("14:0,15:100") == [14: 0, 15: 100])
        #expect(KeyDebounce.Options.decode("14:9999,x:5,300:5,15,16:30:2,17:-4") == [:])
        #expect(KeyDebounce.Options.encode([15: 100, 14: 0]) == "14:0,15:100")
    }

    /// No release is ever dropped, and no key is dropped twice running
    /// outside its window.
    @Test
    func releasesAlwaysPass() {
        var random = InputTestRandom(seed: 7)
        var debounce = KeyDebounce()
        var time: UInt64 = 0
        for _ in 0..<20_000 {
            time += random.next() % 60
            let isDown = random.next() % 2 == 0
            let dropped = drops(&debounce, UInt16(random.next() % 4), isDown, time, isRepeat: random.next() % 5 == 0)
            if !isDown { #expect(!dropped) }
        }
    }
}

struct SuperKeyStateTests {
    private func down(_ time: UInt64, isRepeat: Bool = false, held: Bool = false) -> SuperKey.Event {
        .down(isRepeat: isRepeat, hasModifiers: held, time: time * ms)
    }
    private func up(_ time: UInt64) -> SuperKey.Event { .up(time: time * ms) }

    @Test
    func aTapAHoldAndACombination() {
        var state = SuperKey.State()
        #expect(state.handle(down(0), isArmed: true) == .swallow)
        #expect(state.handle(up(120), isArmed: true) == .tap)
        #expect(state.handle(down(1_000), isArmed: true) == .swallow)
        #expect(state.handle(up(1_600), isArmed: true) == .swallow)
        #expect(state.handle(down(2_000), isArmed: true) == .swallow)
        #expect(state.handle(.other, isArmed: true) == .addModifiers)
        #expect(state.handle(up(2_100), isArmed: true) == .swallow)
        #expect(state.handle(.other, isArmed: true) == .pass)
    }

    @Test
    func anotherModifierMeansItWasNoTap() {
        var state = SuperKey.State()
        _ = state.handle(down(0), isArmed: true)
        #expect(state.handle(.modifier, isArmed: true) == .pass)
        #expect(state.handle(up(100), isArmed: true) == .swallow)
        _ = state.handle(down(200, held: true), isArmed: true)
        #expect(state.handle(up(300), isArmed: true) == .swallow)
    }

    @Test
    func aPressFromBeforeStaysWithItsApp() {
        var state = SuperKey.State()
        #expect(state.handle(down(0), isArmed: false) == .pass)
        #expect(state.handle(down(500, isRepeat: true), isArmed: true) == .pass)
        #expect(state.handle(.other, isArmed: true) == .pass)
        #expect(state.handle(up(600), isArmed: true) == .pass)
        #expect(state.handle(down(700), isArmed: true) == .swallow)
        // Disarmed in between: a stray release hurts nobody.
        #expect(state.handle(up(710), isArmed: false) == .pass)
        #expect(!state.isHeld)
    }

    @Test
    func aRepeatAloneIsNotAPress() {
        var state = SuperKey.State()
        #expect(state.handle(down(0, isRepeat: true), isArmed: true) == .swallow)
        #expect(!state.isHeld)
        #expect(state.handle(.other, isArmed: true) == .pass)
    }

    @Test
    func anUnmappedKeyIsNeverDead() {
        var state = SuperKey.State()
        #expect(state.handle(.unmapped, isArmed: true) == .requestMapping)
        #expect(state.handle(.unmapped, isArmed: false) == .pass)
    }

    @Test
    func modifiersReadAndFallBack() {
        #expect(SuperKey.modifiers("control+command") == [.maskControl, .maskCommand])
        #expect(SuperKey.modifiers(nil) == SuperKey.allModifiers)
        #expect(SuperKey.modifiers("shift") == SuperKey.allModifiers)
        #expect(SuperKey.modifiers("control+banana") == SuperKey.allModifiers)
        #expect(SuperKey.modifiers("") == SuperKey.allModifiers)
        #expect(SuperKey.string([.maskCommand, .maskControl]) == "control+command")
        #expect(SuperKey.symbols(SuperKey.allModifiers) == "⌃⌥⇧⌘")
    }
}

struct KeyEngineTests {
    private final class Log: @unchecked Sendable {
        var taps: [SuperKey.TapAction] = []
        var requests = 0
        var watches: [@Sendable () -> Void] = []
    }

    private let fake = FakeInputSystem()
    private let log = Log()
    private let f18 = SuperKey.triggerKeyCode

    private func engine(_ config: KeyConfig, armed: Bool = true) -> KeyEngine {
        let log = log
        let engine = KeyEngine(
            system: fake.system,
            actions: .init(tap: { log.taps.append($0) }, requestMapping: { log.requests += 1 }),
            after: { _, work in log.watches.append(work) })
        engine.update(config)
        engine.arm(armed)
        return engine
    }

    private func key(_ engine: KeyEngine, _ code: CGKeyCode, _ down: Bool, _ time: UInt64, flags: CGEventFlags = []) -> CGEvent? {
        engine.handle(down ? .keyDown : .keyUp, inputKeyEvent(code, down: down, flags: flags, time: time * ms))
    }

    @Test
    func heldItAddsItsModifiersAndNothingElse() {
        let engine = engine(KeyConfig(superKey: .init(modifiers: [.maskControl, .maskCommand])))
        #expect(key(engine, f18, true, 1) == nil)
        #expect(engine.isSuperKeyHeld)
        let k = key(engine, CGKeyCode(kVK_ANSI_K), true, 50)
        #expect(k?.flags.isSuperset(of: [.maskControl, .maskCommand]) == true)
        #expect(k?.flags.contains(.maskAlternate) == false)
        #expect(key(engine, CGKeyCode(kVK_ANSI_K), false, 60) != nil)
        #expect(key(engine, f18, false, 100) == nil)
        #expect(key(engine, CGKeyCode(kVK_ANSI_K), true, 200)?.flags == [])
        #expect(log.taps.isEmpty && fake.posted.isEmpty)
    }

    @Test
    func tappedItDoesItsOwnThing() {
        let engine = engine(KeyConfig(superKey: .init(tapAction: .escape)))
        _ = key(engine, f18, true, 1)
        #expect(key(engine, f18, false, 90) == nil)
        #expect(log.taps == [.escape])
        _ = key(engine, f18, true, 200)
        #expect(engine.flagsForClick() == SuperKey.allModifiers)
        _ = key(engine, f18, false, 250)
        #expect(log.taps == [.escape])
        #expect(engine.flagsForClick() == nil)
    }

    @Test
    func unarmedARealF18IsJustF18() {
        let engine = engine(KeyConfig(superKey: .init()), armed: false)
        #expect(key(engine, f18, true, 1) != nil)
        #expect(key(engine, f18, false, 2) != nil)
        #expect(engine.flagsForClick() == nil)
    }

    @Test
    func aRawKeyPassesAndAsksForMapping() {
        let engine = engine(KeyConfig(superKey: .init()))
        let caps = inputKeyEvent(CGKeyCode(kVK_CapsLock), down: true, time: 1)
        #expect(engine.handle(.flagsChanged, caps) === caps)
        #expect(log.requests == 1)
        let shift = inputKeyEvent(CGKeyCode(kVK_Shift), down: true, time: 1)
        #expect(engine.handle(.flagsChanged, shift) === shift)
        #expect(log.requests == 1)
    }

    @Test
    func aHoldWhoseReleaseWasMissedIsForgotten() {
        let engine = engine(KeyConfig(superKey: .init()))
        fake.keysDown = [f18]
        _ = key(engine, f18, true, 1)
        #expect(log.watches.count == 1)
        log.watches.removeFirst()()
        #expect(engine.isSuperKeyHeld)
        #expect(log.watches.count == 1)
        fake.keysDown = []
        log.watches.removeFirst()()
        #expect(!engine.isSuperKeyHeld)
        #expect(log.watches.isEmpty)
        #expect(key(engine, CGKeyCode(kVK_ANSI_K), true, 9_000)?.flags == [])
    }

    @Test
    func aPasswordFieldEndsAHold() {
        let engine = engine(KeyConfig(superKey: .init()))
        fake.keysDown = [f18]
        _ = key(engine, f18, true, 1)
        fake.isSecureInputOn = true
        log.watches.removeFirst()()
        #expect(!engine.isSuperKeyHeld)
    }

    @Test
    func anOldCheckNeverEndsANewPress() {
        let engine = engine(KeyConfig(superKey: .init()))
        _ = key(engine, f18, true, 1)
        _ = key(engine, f18, false, 2)
        _ = key(engine, f18, true, 3)
        log.watches.removeFirst()()
        #expect(engine.isSuperKeyHeld)
    }

    @Test
    func resetDisarmAndChangingTheKeyLetGo() {
        let engine = engine(KeyConfig(superKey: .init()))
        for letGo in [{ engine.reset() }, { engine.arm(false); engine.arm(true) },
                      { engine.update(KeyConfig(superKey: .init(source: .rightCommand))) }] {
            _ = key(engine, f18, true, 1)
            #expect(engine.isSuperKeyHeld)
            letGo()
            #expect(!engine.isSuperKeyHeld)
            _ = key(engine, f18, false, 2)
        }
    }

    @Test
    func bothFeaturesShareTheTap() {
        let engine = engine(KeyConfig(debounce: .init(window: 20), superKey: .init(tapAction: .escape)))
        let e = CGKeyCode(kVK_ANSI_E)
        #expect(key(engine, e, true, 100) != nil)
        #expect(key(engine, e, false, 150) != nil)
        #expect(key(engine, e, true, 160) == nil)
        #expect(key(engine, e, false, 165) != nil)
        // The super key itself isn't filtered: a lost release would show.
        _ = key(engine, f18, true, 200)
        _ = key(engine, f18, false, 210)
        _ = key(engine, f18, true, 215)
        #expect(engine.isSuperKeyHeld)
    }

    @Test
    func pressedKeysCarryTheFlagsAFingerWould() {
        #expect(KeyPress.flags(ToolShortcut(keyCode: UInt16(kVK_ANSI_K), modifiers: [.command, .shift])) == [.maskCommand, .maskShift])
        #expect(KeyPress.flags(ToolShortcut(keyCode: UInt16(kVK_LeftArrow), modifiers: .control))
            == [.maskControl, .maskSecondaryFn, .maskNumericPad])
        #expect(KeyPress.flags(ToolShortcut(keyCode: UInt16(kVK_F5), modifiers: [])) == .maskSecondaryFn)
        KeyPress.post(ToolShortcut(keyCode: UInt16(kVK_ANSI_K), modifiers: .command), fake.system)
        #expect(fake.posted.map(\.event.type) == [.keyDown, .keyUp])
        #expect(fake.posted.allSatisfy { $0.event.flags == .maskCommand && $0.target == .hardware })
    }
}

@MainActor
struct KeyMapperTests {
    private let caps = KeyMapping.superKey(.capsLock)
    private let users = KeyMapping(source: 0x7_0000_0064, destination: 0x7_0000_0035)

    private func mapper(_ keyboards: FakeKeyboards, _ defaults: UserDefaults, boot: String = "one") -> KeyMapper {
        KeyMapper(hid: keyboards, defaults: defaults, boot: boot)
    }

    @Test
    func mapsEveryKeyboardAndPutsItBack() throws {
        withScratchDefaults { defaults in
            let keyboards = FakeKeyboards([1: [], 2: [users]])
            keyboards.isCapsLockLit = true
            let mapper = mapper(keyboards, defaults)
            #expect(mapper.apply(.capsLock) == .mapped)
            #expect(keyboards.contents == [1: [caps], 2: [caps, users]])
            #expect(!keyboards.isCapsLockLit)
            let writes = keyboards.writes
            #expect(mapper.apply(.capsLock) == .mapped)
            #expect(keyboards.writes == writes)
            #expect(mapper.clear())
            #expect(keyboards.contents == [1: [], 2: [users]])
            #expect(defaults.object(forKey: KeyMapper.journalKey) == nil)
        }
    }

    @Test
    func theNextStartUndoesACrash() throws {
        withScratchDefaults { defaults in
            let keyboards = FakeKeyboards([1: [users], 2: []])
            #expect(mapper(keyboards, defaults).apply(.rightCommand) == .mapped)
            // The app is gone without a word; a new one starts.
            #expect(mapper(keyboards, defaults).clear())
            #expect(keyboards.contents == [1: [users], 2: []])
            // Or starts with another key chosen.
            #expect(mapper(keyboards, defaults).apply(.rightCommand) == .mapped)
            #expect(mapper(keyboards, defaults).apply(.capsLock) == .mapped)
            #expect(keyboards.contents == [1: [caps, users], 2: [caps]])
        }
    }

    /// Whichever write it dies at, what it was about to change is on record.
    @Test
    func everyWriteIsWrittenDownFirst() throws {
        withScratchDefaults { defaults in
            let keyboards = FakeKeyboards([1: [], 2: []])
            var recorded: [Int] = []
            keyboards.beforeWrite = {
                let journal = defaults.data(forKey: KeyMapper.journalKey).flatMap { try? JSONDecoder().decode(KeyMapper.Journal.self, from: $0) }
                recorded.append(journal?.keyboards.count ?? 0)
            }
            _ = mapper(keyboards, defaults).apply(.capsLock)
            #expect(recorded == [1, 2])
        }
    }

    @Test
    func aKeyTheUserMappedIsLeftAlone() throws {
        withScratchDefaults { defaults in
            let theirs = KeyMapping(source: caps.source, destination: 0x7_0000_0029)
            for table in [[theirs], [caps]] {
                let before: [UInt64: [KeyMapping]?] = [1: [], 2: table]
                let keyboards = FakeKeyboards(before)
                #expect(mapper(keyboards, defaults).apply(.capsLock) == .conflict)
                #expect(keyboards.contents == before)
                #expect(keyboards.writes == 0)
            }
            // One that arrives later with such a mapping ends ours.
            let keyboards = FakeKeyboards([1: []])
            let mapper = mapper(keyboards, defaults)
            #expect(mapper.apply(.capsLock) == .mapped)
            keyboards.contents[2] = .some([theirs])
            #expect(mapper.apply(.capsLock) == .conflict)
            #expect(keyboards.contents == [1: [], 2: [theirs]])
        }
    }

    @Test
    func aMappingTheUserMadeMeanwhileSurvives() throws {
        withScratchDefaults { defaults in
            let keyboards = FakeKeyboards([1: []])
            let mapper = mapper(keyboards, defaults)
            _ = mapper.apply(.capsLock)
            keyboards.contents[1] = .some([caps, users])
            #expect(mapper.clear())
            #expect(keyboards.contents == [1: [users]])
        }
    }

    @Test
    func refusalsLeaveNothingHalfDone() throws {
        withScratchDefaults { defaults in
            for spoil in [{ (k: FakeKeyboards) in k.refuses = [2] }, { $0.ignores = [2] }, { $0.contents[2] = .some(nil) }] {
                let keyboards = FakeKeyboards([1: [users], 2: []])
                spoil(keyboards)
                #expect(mapper(keyboards, defaults).apply(.capsLock) == .refused)
                #expect(keyboards.contents[1] == .some([users]))
            }
            let keyboards = FakeKeyboards([:])
            #expect(mapper(keyboards, defaults).apply(.capsLock) == .noKeyboard)
            keyboards.canList = false
            #expect(mapper(keyboards, defaults).apply(.capsLock) == .refused)
        }
    }

    @Test
    func whatCouldntBeUndoneIsTriedAgain() throws {
        withScratchDefaults { defaults in
            let keyboards = FakeKeyboards([1: []])
            let mapper = mapper(keyboards, defaults)
            _ = mapper.apply(.capsLock)
            keyboards.refuses = [1]
            #expect(!mapper.clear())
            keyboards.refuses = []
            #expect(mapper.clear())
            #expect(keyboards.contents == [1: []])
        }
    }

    @Test
    func aRestartedMacHasNothingToUndo() throws {
        withScratchDefaults { defaults in
            _ = mapper(FakeKeyboards([1: []]), defaults).apply(.capsLock)
            // The same number is another keyboard now, with a mapping of the user's.
            let keyboards = FakeKeyboards([1: [caps]])
            #expect(mapper(keyboards, defaults, boot: "two").clear())
            #expect(keyboards.contents == [1: [caps]])
            #expect(defaults.object(forKey: KeyMapper.journalKey) == nil)
            defaults.set(Data([1, 2, 3]), forKey: KeyMapper.journalKey)
            #expect(mapper(keyboards, defaults).clear())
            #expect(defaults.object(forKey: KeyMapper.journalKey) == nil)
        }
    }

    @Test
    func tablesAreReadAsMacOSWritesThem() {
        #expect(KeyMapping.table(nil) == [])
        #expect(KeyMapping.table(KeyMapping.property([caps, users])) == [caps, users])
        #expect(KeyMapping.table("rubbish") == nil)
        #expect(KeyMapping.table([["HIDKeyboardModifierMappingSrc": 1]]) == nil)
    }
}

@MainActor
struct PointerAccelerationTests {
    private let linear = PointerAcceleration.linearKey
    private func mouse(_ value: Int64) -> Mouse { Mouse(curve: nil, values: [linear: PointerValue(raw: value, isBoolean: true)]) }

    @Test
    func turnsItOffAndPutsItBack() throws {
        withScratchDefaults { defaults in
            let old = Mouse(curve: "HIDMouseAcceleration", values: ["HIDMouseAcceleration": PointerValue(raw: 45_056)])
            let before = [1: mouse(0), 2: mouse(1), 3: old, 4: Mouse(curve: nil, values: [:])]
            let mice = FakeMice(Dictionary(uniqueKeysWithValues: before.map { (UInt64($0.key), $0.value) }))
            let started = mice.contents
            let acceleration = PointerAcceleration(hid: mice, defaults: defaults, boot: "one")
            acceleration.apply()
            #expect(mice.contents[1]?.values[linear] == PointerValue(raw: 1, isBoolean: true))
            #expect(mice.contents[3]?.values["HIDMouseAcceleration"] == PointerValue(raw: -1))
            #expect(mice.writes == 2)
            acceleration.apply()
            #expect(mice.writes == 2)
            #expect(acceleration.restore())
            #expect(mice.contents == started)
            #expect(defaults.object(forKey: PointerAcceleration.journalKey) == nil)
        }
    }

    @Test
    func aCrashIsRepairedAndTheFirstValueKept() throws {
        withScratchDefaults { defaults in
            let mice = FakeMice([1: mouse(0)])
            var wasRecorded = false
            mice.beforeWrite = { wasRecorded = defaults.object(forKey: PointerAcceleration.journalKey) != nil }
            PointerAcceleration(hid: mice, defaults: defaults, boot: "one").apply()
            #expect(wasRecorded)
            // A new run applies again before anything is restored.
            let next = PointerAcceleration(hid: mice, defaults: defaults, boot: "one")
            next.apply()
            #expect(next.restore())
            #expect(mice.contents == [1: mouse(0)])
        }
    }

    @Test
    func aValueTheUserChangedSinceStays() throws {
        withScratchDefaults { defaults in
            let mice = FakeMice([1: Mouse(curve: nil, values: ["HIDPointerAcceleration": PointerValue(raw: 100)])])
            let acceleration = PointerAcceleration(hid: mice, defaults: defaults, boot: "one")
            acceleration.apply()
            mice.contents[1]?.values["HIDPointerAcceleration"] = PointerValue(raw: 200)
            #expect(acceleration.restore())
            #expect(mice.contents[1]?.values["HIDPointerAcceleration"] == PointerValue(raw: 200))
        }
    }

    @Test
    func anotherStartOfTheMacOrAnUnpluggedMouse() throws {
        withScratchDefaults { defaults in
            let mice = FakeMice([1: mouse(0)])
            PointerAcceleration(hid: mice, defaults: defaults, boot: "one").apply()
            let writes = mice.writes
            #expect(PointerAcceleration(hid: mice, defaults: defaults, boot: "two").restore())
            #expect(mice.writes == writes)
            let acceleration = PointerAcceleration(hid: mice, defaults: defaults, boot: "two")
            mice.contents = [5: mouse(0)]
            acceleration.apply()
            mice.contents = [:]
            #expect(acceleration.restore())
        }
    }
}
