import SwiftUI

/// How the Vitals tab hands its arrange mode to whoever owns it (the
/// overlay, through `AppModel.beginArrangingVitals`). Nil where widgets
/// can't be arranged (renders, previews).
struct VitalsArrangeControl {
    var isArranging: Bool
    var usesGlass: Bool = false
    var setArranging: (Bool) -> Void
}

/// Each widget's span, read by `VitalsGridLayout`.
struct VitalsSpanKey: LayoutValueKey {
    static let defaultValue: VitalsGridPacking.Span = .half
}

/// Lays the Vitals widgets out in rows (`VitalsGridPacking.rows`): two
/// half tiles side by side at the taller one's height, a card or a lone
/// tile across the whole width.
///
/// One flat container for every widget, rather than a stack of rows, so a
/// widget keeps its identity as it moves between rows: the press that is
/// dragging it isn't cancelled by a reorder. The dragged widget is placed
/// under the pointer (`lifted`) in the same layout pass that moves the
/// others, so it never lags a frame behind.
struct VitalsGridLayout: Layout {
    var spacing: CGFloat = 8
    var lifted: Lifted?

    struct Lifted: Equatable {
        /// The subview's index.
        var index: Int
        /// Its top-left corner, in the grid's own coordinates.
        var origin: CGPoint
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        let heights = rowHeights(subviews, width: width)
        return CGSize(width: width, height: Self.totalHeight(heights, spacing: spacing))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = Self.rows(subviews)
        let heights = rowHeights(subviews, width: bounds.width)
        var y = bounds.minY
        for (row, height) in zip(rows, heights) {
            let width = columnWidth(row, total: bounds.width)
            for (column, index) in row.enumerated() {
                var origin = CGPoint(x: bounds.minX + CGFloat(column) * (width + spacing), y: y)
                if let lifted, lifted.index == index {
                    origin = CGPoint(x: bounds.minX + lifted.origin.x, y: bounds.minY + lifted.origin.y)
                }
                subviews[index].place(at: origin, anchor: .topLeading, proposal: ProposedViewSize(width: width, height: height))
            }
            y += height + spacing
        }
    }

    static func rows(_ subviews: Subviews) -> [[Int]] {
        VitalsGridPacking.rows(subviews.map { $0[VitalsSpanKey.self] })
    }

    static func totalHeight(_ heights: [CGFloat], spacing: CGFloat) -> CGFloat {
        heights.reduce(0, +) + spacing * CGFloat(max(0, heights.count - 1))
    }

    private func columnWidth(_ row: [Int], total: CGFloat) -> CGFloat {
        row.count == 2 ? max(0, (total - spacing) / 2) : total
    }

    private func rowHeights(_ subviews: Subviews, width: CGFloat) -> [CGFloat] {
        Self.rows(subviews).map { row in
            let columnWidth = columnWidth(row, total: width)
            return row.map { subviews[$0].sizeThatFits(ProposedViewSize(width: columnWidth, height: nil)).height }.max() ?? 0
        }
    }
}

/// Each widget's frame in the grid, for drop targets and click hit tests.
struct VitalsWidgetFramesKey: PreferenceKey {
    static let defaultValue: [VitalsWidget: CGRect] = [:]
    static func reduce(value: inout [VitalsWidget: CGRect], nextValue: () -> [VitalsWidget: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

/// The arrange-mode wobble, the tab bar's (`IslandTabJiggle`) scaled down
/// for tiles a few times wider than a tab: the same edge travel, a smaller
/// angle. Driven by a paused-when-idle timeline, so nothing ticks outside
/// arrange mode.
struct VitalsWidgetJiggle: ViewModifier {
    var isActive: Bool
    var seed: Int
    /// Full-width cards turn half as far.
    var isWide: Bool

    func body(content: Content) -> some View {
        TimelineView(.animation(minimumInterval: nil, paused: !isActive)) { context in
            content.rotationEffect(.degrees(isActive ? Self.angle(at: context.date, seed: seed) * (isWide ? 0.5 : 1) : 0))
        }
    }

    static func angle(at date: Date, seed: Int) -> Double {
        let period = 0.3 + Double(seed % 3) * 0.025
        let phase = Double(seed) * 1.7
        return 0.55 * sin(2 * .pi * date.timeIntervalSinceReferenceDate / period + phase)
    }
}

/// The minus / plus disc on a widget's corner in arrange mode, as on the
/// tab bar's pills.
struct VitalsArrangeBadge: View {
    var systemName: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 8, weight: .heavy))
                .foregroundStyle(.white.opacity(0.92))
                .frame(width: 16, height: 16)
                .background(Color(white: 0.3), in: Circle())
                .overlay { Circle().strokeBorder(.black.opacity(0.55), lineWidth: 1) }
                // A finger-sized target around the small disc.
                .padding(3)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .offset(x: -7, y: -7)
        .accessibilityHidden(true)
    }
}

/// Done: a glass capsule on a glass panel, else a soft white one (the tab
/// bar's Done pill).
struct VitalsDonePill: View {
    var title: String
    var usesGlass: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .frame(minHeight: 24)
                .modifier(Background(usesGlass: usesGlass))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.defaultAction)
        .accessibilityIdentifier("vitals-arrange-done")
    }

    private struct Background: ViewModifier {
        var usesGlass: Bool

        func body(content: Content) -> some View {
            if usesGlass, LiquidGlass.isSupported {
                content.islandGlass(in: Capsule(), tint: .white.opacity(0.1))
            } else {
                content
                    .background(Color.white.opacity(0.16), in: Capsule())
                    .overlay { Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.75) }
            }
        }
    }
}
