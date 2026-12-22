import SwiftUI

struct IslandCompactButtonStyle: ButtonStyle {
    var tint: Color
    var haptic: HapticEvent = .buttons

    @Environment(\.islandControlGlass) private var usesGlass

    func makeBody(configuration: Configuration) -> some View {
        compactBody(configuration).notchHapticOnPress(configuration.isPressed, haptic)
    }

    @ViewBuilder
    private func compactBody(_ configuration: Configuration) -> some View {
        let label = configuration.label
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(tint == .secondary ? .white.opacity(usesGlass ? 0.8 : 0.7) : tint)
            .padding(.horizontal, usesGlass ? 12 : 10)
            .padding(.vertical, usesGlass ? 4 : 5)

        if usesGlass, LiquidGlass.isSupported {
            label
                .islandGlass(in: Capsule(), tint: tint == .secondary ? nil : tint.opacity(0.18))
                .opacity(configuration.isPressed ? 0.8 : 1)
        } else {
            label
                .background(
                    (tint == .secondary ? Color.white.opacity(0.08) : tint.opacity(0.15)),
                    in: Capsule()
                )
                .opacity(configuration.isPressed ? 0.7 : 1)
        }
    }
}

/// Approval / question actions. On a glass panel every kind is a Liquid Glass
/// capsule: `.secondary` (Deny) is plain glass, `.warning` (Allow) keeps its warm
/// orange as a prominent tint, `.primary` (Always / Submit) is paper-tinted.
/// Without glass it renders the original solid rounded-rect buttons unchanged.
struct IslandActionButtonStyle: ButtonStyle {
    enum Kind {
        case primary
        case secondary
        case warning
    }

    let kind: Kind
    var expands = false
    var haptic: HapticEvent = .confirm

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.islandControlGlass) private var usesGlass

    private static let warm = Color(red: 0.85, green: 0.55, blue: 0.15)

    func makeBody(configuration: Configuration) -> some View {
        Group {
            if usesGlass, LiquidGlass.isSupported {
                glassBody(configuration)
            } else {
                legacyBody(configuration)
            }
        }
        .notchHapticOnPress(configuration.isPressed, haptic)
    }

    // MARK: Glass

    private func glassBody(_ configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(glassForeground)
            .lineLimit(1)
            .frame(maxWidth: expands ? .infinity : nil)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .contentShape(Capsule())
            .islandGlass(
                in: Capsule(),
                tint: glassTint(configuration.isPressed),
                interactive: isEnabled
            )
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }

    private var glassForeground: Color {
        guard isEnabled else {
            return V6Palette.paper.opacity(0.4)
        }

        switch kind {
        case .primary:
            return .black.opacity(0.86)
        case .warning:
            return .white
        case .secondary:
            return V6Palette.paper.opacity(0.9)
        }
    }

    private func glassTint(_ isPressed: Bool) -> Color? {
        guard isEnabled else { return nil }

        let pressedFactor: Double = isPressed ? 0.8 : 1
        switch kind {
        case .primary:
            return V6Palette.paper.opacity(0.86 * pressedFactor)
        case .warning:
            return Self.warm.opacity(0.9 * pressedFactor)
        case .secondary:
            return isPressed ? .white.opacity(0.08) : nil
        }
    }

    // MARK: Legacy (macOS < 26, or glass turned off)

    private func legacyBody(_ configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11.8, weight: .semibold))
            .foregroundStyle(foregroundColor)
            .lineLimit(1)
            .frame(maxWidth: expands ? .infinity : nil)
            .padding(.horizontal, 13)
            .padding(.vertical, 8)
            .background(backgroundColor(configuration.isPressed), in: RoundedRectangle(cornerRadius: IslandRadius.inner, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: IslandRadius.inner, style: .continuous)
                    .strokeBorder(strokeColor, lineWidth: 1)
            )
            .opacity(configuration.isPressed ? 0.82 : 1)
    }

    private var foregroundColor: Color {
        guard isEnabled else {
            return V6Palette.paper.opacity(0.42)
        }

        switch kind {
        case .primary:
            return .black.opacity(0.88)
        case .warning:
            return .white
        case .secondary:
            return V6Palette.paper.opacity(0.78)
        }
    }

    private var strokeColor: Color {
        guard isEnabled else {
            return .white.opacity(0.07)
        }

        switch kind {
        case .primary:
            return V6Palette.paper.opacity(0.86)
        case .warning:
            return Self.warm.opacity(0.42)
        case .secondary:
            return .white.opacity(0.07)
        }
    }

    private func backgroundColor(_ isPressed: Bool) -> Color {
        guard isEnabled else {
            return Color.white.opacity(0.055)
        }

        let pressedFactor: Double = isPressed ? 0.78 : 1
        switch kind {
        case .primary:
            return V6Palette.paper.opacity(pressedFactor)
        case .warning:
            return Self.warm.opacity(pressedFactor)
        case .secondary:
            return Color.white.opacity(isPressed ? 0.11 : 0.065)
        }
    }
}
