// Ported from Vorssaint (Services/DockPreview/DockPreviewService.swift, Services/DockTileResolver.swift,
// Services/DockClick/DockClickSupport.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import ApplicationServices

enum DockEdge: String, Sendable { case bottom, left, right }

/// The Dock's own settings, as far as finding its icons goes. Only read.
struct DockLayout: Equatable, Sendable {
    var edge = DockEdge.bottom
    var hidesItself = false
    var tileSize: CGFloat = 64
    /// The largest an icon gets under the pointer.
    var hoverTileSize: CGFloat = 64

    init(edge: DockEdge = .bottom, hidesItself: Bool = false, tileSize: CGFloat = 64, hoverTileSize: CGFloat? = nil) {
        self.edge = edge
        self.hidesItself = hidesItself
        self.tileSize = tileSize
        self.hoverTileSize = hoverTileSize ?? tileSize
    }

    init(reading value: (String) -> Any?) {
        func number(_ key: String) -> Double? { (value(key) as? NSNumber)?.doubleValue }
        edge = (value("orientation") as? String).flatMap(DockEdge.init) ?? .bottom
        hidesItself = (value("autohide") as? NSNumber)?.boolValue ?? false
        tileSize = CGFloat(min(max(number("tilesize") ?? 64, 16), 256))
        // System Settings writes no large size until its slider moves.
        let large = CGFloat(min(max(number("largesize") ?? 128, 16), 256))
        let magnifies = (value("magnification") as? NSNumber)?.boolValue ?? false
        hoverTileSize = magnifies ? max(tileSize, large) : tileSize
    }

    /// The strip along the screen edge where Dock icons can be. Generous:
    /// it only decides whether asking the Dock is worth it.
    func strip(on screen: CGRect) -> CGRect {
        let depth = max(110, hoverTileSize * 1.4 + 40)
        return switch edge {
        case .bottom: CGRect(x: screen.minX, y: screen.maxY - depth, width: screen.width, height: depth)
        case .left: CGRect(x: screen.minX, y: screen.minY, width: depth, height: screen.height)
        case .right: CGRect(x: screen.maxX - depth, y: screen.minY, width: depth, height: screen.height)
        }
    }

    func isNear(_ point: CGPoint, screens: [WindowScreen]) -> Bool {
        screens.contains { $0.frame.contains(point) && strip(on: $0.frame).contains(point) }
    }
}

/// A running app's icon in the Dock.
struct DockIcon: Equatable, Sendable {
    let app: RunningApp
    let frame: CGRect
}

protocol DockAccess: Sendable {
    func layout() -> DockLayout
    /// The running app whose icon is under `point`. Waits for the Dock, a
    /// quarter of a second at most.
    func icon(at point: CGPoint) -> DockIcon?
}

struct LiveDockAccess: DockAccess {
    private static let bundleID = "com.apple.dock"

    func layout() -> DockLayout {
        DockLayout { CFPreferencesCopyAppValue($0 as CFString, Self.bundleID as CFString) }
    }

    func icon(at point: CGPoint) -> DockIcon? {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).first?.processIdentifier,
              Self.dockOwns(point, dock: dock, windows: WindowSystem.serverWindows(.optionOnScreenOnly)),
              var element = AXElement.app(dock, timeout: 0.25).element(at: point)
        else { return nil }
        // The icon itself, or a badge or label inside it.
        for _ in 0..<4 where element.role != "AXDockItem" {
            guard let parent = element.element(kAXParentAttribute) else { return nil }
            element = parent
        }
        guard element.role == "AXDockItem", element.subrole == "AXApplicationDockItem",
              element.bool("AXIsApplicationRunning") != false,
              let url = element.url(kAXURLAttribute), let frame = element.frame,
              let app = Self.app(at: url)
        else { return nil }
        return DockIcon(app: app, frame: frame)
    }

    /// Two copies of one app running at once can't be told apart by their
    /// icons, so neither is acted on.
    private static func app(at url: URL) -> RunningApp? {
        let path = url.resolvingSymlinksInPath().path
        let id = Bundle(url: url)?.bundleIdentifier
        let candidates = (id.map(NSRunningApplication.runningApplications(withBundleIdentifier:))
            ?? NSWorkspace.shared.runningApplications).filter {
                !$0.isTerminated && $0.activationPolicy == .regular
                    && $0.bundleURL?.resolvingSymlinksInPath().path == path
            }
        return candidates.count == 1 ? RunningApp(candidates[0]) : nil
    }

    /// Whether the Dock, not a window, menu or overlay above it, is what's
    /// under `point`.
    static func dockOwns(_ point: CGPoint, dock: pid_t, windows: [ServerWindow]) -> Bool {
        let level = Int(CGWindowLevelForKey(.dockWindow))
        for window in windows where window.alpha > 0.01 && window.frame.contains(point) {
            if window.pid == dock { return window.layer == level }
            // Click-through overlays (screen dimmers, NotchTune's own) cover
            // whole displays; anything smaller above the Dock is in the way.
            if window.layer > level, window.frame.width >= 1000, window.frame.height >= 600 { continue }
            return false
        }
        return false
    }
}
