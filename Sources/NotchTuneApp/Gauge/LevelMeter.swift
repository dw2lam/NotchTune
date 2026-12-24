import SwiftUI

/// How much of something, along a line: a soft bar with a bead at the level.
/// As wide as it's given; `height` is what it takes in the layout, and the
/// bead stands out of it a little.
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

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let level = level.isFinite ? min(1, max(0, level)) : 0
        let thickness = height + 1
        ZStack {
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
        .frame(height: height)
        .animation(reduceMotion || !springs ? nil : .spring(response: 0.36, dampingFraction: 0.72), value: level)
        .animation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.6), value: isHeld)
        .accessibilityHidden(true)
    }
}

/// Several parts end to end, each a share of the whole.
struct StackedLevelMeter: View {
    let parts: [(fraction: Double, tint: Color)]
    var height: CGFloat = 5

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
        .frame(height: height)
        .animation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.72), value: parts.map(\.to))
        .accessibilityHidden(true)
    }
}

/// How much of something, around a circle.
struct LevelRing: View {
    let level: Double
    var tint: Color = V6Palette.paper
    let size: CGFloat
    var depth: CGFloat = 4
    var springs = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let level = level.isFinite ? min(1, max(0, level)) : 0
        ZStack {
            Circle().inset(by: depth / 2).stroke(V6Palette.paper.opacity(0.15), lineWidth: depth)
            Circle().inset(by: depth / 2).trim(from: 0, to: level)
                .stroke(tint.gradient, style: StrokeStyle(lineWidth: depth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: size, height: size)
        .animation(reduceMotion || !springs ? nil : .spring(response: 0.6, dampingFraction: 0.8), value: level)
        .accessibilityHidden(true)
    }
}
