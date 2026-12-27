import AppKit
import Testing
@testable import NotchTuneApp

/// A hand on the level that hangs from the notch.
@MainActor
struct LevelHandleTests {
    private static let meter: ClosedRange<CGFloat> = 50...210

    @Test
    func theBarsBeadStaysUnderTheHand() throws {
        let track = LevelTrack(look: .bar, meter: Self.meter)
        let meter = Self.meter
        #expect(track.clicking(0.5, at: meter.lowerBound) == 0 && track.clicking(0.5, at: meter.upperBound) == 1)
        #expect(track.clicking(0.5, at: 20) == nil && track.clicking(0.5, at: 240) == nil, "the sign and the figure")
        for level in [0.1, 0.35, 0.8] {
            // Where the bead is drawn for a level is where a click asks for it.
            let bar = PlushFill(level: level, thickness: PlushBar.thickness).path(in: CGRect(x: 0, y: 0, width: 160, height: 34)).boundingRect
            let bead = bar.maxX - (7 + 2.6 * min(1, level * 8)) * PlushBar.thickness / 14
            #expect(abs(try #require(track.clicking(0, at: meter.lowerBound + bead)) - level) < 0.001)
        }
        // Dragged out past the end and back, it's still under it.
        let past = track.dragging(0.9, from: 180, to: 260)
        #expect(past > 1 && abs(track.dragging(past, from: 260, to: 180) - 0.9) < 0.0001)
    }

    @Test
    func theWheelTurnsWithTheHand() throws {
        let track = LevelTrack(look: .dial, meter: Self.meter)
        #expect(try #require(track.clicking(0.5, at: 130)) == 0.5, "the needle")
        // Clicked, a tick comes to the needle.
        for half: CGFloat in [80, 151] {
            let track = LevelTrack(look: .dial, meter: (130 - half)...(130 + half))
            for index in [18, 22, 27, 31] {
                let ticks = DialTicks(level: 0.5, side: index < 24 ? .below : .above).ticks(halfWidth: half)
                let place = index < 24 ? index - (24 - ticks.count) : index - 25
                let level = try #require(track.clicking(0.5, at: 130 + ticks[place].x))
                #expect(abs(level * 48 - Double(index)) < 0.3, "tick \(index)")
            }
        }
        #expect(track.dragging(0.5, from: 130, to: 160) < 0.5 && track.dragging(0.5, from: 130, to: 100) > 0.5)
        #expect(track.dragging(0.05, from: 100, to: 250) == -LevelTrack.give)
        // Every place on the row has one, and further is more.
        let levels = stride(from: CGFloat(-60), through: 320, by: 4).map { track.dragging(0.5, from: 130, to: 260 - $0) }
        #expect(levels.allSatisfy(\.isFinite) && zip(levels, levels.dropFirst()).allSatisfy { $0 <= $1 })
    }

    // MARK: Clicks

    /// Off the screen, and sent straight to it.
    @MainActor
    private final class Stage {
        let gauge = NotchGauge(), window: NSWindow, handle: LevelHandle
        var moved: [Double] = []

        init(_ look: NotchLevelLook, level: Double = 0.5) {
            window = NSWindow(contentRect: CGRect(x: -9000, y: -9000, width: 260, height: 48), styleMask: .borderless, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            handle = LevelHandle(gauge: gauge, track: { LevelTrack(look: look, meter: LevelHandleTests.meter) }, restingAt: CGPoint(x: -8900, y: -8980))
            window.contentView = handle
            gauge.linger = .seconds(60)
            gauge.show(.init(kind: .volume, level: level), move: { [unowned self] in moved.append($0) })
        }

        func event(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat = 20) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: CGPoint(x: x, y: y), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1
            )!
        }
    }

    @Test
    func aClickOnTheBarSetsItAtOnce() {
        let stage = Stage(.bar), scale = PlushBar.thickness / 14
        /// Where the bead is for a level.
        func bead(_ level: CGFloat) -> CGFloat { 50 + 7 * scale + (160 - 16.6 * scale) * level }
        stage.handle.mouseDown(with: stage.event(.leftMouseDown, bead(0.75)))
        #expect(stage.gauge.hand == .pressed && abs(stage.gauge.reading!.level - 0.75) < 0.001)
        stage.handle.mouseDragged(with: stage.event(.leftMouseDragged, bead(0.25)))
        #expect(stage.gauge.hand == .turning && abs(stage.gauge.reading!.level - 0.25) < 0.001)
        stage.handle.mouseUp(with: stage.event(.leftMouseUp, bead(0.25)))
        #expect(stage.gauge.hand == .away && stage.moved.count == 2)
        // Beside the bar it moves nothing until it's dragged.
        stage.handle.mouseDown(with: stage.event(.leftMouseDown, 20))
        stage.handle.mouseUp(with: stage.event(.leftMouseUp, 20))
        #expect(stage.moved.count == 2)
    }

    @Test
    func theDialIsClickedOrTurned() {
        let stage = Stage(.dial)
        stage.handle.mouseDown(with: stage.event(.leftMouseDown, 170))
        #expect(stage.moved.isEmpty, "it may be about to be turned")
        // A hand shakes a little.
        stage.handle.mouseDragged(with: stage.event(.leftMouseDragged, 171))
        stage.handle.mouseUp(with: stage.event(.leftMouseUp, 171))
        #expect(stage.moved.count == 1 && stage.gauge.reading!.level > 0.6)
        let before = stage.gauge.reading!.level
        stage.handle.mouseDown(with: stage.event(.leftMouseDown, 120))
        for x in stride(from: CGFloat(124), through: 180, by: 4) { stage.handle.mouseDragged(with: stage.event(.leftMouseDragged, x)) }
        let turned = stage.gauge.reading!.level
        #expect(turned < before - 0.1)
        stage.handle.mouseUp(with: stage.event(.leftMouseUp, 400))
        #expect(stage.gauge.reading!.level == turned && stage.gauge.hand == .away)
    }

    @Test
    func theWheelClicksFromTickToTick() {
        let stage = Stage(.dial)
        stage.handle.mouseDown(with: stage.event(.leftMouseDown, 160))
        var turned: [Double] = []
        for x in stride(from: CGFloat(157), through: 100, by: -1) {
            stage.handle.mouseDragged(with: stage.event(.leftMouseDragged, x))
            let level = stage.gauge.reading!.level
            #expect(abs(level * 48 - (level * 48).rounded()) < 1e-9 && abs(stage.gauge.slack) <= 0.5 / 48 + 1e-9)
            turned.append(level + stage.gauge.slack)
        }
        // The wheel itself goes with the hand all the way.
        #expect(zip(turned, turned.dropFirst()).allSatisfy { $1 > $0 && $1 - $0 < 1.0 / 48 })
        #expect(stage.moved.count == Set(stage.moved).count && stage.moved.count >= 6, "it only sets a level it isn't at")
        stage.handle.mouseUp(with: stage.event(.leftMouseUp, 100))
        #expect(stage.gauge.slack == 0, "let go, it settles")
    }

    @Test
    func anEndGivesALittleAndComesBack() async {
        for look in NotchLevelLook.allCases {
            let stage = Stage(look, level: 0.97), way: CGFloat = look == .dial ? -1 : 1, from: CGFloat = look == .dial ? 200 : 205
            stage.handle.mouseDown(with: stage.event(.leftMouseDown, from))
            for step in 1...30 { stage.handle.mouseDragged(with: stage.event(.leftMouseDragged, from + way * CGFloat(step) * 4)) }
            #expect(stage.gauge.reading!.level == 1 && stage.gauge.slack > 0 && stage.gauge.slack < 2.0 / 48, "\(look)")
            stage.handle.mouseUp(with: stage.event(.leftMouseUp, 100))
            #expect(stage.gauge.slack == 0)
        }
        // A key that has nothing more to give goes against it as well.
        let gauge = NotchGauge()
        for level in [0.5, 0.5, 1] {
            gauge.show(.init(kind: .volume, level: level))
            #expect(gauge.slack == 0)
        }
        gauge.show(.init(kind: .volume, level: 1))
        #expect(gauge.slack > 0)
        await waitUntilTrue { gauge.slack == 0 }
        gauge.hide()
    }

    @Test
    func aSwipeTurnsItAndRollsOn() throws {
        /// `x`: the way the content goes.
        func swipe(_ x: Int32, _ phase: Int64, _ momentum: Int64 = 0) throws -> NSEvent {
            let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: x, wheel3: 0))
            event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
            return try #require(NSEvent(cgEvent: event))
        }
        let stage = Stage(.dial), one = try swipe(10, 1)
        let way: Int32 = one.isDirectionInvertedFromDevice ? -1 : 1
        stage.handle.scrollWheel(with: try swipe(way * 10, 1))
        for _ in 0..<4 { stage.handle.scrollWheel(with: try swipe(way * 10, 2)) }
        let level = stage.gauge.reading!.level
        #expect(level > 0.55 && stage.gauge.hand == .turning)
        stage.handle.scrollWheel(with: try swipe(0, 4))
        #expect(stage.gauge.hand == .away && stage.gauge.slack == 0)
        // Fast enough, it rolls to the end, and stays there.
        stage.handle.scrollWheel(with: try swipe(way * 40, 0, 1))
        #expect(stage.gauge.reading!.level > level && stage.gauge.hand == .turning)
        for _ in 0..<12 { stage.handle.scrollWheel(with: try swipe(way * 40, 0, 2)) }
        #expect(stage.gauge.reading!.level == 1 && stage.gauge.hand == .away && stage.gauge.slack == 0)
        stage.handle.scrollWheel(with: try swipe(0, 0, 3))
        #expect(stage.gauge.hand == .away)
    }

    @Test
    func aTickHoldsAndTheNextSnapsOver() {
        let places = stride(from: 3.0, through: 5, by: 0.05).map(DialFeel.clicking)
        #expect(zip(places, places.dropFirst()).allSatisfy { $0 < $1 }, "never backwards")
        #expect(abs(DialFeel.clicking(4) - 4) < 1e-9 && abs(DialFeel.clicking(4.5) - 4.5) < 1e-9)
        let near = DialFeel.clicking(4.1) - DialFeel.clicking(4), between = DialFeel.clicking(4.55) - DialFeel.clicking(4.45)
        #expect(between > near * 4)
    }

    @Test
    func aPointerThatOnlyRestsThereDoesNotKeepIt() async {
        let stage = Stage(.bar)
        stage.gauge.linger = .milliseconds(30)
        stage.handle.mouseEntered(with: stage.event(.mouseMoved, 100, 20))
        stage.gauge.stay()
        await waitUntilTrue { stage.gauge.reading == nil }
        stage.gauge.show(.init(kind: .volume, level: 0.5), move: { _ in })
        stage.handle.mouseMoved(with: stage.event(.mouseMoved, 110, 20))
        try? await Task.sleep(for: .milliseconds(150))
        #expect(stage.gauge.isShown)
        stage.handle.mouseExited(with: stage.event(.mouseMoved, 300, 20))
        await waitUntilTrue { stage.gauge.reading == nil }
    }

    @Test
    func voiceOverKnowsItAsASlider() {
        let stage = Stage(.dial)
        #expect(stage.handle.accessibilityRole() == .slider && stage.handle.accessibilityLabel() == "Volume")
        #expect(stage.handle.accessibilityPerformIncrement() && stage.moved == [0.5625])
        #expect(stage.handle.accessibilityPerformDecrement() && stage.moved.last == 0.5)
        #expect(stage.handle.accessibilityValueDescription() == "50%" && stage.handle.acceptsFirstMouse(for: nil))
    }
}
