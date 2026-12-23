import SwiftUI

/// How much of something, along a line: the dial's ticks with its needle at
/// the level, or the plush bar. As wide as it's given; `height` is what it
/// takes in the layout, and the needle and the bead stand out of it a little.
struct LevelMeter: View {
    /// 0…1
    let level: Double
    var tint: Color = V6Palette.paper
    var height: CGFloat = 5
    /// Where the level goes past what's usual, and its colour from there.
    var limit: Double?
    var limitTint: Color = IslandDesignPalette.Status.waitingAggregate
    /// In the hand: it stands a little taller.
    var isHeld = false
    /// Off for one that creeps along by itself, like a song's position.
    var springs = true

    @Environment(\.levelLook) private var look
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let level = level.isFinite ? min(1, max(0, level)) : 0
        Group {
            switch look {
            case .dial: ticks(level)
            case .bar: plush(level)
            }
        }
        .frame(height: height)
        .animation(reduceMotion || !springs ? nil : .spring(response: 0.36, dampingFraction: 0.72), value: level)
        .animation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.6), value: isHeld)
        .accessibilityHidden(true)
    }

    /// On a thin one the light wouldn't show, only cost.
    private var glows: Bool { height >= 6 }

    // MARK: Dial

    @ViewBuilder
    private func ticks(_ level: Double) -> some View {
        let give: CGFloat = isHeld ? 1 : 0
        let dim = ScaleTicks(from: 0, to: 1, level: level, side: .above, give: give)
        ZStack {
            dim.fill(V6Palette.paper.opacity(0.2))
            if let limit, level > limit {
                lit(level, from: 0, to: limit, tint: tint, give: give)
                lit(level, from: limit, to: 1, tint: limitTint, give: give)
            } else {
                lit(level, from: 0, to: 1, tint: tint, give: give)
            }
            if level > 0 {
                if glows { ScaleNeedle(level: level, give: give).fill(tint.opacity(0.5)).blur(radius: height * 0.45) }
                ScaleNeedle(level: level, give: give).fill(.white)
            }
        }
    }

    /// The ticks behind the needle, each with a soft edge of its own light.
    private func lit(_ level: Double, from: Double, to: Double, tint: Color, give: CGFloat) -> some View {
        let ticks = ScaleTicks(from: from, to: to, level: level, side: .below, give: give)
        return ZStack {
            if glows { ticks.fill(tint).blur(radius: height * 0.35).opacity(0.55) }
            ticks.fill(tint)
        }
    }

    // MARK: Plush

    private func plush(_ level: Double) -> some View {
        let thickness = height + 1
        return ZStack {
            Capsule().fill(V6Palette.paper.opacity(0.15)).frame(height: thickness)
            if let limit, level > limit {
                PlushFill(level: level, squish: isHeld ? 1 : 0, thickness: thickness).fill(limitTint.gradient)
                PlushFill(level: level, squish: isHeld ? 1 : 0, thickness: thickness).fill(tint.gradient)
                    .mask(alignment: .leading) { GeometryReader { Rectangle().frame(width: $0.size.width * limit).padding(.vertical, -8) } }
            } else {
                PlushFill(level: level, squish: isHeld ? 1 : 0, thickness: thickness).fill(tint.gradient)
            }
        }
        // The bead stands out of the bar.
        .padding(.vertical, -4)
    }
}

/// Several parts end to end, each a share of the whole.
struct StackedLevelMeter: View {
    let parts: [(fraction: Double, tint: Color)]
    var height: CGFloat = 5

    @Environment(\.levelLook) private var look
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Part: Identifiable {
        let id: Int
        let from: Double, to: Double
        let tint: Color
    }

    private var laidOut: [Part] {
        var end = 0.0
        return parts.enumerated().map { index, part in
            let start = end
            end = min(1, start + (part.fraction.isFinite ? max(0, part.fraction) : 0))
            return Part(id: index, from: start, to: end, tint: part.tint)
        }
    }

    var body: some View {
        let parts = laidOut, level = parts.last?.to ?? 0
        ZStack {
            switch look {
            case .dial:
                ScaleTicks(from: 0, to: 1, level: level, side: .above, give: 0).fill(V6Palette.paper.opacity(0.2))
                ForEach(parts) { part in
                    ScaleTicks(from: part.from, to: part.to, level: level, side: .below, give: 0).fill(part.tint)
                }
                if level > 0 { ScaleNeedle(level: level, give: 0).fill(.white) }
            case .bar:
                Capsule().fill(V6Palette.paper.opacity(0.15)).frame(height: height + 1)
                GeometryReader { geometry in
                    HStack(spacing: 0) {
                        ForEach(parts) { part in
                            // The last one reaches into the bead.
                            Rectangle().fill(part.tint.gradient)
                                .frame(width: part.id == parts.last?.id ? nil : geometry.size.width * (part.to - part.from))
                        }
                    }
                }
                .mask { PlushFill(level: level, squish: 0, thickness: height + 1) }
                .padding(.vertical, -4)
            }
        }
        .frame(height: height)
        .animation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.72), value: parts.map(\.to))
        .accessibilityHidden(true)
    }
}

/// The dial's ticks along a line that stays put, on one side of the level.
struct ScaleTicks: Shape {
    let from: Double, to: Double
    var level: Double
    let side: DialTicks.Side
    var give: CGFloat

    var animatableData: AnimatablePair<Double, CGFloat> {
        get { AnimatablePair(level, give) }
        set { (level, give) = (newValue.first, newValue.second) }
    }

    /// Where the needle stands: its whole width stays on the scale.
    static func x(_ level: Double, in rect: CGRect) -> CGFloat {
        let inset = tick(rect.height) * 0.75
        return rect.minX + inset + (rect.width - 2 * inset) * CGFloat(level)
    }

    static func tick(_ height: CGFloat) -> CGFloat { min(2, max(1.25, height * 0.28)) }
    private static func pitch(_ height: CGFloat) -> CGFloat { tick(height) * 2.6 + 0.6 }

    func path(in rect: CGRect) -> Path {
        Path { path in
            let width = Self.tick(rect.height), first = Self.x(0, in: rect), last = Self.x(1, in: rect)
            let count = Int(((last - first) / Self.pitch(rect.height)).rounded())
            guard count > 0 else { return }
            let needle = Self.x(level, in: rect)
            for index in 0...count {
                let share = Double(index) / Double(count), x = first + (last - first) * CGFloat(share)
                guard share >= from, share < to || to >= 1 else { continue }
                let away = x - needle
                // One under the needle is the needle.
                guard side == .below ? away < -width * 1.1 && level > 0 : away > width * 1.1 || level <= 0 else { continue }
                // They stand taller the nearer they are to it.
                let half = rect.height / 2 * (0.78 + (0.34 + give * 0.3) * exp(-away * away / (rect.height * rect.height * 5)))
                path.addRoundedRect(
                    in: CGRect(x: x - width / 2, y: rect.midY - half, width: width, height: half * 2),
                    cornerSize: CGSize(width: width / 2, height: width / 2)
                )
            }
        }
    }
}

private struct ScaleNeedle: Shape {
    var level: Double
    var give: CGFloat

    var animatableData: AnimatablePair<Double, CGFloat> {
        get { AnimatablePair(level, give) }
        set { (level, give) = (newValue.first, newValue.second) }
    }

    func path(in rect: CGRect) -> Path {
        let width = ScaleTicks.tick(rect.height) * 1.45, half = rect.height / 2 + 1.8 + rect.height * 0.12 + give * 2
        return Path(
            roundedRect: CGRect(x: ScaleTicks.x(level, in: rect) - width / 2, y: rect.midY - half, width: width, height: half * 2),
            cornerRadius: width / 2
        )
    }
}

// MARK: - Around

/// How much of something, around a circle.
struct LevelRing: View {
    let level: Double
    var tint: Color = V6Palette.paper
    let size: CGFloat
    /// How long the ticks are, or how thick the plush ring is.
    var depth: CGFloat = 4
    var springs = true

    /// Smaller than this, ticks run together: it's a plain ring in both looks.
    static let smallestDial: CGFloat = 20

    @Environment(\.levelLook) private var look
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let level = level.isFinite ? min(1, max(0, level)) : 0
        ZStack {
            if look == .dial, size >= Self.smallestDial {
                RingTicks(level: level, side: .above, depth: depth).fill(V6Palette.paper.opacity(0.2))
                RingTicks(level: level, side: .below, depth: depth).fill(tint).blur(radius: depth * 0.4).opacity(0.55)
                RingTicks(level: level, side: .below, depth: depth).fill(tint)
                if level > 0 {
                    RingNeedle(level: level, depth: depth).fill(tint).blur(radius: depth * 0.5).opacity(0.6)
                    RingNeedle(level: level, depth: depth).fill(.white)
                }
            } else {
                Circle().inset(by: depth / 2).stroke(V6Palette.paper.opacity(0.15), lineWidth: depth)
                Circle().inset(by: depth / 2).trim(from: 0, to: level)
                    .stroke(tint.gradient, style: StrokeStyle(lineWidth: depth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
        }
        .frame(width: size, height: size)
        .animation(reduceMotion || !springs ? nil : .spring(response: 0.6, dampingFraction: 0.8), value: level)
        .accessibilityHidden(true)
    }
}

private struct RingTicks: Shape {
    var level: Double
    let side: DialTicks.Side
    let depth: CGFloat

    var animatableData: Double {
        get { level }
        set { level = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let radius = min(rect.width, rect.height) / 2, width = min(1.8, max(1.1, depth * 0.36))
        let count = max(8, Int((2 * .pi * (radius - depth / 2) / (width * 2.5)).rounded()))
        var path = Path()
        for index in 0..<count {
            let share = Double(index) / Double(count), away = share - level
            // The needle stands in for the one it's on.
            guard side == .below ? away < -0.35 / Double(count) : away > 0.35 / Double(count) || level <= 0 else { continue }
            path.addPath(
                Path(roundedRect: CGRect(x: -width / 2, y: -radius, width: width, height: depth), cornerRadius: width / 2),
                transform: CGAffineTransform(translationX: rect.midX, y: rect.midY).rotated(by: share * 2 * .pi)
            )
        }
        return path
    }
}

private struct RingNeedle: Shape {
    var level: Double
    let depth: CGFloat

    var animatableData: Double {
        get { level }
        set { level = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let radius = min(rect.width, rect.height) / 2, width = min(2.6, max(1.6, depth * 0.52))
        return Path { path in
            path.addPath(
                Path(roundedRect: CGRect(x: -width / 2, y: -radius - 0.8, width: width, height: depth + 1.8), cornerRadius: width / 2),
                transform: CGAffineTransform(translationX: rect.midX, y: rect.midY).rotated(by: level * 2 * .pi)
            )
        }
    }
}
