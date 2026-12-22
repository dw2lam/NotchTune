import SwiftUI

/// What the Everyday cards share, so Timers, Keep Awake and Quick Toggles
/// read as one page.
enum EverydayStyle {
    static let accent = IslandDesignPalette.Status.waitingAggregate
    static let controlHeight: CGFloat = 26

    static func paper(_ opacity: Double) -> Color { V6Palette.paper.opacity(opacity) }
}

/// A capsule button: a duration, a choice, a small action.
struct EverydayChip: View {
    enum Look { case plain, selected, prominent, destructive }

    let title: String
    var symbol: String?
    var look: Look = .plain
    var help: String?
    let action: () -> Void

    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 10.5, weight: .semibold))
                }
                if !title.isEmpty {
                    Text(title)
                        .font(.system(size: 11.5, weight: .medium))
                        .monospacedDigit()
                        .lineLimit(1)
                }
            }
            .foregroundStyle(foreground)
            .padding(.horizontal, title.isEmpty ? 8 : 10)
            .frame(height: EverydayStyle.controlHeight)
            .background(Capsule().fill(fill))
            .contentShape(Capsule())
        }
        .buttonStyle(NotchPlainButtonStyle())
        .fixedSize()
        .opacity(isEnabled ? 1 : 0.4)
        .onHover { isHovered = $0 }
        .help(help ?? "")
        .accessibilityLabel(help ?? title)
        .accessibilityAddTraits(look == .selected ? .isSelected : [])
    }

    private var foreground: Color {
        switch look {
        case .plain: EverydayStyle.paper(isHovered ? 1 : 0.82)
        case .selected: V6Palette.ink
        case .prominent: V6Palette.ink
        case .destructive: IslandDesignPalette.Status.waitingForApproval
        }
    }

    private var fill: Color {
        switch look {
        case .plain: EverydayStyle.paper(isHovered ? 0.16 : 0.09)
        case .selected: EverydayStyle.paper(isHovered ? 1 : 0.9)
        case .prominent: EverydayStyle.accent.opacity(isHovered ? 1 : 0.92)
        case .destructive: IslandDesignPalette.Status.waitingForApproval.opacity(isHovered ? 0.26 : 0.16)
        }
    }
}

/// A round glyph button.
struct EverydayIconButton: View {
    let symbol: String
    let help: String
    var size: CGFloat = EverydayStyle.controlHeight
    var isOn = false
    var isProminent = false
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(isProminent || isOn ? V6Palette.ink : EverydayStyle.paper(isHovered ? 1 : 0.75))
                .frame(width: size, height: size)
                .background(Circle().fill(fill))
                .contentShape(Circle())
        }
        .buttonStyle(NotchPlainButtonStyle())
        .onHover { isHovered = $0 }
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private var fill: Color {
        if isProminent { return EverydayStyle.accent.opacity(isHovered ? 1 : 0.92) }
        if isOn { return EverydayStyle.paper(isHovered ? 1 : 0.9) }
        return EverydayStyle.paper(isHovered ? 0.16 : 0.09)
    }
}

/// Two or three words in a row, the current one lit: a card's mode.
struct EverydayModePicker<Mode: Hashable>: View {
    let label: String
    let modes: [(Mode, String)]
    @Binding var selection: Mode

    var body: some View {
        HStack(spacing: 2) {
            ForEach(modes, id: \.0) { mode, title in
                let isSelected = mode == selection
                Button { selection = mode } label: {
                    Text(title)
                        .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(EverydayStyle.paper(isSelected ? 0.95 : 0.5))
                        .padding(.horizontal, 8)
                        .frame(height: 20)
                        .background(Capsule().fill(EverydayStyle.paper(isSelected ? 0.13 : 0)))
                        .contentShape(Capsule())
                }
                .buttonStyle(NotchPlainButtonStyle())
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

/// A question or a problem in place of a card's controls, so asking never
/// opens a window or moves the page.
struct EverydayPrompt: View {
    let symbol: String
    let title: String
    let detail: String
    var tint: Color = EverydayStyle.accent
    var dismissTitle = "Cancel"
    let actionTitle: String
    var isDestructive = false
    let onDismiss: () -> Void
    let onAction: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(EverydayStyle.paper(0.92))
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(EverydayStyle.paper(0.6))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            EverydayChip(title: dismissTitle, action: onDismiss)
            EverydayChip(title: actionTitle, look: isDestructive ? .destructive : .prominent, action: onAction)
        }
    }
}
