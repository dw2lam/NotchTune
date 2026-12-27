import AppKit

/// From a place on the level's row to a level, in both looks.
struct LevelTrack: Equatable {
    let look: NotchLevelLook
    /// Where the meter is in the row.
    let meter: ClosedRange<CGFloat>

    /// And a little to each side.
    private var clickable: ClosedRange<CGFloat> { (meter.lowerBound - 8)...(meter.upperBound + 8) }
    private var middle: CGFloat { (meter.lowerBound + meter.upperBound) / 2 }
    private var halfWidth: CGFloat { (meter.upperBound - meter.lowerBound) / 2 }

    /// Where along the level's whole range `x` is. On the bar that's the
    /// level there; on the wheel, how far it is from the needle.
    private func along(_ x: CGFloat) -> Double {
        switch look {
        case .bar: Double(PlushFill.level(at: x - meter.lowerBound, width: halfWidth * 2))
        case .dial: DialTicks.away(x - middle, halfWidth: halfWidth)
        }
    }

    /// What a hand going from `start` to `end` makes of `level`: the bar's
    /// bead stays under it, and the wheel turns with it.
    func dragging(_ level: Double, from start: CGFloat, to end: CGFloat) -> Double {
        let moved = along(end) - along(start)
        // Against an end the wheel gives so much, and no more to turn back.
        return look == .bar ? level + moved : min(1 + Self.give, max(-Self.give, level - moved))
    }

    static let give = 3 / Double(DialTicks.count)

    /// The level the hand gets at `turned`: the wheel's goes from tick to
    /// tick, the bar's is wherever it is.
    func level(at turned: Double) -> Double {
        let level = min(1, max(0, turned))
        return look == .dial ? DialTicks.nearest(level) : level
    }

    /// And how far from it the wheel is drawn. Past an end it's stiff.
    func slack(at turned: Double) -> Double {
        let within = min(1, max(0, turned)), past = turned - within
        return within - level(at: turned) + (past < 0 ? -1 : 1) * 0.45 * Self.give * (1 - exp(-abs(past) / Self.give))
    }

    /// The same for a swipe, as if the middle was dragged. The bar has no give
    /// to turn back from.
    func swiping(_ level: Double, by points: CGFloat) -> Double {
        min(1 + Self.give, max(-Self.give, dragging(level, from: middle, to: middle + points)))
    }

    /// The level a click at `x` asks for; nil beside the meter.
    func clicking(_ level: Double, at x: CGFloat) -> Double? {
        guard clickable.contains(x) else { return nil }
        return min(1, max(0, look == .bar ? along(x) : level + along(x)))
    }
}

/// What takes the hand over the level that hangs from the notch: the drop
/// it's drawn in lets every click through.
final class LevelHandle: NSView {
    private let gauge: NotchGauge
    private let track: () -> LevelTrack
    /// Where the pointer was when this came out. One that only rests there
    /// doesn't keep it out.
    private let restingAt: CGPoint
    private var drag: (x: CGFloat, level: Double)?
    private var hasMoved = false
    /// A swipe over it, and whether it already ran into an end by itself.
    private var swipe: Double?
    private var isSpent = false

    init(gauge: NotchGauge, track: @escaping () -> LevelTrack, restingAt: CGPoint = NSEvent.mouseLocation) {
        self.gauge = gauge
        self.track = track
        self.restingAt = restingAt
        super.init(frame: .zero)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self
        ))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// macOS sends clicks through what isn't drawn at all.
    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.004).setFill()
        bounds.fill()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func x(_ event: NSEvent) -> CGFloat { convert(event.locationInWindow, from: nil).x }

    // MARK: Hand

    override func mouseDown(with event: NSEvent) {
        guard let level = gauge.reading?.level else { return }
        let x = x(event), track = track()
        hasMoved = false
        gauge.take(.pressed)
        // The bead comes to the hand; the wheel waits to see if it's turned.
        let start = track.look == .bar ? track.clicking(level, at: x) ?? level : level
        drag = (x, start)
        if start != level { set(start) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let last = drag else { return }
        let x = x(event)
        guard hasMoved || abs(x - last.x) > 2 else { return }
        if !hasMoved {
            hasMoved = true
            gauge.take(.turning)
        }
        let track = track(), turned = track.dragging(last.level, from: last.x, to: x)
        drag = (x, turned)
        turn(track, from: last.level, to: turned)
    }

    override func mouseUp(with event: NSEvent) {
        guard drag != nil else { return }
        drag = nil
        let track = track()
        if !hasMoved, track.look == .dial, let level = gauge.reading?.level, let new = track.clicking(level, at: x(event)) { roll(to: DialTicks.nearest(new)) }
        gauge.point(bounds.contains(convert(event.locationInWindow, from: nil)))
        gauge.take(.away)
    }

    private func set(_ level: Double) {
        guard let old = gauge.reading?.level else { return }
        gauge.adjust(to: level)
        if let new = gauge.reading?.level { NotchHaptics.turn(from: old, to: new) }
    }

    /// The wheel or bar goes with the hand, and clicks at every tick; at an
    /// end it stops.
    private func turn(_ track: LevelTrack, from start: Double, to turned: Double) {
        guard let old = gauge.reading?.level else { return }
        gauge.adjust(to: track.level(at: turned))
        gauge.hold(track.slack(at: turned))
        guard let new = gauge.reading?.level else { return }
        if !(0...1).contains(turned), (0...1).contains(start) {
            NotchHaptics.stop()
        } else if track.look == .dial {
            NotchHaptics.click(from: old, to: new)
        } else {
            NotchHaptics.turn(from: old, to: new)
        }
    }

    /// A tick that was clicked comes to the needle, and is felt coming.
    private func roll(to level: Double) {
        guard let old = gauge.reading?.level else { return }
        gauge.adjust(to: level)
        if let new = gauge.reading?.level { NotchHaptics.roll(from: old, to: new) }
    }

    // MARK: Swipe

    /// Two fingers turn it too, and it rolls on when they let go. Up is more.
    override func scrollWheel(with event: NSEvent) {
        guard drag == nil, let level = gauge.reading?.level, gauge.isAdjustable else { return }
        if event.phase.contains(.began) { isSpent = false }
        let hasPhase = !event.phase.isEmpty || !event.momentumPhase.isEmpty
        let isOver = !event.phase.isDisjoint(with: [.ended, .cancelled]) || !event.momentumPhase.isDisjoint(with: [.ended, .cancelled])
        guard !isOver, !isSpent || !hasPhase else { return endSwipe() }
        let track = track(), isSideways = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
        // The way the fingers go, whichever way the pages do.
        let fingers: CGFloat = event.isDirectionInvertedFromDevice ? 1 : -1
        let way = isSideways ? event.scrollingDeltaX * fingers : event.scrollingDeltaY * fingers * (track.look == .bar ? -1 : 1)
        let points = way * (event.hasPreciseScrollingDeltas ? 1 : 8)
        guard points != 0 else { return }
        let start = swipe ?? level, turned = track.swiping(start, by: points)
        gauge.take(.turning)
        swipe = turned
        turn(track, from: start, to: turned)
        // Rolling by itself, it bounces off the end and that's it.
        if !event.momentumPhase.isEmpty, !(0...1).contains(turned) { isSpent = true }
        if isSpent || !hasPhase { endSwipe() }
    }

    private func endSwipe() {
        guard swipe != nil else { return }
        swipe = nil
        gauge.take(.away)
    }

    // MARK: Pointer

    override func mouseEntered(with event: NSEvent) { pointed(event) }
    override func mouseMoved(with event: NSEvent) { pointed(event) }
    override func mouseExited(with event: NSEvent) { gauge.point(false) }

    private func pointed(_ event: NSEvent) {
        guard let window else { return }
        let place = window.convertPoint(toScreen: event.locationInWindow)
        if hypot(place.x - restingAt.x, place.y - restingAt.y) > 2 { gauge.point(true) }
    }

    // MARK: VoiceOver

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .slider }
    override func accessibilityLabel() -> String? { gauge.reading?.label.capitalized }
    override func accessibilityValue() -> Any? { gauge.reading.map { NSNumber(value: $0.level) } }
    override func accessibilityMinValue() -> Any? { NSNumber(value: 0) }
    override func accessibilityMaxValue() -> Any? { NSNumber(value: 1) }
    override func accessibilityValueDescription() -> String? { gauge.reading?.spokenValue }
    override func accessibilityPerformIncrement() -> Bool { step(1) }
    override func accessibilityPerformDecrement() -> Bool { step(-1) }

    private func step(_ direction: Double) -> Bool {
        guard let level = gauge.reading?.level else { return false }
        gauge.adjust(to: level + direction / 16)
        gauge.stay()
        return true
    }
}
