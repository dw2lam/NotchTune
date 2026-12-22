import AppKit
import SwiftUI

enum AppIcons {
    /// Asked for on every redraw, so read from disk only once.
    /// Links are followed first: Safari's own path is one, and would get an
    /// alias badge.
    @MainActor private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 48
        return cache
    }()

    @MainActor
    static func icon(_ app: RunningApp) -> NSImage {
        guard let path = app.bundlePath else {
            return NSRunningApplication(processIdentifier: app.pid)?.icon ?? NSWorkspace.shared.icon(for: .applicationBundle)
        }
        if let known = cache.object(forKey: path as NSString) { return known }
        let icon = NSWorkspace.shared.icon(forFile: (path as NSString).resolvingSymlinksInPath)
        cache.setObject(icon, forKey: path as NSString)
        return icon
    }
}

/// How big the pictures of windows are, in the switcher and Dock previews.
enum PreviewSize: String, CaseIterable, Sendable {
    case small, medium, large

    var width: CGFloat {
        switch self {
        case .small: 160
        case .medium: 208
        case .large: 272
        }
    }

    static var segments: [SettingsSegment<PreviewSize>] {
        [SettingsSegment(.small, "Small"), SettingsSegment(.medium, "Medium"), SettingsSegment(.large, "Large")]
    }
}

/// A window's picture, or its app's icon on a quiet tile when there is none.
struct WindowPicture: View {
    let window: AppWindow
    let image: CGImage?
    let width: CGFloat

    var body: some View {
        let height = (width * 0.625).rounded()
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        ZStack {
            shape.fill(V6Palette.paper.opacity(0.05))
            if let image {
                Image(decorative: image, scale: 2)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .padding(5)
                    .opacity(window.isMinimized || window.isHidden ? 0.55 : 1)
            } else {
                Image(nsImage: AppIcons.icon(window.app))
                    .resizable()
                    .frame(width: height * 0.5, height: height * 0.5)
                    .opacity(window.isMinimized || window.isHidden ? 0.55 : 1)
            }
        }
        .frame(width: width, height: height)
        .accessibilityHidden(true)
    }
}

/// Small marks for a window that isn't in view.
struct WindowStateBadges: View {
    let window: AppWindow

    var body: some View {
        HStack(spacing: 4) {
            if window.isMinimized { glyph("arrow.down.right.and.arrow.up.left", "Minimized") }
            if window.isHidden { glyph("eye.slash", "Hidden") }
            if window.isElsewhere { glyph("rectangle.on.rectangle", "On another desktop") }
        }
    }

    private func glyph(_ symbol: String, _ help: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(V6Palette.paper.opacity(0.5))
            .help(help)
            .accessibilityHidden(true)
    }
}

struct WindowCardButton: View {
    let symbol: String
    let label: String
    let run: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: run) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(V6Palette.paper.opacity(isHovered ? 1 : 0.8))
                .frame(width: 20, height: 20)
                .background(Circle().fill(Color.black.opacity(0.7)))
                .overlay(Circle().strokeBorder(V6Palette.paper.opacity(isHovered ? 0.45 : 0.18), lineWidth: 0.5))
                .contentShape(Circle())
        }
        .buttonStyle(NotchPlainButtonStyle())
        .onHover { isHovered = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}
