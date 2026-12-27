import SwiftUI

/// How a level that's turned looks: brightness and volume, the charger, and
/// the timers. Everything that only tells how much is always the soft bar
/// (`LevelMeter`).
enum NotchLevelLook: String, CaseIterable, Sendable {
    /// A knurled wheel that turns under a needle.
    case dial
    /// A thick, soft bar with a bead at its end.
    case bar

    var title: String {
        switch self {
        case .dial: "Dial"
        case .bar: "Plush bar"
        }
    }

    private static let defaultsKey = "island.levelLook"

    static func saved(in defaults: UserDefaults = .standard) -> NotchLevelLook {
        defaults.string(forKey: defaultsKey).flatMap(NotchLevelLook.init) ?? .dial
    }

    func save(in defaults: UserDefaults = .standard) { defaults.set(rawValue, forKey: Self.defaultsKey) }
}

extension EnvironmentValues {
    /// `AppModel.levelLook`, for everything under it.
    @Entry var levelLook = NotchLevelLook.dial
}

/// The level itself: what it is, how much, and the figure. Only the level
/// moves in it: the wheel turns, the bar's bead goes along, the sun goes round.
struct NotchLevelRow: View {
    let reading: NotchGauge.Reading
    var layout = PopupLayout.row
    var hand = NotchGauge.Hand.away
    /// How far the wheel or bar is from its level (`NotchGauge.slack`).
    var slack = 0.0

    @Environment(\.levelLook) private var look
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The same whichever display it's for: it comes out on that one, so
    /// only VoiceOver says its name. Under a cutout the bar is as far from
    /// the lower edge as from the sides (`PopupParts.inset`).
    static func size(in layout: PopupLayout) -> PopupSize {
        switch layout {
        case let .wings(cutout, _): PopupSize(width: cutout + PopupParts.wing * 2, height: 29)
        case .row: PopupSize(width: PopupParts.rowSign + rowMeter + PopupParts.rowFigure, height: 31)
        }
    }

    /// Where the dial or bar is, from the popup's left.
    static func meter(in layout: PopupLayout) -> ClosedRange<CGFloat> {
        let start = if case .row = layout { PopupParts.rowSign } else { PopupParts.inset }
        return start...(start + meterWidth(in: layout))
    }

    static let meterHeight: CGFloat = 18
    private static let rowMeter: CGFloat = 160

    private static func meterWidth(in layout: PopupLayout) -> CGFloat {
        if case let .wings(cutout, _) = layout { PopupParts.meter(in: cutout + PopupParts.wing * 2) } else { rowMeter }
    }

    private var tint: Color { reading.kind == .brightness ? Self.sunlight : V6Palette.paper }
    private static let sunlight = Color(red: 1, green: 213 / 255, blue: 138 / 255)

    /// Where it's drawn. A hand's own movement isn't an effect to leave out.
    private var shown: Double { reading.level + (reduceMotion && hand != .turning ? 0 : slack) }

    private var motion: Animation? {
        reduceMotion || hand == .turning ? nil : look == .dial ? NotchMotion.wheel : NotchMotion.turns
    }

    var body: some View {
        PopupFrame(
            layout: layout, size: Self.size(in: layout), wing: layout == .row ? PopupParts.rowFigure : PopupParts.wing,
            meterWidth: Self.meterWidth(in: layout), meterHeight: Self.meterHeight
        ) {
            symbol
        } figure: {
            PopupFigure(value: reading.isOff ? "Off" : "\(Int((reading.level * 100).rounded()))", widest: "100", isDim: reading.isOff)
        } meter: {
            switch look {
            case .dial: LevelDial(level: shown, tint: tint, isOff: reading.isOff, isHeld: hand != .away)
            case .bar: PlushBar(level: reading.level, tint: tint, isOff: reading.isOff, slack: shown - reading.level)
            }
        } words: {
            EmptyView()
        }
        .animation(motion, value: shown)
        .animation(.smooth(duration: 0.2), value: reading.isOff)
        .animation(.smooth(duration: 0.2), value: reading.kind)
        .animation(.smooth(duration: 0.2), value: hand)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(reading.label.capitalized)
        .accessibilityValue(reading.spokenValue)
    }

    @ViewBuilder
    private var symbol: some View {
        switch reading.kind {
        case .brightness:
            SunGlyph(level: reading.level)
                .fill(tint)
                .frame(width: 24, height: 24)
                // Beside the dial it has the popup's edges close by.
                .scaleEffect(layout == .row ? 0.88 : 1)
                .transition(.opacity)
        case .volume:
            // One over the other, so the speaker stays put as it's muted.
            ZStack(alignment: .leading) {
                Image(systemName: "speaker.wave.3.fill", variableValue: max(reading.level, 0.01)).opacity(reading.isOff ? 0 : 0.96)
                Image(systemName: "speaker.slash.fill").opacity(reading.isOff ? 0.62 : 0)
            }
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(V6Palette.paper)
            .transition(.opacity)
        }
    }
}

/// A wheel (`DialWheel`) that turns under a needle. What's behind the needle
/// is lit, and glows: each tick by itself, more the nearer it is to the
/// needle, whose own light falls on the wheel. The rim goes on past both ends of the
/// level, bare, so the wheel is as wide at 0 and at 100 as it is between.
struct LevelDial: View {
    let level: Double
    let tint: Color
    var isOff = false
    /// It lights up a little more under a hand.
    var isHeld = false

    private static let needle = CGSize(width: 4, height: 21.5)

    var body: some View {
        let below = DialTicks(level: level, side: .below), above = DialTicks(level: level, side: .above)
        let dim = V6Palette.paper.opacity(0.3), held = isHeld ? 1.0 : 0
        GeometryReader { geometry in
            ZStack {
                DialSurface(
                    radius: DialTicks.radius(geometry.size.width / 2), rise: DialTicks.rise, halfHeight: 10, tint: isOff ? V6Palette.paper : tint,
                    isOff: isOff, isHeld: isHeld
                )
                // Each tick stands out of it, with its shadow away from the
                // light.
                ZStack {
                    below.offset(x: -0.9, y: 0.5)
                    above.offset(x: 0.9, y: 0.5)
                }
                .foregroundStyle(.black.opacity(isOff ? 0.3 : 0.6))
                if !isOff {
                    // Close around each tick; any wider and they'd run together
                    // into a lit patch.
                    ZStack {
                        below.fill(tint).blur(radius: 4.5).opacity(0.85 + held * 0.15)
                        below.fill(tint).blur(radius: 1.6).opacity(0.8)
                    }
                    .mask { fade(solid: 0.05, clear: 0.46) }
                }
                ZStack {
                    DialTicks(level: level, side: .past).fill(V6Palette.paper.opacity(0.14))
                    above.fill(DialWheel.ridge(dim))
                    below.fill(DialWheel.ridge(isOff ? dim : tint))
                }
                .mask { DialWheel.light(edge: DialTicks.edge) }
                DialNeedle(size: Self.needle, tint: tint, isOff: isOff, isHeld: isHeld)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
    }

    /// Whole up to `solid` of the width from the middle, gone at `clear`.
    private func fade(solid: CGFloat, clear: CGFloat) -> some View {
        LinearGradient(
            stops: [.init(color: .clear, location: 0.5 - clear), .init(color: .black, location: 0.5 - solid),
                    .init(color: .black, location: 0.5 + solid), .init(color: .clear, location: 0.5 + clear)],
            startPoint: .leading, endPoint: .trailing
        )
        // The glow reaches past the ticks.
        .padding(.vertical, -10)
    }
}

/// The wheel's ticks on one side of the needle, or the rim past both ends.
/// The wheel is as large as it's given room for; its ticks are as far apart
/// under the needle on every one.
struct DialTicks: Shape {
    enum Side: CaseIterable { case below, above, past }

    var level: Double
    let side: Side

    var animatableData: Double {
        get { level }
        set { level = newValue }
    }

    /// From dark to bright: three to each of macOS's steps.
    static let count = 48
    /// The level at the tick nearest to one.
    static func nearest(_ level: Double) -> Double { (level * Double(count)).rounded() / Double(count) }

    private static let spacing: CGFloat = 10.5
    /// How far round the sides are.
    static let edge: CGFloat = 1.5
    /// How much higher than the front they are.
    static let rise: CGFloat = 5.5

    static func radius(_ halfWidth: CGFloat) -> CGFloat { halfWidth / sin(edge) }

    /// Where on the front of the wheel something is that's `along` its rim
    /// from the needle. They part a little around that.
    private static func place(_ along: CGFloat, radius: CGFloat) -> CGFloat {
        radius * sin(along / radius) + 5 * tanh(along / 3) * cos(along / radius)
    }

    /// How much of the whole range is between the needle and `x` beside it.
    /// Past the sides it goes on as it does there.
    static func away(_ x: CGFloat, halfWidth: CGFloat) -> Double {
        let radius = radius(halfWidth), side = halfWidth * 0.97, inside = min(side, abs(x))
        var near: CGFloat = 0, far = radius * edge
        for _ in 0..<24 {
            let middle = (near + far) / 2
            if place(middle, radius: radius) < inside { near = middle } else { far = middle }
        }
        let along = near + (abs(x) - inside) * 2
        return Double((x < 0 ? -along : along) / (CGFloat(count) * spacing))
    }

    /// The ones in sight, from the needle in the middle.
    func ticks(halfWidth: CGFloat) -> [(x: CGFloat, halfHeight: CGFloat)] {
        let radius = Self.radius(halfWidth), reach = radius * Self.edge / Self.spacing, needle = CGFloat(level) * CGFloat(Self.count)
        let ends = 0...Self.count
        guard halfWidth > 1, needle.isFinite else { return [] }
        return (Int((needle - reach).rounded(.up))...Int((needle + reach).rounded(.down))).compactMap { index in
            let along = (CGFloat(index) - needle) * Self.spacing
            // One under the needle is the needle.
            let isHere = switch side {
            case .below: along <= -2.6 && ends.contains(index)
            case .above: along >= 2.6 && ends.contains(index)
            case .past: abs(along) >= 2.6 && !ends.contains(index)
            }
            guard isHere else { return nil }
            let facing = cos(along / radius)
            return (Self.place(along, radius: radius), side == .past ? 1.6 * max(0.5, facing) : 1.4 + 6.2 * facing)
        }
    }

    func path(in rect: CGRect) -> Path {
        Path { path in
            for tick in ticks(halfWidth: rect.width / 2) {
                DialWheel.tick(
                    at: tick.x, middle: CGPoint(x: rect.midX, y: rect.midY), radius: Self.radius(rect.width / 2),
                    halfHeight: tick.halfHeight, width: 3.3, rise: Self.rise, in: &path
                )
            }
        }
    }
}

/// A soft bar that swells into a bead at its end.
struct PlushBar: View {
    let level: Double
    let tint: Color
    var isOff = false

    /// Pushed past an end, it gives.
    var slack = 0.0

    nonisolated static let thickness: CGFloat = 10

    /// Solid: see-through, the track would show as a seam in the bead.
    private static let offTint = Color(red: 107 / 255, green: 103 / 255, blue: 95 / 255)

    var body: some View {
        ZStack {
            Capsule()
                .fill(V6Palette.paper.opacity(0.17).shadow(.inner(color: .black.opacity(0.55), radius: 2, y: 1)))
                .frame(height: Self.thickness)
            PlushFill(level: level, thickness: Self.thickness)
                .fill((isOff ? Self.offTint : tint).gradient.shadow(.inner(color: .black.opacity(0.22), radius: 1.5, y: -1.5)))
        }
        .offset(x: slack * 160)
    }
}

/// The soft bar itself, in a track `thickness` tall; the bead stands out of
/// it.
struct PlushFill: Shape {
    var level: Double
    var thickness: CGFloat = 14

    var animatableData: Double {
        get { level }
        set { level = newValue }
    }

    /// The level whose bead is at `x`.
    static func level(at x: CGFloat, width: CGFloat, thickness: CGFloat = PlushBar.thickness) -> CGFloat {
        let scale = thickness / 14
        return (x - 7 * scale) / (width - 16.6 * scale)
    }

    func path(in rect: CGRect) -> Path {
        let level = CGFloat(min(max(level, 0), 1)), y = rect.midY, scale = thickness / 14
        guard level > 0.002 else { return Path() }
        // The bead grows as it leaves the start, so a low level is a dot.
        let half = 7 * scale, bead = half + 2.6 * scale * min(1, level * 8)
        // Full, the bead sits flush with the end of the track.
        let start = rect.minX + 7 * scale, end = start + (rect.width - 16.6 * scale) * level
        let neck = max(start, end - bead * 1.7), curve = neck + (end - neck) * 0.55
        return Path { p in
            p.move(to: CGPoint(x: start, y: y - half))
            p.addLine(to: CGPoint(x: neck, y: y - half))
            p.addCurve(
                to: CGPoint(x: end, y: y - bead), control1: CGPoint(x: curve, y: y - half), control2: CGPoint(x: end - bead * 0.7, y: y - bead)
            )
            p.addArc(center: CGPoint(x: end, y: y), radius: bead, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
            p.addCurve(
                to: CGPoint(x: neck, y: y + half), control1: CGPoint(x: end - bead * 0.7, y: y + bead), control2: CGPoint(x: curve, y: y + half)
            )
            p.addLine(to: CGPoint(x: start, y: y + half))
            p.addArc(center: CGPoint(x: start, y: y), radius: half, startAngle: .degrees(90), endAngle: .degrees(270), clockwise: false)
            p.closeSubpath()
        }
    }
}

/// A sun that goes round, and whose rays grow, as it gets brighter.
private struct SunGlyph: Shape {
    var level: Double

    var animatableData: Double {
        get { level }
        set { level = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let bright = CGFloat(min(max(level, 0), 1)), middle = CGPoint(x: rect.midX, y: rect.midY)
        let core = 4.3 + bright * 0.5, from: CGFloat = 7.6, to = from + 0.4 + bright * 2.6
        var rays = Path()
        for index in 0..<8 {
            let angle = CGFloat(index) * .pi / 4 + CGFloat(level) * .pi / 2
            rays.move(to: CGPoint(x: middle.x + cos(angle) * from, y: middle.y + sin(angle) * from))
            rays.addLine(to: CGPoint(x: middle.x + cos(angle) * to, y: middle.y + sin(angle) * to))
        }
        var path = Path(ellipseIn: CGRect(x: middle.x - core, y: middle.y - core, width: core * 2, height: core * 2))
        path.addPath(rays.strokedPath(StrokeStyle(lineWidth: 2.1, lineCap: .round)))
        return path
    }
}
