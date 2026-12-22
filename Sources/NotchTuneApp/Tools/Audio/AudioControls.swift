import SwiftUI

/// The Audio tab's level bar: click or drag anywhere on it. Drawn in SwiftUI
/// because AppKit's own slider turns grey in the notch, which is never the
/// key window.
struct AudioLevelSlider: View {
    let label: String
    let value: Double
    /// 2 for an app that can go past its own volume; 100% is then marked.
    var maximum: Double = 1
    var isDimmed = false
    let onChange: (Double) -> Void

    @State private var dragged: Double?
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let height: CGFloat = 20

    var body: some View {
        let shown = min(max(dragged ?? value, 0), maximum)
        let isActive = isEnabled && (isHovered || dragged != nil)
        GeometryReader { geometry in
            let width = geometry.size.width
            let track: CGFloat = isActive ? 7 : 5
            let filled = width * shown / maximum
            ZStack(alignment: .leading) {
                Capsule().fill(V6Palette.paper.opacity(0.13))
                // Past 100% the bar warms up.
                Rectangle()
                    .fill(IslandDesignPalette.Status.waitingAggregate)
                    .frame(width: filled)
                Rectangle()
                    .fill(V6Palette.paper.opacity(isActive ? 0.95 : 0.8))
                    .frame(width: min(filled, width / maximum))
            }
            .frame(height: track)
            .clipShape(Capsule())
            .overlay(alignment: .leading) {
                if maximum > 1 {
                    Capsule()
                        .fill(V6Palette.paper.opacity(0.45))
                        .frame(width: 1.5, height: 10)
                        .offset(x: width / maximum - 0.75)
                }
            }
            .overlay(alignment: .leading) {
                if isActive {
                    Circle()
                        .fill(V6Palette.paper)
                        .frame(width: 13, height: 13)
                        .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
                        .offset(x: min(max(filled - 6.5, 0), width - 13))
                }
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        guard width > 0 else { return }
                        let next = min(max(drag.location.x / width, 0), 1) * maximum
                        dragged = maximum > 1 ? MixerLogic.snapped(next, maximum: maximum) : next
                        onChange(next)
                    }
                    .onEnded { _ in dragged = nil }
            )
        }
        .frame(height: Self.height)
        .opacity(isEnabled ? (isDimmed ? 0.4 : 1) : 0.3)
        .onHover { isHovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isActive)
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue("\(MixerLogic.percent(shown))%")
        .accessibilityAdjustableAction { direction in
            let step = direction == .increment ? 0.05 : -0.05
            onChange(min(max(value + step, 0), maximum))
        }
    }
}

extension View {
    /// Has the hub follow the levels while this card is on screen.
    func followsLevels(_ hub: AudioHub, for feature: ToolFeatureID, isLive: Bool) -> some View {
        onChange(of: isLive, initial: true) { _, live in hub.setShown(feature, live) }
            .onDisappear { hub.setShown(feature, false) }
    }
}

/// A slider's number, wide enough that the row never shifts.
struct AudioPercent: View {
    let value: Double
    var isMuted = false

    var body: some View {
        Text(isMuted ? "Muted" : "\(MixerLogic.percent(value))%")
            .font(.system(size: 11, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(V6Palette.paper.opacity(isMuted ? 0.4 : 0.62))
            .frame(width: 38, alignment: .trailing)
            .accessibilityHidden(true)
    }
}

/// A small round button on a card.
struct AudioIconButton: View {
    let symbol: String
    let label: String
    var tint: Color = V6Palette.paper.opacity(0.75)
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 24, height: 24)
                .background(Circle().fill(V6Palette.paper.opacity(isHovered ? 0.14 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(NotchPlainButtonStyle())
        .onHover { isHovered = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}

/// A capsule with a word in it, for a card's title row.
struct AudioCapsuleButton: View {
    let title: String
    var symbol: String?
    var isOn = false
    var onTint: Color = V6Palette.paper
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            AudioCapsuleLabel(title: title, symbol: symbol, isOn: isOn, onTint: onTint, isHovered: isHovered)
        }
        .buttonStyle(NotchPlainButtonStyle())
        .onHover { isHovered = $0 }
        .accessibilityLabel(title)
    }
}

struct AudioCapsuleLabel: View {
    let title: String
    var symbol: String?
    var isOn = false
    var onTint: Color = V6Palette.paper
    var isHovered = false

    var body: some View {
        HStack(spacing: 5) {
            if let symbol { Image(systemName: symbol).font(.system(size: 10, weight: .semibold)) }
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .foregroundStyle(isOn ? V6Palette.ink : V6Palette.paper.opacity(isHovered ? 1 : 0.82))
        .padding(.horizontal, 10)
        .frame(height: 22)
        .background(Capsule().fill(isOn ? AnyShapeStyle(onTint) : AnyShapeStyle(V6Palette.paper.opacity(isHovered ? 0.16 : 0.1))))
        .contentShape(Capsule())
    }
}

/// A line of small print with a symbol, and a button when something can be
/// done about it.
struct AudioNote: View {
    let symbol: String
    let text: String
    var tint: Color = V6Palette.paper.opacity(0.5)
    var button: String?
    var action: () -> Void = {}

    var body: some View {
        HStack(alignment: .center, spacing: 7) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(tint)
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(V6Palette.paper.opacity(0.6))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            if let button { AudioCapsuleButton(title: button, action: action) }
        }
        .accessibilityElement(children: .combine)
    }
}
