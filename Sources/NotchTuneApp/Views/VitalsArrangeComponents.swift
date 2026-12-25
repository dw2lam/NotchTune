import SwiftUI

/// How the Vitals tab hands its part of the notch editor to whoever owns it
/// (`AppModel.vitalsArrangeControl`). Nil where widgets can't be arranged
/// (renders, previews).
struct VitalsArrangeControl {
    var isArranging: Bool
    var usesGlass: Bool = false
    var setArranging: (Bool) -> Void
    /// The widget whose options are open, alone on the tab.
    var tuned: VitalsWidget? = nil
    /// Opens a widget's options, or goes back to all of them (nil).
    var tune: (VitalsWidget?) -> Void = { _ in }
    var openLibrary: () -> Void = {}
    /// The alerts each widget's options offer.
    var alerts: VitalsAlerts? = nil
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
    /// Draws them as figures, in one of the looks that do.
    var figures: (look: VitalsLook, widgets: [VitalsWidget])?

    struct Lifted: Equatable {
        /// The subview's index.
        var index: Int
        /// Its top-left corner, in the grid's own coordinates.
        var origin: CGPoint
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        if let packed = packed(subviews, width: width) { return CGSize(width: width, height: packed.height) }
        let heights = rowHeights(subviews, width: width)
        return CGSize(width: width, height: Self.totalHeight(heights, spacing: spacing))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        if let packed = packed(subviews, width: bounds.width) {
            for (index, frame) in packed.frames.enumerated() {
                let origin = lifted.flatMap { $0.index == index ? $0.origin : nil } ?? frame.origin
                subviews[index].place(
                    at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), anchor: .topLeading, proposal: ProposedViewSize(frame.size)
                )
            }
            return
        }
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

    /// Nil too while a widget is on its way in or out of the grid and the
    /// views don't match the list yet.
    private func packed(_ subviews: Subviews, width: CGFloat) -> (frames: [CGRect], height: CGFloat)? {
        guard let figures, figures.widgets.count == subviews.count else { return nil }
        return VitalsFigurePacking.frames(figures.look, figures.widgets, width: width)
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
        // Overhangs the corner, but not past the 2pt over the first row.
        .offset(x: -7, y: -5)
        .accessibilityHidden(true)
    }
}
