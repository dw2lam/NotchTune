import SwiftUI

struct MusicPressButtonStyle: ButtonStyle {
    var haptic: HapticEvent = .buttons

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .notchPressDim(configuration.isPressed)
            .notchHapticOnPress(configuration.isPressed, haptic)
    }
}

extension Button {
    func musicPressStyle() -> some View {
        buttonStyle(MusicPressButtonStyle())
    }
}
