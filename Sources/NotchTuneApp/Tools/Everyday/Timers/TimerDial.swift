import SwiftUI

/// What a tick on a timer's dial stands for, and which ones carry a number.
struct TimerDialScale: Equatable, Sendable {
    /// Seconds from one tick to the next.
    let unit: Double
    /// Every so many ticks there's a taller one, with a number.
    let major: Int
    /// Nil when it doesn't end: a stopwatch.
    let last: Int?

    /// For setting one: a tick a minute.
    static let minutes = TimerDialScale(unit: 60, major: 5, last: 180)
    static let stopwatch = TimerDialScale(unit: 5, major: 6, last: nil)

    /// For one that's running: fine enough to see it turn, with a number or
    /// two always in sight.
    static func counting(down duration: TimeInterval) -> TimerDialScale {
        let (unit, major): (Double, Int) = switch duration {
        case ...180: (5, 6)
        case ...1200: (15, 4)
        case ...10800: (60, 5)
        default: (300, 6)
        }
        return TimerDialScale(unit: unit, major: major, last: Int((duration / unit).rounded(.up)))
    }

    func number(at tick: Int) -> String {
        let seconds = Int((Double(tick) * unit).rounded())
        if seconds % 60 != 0 { return String(format: "%d:%02d", seconds / 60, seconds % 60) }
        return TimerRulerScale.label(seconds / 60)
    }
}

/// The levels' wheel, for time: a tick a minute with a taller one and a
/// number every five, turning under the needle. What's set, or left, is lit.
struct TimerDial: View {
    /// Seconds.
    let value: TimeInterval
    let scale: TimerDialScale
    var tint: Color = EverydayStyle.accent
    var isOff = false
    /// Small enough for a timer's row.
    var isCompact = false
    /// In the hand: it lights up a little more.
    var isHeld = false
    /// Turned by hand it holds at every tick; one that runs goes round evenly.
    var clicks = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    /// What isn't reached.
    private var dim: Color { V6Palette.paper.opacity(contrast == .increased ? 0.45 : 0.26) }

    var body: some View {
        GeometryReader { geometry in
            let wheel = TimerWheel(width: geometry.size.width, spacing: isCompact ? 7 : TimerRulerScale.spacing)
            let position = max(0, value / scale.unit), numbers: CGFloat = isCompact ? 10 : 14
            VStack(spacing: 0) {
                ZStack {
                    ForEach(marks(around: position, on: wheel), id: \.self) { tick in
                        Text(scale.number(at: tick))
                            .font(.system(size: isCompact ? 8.5 : 10, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(Double(tick) <= position + 0.01 && !isOff ? tint : V6Palette.paper.opacity(contrast == .increased ? 0.8 : 0.5))
                            .fixedSize()
                            .modifier(OnWheel(position: position, tick: Double(tick), wheel: wheel, clicks: clicks))
                    }
                }
                .frame(width: geometry.size.width, height: numbers)
                ticks(position, wheel)
            }
            .mask { fade(solid: 0.24, clear: 0.5) }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isHeld)
        .accessibilityHidden(true)
    }

    private func ticks(_ position: Double, _ wheel: TimerWheel) -> some View {
        let held = isHeld ? 1.0 : 0
        let below = TimerTicks(position: position, scale: scale, wheel: wheel, side: .below, clicks: clicks)
        let above = TimerTicks(position: position, scale: scale, wheel: wheel, side: .above, clicks: clicks)
        let size: CGFloat = isCompact ? 17 : 21
        return ZStack {
            if !isOff {
                ZStack {
                    below.fill(tint).blur(radius: 4).opacity(0.5 + held * 0.3)
                    below.fill(tint).blur(radius: 1.3).opacity(0.7)
                }
                .mask { fade(solid: 0.02, clear: 0.36) }
            }
            above.fill(DialFeel.ridge(dim))
            below.fill(DialFeel.ridge(isOff ? dim : tint))
            DialNeedle(
                position: clicks ? position : nil, size: CGSize(width: isCompact ? 2.5 : 3, height: size), tint: tint, isOff: isOff, isHeld: isHeld
            )
        }
        .frame(maxHeight: .infinity)
    }

    /// The numbers in sight.
    private func marks(around position: Double, on wheel: TimerWheel) -> [Int] {
        let reach = wheel.reach / wheel.spacing, step = scale.major
        let first = max(0, Int(((position - reach) / Double(step)).rounded(.up))), last = Int((position + reach) / Double(step))
        guard first <= last else { return [] }
        return (first...last).map { $0 * step }.filter { $0 <= scale.last ?? .max }
    }

    private func fade(solid: CGFloat, clear: CGFloat) -> some View {
        LinearGradient(
            stops: [.init(color: .clear, location: 0.5 - clear), .init(color: .black, location: 0.5 - solid),
                    .init(color: .black, location: 0.5 + solid), .init(color: .clear, location: 0.5 + clear)],
            startPoint: .leading, endPoint: .trailing
        )
        .padding(.vertical, -8)
    }
}

/// The wheel's shape: true to size under the needle, closing up towards the
/// sides.
struct TimerWheel: Equatable {
    let width: CGFloat
    let spacing: CGFloat

    private static let edge: CGFloat = 1.25
    private var radius: CGFloat { max(1, width / 2 / sin(Self.edge)) }
    /// How much of the rim is in sight on each side.
    var reach: CGFloat { radius * Self.edge }

    func x(_ along: CGFloat) -> CGFloat { radius * sin(max(-1.5, min(1.5, along / radius))) }
    /// And back: how far along the rim a click beside the needle is.
    /// Past the sides it carries on as fast as it goes there.
    func along(_ x: CGFloat) -> CGFloat {
        let side = width / 2, inside = max(-side, min(side, x))
        return radius * asin(max(-1, min(1, inside / radius))) + (x - inside) / cos(Self.edge)
    }
    func narrowing(_ along: CGFloat) -> CGFloat { cos(max(-1.5, min(1.5, along / radius))) }
}

private struct TimerTicks: Shape {
    var position: Double
    let scale: TimerDialScale
    let wheel: TimerWheel
    let side: DialTicks.Side
    let clicks: Bool

    var animatableData: Double {
        get { position }
        set { position = newValue }
    }

    func path(in rect: CGRect) -> Path {
        Path { path in
            let reach = Double(wheel.reach / wheel.spacing), position = clicks ? DialFeel.clicking(position) : position
            let first = max(0, Int((position - reach).rounded(.up))), last = min(scale.last ?? .max, Int(position + reach))
            guard first <= last else { return }
            for index in first...last {
                let along = CGFloat(Double(index) - position) * wheel.spacing
                // One under the needle is the needle.
                guard side == .below ? along <= -2.2 : along >= 2.2 else { continue }
                let isMajor = index.isMultiple(of: scale.major)
                let half = rect.height * (isMajor ? 0.31 : 0.19) + 2.6 * exp(-along * along / 420)
                // They part a little around the needle.
                let x = rect.midX + wheel.x(along) + 3 * tanh(along / 3)
                let width = DialFeel.width(at: x - rect.midX, halfWidth: rect.width / 2)
                path.addRoundedRect(
                    in: CGRect(x: x - width / 2, y: rect.midY - half, width: width, height: half * 2),
                    cornerSize: CGSize(width: width / 2, height: width / 2)
                )
            }
        }
    }
}

/// Carries a number round with its tick.
private struct OnWheel: GeometryEffect {
    var position: Double
    let tick: Double
    let wheel: TimerWheel
    let clicks: Bool

    var animatableData: Double {
        get { position }
        set { position = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        let position = clicks ? DialFeel.clicking(position) : position
        let along = CGFloat(tick - position) * wheel.spacing, narrow = max(0.2, wheel.narrowing(along))
        return ProjectionTransform(
            CGAffineTransform(translationX: size.width / 2 + wheel.x(along), y: 0).scaledBy(x: narrow, y: 1)
                .translatedBy(x: -size.width / 2, y: 0)
        )
    }
}
