import SwiftUI

/// A card on the wheel: what it looks like, over its name.
struct NotchLibraryCard: View, @MainActor Equatable {
    let model: AppModel
    let item: NotchLibraryItem
    let title: String
    let isOn: Bool
    let isMatch: Bool
    /// Counts up each time it's added, for the pop.
    let pops: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func == (a: Self, b: Self) -> Bool {
        a.item == b.item && a.isOn == b.isOn && a.isMatch == b.isMatch && a.pops == b.pops && a.title == b.title
    }

    private static let captionHeight: CGFloat = 28

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        VStack(spacing: 0) {
            picture
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            HStack(spacing: 5) {
                Image(systemName: item.symbol)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.55))
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1)
                Spacer(minLength: 0)
                if isOn {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.black, IslandDesignPalette.Status.completed)
                        .transition(.scale(scale: 0.2).combined(with: .opacity))
                }
            }
            .padding(.horizontal, 10)
            .frame(height: Self.captionHeight)
            .background(Color(white: 0.13))
        }
        .background(Color(white: 0.075))
        .clipShape(shape)
        .overlay { shape.strokeBorder(.white.opacity(0.13), lineWidth: 0.75) }
        .saturation(isMatch ? 1 : 0)
        .opacity(isMatch ? 1 : 0.35)
        .contentShape(shape)
        .keyframeAnimator(initialValue: 1.0, trigger: reduceMotion ? 0 : pops) { card, scale in
            card.scaleEffect(scale)
        } keyframes: { _ in
            SpringKeyframe(1.09, duration: 0.14, spring: .snappy)
            SpringKeyframe(1.0, duration: 0.32, spring: .bouncy)
        }
    }

    @ViewBuilder
    private var picture: some View {
        switch item {
        case let .widget(widget):
            VitalsWidgetPreview(model: model, widget: widget)
        case let .feature(id):
            if let image = NotchLibraryPictures.image(id) {
                Color.clear.overlay(alignment: NotchLibraryPictures.isStrip(image.size) ? .center : .topLeading) {
                    let scale = NotchLibraryPictures.scale(image.size, to: NotchLibraryView.cardSize.width)
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: image.size.width * scale, height: image.size.height * scale)
                }
            } else {
                Image(systemName: item.symbol)
                    .font(.system(size: 32, weight: .medium))
                    .foregroundStyle(id.settingsPage.tint.gradient)
            }
        }
    }
}

/// A Vitals widget as it is right now, small.
private struct VitalsWidgetPreview: View {
    let model: AppModel
    let widget: VitalsWidget

    var body: some View {
        let width: CGFloat = widget.isFullWidth ? 520 : 250
        let scale = (NotchLibraryView.cardSize.width - 16) / width
        SystemPanelView(
            sampler: model.systemMetrics, layoutStore: model.vitalsLayout,
            isLive: false, lang: model.lang, preview: widget
        )
        .environment(model.fans)
        .frame(width: width)
        .fixedSize()
        .scaleEffect(scale)
        .frame(width: width * scale)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The features' pictures, drawn with made-up content
/// (`Resources/FeaturePictures`). Ones that only have options, nothing to
/// see, have none and show their symbol.
@MainActor
enum NotchLibraryPictures {
    private static var loaded: [ToolFeatureID: NSImage?] = [:]

    static func image(_ id: ToolFeatureID) -> NSImage? {
        if let known = loaded[id] { return known }
        let image = Bundle.appResources.url(forResource: "feature-\(id.rawValue)", withExtension: "webp")
            .flatMap(NSImage.init(contentsOf:))
        // Drawn at two pixels a point.
        if let rep = image?.representations.first {
            image?.size = NSSize(width: Double(rep.pixelsWide) / 2, height: Double(rep.pixelsHigh) / 2)
        }
        loaded[id] = image
        return image
    }

    /// A row or two: there's nothing to crop.
    static func isStrip(_ size: CGSize) -> Bool { size.height < 45 }

    /// Strips fit the card; the rest fill it with their top left corner,
    /// where the title and the first rows are.
    static func scale(_ size: CGSize, to width: CGFloat) -> CGFloat {
        isStrip(size) ? min((width - 16) / size.width, 1) : max(width / size.width, 0.8)
    }

    /// Let go of them with the library.
    static func unload() { loaded = [:] }
}
