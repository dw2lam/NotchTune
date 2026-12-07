import SwiftUI

/// A thin capsule bar: a faint track with `fraction` of it filled.
struct MetricBar: View {
    var fraction: Double
    var tint: Color
    var height: CGFloat = 4

    var body: some View {
        GeometryReader { geometry in
            let clamped = min(1, max(0, fraction.isFinite ? fraction : 0))
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.white.opacity(0.08))
                Capsule()
                    .fill(tint)
                    // Never thinner than the bar is tall, so a sliver still
                    // reads as a rounded cap rather than vanishing.
                    .frame(width: clamped > 0 ? max(height, geometry.size.width * clamped) : 0)
            }
        }
        .frame(height: height)
        .animation(.easeOut(duration: 0.35), value: fraction)
        .accessibilityHidden(true)
    }
}

/// A thin capsule bar holding several parts end to end (memory's app,
/// wired and compressed), each a fraction of the whole track.
struct StackedMetricBar: View {
    var parts: [(fraction: Double, tint: Color)]
    var height: CGFloat = 4

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 1) {
                ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                    let clamped = min(1, max(0, part.fraction.isFinite ? part.fraction : 0))
                    if clamped > 0 {
                        Rectangle()
                            .fill(part.tint)
                            .frame(width: max(1, geometry.size.width * clamped))
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.white.opacity(0.08))
            .clipShape(Capsule())
        }
        .frame(height: height)
        .animation(.easeOut(duration: 0.35), value: parts.map(\.fraction))
        .accessibilityHidden(true)
    }
}

/// A line over the last `values`, scaled to `ceiling` (or the largest value),
/// with a faint fill under it. Right-aligned to `capacity` points, so a
/// history that's still filling grows in from the right edge.
struct Sparkline: View {
    var values: [Double]
    var tint: Color
    /// Fixed top of the scale (1 for a load fraction); nil scales to the
    /// largest value shown, for open-ended numbers like throughput.
    var ceiling: Double?
    var capacity: Int = SystemMetricsSampler.historyLength

    var body: some View {
        Canvas { context, size in
            guard values.count >= 2 else {
                // Nothing to plot yet: a resting baseline.
                var baseline = Path()
                baseline.move(to: CGPoint(x: 0, y: size.height - 0.5))
                baseline.addLine(to: CGPoint(x: size.width, y: size.height - 0.5))
                context.stroke(baseline, with: .color(.white.opacity(0.08)), lineWidth: 1)
                return
            }
            let points = Self.points(values: values, ceiling: ceiling, capacity: capacity, size: size)
            var line = Path()
            line.addLines(points)
            var fill = line
            fill.addLine(to: CGPoint(x: points.last!.x, y: size.height))
            fill.addLine(to: CGPoint(x: points.first!.x, y: size.height))
            fill.closeSubpath()
            context.fill(fill, with: .linearGradient(
                Gradient(colors: [tint.opacity(0.22), tint.opacity(0.02)]),
                startPoint: .zero,
                endPoint: CGPoint(x: 0, y: size.height)
            ))
            context.stroke(line, with: .color(tint), style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
        }
        .accessibilityHidden(true)
    }

    /// Plot positions, newest at the right edge. Values are clamped to the
    /// scale, and a 1.2pt margin keeps the stroke inside the frame.
    nonisolated static func points(values: [Double], ceiling: Double?, capacity: Int, size: CGSize) -> [CGPoint] {
        let shown = Array(values.suffix(max(2, capacity)))
        let top = max(ceiling ?? shown.max() ?? 1, .leastNonzeroMagnitude)
        let step = size.width / CGFloat(max(1, capacity - 1))
        let start = size.width - step * CGFloat(shown.count - 1)
        let usable = max(0, size.height - 1.2)
        return shown.enumerated().map { index, value in
            let ratio = min(1, max(0, value / top))
            return CGPoint(x: start + step * CGFloat(index), y: size.height - 0.6 - usable * ratio)
        }
    }
}
