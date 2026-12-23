import SwiftUI

/// The selected tab's pill on its way to another tab, the way Apple's own
/// tabs do it: it lifts off as a lens of Liquid Glass, glides across with its
/// front edge ahead of its back one, and is laid down flat again.
///
/// Worked out from the clock alone: it can be turned around midway, and
/// nothing runs once it's down.
struct IslandTabGlide: Equatable {
    /// Where the pill is along the bar.
    struct Span: Equatable {
        var minX: CGFloat
        var maxX: CGFloat

        var width: CGFloat { maxX - minX }
        var midX: CGFloat { (minX + maxX) / 2 }
    }

    let from: Span
    let to: Span
    /// How fast each edge was already going, in points a second.
    private let speed: Span
    private let liftFrom: CGFloat
    private let start: TimeInterval
    /// Up in the air for as long as the button is down.
    let isHeld: Bool

    /// Off a pill lying at `span`.
    init(liftingFrom span: Span, at now: TimeInterval) {
        self.init(from: span, to: span, speed: Span(minX: 0, maxX: 0), liftFrom: 0, start: now, isHeld: true)
    }

    private init(from: Span, to: Span, speed: Span, liftFrom: CGFloat, start: TimeInterval, isHeld: Bool) {
        self.from = from
        self.to = to
        self.speed = speed
        self.liftFrom = liftFrom
        self.start = start
        self.isHeld = isHeld
    }

    /// On to another place from wherever it is now, and down there.
    func landing(on span: Span, at now: TimeInterval) -> IslandTabGlide {
        IslandTabGlide(from: self.span(at: now), to: span, speed: speeds(at: now), liftFrom: lift(at: now), start: now, isHeld: false)
    }

    func isFar(from span: Span) -> Bool {
        abs(to.minX - span.minX) > 2 || abs(to.maxX - span.maxX) > 2
    }

    // MARK: Timing

    private static let rising = Spring(duration: 0.2, bounce: 0)
    private static let front = Spring(duration: 0.3, bounce: 0.06)
    private static let back = Spring(duration: 0.42, bounce: 0.1)
    /// A little past flat, as something soft put down.
    private static let falling = Spring(duration: 0.34, bounce: 0.28)

    /// Off the bar first, then away.
    private var leaves: TimeInterval { liftFrom > 0.4 || from == to ? 0 : 0.05 }
    private var lands: TimeInterval { from == to ? 0.08 : 0.26 }
    var duration: TimeInterval { lands + 0.5 }
    var end: TimeInterval { isHeld ? .infinity : start + duration }

    // MARK: Now

    func span(at now: TimeInterval) -> Span {
        let time = now - start - leaves
        guard time > 0 else { return from }
        guard isHeld || now < end else { return to }
        let (left, right) = springs
        return Span(
            minX: from.minX + left.value(target: to.minX - from.minX, initialVelocity: speed.minX, time: time),
            maxX: from.maxX + right.value(target: to.maxX - from.maxX, initialVelocity: speed.maxX, time: time)
        )
    }

    private func speeds(at now: TimeInterval) -> Span {
        let time = now - start - leaves
        guard time > 0, now < end else { return Span(minX: 0, maxX: 0) }
        let (left, right) = springs
        return Span(
            minX: left.velocity(target: to.minX - from.minX, initialVelocity: speed.minX, time: time),
            maxX: right.velocity(target: to.maxX - from.maxX, initialVelocity: speed.maxX, time: time)
        )
    }

    private var springs: (left: Spring, right: Spring) {
        to.midX >= from.midX ? (Self.back, Self.front) : (Self.front, Self.back)
    }

    /// 0 lying on the bar, 1 all the way up; for a moment just under 0 as
    /// it's laid down.
    func lift(at now: TimeInterval) -> CGFloat {
        let time = max(0, now - start)
        guard isHeld || now < end else { return 0 }
        func risen(_ time: TimeInterval) -> CGFloat {
            liftFrom + Self.rising.value(target: 1 - liftFrom, initialVelocity: 0, time: time)
        }
        guard !isHeld, time > lands else { return risen(time) }
        let top = risen(lands)
        return top - Self.falling.value(target: top, initialVelocity: 0, time: time - lands)
    }

    /// The pill as drawn, in a bar this high.
    func frame(at now: TimeInterval, barHeight: CGFloat, pillHeight: CGFloat) -> CGRect {
        let span = span(at: now)
        let rise = Self.rise * lift(at: now)
        // What it gains in length it loses in height.
        let stretch = max(0, span.width / max(1, max(from.width, to.width)) - 1)
        let height = (pillHeight + 2 * rise) * (1 - min(0.14, stretch * 0.14))
        return CGRect(x: span.minX - rise, y: (barHeight - height) / 2, width: max(1, span.width + 2 * rise), height: height)
    }

    /// How far it grows each way when it's up.
    static let rise: CGFloat = 4
}

// MARK: - Drawing

/// The pill lying on the bar, under its tab's name.
struct IslandTabRestingPill: View {
    var body: some View {
        Capsule().fill(Color.white.opacity(0.13))
    }
}

/// Under the names while it moves: what's left of the flat pill, and the
/// shadow of the glass above.
struct IslandTabGlideFloor: View {
    let glide: IslandTabGlide
    let now: TimeInterval
    let pillHeight: CGFloat

    var body: some View {
        GeometryReader { bar in
            let frame = glide.frame(at: now, barHeight: bar.size.height, pillHeight: pillHeight)
            let lift = min(1, max(0, glide.lift(at: now)))
            ZStack {
                Capsule().fill(.black.opacity(0.34 * lift)).blur(radius: 5).offset(y: 3)
                IslandTabRestingPill().opacity(1 - 0.75 * lift)
            }
            .frame(width: frame.width, height: frame.height)
            .position(x: frame.midX, y: frame.midY)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Over the names while it moves, so they bend through it as it passes.
struct IslandTabLens: View {
    let glide: IslandTabGlide
    let now: TimeInterval
    let pillHeight: CGFloat
    let usesGlass: Bool

    var body: some View {
        GeometryReader { bar in
            let frame = glide.frame(at: now, barHeight: bar.size.height, pillHeight: pillHeight)
            lens
                .frame(width: frame.width, height: frame.height)
                // There from the first moment it's off the bar, gone as it touches down.
                .opacity(min(1, max(0, glide.lift(at: now) * 2.5)))
                .position(x: frame.midX, y: frame.midY)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var lens: some View {
        if usesGlass, #available(macOS 26.0, *) {
            Color.clear.glassEffect(.clear, in: Capsule())
        } else {
            Capsule()
                .fill(LinearGradient(colors: [.white.opacity(0.16), .white.opacity(0.05)], startPoint: .top, endPoint: .bottom))
                .overlay {
                    Capsule().strokeBorder(
                        LinearGradient(
                            colors: [.white.opacity(0.55), .white.opacity(0.08), .white.opacity(0.28)],
                            startPoint: .top, endPoint: .bottom
                        ),
                        lineWidth: 1
                    )
                }
        }
    }
}
