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

/// What a press does to it before it springs back: 0 at rest, 1 pressed in.
struct LevelGive: Equatable {
    var squish: CGFloat = 0
    /// Sideways, against the end it's at.
    var push: CGFloat = 0
}

/// The level itself: what it is, how much, and the figure.
struct NotchLevelRow: View {
    let reading: NotchGauge.Reading
    var layout = PopupLayout.row
    var give = LevelGive()
    /// By a hand, which it follows as it goes.
    var isTurning = false

    @Environment(\.levelLook) private var look
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func size(for reading: NotchGauge.Reading, in layout: PopupLayout) -> PopupSize {
        let words: CGFloat = reading.name == nil ? 0 : 12
        return switch layout {
        case let .wings(cutout, _): PopupSize(width: cutout + PopupParts.wing * 2, height: 33 + words)
        case .row: PopupSize(width: PopupParts.rowSign + rowMeter + PopupParts.wing, height: 38 + words)
        }
    }

    /// Where the dial or bar is, from the popup's left.
    static func meter(in layout: PopupLayout) -> ClosedRange<CGFloat> {
        let width = meterWidth(in: layout)
        let start = switch layout {
        case let .wings(cutout, _): PopupParts.wing + (cutout - width) / 2
        case .row: PopupParts.rowSign
        }
        return start...(start + width)
    }

    private static let rowMeter: CGFloat = 160

    private static func meterWidth(in layout: PopupLayout) -> CGFloat {
        if case let .wings(cutout, _) = layout { PopupParts.meter(under: cutout) } else { rowMeter }
    }

    private var tint: Color { reading.kind == .brightness ? Self.sunlight : V6Palette.paper }
    private static let sunlight = Color(red: 1, green: 213 / 255, blue: 138 / 255)

    var body: some View {
        PopupFrame(
            layout: layout, size: Self.size(for: reading, in: layout), meterWidth: Self.meterWidth(in: layout), meterHeight: 24
        ) {
            symbol.scaleEffect(x: 1 + give.squish * 0.12, y: 1 - give.squish * 0.08)
        } figure: {
            PopupFigure(value: reading.isOff ? "Off" : "\(Int((reading.level * 100).rounded()))", isDim: reading.isOff)
        } meter: {
            Group {
                switch look {
                case .dial: LevelDial(level: reading.level, tint: tint, isOff: reading.isOff, squish: give.squish)
                case .bar: PlushBar(level: reading.level, tint: tint, isOff: reading.isOff, squish: give.squish)
                }
            }
            .animation(reduceMotion || isTurning ? nil : .spring(response: 0.32, dampingFraction: 0.62), value: reading.level)
            .offset(x: give.push)
        } words: {
            if let name = reading.name {
                Text(name)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(V6Palette.paper.opacity(0.62))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .animation(.smooth(duration: 0.2), value: reading.isOff)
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
                .frame(width: 26, height: 26)
                .animation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.6), value: reading.level)
                .transition(.scale(scale: 0.5).combined(with: .opacity))
        case .volume:
            Image(systemName: reading.symbol, variableValue: reading.symbolValue)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(V6Palette.paper.opacity(reading.isOff ? 0.62 : 0.96))
                .contentTransition(.symbolEffect(.replace))
                .transition(.scale(scale: 0.5).combined(with: .opacity))
        }
    }
}

/// A wheel seen from the front: its ticks turn past the needle, close up
/// towards the sides, and stand taller the nearer they are to it. What's
/// behind the needle is lit, and glows: each tick by itself, more the nearer
/// it is to the needle, on plain black.
struct LevelDial: View {
    let level: Double
    let tint: Color
    var isOff = false
    var squish: CGFloat = 0

    var body: some View {
        let below = DialTicks(level: level, squish: squish, side: .below)
        let above = DialTicks(level: level, squish: squish, side: .above)
        let dim = V6Palette.paper.opacity(0.24)
        ZStack {
            if !isOff {
                // Close around each tick; any wider and they'd run together
                // into a lit patch.
                ZStack {
                    below.fill(tint).blur(radius: 4).opacity(0.55 + squish * 0.3)
                    below.fill(tint).blur(radius: 1.3).opacity(0.75)
                    above.fill(V6Palette.paper).blur(radius: 2).opacity(0.2 + squish * 0.1)
                }
                .mask { fade(solid: 0.02, clear: 0.34) }
            }
            ZStack {
                above.fill(dim)
                below.fill(isOff ? dim : tint)
            }
            .mask { fade(solid: 0.2, clear: 0.5) }
            if !isOff {
                needle.fill(tint).frame(width: 4, height: 23 + squish * 5).blur(radius: 5.5).opacity(0.75 + squish * 0.25)
                needle.fill(.white).frame(width: 3, height: 23 + squish * 5).blur(radius: 2).opacity(0.5)
            }
            needle
                .fill(.white.opacity(isOff ? 0.7 : 1))
                .frame(width: 3, height: 23 + squish * 5)
        }
    }

    private var needle: Capsule { Capsule() }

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

/// The wheel's ticks on one side of the needle.
struct DialTicks: Shape {
    enum Side { case below, above }

    var level: Double
    var squish: CGFloat = 0
    let side: Side

    var animatableData: AnimatablePair<Double, CGFloat> {
        get { AnimatablePair(level, squish) }
        set { (level, squish) = (newValue.first, newValue.second) }
    }

    /// From dark to bright: three to each of macOS's steps.
    static let count = 48
    private static let spacing: CGFloat = 7.4
    private static let radius: CGFloat = 104

    /// How much of the whole range is between the needle and `x` beside it.
    /// Past the sides it goes on as it does there.
    static func away(_ x: CGFloat, halfWidth: CGFloat) -> Double {
        // Around the needle they part a little.
        let x = x - 4 * tanh(x / 7), side = halfWidth * 0.97, inside = max(-side, min(side, x))
        let along = radius * asin(inside / halfWidth) + (x - inside) * 2
        return Double(along / (CGFloat(count) * spacing))
    }

    /// The ones in sight, from the needle in the middle.
    func ticks(halfWidth: CGFloat) -> [(x: CGFloat, halfHeight: CGFloat)] {
        (0...Self.count).compactMap { index in
            let along = (CGFloat(index) - CGFloat(level) * CGFloat(Self.count)) * Self.spacing, angle = along / Self.radius
            // One under the needle is the needle.
            guard abs(angle) < 1.4, side == .below ? along <= -2.2 : along >= 2.2 else { return nil }
            // They part a little around the needle.
            return (halfWidth * sin(angle) + 4 * tanh(along / 3), 4.4 + (4.6 + squish * 4) * exp(-along * along / 420))
        }
    }

    func path(in rect: CGRect) -> Path {
        Path { path in
            for tick in ticks(halfWidth: rect.width / 2) {
                path.addRoundedRect(
                    in: CGRect(x: rect.midX + tick.x - 1, y: rect.midY - tick.halfHeight, width: 2, height: tick.halfHeight * 2),
                    cornerSize: CGSize(width: 1, height: 1)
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
    var squish: CGFloat = 0

    /// Solid: see-through, the track would show as a seam in the bead.
    private static let offTint = Color(red: 107 / 255, green: 103 / 255, blue: 95 / 255)

    var body: some View {
        ZStack {
            Capsule()
                .fill(V6Palette.paper.opacity(0.17))
                .frame(height: 14)
            PlushFill(level: level, squish: squish)
                .fill((isOff ? Self.offTint : tint).gradient)
        }
    }
}

/// The soft bar itself, in a track `thickness` tall; the bead stands out of
/// it.
struct PlushFill: Shape {
    var level: Double
    var squish: CGFloat
    var thickness: CGFloat = 14

    var animatableData: AnimatablePair<Double, CGFloat> {
        get { AnimatablePair(level, squish) }
        set { (level, squish) = (newValue.first, newValue.second) }
    }

    /// The level whose bead is at `x`, in a bar 14 tall.
    static func level(at x: CGFloat, width: CGFloat) -> CGFloat { (x - 7) / (width - 16.6) }

    func path(in rect: CGRect) -> Path {
        let level = CGFloat(min(max(level, 0), 1.04)), y = rect.midY, scale = thickness / 14
        guard level > 0.002 else { return Path() }
        // The bead grows as it leaves the start, so a low level is a dot.
        let half = (7 + squish * 0.8) * scale, bead = half + (2.6 + squish * 3) * scale * min(1, level * 8)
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

/// A sun that turns, and whose rays grow, as it gets brighter.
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
