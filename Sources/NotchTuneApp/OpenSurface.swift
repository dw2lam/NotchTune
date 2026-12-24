import SwiftUI

/// The size the open notch is to have. The window takes it (or keeps the
/// larger of the two while it shrinks) in one step; `IslandPanelView` glides
/// its outline there, so a new height costs one layout and not one a frame.
struct OpenSurface: Equatable {
    var size: CGSize
    /// False where it's just there: an opening, another display.
    var glides: Bool

    /// Just under the tabs' own transition, with no overshoot: the content
    /// and what holds it settle together.
    static let glide = Animation.smooth(duration: 0.36)
    /// The glide is over, to a fraction of a point.
    static let settled: TimeInterval = 0.5
}
