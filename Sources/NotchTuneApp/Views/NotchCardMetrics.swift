import SwiftUI

/// The open notch's own scale. It hangs over what someone is working on, so
/// its cards sit close: every tab's cards take their spacing from here.
enum NotchCardMetrics {
    static let padding: CGFloat = 10
    static let spacing: CGFloat = 7
    /// Over the tab bar and under it.
    static let barTop: CGFloat = 5
    static let barBottom: CGFloat = 7
    /// What a tab's window needs beyond its content: the bar, the space
    /// around it and a little under the cards.
    static let chrome: CGFloat = 42
    /// The Music tab's cover, which sets the tab's height.
    static let cover: CGFloat = 132
}
