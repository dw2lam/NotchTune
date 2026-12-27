import SwiftUI

/// How the notch moves. Only its opening has a spring to it: the panel, and a
/// popup growing out of the closed notch. Everything after that, whatever
/// changes in it or is changed by hand, goes to where it's going and stops,
/// with no overshoot and without anything growing under a press.
enum NotchMotion {
    /// The closed notch, or what's in the open one, taking another size.
    static let steady = Animation.smooth(duration: 0.35)
    /// A level going to its new place: quick enough for a key that repeats.
    static let turns = Animation.smooth(duration: 0.22)
    /// A wheel has weight: it rolls a little too far, and back.
    static let wheel = Animation.spring(duration: 0.36, bounce: 0.38)
}

extension View {
    /// A press in the notch: it goes a little dark, and stays the size it is.
    func notchPressDim(_ isPressed: Bool) -> some View {
        opacity(isPressed ? 0.68 : 1).animation(.easeOut(duration: 0.12), value: isPressed)
    }
}
