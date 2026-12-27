import SwiftUI

/// Where a popup's parts go: its sign, its figure, the meter between them and
/// a line of words.
enum PopupLayout: Hashable, Sendable {
    /// Grown out of the hardware cutout: the sign to its left and the figure
    /// to its right, in the `top` the notch takes, and the rest below.
    case wings(cutout: CGFloat, top: CGFloat)
    /// Everything beside each other, in as little room as it takes, where
    /// there's no cutout to go around.
    case row

    /// `cutout` is 0 without one.
    static func around(_ cutout: CGFloat, top: CGFloat) -> PopupLayout { cutout > 0 ? .wings(cutout: cutout, top: top) : .row }
}

/// How large a popup is, less the notch it grows out of.
struct PopupSize: Equatable, Sendable {
    var width: CGFloat
    var height: CGFloat
}

/// The parts of a popup in their places.
struct PopupFrame<Sign: View, Figure: View, Meter: View, Words: View>: View {
    let layout: PopupLayout
    let size: PopupSize
    /// What the sign and the figure each get.
    var wing: CGFloat = PopupParts.wing
    var meterWidth: CGFloat
    var meterHeight: CGFloat = 20
    /// From the cutout to the meter.
    var meterTop: CGFloat = 2
    @ViewBuilder let sign: Sign
    @ViewBuilder let figure: Figure
    @ViewBuilder let meter: Meter
    @ViewBuilder let words: Words

    var body: some View {
        switch layout {
        case let .wings(cutout, top):
            VStack(spacing: 0) {
                HStack(spacing: cutout) {
                    side { sign }.frame(width: wing, height: top)
                    side { figure }.frame(width: wing, height: top)
                }
                middle
                    .padding(.top, meterTop)
                    .frame(width: size.width, height: size.height, alignment: .top)
            }
            .frame(width: size.width, height: size.height + top)
        case .row:
            HStack(spacing: 0) {
                side { sign }.frame(width: PopupParts.rowSign)
                middle.frame(maxWidth: .infinity)
                side { figure }.frame(width: wing)
            }
            .frame(width: size.width, height: size.height)
        }
    }

    /// Keeps its place with nothing in it.
    private func side(@ViewBuilder _ content: () -> some View) -> some View { ZStack { Color.clear; content() } }

    private var middle: some View {
        VStack(spacing: 1) {
            meter.frame(width: meterWidth, height: meterWidth > 0 ? meterHeight : 0)
            if case .row = layout { words } else { words.padding(.horizontal, 16) }
        }
    }
}

enum PopupParts {
    static let wing: CGFloat = 54
    /// The sign's place in a row, and its inset.
    static let rowSign: CGFloat = 38
    /// The figure's.
    static let rowFigure: CGFloat = 46
    /// Lines of words, under a meter or alone.
    static let words: CGFloat = 15

    /// From the popup's sides to its meter: as far as it is from the lower
    /// edge, so it follows the corners.
    static let inset: CGFloat = 13

    /// The meter's under a cutout: all there is.
    static func meter(in width: CGFloat) -> CGFloat { width - inset * 2 }
}

/// The line a popup says under its meter: what matters first, the rest
/// quieter, and only as much as fits.
struct PopupWords: View {
    let first: String
    var second: String?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            if let second { line(first, second).fixedSize() }
            line(first, nil)
        }
        .frame(height: PopupParts.words)
        .contentTransition(.opacity)
    }

    private func line(_ first: String, _ second: String?) -> some View {
        (
            Text(first).foregroundColor(V6Palette.paper.opacity(0.92)).fontWeight(.semibold)
                + Text(second.map { "  \($0)" } ?? "").foregroundColor(V6Palette.paper.opacity(0.62))
        )
        .font(.system(size: 11))
        .monospacedDigit()
        .lineLimit(1)
        .truncationMode(.middle)
    }
}

/// A popup's figure, beside the cutout. It keeps its end where it is as it
/// gets longer.
struct PopupFigure: View {
    let value: String
    var unit = ""
    /// The longest it'll be.
    var widest: String?
    var isDim = false

    var body: some View {
        ZStack(alignment: .trailing) {
            if let widest { text(widest).hidden() }
            text(value)
        }
        .foregroundStyle(V6Palette.paper.opacity(isDim ? 0.62 : 0.96))
    }

    private func text(_ value: String) -> some View {
        (
            Text(value).font(.system(size: 14.5, weight: .semibold))
                + Text(unit).font(.system(size: 10.5, weight: .semibold)).foregroundColor(V6Palette.paper.opacity(0.7))
        )
        .monospacedDigit()
        .lineLimit(1)
        .fixedSize()
    }
}
