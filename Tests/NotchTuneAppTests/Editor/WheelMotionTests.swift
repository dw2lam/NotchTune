import AppKit
import Testing
@testable import NotchTuneApp

struct WheelMotionTests {
    /// Rolls it until it rests; how long that took and how far it went past
    /// its target.
    private func settle(_ wheel: inout WheelMotion, frame: Double = 1.0 / 120) -> (seconds: Double, overshoot: Double) {
        guard let target = wheel.target.map(Double.init) else { return (0, 0) }
        let from = wheel.position
        var seconds = 0.0, overshoot = 0.0
        while wheel.isMoving, seconds < 10 {
            wheel.advance(by: frame)
            seconds += frame
            let past = (wheel.position - target) * (target >= from ? 1 : -1)
            overshoot = max(overshoot, past)
        }
        return (seconds, overshoot)
    }

    @Test(arguments: [0.0, 0.8, 3, 9, 25, -4, -30])
    func lettingGoAlwaysEndsOnACard(speed: Double) {
        var wheel = WheelMotion(count: 40, position: 20)
        wheel.drag(by: 0.37)
        wheel.release(at: speed)
        let (seconds, overshoot) = settle(&wheel)
        #expect(wheel.position == wheel.position.rounded())
        #expect(seconds < 2)
        #expect(overshoot < 0.01)
        if speed > 1.5 { #expect(wheel.centered > 20) }
        if speed < -1.5 { #expect(wheel.centered < 20) }
    }

    @Test
    func aHarderFlickGoesFurther() {
        func landing(_ speed: Double) -> Int {
            var wheel = WheelMotion(count: 60)
            wheel.release(at: speed)
            _ = settle(&wheel)
            return wheel.centered
        }
        #expect(landing(4) < landing(12))
        #expect(landing(12) < landing(30))
        #expect(landing(1000) == 59)
    }

    /// Letting go doesn't change how fast it's going.
    @Test
    func theGlideStartsAtTheFingersSpeed() {
        var wheel = WheelMotion(count: 60)
        wheel.release(at: 12)
        let before = wheel.position
        wheel.advance(by: 0.002)
        #expect(abs((wheel.position - before) / 0.002 - 12) < 0.6)
    }

    @Test
    func theEndsGiveALittleAndPullBack() {
        var wheel = WheelMotion(count: 5)
        for _ in 0..<200 { wheel.drag(by: -0.2) }
        #expect(wheel.position < 0 && wheel.position >= -0.46)
        #expect(wheel.centered == 0)
        wheel.release(at: -20)
        _ = settle(&wheel)
        #expect(wheel.position == 0)
    }

    /// A slow frame, or a long one after the Mac was busy, lands in the same
    /// place.
    @Test
    func theFrameRateDoesNotMatter() {
        var fast = WheelMotion(count: 60), slow = fast
        fast.spin(to: 30)
        slow.spin(to: 30)
        for _ in 0..<48 { fast.advance(by: 1.0 / 120) }
        for _ in 0..<8 { slow.advance(by: 6.0 / 120) }
        #expect(abs(fast.position - slow.position) < 0.001)
    }

    @Test
    func nothingToRollIsSafe() {
        var wheel = WheelMotion(count: 0)
        wheel.drag(by: 3)
        wheel.release(at: 10)
        wheel.spin(to: 4)
        _ = settle(&wheel)
        #expect(wheel.centered == 0)
        wheel.reload(count: 3, centered: 9)
        #expect(wheel.centered == 2)
    }

    @Test
    func aSwipeKeepsTheWayItStarted() {
        var swipe = WheelSwipe()
        #expect(swipe.move(x: -6, y: 1, at: 0) == 6)
        #expect(swipe.move(x: -4, y: -30, at: 0.01) == 4)
        #expect(swipe.axis == .horizontal)
        #expect(swipe.speed(at: 0.011) > 300)
        #expect(swipe.speed(at: 0.2) == 0, "resting before letting go is no flick")
        var vertical = WheelSwipe()
        #expect(vertical.move(x: 1, y: -8, at: 0) == 8)
    }

    @Test @MainActor
    func quickStepsAddUpAndEachCardTicksOnce() {
        let wheel = WheelModel(count: 10, spacing: 100)
        var passed: [Int] = []
        wheel.onChange = { passed.append($0) }
        for _ in 0..<3 { wheel.step(by: 1) }
        while wheel.advance(by: 1.0 / 120) {}
        #expect(wheel.centered == 3)
        #expect(passed == [1, 2, 3])
        wheel.skipsMotion = true
        wheel.spin(to: 8)
        #expect(wheel.position == 8 && !wheel.isMoving)
    }

    @Test @MainActor
    func goingRoundTakesTheShortWay() {
        let wheel = WheelModel(count: 10, spacing: 100, loops: true)
        wheel.skipsMotion = true
        let start = wheel.position
        wheel.spin(to: 9)
        #expect(wheel.centered == 9 && wheel.position == start - 1)
        wheel.step(by: 3)
        #expect(wheel.centered == 2 && wheel.position == start + 2)
        #expect(wheel.card(at: Int(start) - 2) == 8, "there's a card on both sides of the first")
        wheel.reload(count: 4, centered: 3)
        #expect(wheel.centered == 3 && wheel.count == 4)
        let ends = WheelModel(count: 3, spacing: 100)
        #expect(ends.card(at: -1) == nil && ends.card(at: 3) == nil)
    }

    // MARK: Scrolling

    /// A trackpad swipe as macOS sends it, momentum included.
    @MainActor
    private func swipe(_ view: WheelInputView, points: Double, events: Int, vertical: Bool = false, isOver: Bool = true) -> [Bool] {
        var time = 1.0
        func scroll(_ phase: NSEvent.Phase, _ travel: Double = 0, momentum: NSEvent.Phase = []) -> Bool {
            time += 1.0 / 120
            return view.roll(WheelScroll(x: vertical ? 0 : -travel, y: vertical ? -travel : 0, phase: phase, momentum: momentum, time: time), isOver: isOver)
        }
        var taken = [scroll(.began, points / Double(events))]
        for _ in 1..<events { taken.append(scroll(.changed, points / Double(events))) }
        taken.append(scroll(.ended))
        for travel in [40.0, 20, 5] { taken.append(scroll([], travel, momentum: .changed)) }
        return taken
    }

    @MainActor
    private func rolled(_ body: (WheelInputView) -> Void) -> Int {
        let wheel = WheelModel(count: 60, centered: 20, spacing: 174)
        body(WheelInputView(wheel: wheel))
        while wheel.advance(by: 1.0 / 120) {}
        return wheel.centered - 20
    }

    @Test @MainActor
    func aSwipeRollsItEitherWayAndMomentumDoesNotAddToIt() {
        #expect(rolled { _ = swipe($0, points: 200, events: 10) } > 2)
        #expect(rolled { _ = swipe($0, points: -200, events: 10) } < -2)
        #expect(rolled { _ = swipe($0, points: 200, events: 10, vertical: true) } > 2)
        // Slow, it goes as far as the fingers did.
        #expect(rolled { _ = swipe($0, points: 174, events: 200) } == 1)
        #expect(rolled { _ = swipe($0, points: 30, events: 100) } == 0, "a nudge falls back")
    }

    @Test @MainActor
    func aSwipeThatStartedElsewhereIsLeftAlone() {
        var taken: [Bool] = []
        #expect(rolled { taken = swipe($0, points: 200, events: 10, isOver: false) } == 0)
        #expect(!taken.contains(true))
    }

    @Test @MainActor
    func aMouseWheelTurnsACardANotch() {
        #expect(rolled { view in
            for _ in 0..<3 { _ = view.roll(WheelScroll(y: -1, isPrecise: false, time: 1), isOver: true) }
        } == 3)
        #expect(rolled { _ = $0.roll(WheelScroll(y: 3, isPrecise: false, time: 1), isOver: true) } == -1)
    }
}
