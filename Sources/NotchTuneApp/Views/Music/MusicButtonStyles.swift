import SwiftUI

struct MusicPressButtonStyle: ButtonStyle {
    var haptic: HapticEvent = .buttons

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1.0)
            .animation(.spring(response: 0.35, dampingFraction: 0.7), value: configuration.isPressed)
            .notchHapticOnPress(configuration.isPressed, haptic)
    }
}

extension Button {
    func musicPressStyle() -> some View {
        buttonStyle(MusicPressButtonStyle())
    }
}
