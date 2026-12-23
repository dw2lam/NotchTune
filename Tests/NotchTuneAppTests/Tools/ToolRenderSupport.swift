import AppKit
import SwiftUI
@testable import NotchTuneApp

/// Draws a feature's view offscreen on the notch's black, at the notch's
/// content width, and returns its size. Set `NOTCHTUNE_TOOLS_RENDER_DIR` to
/// also write `<name>.png`. Never touches the screen.
@MainActor
@discardableResult
func renderToolView(
    _ view: some View,
    name: String,
    width: CGFloat = OverlayPanelController.preferredNotchOpenedPanelWidth - 32,
    settles: TimeInterval = 0
) throws -> CGSize {
    let hosting = NSHostingView(rootView: view
        .frame(width: width)
        .fixedSize(horizontal: false, vertical: true)
        .padding(16)
        .background(Color.black)
        .environment(\.colorScheme, .dark))
    let window = NSWindow(
        contentRect: NSRect(x: -20000, y: -20000, width: width + 32, height: 400),
        styleMask: [.borderless], backing: .buffered, defer: false
    )
    window.isReleasedWhenClosed = false
    window.contentView = hosting
    defer { window.close() }
    let size = hosting.fittingSize
    window.setContentSize(size)
    hosting.layoutSubtreeIfNeeded()
    // What plays as it appears is drawn once it has.
    if settles > 0 { RunLoop.main.run(until: .now.addingTimeInterval(settles)) }
    if let directory = ProcessInfo.processInfo.environment["NOTCHTUNE_TOOLS_RENDER_DIR"],
       let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])?
            .write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
    }
    return size
}
