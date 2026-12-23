import AppKit

/// From a place on the level's row to a level, in both looks.
struct LevelTrack: Equatable {
    let look: NotchLevelLook

    /// Where the meter is in the row, and a little to each side.
    private static let meter = NotchLevelRow.meter
    static let clickable = (meter.lowerBound - 8)...(meter.upperBound + 8)
    private static var middle: CGFloat { (meter.lowerBound + meter.upperBound) / 2 }
    private static var halfWidth: CGFloat { (meter.upperBound - meter.lowerBound) / 2 }

    /// Where along the level's whole range `x` is. On the bar that's the
    /// level there; on the wheel, how far it is from the needle.
    private func along(_ x: CGFloat) -> Double {
        switch look {
        case .bar: Double(PlushFill.level(at: x - Self.meter.lowerBound, width: Self.halfWidth * 2))
        case .dial: DialTicks.away(x - Self.middle, halfWidth: Self.halfWidth)
        }
    }

    /// What a hand going from `start` to `end` makes of `level`: the bar's
    /// bead stays under it, and the wheel turns with it.
    func dragging(_ level: Double, from start: CGFloat, to end: CGFloat) -> Double {
        let moved = along(end) - along(start)
        return look == .bar ? level + moved : min(1, max(0, level - moved))
    }

    /// The level a click at `x` asks for; nil beside the meter.
    func clicking(_ level: Double, at x: CGFloat) -> Double? {
        guard Self.clickable.contains(x) else { return nil }
        return min(1, max(0, look == .bar ? along(x) : level + along(x)))
    }
}

/// What takes the hand over the level that hangs from the notch: the drop
/// it's drawn in lets every click through.
final class LevelHandle: NSView {
    private let gauge: NotchGauge
    private let look: () -> NotchLevelLook
    /// Where the pointer was when this came out. One that only rests there
    /// doesn't keep it out.
    private let restingAt: CGPoint
    private var drag: (x: CGFloat, level: Double)?
    private var hasMoved = false

    init(gauge: NotchGauge, look: @escaping () -> NotchLevelLook, restingAt: CGPoint = NSEvent.mouseLocation) {
        self.gauge = gauge
        self.look = look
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
        let x = x(event), track = LevelTrack(look: look())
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
        let level = LevelTrack(look: look()).dragging(last.level, from: last.x, to: x)
        drag = (x, level)
        set(level)
    }

    override func mouseUp(with event: NSEvent) {
        guard drag != nil else { return }
        drag = nil
        let track = LevelTrack(look: look())
        if !hasMoved, track.look == .dial, let level = gauge.reading?.level, let new = track.clicking(level, at: x(event)) { set(new) }
        gauge.point(bounds.contains(convert(event.locationInWindow, from: nil)))
        gauge.take(.away)
    }

    private func set(_ level: Double) {
        guard let old = gauge.reading?.level else { return }
        gauge.adjust(to: level)
        if let new = gauge.reading?.level { NotchHaptics.turn(from: old, to: new) }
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
