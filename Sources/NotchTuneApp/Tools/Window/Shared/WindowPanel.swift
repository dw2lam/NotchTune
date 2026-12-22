import AppKit
import SwiftUI

/// A borderless, see-through panel that floats over other apps without
/// taking the front from them. The view inside draws its own background.
final class WindowPanel: NSPanel {
    private let takesKeys: Bool
    var onCancel: (() -> Void)?

    init(level: NSWindow.Level = .statusBar, takesKeys: Bool = false, ignoresMouse: Bool = false, hasShadow: Bool = true) {
        self.takesKeys = takesKeys
        super.init(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true
        )
        self.level = level
        self.hasShadow = hasShadow
        ignoresMouseEvents = ignoresMouse
        isOpaque = false
        backgroundColor = .clear
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        appearance = NSAppearance(named: .darkAqua)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { takesKeys }
    override func cancelOperation(_ sender: Any?) { onCancel?() }

    /// Fills the panel with `view` and returns the size it wants.
    @discardableResult
    func setView(_ view: some View, maximum: CGSize = CGSize(width: 4000, height: 4000)) -> CGSize {
        let hosting = FirstClickHostingView(rootView: view)
        hosting.sizingOptions = []
        contentView = hosting
        return NSHostingController(rootView: view).sizeThatFits(in: maximum)
    }

    /// `frame` in the window server's top-left coordinates.
    func place(_ frame: CGRect) {
        guard let top = NSScreen.screens.first?.frame.maxY else { return }
        setFrame(frame.flipped(top: top), display: true)
    }
}

/// Takes the first click even though its panel is never in front.
private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The dark, slightly see-through surface the window features' panels share.
struct WindowPanelSurface: View {
    var radius: CGFloat = 20

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            WindowBlur().clipShape(shape)
            shape.fill(Color.black.opacity(0.62))
            shape.strokeBorder(V6Palette.paper.opacity(0.12), lineWidth: 0.5)
        }
    }
}

private struct WindowBlur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}
