import CoreGraphics
import Foundation
import Testing
@testable import NotchTuneApp

private let ms: UInt64 = 1_000_000

struct SmoothScrollTests {
    private func run(_ engine: inout SmoothScroll.Engine, _ options: SmoothScroll.Options, hz: Double) -> (total: Double, time: Double) {
        var total = 0.0, frames = 0.0
        while engine.isActive, frames < 10_000 {
            let frame = engine.advance(1 / hz, options)
            total += frame.vertical
            frames += 1
            #expect(frame.isLast == !engine.isActive)
        }
        return (total, frames / hz)
    }

    @Test(arguments: [0, 40, 100], [0, 65, 100])
    func aNotchTravelsItsWholeDistanceAtEveryRefreshRate(coast: Int, response: Int) {
        let options = SmoothScroll.Options(step: 40, response: response, coast: coast)
        for hz in [60.0, 120, 240] {
            var engine = SmoothScroll.Engine()
            engine.add(vertical: 40, horizontal: 0)
            engine.add(vertical: 40, horizontal: 0)
            let (total, time) = run(&engine, options, hz: hz)
            #expect(total == 80, "\(hz) Hz")
            #expect(time < 3)
        }
    }

    @Test
    func theGestureHasTheSameShapeAt60And120() {
        let options = SmoothScroll.Options()
        var slow = SmoothScroll.Engine(), fast = SmoothScroll.Engine()
        slow.add(vertical: 400, horizontal: 0)
        fast.add(vertical: 400, horizontal: 0)
        var a = 0.0, b = 0.0
        for _ in 0..<6 {
            a += slow.advance(1.0 / 60, options).vertical
            b += fast.advance(1.0 / 120, options).vertical + fast.advance(1.0 / 120, options).vertical
            #expect(abs(a - b) <= 4)
        }
    }

    @Test
    func turningBackAnswersAtOnce() {
        var engine = SmoothScroll.Engine()
        engine.add(vertical: 400, horizontal: 0)
        _ = engine.advance(1.0 / 60, .init())
        engine.add(vertical: -40, horizontal: 0)
        #expect(engine.vertical.remaining == -40)
        #expect(engine.advance(1.0 / 60, .init()).vertical < 0)
    }

    @Test
    func aStallNeverJumpsAndRubbishIsIgnored() {
        var engine = SmoothScroll.Engine()
        engine.add(vertical: 1000, horizontal: .nan)
        let stalled = engine.advance(5, .init()).vertical
        var other = SmoothScroll.Engine()
        other.add(vertical: 1000, horizontal: 0)
        #expect(stalled == other.advance(SmoothScroll.longestFrame, .init()).vertical)
        #expect(engine.horizontal.remaining == 0)
        #expect(SmoothScroll.frameDistance(10, elapsed: 0, options: .init(), glide: 10) == 0)
        #expect(SmoothScroll.frameDistance(.infinity, elapsed: 1, options: .init(), glide: 10) == 0)
    }

    @Test
    func coastingTakesLonger() {
        func time(_ coast: Int) -> Double {
            var engine = SmoothScroll.Engine()
            engine.add(vertical: 200, horizontal: 0)
            return run(&engine, .init(step: 40, response: 65, coast: coast), hz: 120).time
        }
        #expect(time(100) > time(0) * 1.4)
    }

    @Test
    func aNotchElsewhereStartsAfresh() {
        let here = SmoothScroll.Target(point: CGPoint(x: 100, y: 100), pid: 1, window: 1)
        var there = here
        there.point.x += 10
        #expect(!there.isElsewhere(from: here))
        there.point.x += 30
        #expect(there.isElsewhere(from: here))
        #expect(SmoothScroll.Target(point: here.point, pid: 1, window: 2).isElsewhere(from: here))
    }
}

struct ScrollPipelineTests {
    private func tick(_ v: Int64, _ h: Int64 = 0, flags: CGEventFlags = [], time: UInt64 = 1_000_000_000) -> WheelTick {
        WheelTick(vertical: WheelDelta(line: v, point: v * 10, fixed: Double(v)),
                  horizontal: WheelDelta(line: h, point: h * 10, fixed: Double(h)), flags: flags, time: time)
    }

    private func process(_ tick: WheelTick, _ config: ScrollConfig, leftAlone: Bool = false, canGlide: Bool = true)
        -> ScrollPipeline.Outcome {
        var pipeline = ScrollPipeline()
        return pipeline.process(tick, config, isLeftAlone: leftAlone, canGlide: canGlide)
    }

    @Test
    func nothingOnMeansNothingChanges() {
        #expect(process(tick(1, 1), ScrollConfig()) == .pass(isTouch: false))
        #expect(!ScrollConfig().needsTap)
    }

    @Test
    func eachAxisReversesOnItsOwn() {
        #expect(process(tick(2, 3), ScrollConfig(reverseVertical: true)) == .rewrite(tick(-2, 3), linesOnly: false))
        #expect(process(tick(2, 3), ScrollConfig(reverseHorizontal: true)) == .rewrite(tick(2, -3), linesOnly: false))
    }

    @Test
    func aTrackpadIsNeverTouched() {
        let config = ScrollConfig(reverseVertical: true, reverseHorizontal: true, sidewaysKey: .shift, smooth: .init(),
                                  linesPerNotch: 3)
        var pipeline = ScrollPipeline()
        var gesture = tick(1)
        gesture.isContinuous = true
        gesture.scrollPhase = 2
        #expect(pipeline.process(gesture, config, isLeftAlone: false, canGlide: true) == .pass(isTouch: true))
        var momentum = gesture
        momentum.scrollPhase = 0
        momentum.momentumPhase = 1
        #expect(pipeline.process(momentum, config, isLeftAlone: false, canGlide: true) == .pass(isTouch: true))
        // Between the two, one event without a phase but with their count.
        var between = tick(1, time: gesture.time + 50 * ms)
        between.isContinuous = true
        between.scrollCount = 1
        #expect(pipeline.process(between, config, isLeftAlone: false, canGlide: true) == .pass(isTouch: true))
        // Much later, the same event can only be a wheel.
        between.time = gesture.time + 2_000 * ms
        #expect(pipeline.process(between, config, isLeftAlone: false, canGlide: true) != .pass(isTouch: true))
        // And a plain notch always is one.
        #expect(pipeline.process(tick(1), config, isLeftAlone: false, canGlide: true) != .pass(isTouch: true))
    }

    @Test
    func directionComesBeforeSideways() {
        let config = ScrollConfig(reverseVertical: true, sidewaysKey: .shift)
        // The wheel that was turned is the vertical one, so its setting counts.
        #expect(process(tick(2, flags: .maskShift), config) == .rewrite(tick(0, -2), linesOnly: false))
    }

    @Test
    func sidewaysNeedsItsKeyAloneAndAVerticalNotch() {
        let config = ScrollConfig(sidewaysKey: .option)
        #expect(process(tick(1, flags: .maskAlternate), config) == .rewrite(tick(0, 1), linesOnly: false))
        #expect(process(tick(1), config) == .pass(isTouch: false))
        #expect(process(tick(1, flags: [.maskAlternate, .maskCommand]), config) == .pass(isTouch: false))
        #expect(process(tick(1, 1, flags: .maskAlternate), config) == .pass(isTouch: false))
        // Caps Lock and the like aren't held keys.
        #expect(process(tick(1, flags: [.maskAlternate, .maskAlphaShift]), config)
            == .rewrite(tick(0, 1, flags: .maskAlphaShift), linesOnly: false))
    }

    @Test
    func smoothWinsOverLinear() {
        let config = ScrollConfig(smooth: .init(step: 50), linesPerNotch: 3)
        #expect(process(tick(1), config) == .glide(.init(vertical: 50, horizontal: 0, flags: [], isContinuous: false, isSideways: false)))
        // Even where a glide has nowhere to go: the two never mix.
        #expect(process(tick(1), config, canGlide: false) == .pass(isTouch: false))
    }

    @Test
    func smoothComesLastAndSeesTheRest() {
        let config = ScrollConfig(reverseVertical: true, sidewaysKey: .shift, smooth: .init(step: 40))
        #expect(process(tick(1, flags: .maskShift), config)
            == .glide(.init(vertical: 0, horizontal: -40, flags: [], isContinuous: false, isSideways: true)))
        // Without the sideways feature, Shift still means sideways to apps.
        #expect(process(tick(1, flags: .maskShift), ScrollConfig(smooth: .init(step: 40)))
            == .glide(.init(vertical: 0, horizontal: 40, flags: .maskShift, isContinuous: false, isSideways: false)))
    }

    @Test
    func aFineWheelGlidesByItsFraction() {
        var fine = WheelTick(vertical: WheelDelta(line: 0, point: 1, fixed: 0.125), time: 1)
        #expect(process(fine, ScrollConfig(smooth: .init(step: 40)))
            == .glide(.init(vertical: 5, horizontal: 0, flags: [], isContinuous: false, isSideways: false)))
        // A continuous wheel already moves in pixels.
        fine = WheelTick(vertical: WheelDelta(line: 1, point: 12, fixed: 1.2), isContinuous: true, time: 1)
        #expect(process(fine, ScrollConfig(smooth: .init(step: 40)))
            == .glide(.init(vertical: 12, horizontal: 0, flags: [], isContinuous: true, isSideways: false)))
        #expect(process(WheelTick(), ScrollConfig(smooth: .init())) == .pass(isTouch: false))
    }

    @Test
    func controlStaysTheZoom() {
        let config = ScrollConfig(reverseVertical: true, smooth: .init(), linesPerNotch: 5)
        #expect(process(tick(1, flags: .maskControl), config) == .rewrite(tick(-1, flags: .maskControl), linesOnly: false))
    }

    @Test
    func linearCountsNotchesNotSpeed() {
        let config = ScrollConfig(linesPerNotch: 4)
        for speed: Int64 in [1, 3, 12] {
            #expect(process(tick(speed), config)
                == .rewrite(WheelTick(vertical: WheelDelta(line: 4), time: 1_000_000_000), linesOnly: true))
            #expect(process(tick(-speed), config)
                == .rewrite(WheelTick(vertical: WheelDelta(line: -4), time: 1_000_000_000), linesOnly: true))
        }
    }

    @Test
    func linearSavesUpPartsOfALine() {
        var pipeline = ScrollPipeline()
        let config = ScrollConfig(linesPerNotch: 1)
        let quarter = WheelTick(vertical: WheelDelta(line: 0, point: 2, fixed: 0.25), time: 1)
        var lines: Int64 = 0
        for _ in 0..<8 {
            switch pipeline.process(quarter, config, isLeftAlone: false, canGlide: false) {
            case let .rewrite(tick, linesOnly):
                #expect(linesOnly)
                lines += tick.vertical.line
            case .swallow: break
            default: Issue.record("a part of a notch got through")
            }
        }
        #expect(lines == 2)
        // Turning back owes nothing to the old direction.
        #expect(ScrollPipeline.linear(WheelDelta(line: -1), isContinuous: false, lines: 1, carry: 0.9).0.line == -1)
    }

    @Test
    func linearOnAContinuousWheelStaysExact() {
        let (delta, carry) = ScrollPipeline.linear(WheelDelta(line: 0, point: 3, fixed: 0.3), isContinuous: true, lines: 2, carry: 0)
        #expect(delta == WheelDelta(line: 0, point: 6, fixed: 0.6))
        #expect(abs(carry) < 0.0001)
        // Its acceleration is capped at one notch.
        #expect(ScrollPipeline.linear(WheelDelta(line: 9, point: 90, fixed: 9), isContinuous: true, lines: 2, carry: 0).0.point == 20)
        #expect(ScrollPipeline.linear(WheelDelta(line: 0, point: 0, fixed: .nan), isContinuous: true, lines: 2, carry: 3).carry == 0)
    }

    @Test
    func anAppLeftAloneSeesTheWheelAsItIs() {
        let config = ScrollConfig(reverseVertical: true, smooth: .init(), sideWheel: [MouseInput.sideWheelLeft: shortcut])
        #expect(process(tick(1), config, leftAlone: true) == .pass(isTouch: false))
        #expect(process(tick(0, 1), config, leftAlone: true) == .pass(isTouch: false))
    }

    private let shortcut = ToolShortcut(keyCode: 0, modifiers: .command)

    @Test
    func aSideWheelRunsOncePerPush() {
        var pipeline = ScrollPipeline()
        let config = ScrollConfig(sideWheel: [MouseInput.sideWheelLeft: shortcut])
        func push(_ h: Int64, _ time: UInt64) -> ScrollPipeline.Outcome {
            pipeline.process(tick(0, h, time: time), config, isLeftAlone: false, canGlide: true)
        }
        #expect(push(1, 1_000 * ms) == .sideWheel(MouseInput.sideWheelLeft, isNew: true))
        #expect(push(1, 1_100 * ms) == .sideWheel(MouseInput.sideWheelLeft, isNew: false))
        #expect(push(1, 1_300 * ms) == .sideWheel(MouseInput.sideWheelLeft, isNew: false))
        #expect(push(1, 1_700 * ms) == .sideWheel(MouseInput.sideWheelLeft, isNew: true))
        // The other direction has no shortcut and scrolls.
        #expect(push(-1, 1_800 * ms) == .pass(isTouch: false))
        // Mostly vertical isn't the side wheel.
        #expect(pipeline.process(tick(3, 1), config, isLeftAlone: false, canGlide: true) == .pass(isTouch: false))
    }

    // MARK: Written to real events

    @Test
    func rewritingAnEventKeepsAllThreeUnits() {
        for isContinuous in [false, true] {
            let event = inputWheelEvent(line: (3, -1), point: (31, -7), fixed: (3.125, -0.75), isContinuous: isContinuous)
            var tick = WheelTick(event, time: 5)
            #expect(tick.vertical == WheelDelta(line: 3, point: 31, fixed: 3.125))
            tick.vertical.reverse()
            tick.horizontal.reverse()
            tick.write(to: event, linesOnly: false)
            let written = WheelTick(event, time: 5)
            #expect(written.vertical == WheelDelta(line: -3, point: -31, fixed: -3.125))
            #expect(written.horizontal == WheelDelta(line: 1, point: 7, fixed: 0.75))
            #expect(written.isContinuous == isContinuous)
        }
    }

    @Test
    func thePureTransformIsFast() {
        var pipeline = ScrollPipeline()
        let config = ScrollConfig(reverseVertical: true, reverseHorizontal: true, sidewaysKey: .shift, linesPerNotch: 3,
                                  sideWheel: [MouseInput.sideWheelLeft: shortcut])
        let event = inputWheelEvent(line: (1, 0), point: (10, 0), fixed: (1, 0), flags: .maskShift)
        let count = 20_000
        var changed = 0
        let elapsed = ContinuousClock().measure {
            for index in 0..<count {
                let tick = WheelTick(event, time: UInt64(index))
                if case .rewrite = pipeline.process(tick, config, isLeftAlone: false, canGlide: false) { changed += 1 }
            }
        }
        #expect(changed == count)
        let each = elapsed / count
        print("scroll transform: \(each) per notch")
        // A debug build on a busy Mac; macOS allows a tap about a second.
        #expect(each < .microseconds(100))
    }
}

struct ScrollEngineTests {
    private let fake = FakeInputSystem()
    private let clock = FakeGlideClock()

    private final class Runs: @unchecked Sendable { var shortcuts: [ToolShortcut] = []; var captured: [Int64] = [] }
    private let runs = Runs()

    private func engine(_ config: ScrollConfig) -> ScrollEngine {
        let runs = runs
        let engine = ScrollEngine(system: fake.system, clock: clock, ownPID: 42,
                                  onShortcut: { runs.shortcuts.append($0) }, onCapture: { runs.captured.append($0) })
        engine.update(config)
        return engine
    }

    private func finish() -> Int {
        var frames = 0
        while clock.isTicking, frames < 5_000 { clock.tick(); frames += 1 }
        return frames
    }

    private func travelled() -> (v: Int64, h: Int64) {
        fake.posted.reduce((0, 0)) {
            ($0.0 + $1.event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1),
             $0.1 + $1.event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2))
        }
    }

    @Test
    func aNotchBecomesAGlideToItsOwnApp() {
        let engine = engine(ScrollConfig(smooth: .init(step: 60)))
        #expect(engine.handle(inputWheelEvent(line: (-1, 0), flags: .maskCommand)) == nil)
        #expect(engine.isGliding && clock.isTicking)
        #expect(finish() > 3)
        #expect(!engine.isGliding)
        #expect(travelled().v == -60 && travelled().h == 0)
        for posted in fake.posted {
            #expect(posted.target == .app(500))
            #expect(posted.event.getIntegerValueField(.scrollWheelEventIsContinuous) == 1)
            #expect(posted.event.getIntegerValueField(.scrollWheelEventScrollPhase) == 0)
            #expect(posted.event.flags.contains(.maskCommand))
            #expect(posted.event.timestamp == fake.now)
        }
    }

    @Test
    func theClockOnlyRunsWhileGliding() {
        let engine = engine(ScrollConfig(smooth: .init()))
        #expect(!clock.isTicking)
        _ = engine.handle(inputWheelEvent(line: (1, 0)))
        #expect(clock.isTicking)
        engine.stopGlide()
        #expect(!clock.isTicking && !engine.isGliding)
    }

    @Test
    func aTrackpadStopsTheGlide() {
        let engine = engine(ScrollConfig(smooth: .init()))
        _ = engine.handle(inputWheelEvent(line: (1, 0)))
        let touch = inputWheelEvent(line: (1, 0), isContinuous: true)
        touch.setIntegerValueField(.scrollWheelEventScrollPhase, value: 1)
        #expect(engine.handle(touch) === touch)
        #expect(!clock.isTicking)
    }

    @Test
    func anEmptyEventBetweenNotchesIsNoReasonToStop() {
        let engine = engine(ScrollConfig(smooth: .init()))
        _ = engine.handle(inputWheelEvent(line: (1, 0)))
        _ = engine.handle(inputWheelEvent())
        #expect(clock.isTicking)
    }

    @Test
    func anotherWindowStartsAfresh() {
        let engine = engine(ScrollConfig(smooth: .init(step: 100)))
        _ = engine.handle(inputWheelEvent(line: (1, 0)))
        fake.windowNumber = 8
        _ = engine.handle(inputWheelEvent(line: (1, 0), target: 501))
        _ = finish()
        #expect(travelled().v == 100)
        #expect(fake.posted.allSatisfy { $0.target == .app(501) })
    }

    @Test
    func whereAGlideCantGoTheNotchGoesThrough() {
        let engine = engine(ScrollConfig(smooth: .init()))
        let own = inputWheelEvent(line: (1, 0), target: 42)
        #expect(engine.handle(own) === own)
        let nobody = inputWheelEvent(line: (1, 0), target: 0)
        #expect(engine.handle(nobody) === nobody)
        fake.windowNumber = 0
        let windowless = inputWheelEvent(line: (1, 0))
        #expect(engine.handle(windowless) === windowless)
        fake.windowNumber = 7
        clock.hasDisplays = false
        let undisplayed = inputWheelEvent(line: (1, 0))
        #expect(engine.handle(undisplayed) === undisplayed)
        #expect(!engine.isGliding && fake.posted.isEmpty)
    }

    @Test
    func aDisplayThatStoppedCallingBackNeverEatsTheWheel() {
        let engine = engine(ScrollConfig(smooth: .init()))
        #expect(engine.handle(inputWheelEvent(line: (1, 0))) == nil)
        fake.now += 400 * ms
        let next = inputWheelEvent(line: (1, 0))
        #expect(engine.handle(next) === next)
        #expect(!engine.isGliding)
        // The next one tries again, but only once.
        #expect(engine.handle(inputWheelEvent(line: (1, 0))) == nil)
        fake.now += 400 * ms
        for _ in 0..<4 {
            let event = inputWheelEvent(line: (1, 0))
            #expect(engine.handle(event) === event)
        }
        engine.clockChanged()
        #expect(engine.handle(inputWheelEvent(line: (1, 0))) == nil)
        #expect(clock.isTicking)
    }

    @Test
    func anotherComputersScrollingAndOurOwnPass() {
        let engine = engine(ScrollConfig(reverseVertical: true, smooth: .init()))
        fake.paths[77] = "/System/Library/CoreServices/RemoteManagement/ScreensharingAgent.bundle/Contents/MacOS/ScreensharingAgent"
        fake.paths[78] = "/Applications/Steer.app/Contents/MacOS/Steer"
        for source: pid_t in [77, 42] {
            let event = inputWheelEvent(line: (1, 0), source: source)
            #expect(engine.handle(event) === event)
            #expect(event.getIntegerValueField(.scrollWheelEventDeltaAxis1) == 1)
        }
        #expect(engine.handle(inputWheelEvent(line: (1, 0), source: 78)) == nil)
    }

    @Test
    func anAppLeftAloneIsPickedByWhereTheEventGoes() {
        let engine = engine(ScrollConfig(reverseVertical: true, leaveAlone: [500]))
        let left = inputWheelEvent(line: (1, 0))
        #expect(engine.handle(left)?.getIntegerValueField(.scrollWheelEventDeltaAxis1) == 1)
        let other = inputWheelEvent(line: (1, 0), target: 501)
        #expect(engine.handle(other)?.getIntegerValueField(.scrollWheelEventDeltaAxis1) == -1)
    }

    @Test
    func sideWheelShortcutsAndCapturing() {
        let shortcut = ToolShortcut(keyCode: 0, modifiers: .command)
        let engine = engine(ScrollConfig(sideWheel: [MouseInput.sideWheelRight: shortcut]))
        #expect(engine.handle(inputWheelEvent(line: (0, -1), time: 1_000 * ms)) == nil)
        #expect(engine.handle(inputWheelEvent(line: (0, -1), time: 1_010 * ms)) == nil)
        #expect(runs.shortcuts == [shortcut])
        engine.update(ScrollConfig(isCapturing: true))
        #expect(engine.handle(inputWheelEvent(line: (0, 1), time: 3_000 * ms)) == nil)
        #expect(runs.captured == [MouseInput.sideWheelLeft])
        let vertical = inputWheelEvent(line: (1, 0))
        #expect(engine.handle(vertical) === vertical)
    }

    @Test
    func optionsApplyAtOnceAndEndAGlide() {
        let engine = engine(ScrollConfig(smooth: .init()))
        _ = engine.handle(inputWheelEvent(line: (1, 0)))
        engine.update(ScrollConfig(linesPerNotch: 2))
        #expect(!clock.isTicking)
        #expect(engine.handle(inputWheelEvent(line: (5, 0)))?.getIntegerValueField(.scrollWheelEventDeltaAxis1) == 2)
    }
}
