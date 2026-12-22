import AppKit
import Foundation
import Testing
@testable import NotchTuneApp

private let ms: UInt64 = 1_000_000

struct ClickFilterTests {
    private let window = 25 * ms

    @Test
    func aSecondPressTooSoonTakesItsReleaseWithIt() {
        var filter = ClickFilter()
        func drops(_ phase: PressPhase, _ time: UInt64) -> Bool { filter.drops(phase, 0, at: time * ms, window: window) { false } }
        #expect(!drops(.down, 100))
        #expect(!drops(.up, 180))
        #expect(drops(.down, 190))
        #expect(drops(.drag, 195))
        #expect(drops(.up, 200))
        #expect(!drops(.down, 300))
        #expect(!drops(.up, 350))
        // A real double click.
        #expect(!drops(.down, 420))
        #expect(!drops(.up, 480))
    }

    @Test
    func chatterWithinAPressAndALostRelease() {
        var filter = ClickFilter()
        #expect(!filter.drops(.down, 0, at: 100 * ms, window: window) { false })
        #expect(filter.drops(.down, 0, at: 105 * ms, window: window) { false })
        #expect(!filter.drops(.up, 0, at: 200 * ms, window: window) { false })
        // This press's release never comes; the button must not go dead.
        #expect(!filter.drops(.down, 0, at: 400 * ms, window: window) { false })
        #expect(!filter.drops(.down, 0, at: 900 * ms, window: window) { false })
    }

    @Test
    func excusedOtherButtonsAndStrayReleases() {
        var filter = ClickFilter()
        #expect(!filter.drops(.up, 1, at: 1 * ms, window: window) { false })
        #expect(!filter.drops(.down, 3, at: 1 * ms, window: window) { false })
        #expect(!filter.drops(.down, 0, at: 10 * ms, window: window) { false })
        #expect(!filter.drops(.up, 0, at: 20 * ms, window: window) { false })
        #expect(!filter.drops(.down, 0, at: 21 * ms, window: window) { true })
    }
}

struct DesktopDragTests {
    @Test
    func sidewaysStepsThroughSpaces() {
        var drag = DesktopDrag(from: .zero)
        #expect(drag.move(to: CGPoint(x: 100, y: 0), at: 0) == nil)
        #expect(!drag.hasFired)
        #expect(drag.move(to: CGPoint(x: 230, y: 0), at: 0.1) == .spaceRight)
        // The slide of the last one is still running.
        #expect(drag.move(to: CGPoint(x: 470, y: 0), at: 0.2) == nil)
        #expect(drag.move(to: CGPoint(x: 471, y: 0), at: 0.6) == .spaceRight)
        #expect(drag.move(to: CGPoint(x: 0, y: 0), at: 1.2) == .spaceLeft)
    }

    @Test
    func upAndDownFireOnceAndKeepThePress() {
        var drag = DesktopDrag(from: .zero)
        #expect(drag.move(to: CGPoint(x: 10, y: -160), at: 0) == .missionControl)
        #expect(drag.move(to: CGPoint(x: 900, y: -900), at: 2) == nil)
        var down = DesktopDrag(from: .zero)
        #expect(down.move(to: CGPoint(x: 0, y: 160), at: 0) == .appWindows)
    }

    @Test
    func rubbishPointsAndFollowing() {
        var drag = DesktopDrag(from: .zero)
        #expect(drag.move(to: CGPoint(x: CGFloat.nan, y: 0), at: 0) == nil)
        #expect(DesktopDrag.action(.spaceLeft, movesDesktop: true) == .spaceRight)
        #expect(DesktopDrag.action(.missionControl, movesDesktop: true) == .missionControl)
        #expect(DesktopShortcuts.flags(0x840000) == [.maskControl, .maskSecondaryFn])
    }
}

struct ButtonMachineTests {
    private let shortcut = ToolShortcut(keyCode: 0, modifiers: .command)
    private func event(_ phase: PressPhase, _ button: Int64, _ time: UInt64, _ point: CGPoint = .zero) -> ButtonMachine.Event {
        .init(phase: phase, button: button, point: point, time: time * ms)
    }

    @Test
    func aShortcutOwnsItsWholePress() {
        var machine = ButtonMachine()
        let config = ButtonConfig(shortcuts: [3: shortcut], sideButtons: true)
        #expect(machine.handle(event(.down, 3, 1), config, .init()) == .shortcut(shortcut))
        #expect(machine.isBusy)
        #expect(machine.handle(event(.drag, 3, 2), config, .init()) == .swallow)
        #expect(machine.handle(event(.up, 3, 3), config, .init()) == .swallow)
        #expect(!machine.isBusy)
        #expect(machine.handle(event(.down, 4, 4), config, .init()) == .navigate(.forward))
    }

    @Test
    func turnedOffInTheMiddleOfAPressItsReleaseStillBelongsToIt() {
        var machine = ButtonMachine()
        let config = ButtonConfig(shortcuts: [3: shortcut])
        _ = machine.handle(event(.down, 3, 1), config, .init())
        #expect(machine.handle(event(.up, 3, 2), ButtonConfig(), .init()) == .swallow)
        // And one that went through while off keeps its release.
        #expect(machine.handle(event(.down, 3, 3), ButtonConfig(), .init()) == .pass)
        #expect(machine.handle(event(.up, 3, 4), config, .init()) == .pass)
    }

    @Test
    func aDragButtonThatNeverDraggedIsAClick() {
        var machine = ButtonMachine()
        let config = ButtonConfig(dragButton: 2)
        #expect(machine.handle(event(.down, 2, 1), config, .init()) == .hold)
        #expect(machine.handle(event(.drag, 2, 2, CGPoint(x: 5, y: 0)), config, .init()) == .swallow)
        #expect(machine.handle(event(.up, 2, 3), config, .init()) == .release)
        #expect(machine.handle(event(.down, 2, 4), config, .init()) == .hold)
        #expect(machine.handle(event(.drag, 2, 5, CGPoint(x: -230, y: 0)), config, .init()) == .drag(.spaceLeft))
        #expect(machine.handle(event(.up, 2, 6), config, .init()) == .swallow)
    }

    private func three(_ config: ButtonConfig = ButtonConfig(middleClick: true)) -> (ButtonConfig, ButtonMachine.Surroundings) {
        (config, .init(fingers: { .init(count: 3, age: 0.01, settled: 0.1) }))
    }

    @Test
    func threeFingersMakeAWholeMiddleClick() {
        var machine = ButtonMachine()
        let (config, around) = three()
        #expect(machine.handle(event(.down, 0, 1_000), config, around) == .middle)
        #expect(machine.handle(event(.drag, 0, 1_010), config, .init()) == .middle)
        // The trackpad's echo, whole.
        #expect(machine.handle(event(.down, 1, 1_020), config, around) == .swallow)
        #expect(machine.handle(event(.up, 1, 1_030), config, around) == .swallow)
        #expect(machine.handle(event(.up, 0, 1_050), config, .init()) == .middle)
        #expect(machine.handle(event(.down, 0, 1_100), config, around) == .swallow)
        #expect(machine.handle(event(.up, 0, 1_110), config, around) == .swallow)
        #expect(machine.handle(event(.down, 0, 2_000), config, around) == .middle)
    }

    @Test
    func aMiddlePressWhoseReleaseWentMissingIsReleased() {
        var machine = ButtonMachine()
        let (config, around) = three()
        #expect(machine.handle(event(.down, 0, 1_000), config, around) == .middle)
        #expect(machine.takeLostMiddle() == false)
        #expect(machine.handle(event(.down, 0, 12_000), config, .init()) == .pass)
        #expect(machine.takeLostMiddle() == true)
        #expect(machine.takeLostMiddle() == false)
        #expect(machine.handle(event(.up, 0, 12_050), config, .init()) == .pass)
        #expect(machine.interrupted(at: 13_000 * ms, isDown: { _ in true }) == false)
    }

    @Test
    func anInterruptionLetsGo() {
        var machine = ButtonMachine()
        let config = ButtonConfig(middleClick: true, shortcuts: [3: shortcut], dragButton: 4)
        _ = machine.handle(event(.down, 0, 1), config, three().1)
        _ = machine.handle(event(.down, 3, 2), config, .init())
        _ = machine.handle(event(.down, 4, 3), config, .init())
        #expect(machine.interrupted(at: 5 * ms, isDown: { $0 == 4 }) == true)
        // 3 was let go unseen, 4 is still down and was never delivered.
        #expect(machine.handle(event(.up, 3, 6), config, .init()) == .pass)
        #expect(machine.handle(event(.drag, 4, 7, CGPoint(x: 900, y: 0)), config, .init()) == .swallow)
        #expect(machine.handle(event(.up, 4, 8), config, .init()) == .swallow)
        #expect(machine.handle(event(.up, 0, 9), config, .init()) == .pass)
    }

    @Test
    func leftAloneAndNoWayBack() {
        var machine = ButtonMachine()
        let config = ButtonConfig(shortcuts: [5: shortcut], sideButtons: true)
        let alone = ButtonMachine.Surroundings(isLeftAlone: { true })
        #expect(machine.handle(event(.down, 5, 1), config, alone) == .pass)
        #expect(machine.handle(event(.up, 5, 2), config, .init()) == .pass)
        #expect(machine.handle(event(.down, 3, 3), config, .init(canNavigate: { false })) == .pass)
        #expect(machine.handle(event(.down, 2, 4), config, .init()) == .pass)
    }

    /// Whatever is pressed, let go, switched on or off or missed, an app sees
    /// every release of every press it saw, and never half a press of ours.
    @Test
    func noSequenceEverLeavesAButtonDown() {
        var random = InputTestRandom(seed: 0x5EED)
        for _ in 0..<400 {
            var machine = ButtonMachine()
            var config = ButtonConfig()
            var physical: Set<Int64> = []
            /// Down in the app's eyes: its own button, or the middle one.
            var seen: [Int64: Int64] = [:]
            var time: UInt64 = 1_000
            func check(_ verdict: ButtonMachine.Verdict, _ phase: PressPhase, _ button: Int64) {
                if machine.takeLostMiddle() { for (key, value) in seen where value == 2 && key <= 1 { seen[key] = nil } }
                switch (phase, verdict) {
                case (.down, .pass): seen[button] = button
                case (.down, .middle): seen[button] = 2
                case (.up, .pass):
                    #expect(seen[button] == nil || seen[button] == button, "released as another button")
                    seen[button] = nil
                case (.up, .middle):
                    #expect(seen[button] == 2)
                    seen[button] = nil
                case (.up, .release): #expect(seen[button] == nil)
                case (.up, _): #expect(seen[button] == nil, "swallowed a release the app needs")
                default: break
                }
            }
            for _ in 0..<60 {
                time += random.next() % 400
                switch random.next() % 12 {
                case 0:
                    config = ButtonConfig(
                        clickWindow: random.next() % 2 == 0 ? 25 * ms : nil, middleClick: random.next() % 2 == 0,
                        shortcuts: random.next() % 2 == 0 ? [3: shortcut] : [:], dragButton: random.next() % 2 == 0 ? 2 : nil,
                        sideButtons: random.next() % 2 == 0, isCapturing: random.next() % 6 == 0)
                case 1:
                    if machine.interrupted(at: time * ms, isDown: { physical.contains($0) }) {
                        for (key, value) in seen where value == 2 && key <= 1 { seen[key] = nil }
                    }
                default:
                    let button = Int64(random.next() % 5)
                    let phase: PressPhase
                    if physical.contains(button) { phase = random.next() % 2 == 0 ? .up : .drag } else { phase = .down }
                    let fingers = random.next() % 2 == 0 ? 3 : 1
                    let isAlone = random.next() % 5 == 0
                    let verdict = machine.handle(
                        event(phase, button, time, CGPoint(x: Double(random.next() % 900), y: 0)), config,
                        .init(isLeftAlone: { isAlone }, fingers: { .init(count: fingers, age: 0, settled: 1) }))
                    if phase == .down { physical.insert(button) }
                    if phase == .up { physical.remove(button) }
                    check(verdict, phase, button)
                }
            }
            for button in physical {
                time += 5_000
                check(machine.handle(event(.up, button, time), config, .init()), .up, button)
            }
            #expect(seen.isEmpty)
            #expect(!machine.isBusy)
        }
    }
}

struct InputTestRandom {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

struct ButtonEngineTests {
    private final class Log: @unchecked Sendable {
        var shortcuts: [ToolShortcut] = []
        var drags: [DesktopDrag.Action] = []
        var navigations: [NavigationPress] = []
        var captured: [Int64] = []
        var idles = 0
        var superFlags: CGEventFlags?
        var fingers = MiddleClick.Fingers()
    }

    private let fake = FakeInputSystem()
    private let log = Log()

    private func engine(_ config: ButtonConfig, leaveAlone: Set<pid_t> = [], navigates: pid_t? = nil) -> ButtonEngine {
        let log = log
        let engine = ButtonEngine(
            system: fake.system,
            actions: .init(press: { log.shortcuts.append($0) }, drag: { log.drags.append($0) },
                           navigate: { log.navigations.append($0) }, capture: { log.captured.append($0) },
                           becameIdle: { log.idles += 1 }),
            superKeyFlags: { log.superFlags }, fingers: { log.fingers })
        engine.update(config, leaveAlone: leaveAlone, navigates: navigates)
        return engine
    }

    private func send(_ engine: ButtonEngine, _ type: CGEventType, _ button: Int64, x: CGFloat = 10, _ time: UInt64) -> [CGEvent] {
        var ahead: [CGEvent] = []
        let result = engine.handle(type, inputButtonEvent(type, button, at: CGPoint(x: x, y: 10), time: time * ms)) { ahead.append($0) }
        return ahead + (result.map { [$0] } ?? [])
    }

    @Test
    func aClickOfTheDragButtonIsPutBackInOrder() {
        let engine = engine(ButtonConfig(dragButton: 3))
        #expect(send(engine, .otherMouseDown, 3, 1).isEmpty)
        #expect(send(engine, .otherMouseDragged, 3, x: 14, 2).isEmpty)
        let click = send(engine, .otherMouseUp, 3, x: 14, 3)
        #expect(click.map(\.type) == [.otherMouseDown, .otherMouseUp])
        #expect(click.allSatisfy { $0.getIntegerValueField(.mouseEventButtonNumber) == 3 && $0.location.x == 14 })
        #expect(click[0].getIntegerValueField(.eventSourceUserData) == ToolEventTap.ownEventMark)
        #expect(log.idles == 1)
    }

    @Test
    func aDragRunsAndLeavesNoClick() {
        let engine = engine(ButtonConfig(dragButton: 3, dragMovesDesktop: true))
        _ = send(engine, .otherMouseDown, 3, x: 0, 1)
        #expect(send(engine, .otherMouseDragged, 3, x: 300, 2).isEmpty)
        #expect(send(engine, .otherMouseUp, 3, x: 300, 3).isEmpty)
        #expect(log.drags == [.spaceLeft])
    }

    @Test
    func threeFingersArriveAsTheMiddleButton() {
        let engine = engine(ButtonConfig(middleClick: true))
        log.fingers = .init(count: 3, age: 0, settled: 1)
        let down = send(engine, .leftMouseDown, 0, 1_000)
        #expect(down.map(\.type) == [.otherMouseDown])
        #expect(down[0].getIntegerValueField(.mouseEventButtonNumber) == 2)
        #expect(send(engine, .leftMouseDragged, 0, 1_010).map(\.type) == [.otherMouseDragged])
        #expect(send(engine, .leftMouseUp, 0, 1_020).map(\.type) == [.otherMouseUp])
        #expect(fake.posted.isEmpty)
    }

    @Test
    func lettingGoPostsTheMissingReleaseOnce() {
        let engine = engine(ButtonConfig(middleClick: true))
        log.fingers = .init(count: 3, age: 0, settled: 1)
        _ = send(engine, .leftMouseDown, 0, 1_000)
        #expect(engine.reset())
        #expect(fake.posted.map(\.event.type) == [.otherMouseUp])
        #expect(!engine.reset())
        // The finger comes up later: harmless, and passed.
        #expect(send(engine, .leftMouseUp, 0, 1_100).map(\.type) == [.leftMouseUp])
    }

    @Test
    func anInterruptedHoldIsReleasedToo() {
        let engine = engine(ButtonConfig(middleClick: true, dragButton: 3))
        log.fingers = .init(count: 3, age: 0, settled: 1)
        _ = send(engine, .rightMouseDown, 1, 1_000)
        _ = send(engine, .otherMouseDown, 3, 1_001)
        engine.interrupted()
        #expect(fake.posted.map(\.event.type) == [.otherMouseUp])
        #expect(send(engine, .otherMouseUp, 3, 1_100).map(\.type) == [.otherMouseUp])
    }

    @Test
    func theWindowListIsReadOnlyWhenItMatters() {
        fake.appUnder = 500
        let engine = engine(ButtonConfig(clickWindow: 25 * ms, middleClick: true, shortcuts: [3: ToolShortcut(keyCode: 0, modifiers: .command)]),
                            leaveAlone: [500])
        _ = send(engine, .leftMouseDown, 0, 1_000)
        _ = send(engine, .leftMouseUp, 0, 1_100)
        #expect(fake.windowLookups == 0)
        #expect(send(engine, .otherMouseDown, 3, 1_200).count == 1)
        #expect(fake.windowLookups == 1)
        #expect(log.shortcuts.isEmpty)
    }

    @Test
    func navigationTakesOnlyPressesOnTheFrontApp() {
        let engine = engine(ButtonConfig(sideButtons: true), navigates: 500)
        fake.appUnder = 500
        #expect(send(engine, .otherMouseDown, 3, 1).isEmpty)
        #expect(send(engine, .otherMouseUp, 3, 2).isEmpty)
        #expect(log.navigations.map(\.button) == [.back])
        #expect(log.navigations.first?.pid == 500)
        fake.appUnder = 501
        #expect(send(engine, .otherMouseDown, 3, 3).count == 1)
        #expect(send(engine, .otherMouseUp, 3, 4).count == 1)
        engine.update(ButtonConfig(sideButtons: true), leaveAlone: [], navigates: nil)
        fake.appUnder = 500
        #expect(send(engine, .otherMouseDown, 4, 5).count == 1)
    }

    @Test
    func theSuperKeyRidesAlongWithAClick() {
        let engine = engine(ButtonConfig(superKey: true))
        #expect(engine.handle(.leftMouseDown, inputButtonEvent(.leftMouseDown, 0, time: 1)) { _ in }?.flags == [])
        log.superFlags = SuperKey.allModifiers
        let down = engine.handle(.leftMouseDown, inputButtonEvent(.leftMouseDown, 0, time: 2)) { _ in }
        #expect(down?.flags.isSuperset(of: SuperKey.allModifiers) == true)
    }

    @Test
    func aTapClicksWhereThePointerIs() {
        let engine = engine(ButtonConfig(middleClick: true), leaveAlone: [501])
        engine.middleTap()
        #expect(fake.posted.map(\.event.type) == [.otherMouseDown, .otherMouseUp])
        #expect(fake.posted.allSatisfy { $0.event.location == fake.pointer && $0.target == .hardware })
        fake.clearPosted()
        fake.appUnder = 501
        engine.middleTap()
        engine.update(ButtonConfig(), leaveAlone: [], navigates: nil)
        engine.middleTap()
        #expect(fake.posted.isEmpty)
    }

    @Test
    func onlyTheEventsNeededAreAskedFor() {
        #expect(ButtonConfig().events.isEmpty)
        #expect(ButtonConfig(sideButtons: true).events == [.otherMouseDown, .otherMouseUp])
        #expect(ButtonConfig(dragButton: 3).events == [.otherMouseDown, .otherMouseUp, .otherMouseDragged])
        #expect(ButtonConfig(superKey: true).events == [.leftMouseDown, .rightMouseDown, .otherMouseDown])
        #expect(ButtonConfig(clickWindow: 1).events
            == [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp])
        #expect(KeyConfig().events.isEmpty)
        #expect(KeyConfig(debounce: .init()).events == [.keyDown, .keyUp])
    }
}

struct MiddleClickTests {
    private func touch(_ x: Float = 0.5, _ y: Float = 0.5, spread: Float = 0.1) -> MiddleClick.Touch { .init(x: x, y: y, spread: spread) }

    @Test
    func aPressNeedsRestingFingers() {
        func click(_ count: Int, age: TimeInterval = 0.01, settled: TimeInterval = 0.1, since: TimeInterval? = nil, drag: Bool = false) -> MiddleClick.Click {
            MiddleClick.click(.init(count: count, age: age, settled: settled), sinceLast: since, isThreeFingerDragOn: drag)
        }
        #expect(click(3) == .middle)
        #expect(click(2) == .native && click(4) == .native && click(1) == .native)
        #expect(click(3, age: 0.4) == .native)
        #expect(click(3, settled: 0.01) == .native)
        #expect(click(3, since: 0.1) == .drop)
        #expect(click(3, since: 0.5) == .middle)
        #expect(click(3, drag: true) == .native && click(4, drag: true) == .middle)
    }

    private func tap(_ fingers: Int = 3, lasting: TimeInterval = 0.12, moving: Float = 0, spreading: Float = 0, extra: Bool = false,
                     clicked: Bool = false, typed: TimeInterval = 10, drag: Bool = false, wants: Int = 3) -> Bool {
        var tracker = MiddleClick.Tracker()
        tracker.tapFingers = wants
        tracker.isThreeFingerDragOn = drag
        _ = tracker.frame(1, { touch() }, at: 0.98) { typed }
        _ = tracker.frame(fingers, { touch() }, at: 1) { typed }
        if extra { _ = tracker.frame(5, { touch() }, at: 1.02) { typed } }
        if clicked { tracker.clicked() }
        _ = tracker.frame(fingers, { touch(0.5 + moving, spread: 0.1 + spreading) }, at: 1 + lasting / 2) { typed }
        _ = tracker.frame(1, { touch(0.9) }, at: 1 + lasting * 0.9) { typed }
        return tracker.frame(0, { nil }, at: 1 + lasting) { typed }
    }

    @Test
    func aTapIsShortStillAndAlone() {
        #expect(tap())
        #expect(tap(4, wants: 4))
        #expect(!tap(lasting: 0.5))
        #expect(!tap(moving: 0.1))
        #expect(!tap(spreading: 0.1))
        #expect(!tap(extra: true))
        #expect(!tap(clicked: true))
        #expect(!tap(typed: 0.1))
        #expect(!tap(drag: true))
        #expect(!tap(2))
        #expect(!tap(wants: 0))
        #expect(!tap(3, wants: 4))
    }

    @Test
    func theMonitorCountsAndForgets() async {
        await MainActor.run {
            let source = FakeTouchSource()
            let fake = FakeInputSystem(), taps = Shared(0)
            let monitor = TouchMonitor(source: source, system: fake.system) { taps.value += 1 }
            monitor.update(tapFingers: 3, isThreeFingerDragOn: false)
            monitor.start()
            #expect(monitor.hasTrackpad)
            source.onFrame?(3) { touch() }
            fake.now += 100 * ms
            #expect(monitor.fingersForPress().count == 3)
            monitor.restart()
            #expect(monitor.fingersForPress() == .init(count: 0, age: .infinity, settled: .infinity))
            source.onFrame?(3) { touch() }
            fake.now += 100 * ms
            source.onFrame?(0) { nil }
            #expect(taps.value == 1)
            monitor.stop()
            #expect(source.onFrame == nil && source.change == nil)
            source.isAvailable = false
            monitor.start()
            #expect(!monitor.isRunning)
        }
    }

    @Test
    func positionsAreReadOrRefused() {
        var bytes = [UInt8](repeating: 0, count: 96 * 3)
        func put(_ value: Float, _ offset: Int) {
            withUnsafeBytes(of: value) { for (index, byte) in $0.enumerated() { bytes[offset + index] = byte } }
        }
        for (index, x) in [Float(0.2), 0.4, 0.6].enumerated() {
            put(x, index * 96 + 32)
            put(0.5, index * 96 + 36)
        }
        let read = bytes.withUnsafeMutableBytes { MultitouchTouchSource.touch($0.baseAddress, 3) }
        #expect(abs((read?.x ?? 0) - 0.4) < 0.001 && read?.y == 0.5)
        #expect(abs((read?.spread ?? 0) - 0.1333) < 0.001)
        put(80, 32)
        #expect(bytes.withUnsafeMutableBytes { MultitouchTouchSource.touch($0.baseAddress, 3) } == nil)
        #expect(MultitouchTouchSource.touch(nil, 3) == nil)
    }
}

struct SideButtonTests {
    final class Item: MenuElement {
        var key: (String, Int)?
        var enabled: Bool? = true
        var items: [Item] = []
        var answers = true
        init(_ items: [Item] = [], key: (String, Int)? = nil, enabled: Bool? = true, answers: Bool = true) {
            self.items = items
            self.key = key
            self.enabled = enabled
            self.answers = answers
        }
        struct Silent: Error {}
        func menuKey() throws -> (character: String?, modifiers: Int?) {
            if !answers { throw Silent() }
            return (key?.0, key?.1)
        }
        func isEnabled() throws -> Bool? { enabled }
        func children() throws -> [Item] { items }
    }

    private func bar(_ items: [Item]) -> Item { Item([Item([Item(items)])]) }
    private let back = [MenuKey(character: "[")]

    private func search(_ bar: Item, _ keys: [MenuKey]? = nil, late: Bool = false) -> MenuSearch<Item>.Result {
        MenuSearch.run(bar, keys: keys ?? back) { late }
    }

    @Test
    func findsTheCommandByItsKey() {
        let wanted = Item(key: ("[", 0))
        guard case let .found(item, keys) = search(bar([Item(key: ("[", 1)), Item(key: ("B", 0)), wanted])) else {
            return #expect(Bool(false), "not found")
        }
        #expect(item === wanted && keys == back[0])
    }

    @Test
    func theMovedKeyBeatsTheStandardOne() {
        let standard = Item(key: ("[", 0)), moved = Item(key: ("Ö", 0))
        let keys = [MenuKey(character: "ö"), MenuKey(character: "[")]
        guard case let .found(item, _) = search(bar([standard, moved]), keys) else { return #expect(Bool(false)) }
        #expect(item === moved)
        guard case let .found(other, _) = search(bar([standard]), keys) else { return #expect(Bool(false)) }
        #expect(other === standard)
    }

    @Test
    func disabledMissingAndUnanswered() {
        let lagging = Item(key: ("[", 0), enabled: false)
        guard case let .found(item, keys) = search(bar([lagging])) else { return #expect(Bool(false)) }
        #expect(item === lagging && keys == nil)
        if case .unclear = search(bar([lagging, Item(key: ("[", 0), enabled: false)])) {} else { #expect(Bool(false)) }
        if case .absent = search(bar([Item(key: ("Q", 0))])) {} else { #expect(Bool(false)) }
        if case .unclear = search(bar([Item(key: ("Q", 0)), Item(answers: false)])) {} else { #expect(Bool(false)) }
        if case .unclear = search(bar([Item(key: ("[", 0))]), late: true) {} else { #expect(Bool(false)) }
        // In a submenu it's some other command.
        if case .absent = search(bar([Item([Item([Item(key: ("[", 0))])])])) {} else { #expect(Bool(false)) }
    }

    @Test
    func aHugeMenuIsCutShort() {
        let result = search(bar((0..<700).map { _ in Item(key: ("Q", 0)) }))
        if case .unclear = result {} else { #expect(Bool(false)) }
    }

    @Test
    func whoKeepsTheButtons() {
        let web: [String: Any] = [
            "CFBundleURLTypes": [["CFBundleURLSchemes": ["http", "HTTPS"]]],
            "CFBundleDocumentTypes": [["CFBundleTypeExtensions": ["html"]]],
        ]
        #expect(SideButtonRoute.handlesButtonsItself("com.google.Chrome", web))
        #expect(!SideButtonRoute.handlesButtonsItself("com.apple.Safari", web))
        #expect(SideButtonRoute.handlesButtonsItself("org.mozilla.firefox", nil))
        #expect(SideButtonRoute.handlesButtonsItself("com.utmapp.UTM", nil))
        #expect(!SideButtonRoute.handlesButtonsItself("com.example.notes", ["CFBundleURLTypes": [["CFBundleURLSchemes": ["https"]]]]))
        #expect(!SideButtonRoute.handlesButtonsItself(nil, web))
    }

    @Test @MainActor
    func menuKeysAreReadOffAnItem() {
        let item = NSMenuItem(title: "", action: nil, keyEquivalent: "[")
        #expect(MenuKey(item) == MenuKey(character: "["))
        item.keyEquivalentModifierMask = [.command, .option, .control]
        #expect(MenuKey(item) == MenuKey(character: "[", modifiers: 6))
        #expect(MenuKey(NSMenuItem(title: "", action: nil, keyEquivalent: "")) == nil)
        #expect(MenuKey(character: "ö").matches("Ö", 0))
        #expect(!MenuKey(character: "ö").matches("Ö", nil))
        // No menu bar in tests: the standard keys are used.
        var read: [SideButton: MenuKey]?
        NavigationKeys.read(nil) { read = $0 }
        #expect(read?.isEmpty == true)
    }

    /// At launch the menu bar may be put together again meanwhile.
    @Test @MainActor
    func aMenuEmptiedMeanwhileIsNoTrouble() async {
        let menu = NSMenu()
        await withCheckedContinuation { done in
            NavigationKeys.read(menu) { _ in done.resume() }
            menu.removeAllItems()
        }
        #expect(menu.items.isEmpty)
        await withCheckedContinuation { done in NavigationKeys.read(menu) { _ in done.resume() } }
        #expect(menu.items.isEmpty)
    }
}
