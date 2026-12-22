import AppKit
import SwiftUI

/// The shape the notch grows from and to while a gauge shows.
struct NotchGaugeLayout: Equatable {
    /// What's there already: the pill, the bare cutout, or nothing.
    var rest: CGSize
    var grown: CGSize
    /// The gauge's row starts below this.
    var top: CGFloat
    var row: CGFloat

    static let contentWidth: CGFloat = 256
    static let rowHeight: CGFloat = 36
    static let namedRowHeight: CGFloat = 50

    /// `cutout` is the width of the hardware notch, 0 without one; `pill`
    /// that of the closed notch showing on this display, 0 when it's tucked
    /// away or on another one.
    init(cutout: CGFloat, closedHeight: CGFloat, pill: CGFloat, isNamed: Bool) {
        row = isNamed ? Self.namedRowHeight : Self.rowHeight
        if cutout > 0 || pill > 0 {
            top = closedHeight
            // Bare, it starts a hair inside the cutout, so nothing peeks out.
            rest = pill > cutout
                ? CGSize(width: pill, height: closedHeight)
                : CGSize(width: max(0, cutout - 4), height: max(0, closedHeight - 2))
        } else {
            top = 0
            rest = CGSize(width: Self.contentWidth - 40, height: 0)
        }
        grown = CGSize(width: max(Self.contentWidth, cutout + 56, pill), height: top + row)
    }
}

/// Shows the gauge on the display it's about, joined to the notch where
/// there is one. It has a window of its own, just under the notch's: the pill
/// keeps its place and its content on top, and a full-screen app, which hides
/// the notch, still gets the gauge.
@MainActor
final class NotchGaugePresenter {
    private weak var model: AppModel?
    private var panel: WindowPanel?

    init(model: AppModel) {
        self.model = model
        let gauge = model.tools.context.gauge
        gauge.onPresent = { [weak self] in self?.present($0) }
        gauge.onDismiss = { [weak self] in self?.dismiss() }
    }

    /// Room for the outward curve at the top, and for the bar's give.
    static let margin: CGFloat = 16

    private func present(_ reading: NotchGauge.Reading) {
        guard let model else { return }
        let controller = model.overlay.overlayPanelController
        let notchScreen = controller.placedScreen
        guard let screen = reading.display.flatMap(Self.screen) ?? notchScreen ?? NSScreen.main else { return }
        let hasNotch = screen == notchScreen && controller.isShowing
        let isOut = hasNotch && (!model.shouldCollapseClosedNotch || model.isPeeking)
        let layout = NotchGaugeLayout(
            cutout: screen.isNotchedScreen ? screen.notchSize.width : 0,
            closedHeight: screen.closedIslandHeight(density: model.islandDensity),
            pill: isOut ? model.measuredClosedSurfaceWidth : 0, isNamed: reading.name != nil
        )
        let panel = panel ?? WindowPanel(ignoresMouse: true, hasShadow: false)
        self.panel = panel
        panel.setView(NotchGaugeSurface(
            gauge: model.tools.context.gauge, layout: layout,
            earRadius: model.islandNotchTopCurve ? IslandChromeMetrics.closedEarRadius : 0,
            // The open notch shows it in its header instead.
            isCovered: { [weak model] in hasNotch && model?.notchStatus == .opened }
        ))
        let size = CGSize(width: layout.grown.width + Self.margin * 2, height: layout.grown.height + Self.margin)
        panel.setFrame(CGRect(
            x: (screen.frame.midX - size.width / 2).rounded(), y: screen.frame.maxY - size.height,
            width: size.width, height: size.height
        ), display: true)
        if hasNotch, let number = controller.windowNumber {
            panel.order(.below, relativeTo: number)
        } else {
            panel.orderFrontRegardless()
        }
    }

    /// Nothing is kept between presses.
    private func dismiss() {
        panel?.orderOut(nil)
        panel = nil
    }

    private static func screen(_ id: UInt32) -> NSScreen? {
        NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
        }
    }
}

/// Black, flush with the top of the screen, growing out of the notch.
struct NotchGaugeSurface: View {
    let gauge: NotchGauge
    let layout: NotchGaugeLayout
    var earRadius: CGFloat = 0
    var isCovered: @MainActor () -> Bool = { false }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Follows `isShown` a step behind, so the first frame is the notch as it was.
    @State var isGrown = false

    var body: some View {
        ZStack(alignment: .top) {
            GrowingGaugeShape(progress: isGrown || reduceMotion ? 1 : 0, layout: layout, earRadius: earRadius)
                .fill(V6Palette.ink)
            if let reading = gauge.reading {
                NotchGaugeBar(reading: reading, push: gauge.push)
                    .padding(.horizontal, 18)
                    .frame(width: NotchGaugeLayout.contentWidth, height: layout.row)
                    .padding(.top, layout.top)
                    .opacity(isGrown ? 1 : 0)
                    .scaleEffect(isGrown || reduceMotion ? 1 : 0.92, anchor: .top)
            }
        }
        .frame(
            width: layout.grown.width + NotchGaugePresenter.margin * 2,
            height: layout.grown.height + NotchGaugePresenter.margin, alignment: .top
        )
        .opacity(isCovered() || (reduceMotion && !isGrown) ? 0 : 1)
        .onAppear { grow(gauge.isShown) }
        .onChange(of: gauge.isShown) { _, shown in grow(shown) }
    }

    private func grow(_ grows: Bool) {
        withAnimation(
            reduceMotion ? .easeOut(duration: 0.15)
                : grows ? .spring(response: 0.3, dampingFraction: 0.74) : .smooth(duration: 0.3)
        ) { isGrown = grows }
    }
}

/// From the notch as it is to the notch with a row more, about its middle.
struct GrowingGaugeShape: Shape {
    var progress: CGFloat
    let layout: NotchGaugeLayout
    let earRadius: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let width = layout.rest.width + (layout.grown.width - layout.rest.width) * progress
        let height = layout.rest.height + (layout.grown.height - layout.rest.height) * progress
        guard height > 0.5, width > 0 else { return Path() }
        let radius = min(18, height / 2, width / 2)
        return GrowingNotchShape.surfacePath(
            x: rect.midX - width / 2, width: width, height: height, bottomRadius: radius,
            // The bare cutout has none: they'd peek out beside it.
            earRadius: min(earRadius * min(max(progress, 0), 1), max(0, height - radius))
        )
    }
}

/// The gauge itself: what it is, how much, and the figure.
struct NotchGaugeBar: View {
    let reading: NotchGauge.Reading
    var push = NotchGauge.Push()
    /// In the open notch's header: one short line.
    var isCompact = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 5) {
            if let name = reading.name, !isCompact {
                Text(name)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(V6Palette.paper.opacity(0.6))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            HStack(spacing: isCompact ? 7 : 10) {
                Image(systemName: reading.symbol, variableValue: reading.symbolValue)
                    .font(.system(size: isCompact ? 11 : 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(reading.isOff ? 0.6 : 0.95))
                    .frame(width: isCompact ? 17 : 20)
                    .contentTransition(.symbolEffect(.replace))
                track
                    .frame(height: isCompact ? 5 : 7)
                    .keyframeAnimator(initialValue: 1.0, trigger: reduceMotion ? 0 : push.count) { track, stretch in
                        track.scaleEffect(x: stretch, y: 2 - stretch, anchor: push.isAtTop ? .leading : .trailing)
                    } keyframes: { _ in
                        SpringKeyframe(1.045, duration: 0.09, spring: .snappy)
                        SpringKeyframe(1.0, duration: 0.3, spring: .bouncy)
                    }
                Text(SystemMetricsFormat.percent(reading.level))
                    .font(.system(size: isCompact ? 10.5 : 12, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(reading.isOff ? 0.55 : 0.85))
                    .frame(width: isCompact ? 31 : 36, alignment: .trailing)
            }
        }
        .animation(.smooth(duration: 0.2), value: reading.isOff)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(reading.label.capitalized)
        .accessibilityValue(reading.isOff ? "Off" : SystemMetricsFormat.percent(reading.level))
    }

    private var track: some View {
        GeometryReader { geometry in
            let level = min(max(reading.level, 0), 1)
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.2))
                Capsule()
                    .fill(.white.opacity(reading.isOff ? 0.4 : 0.96))
                    // Never narrower than its own round end.
                    .frame(width: level > 0 ? max(geometry.size.height, geometry.size.width * level) : 0)
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.16), value: reading.level)
    }
}
