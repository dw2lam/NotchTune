import AppKit
import CoreGraphics

/// One display, in the coordinates Accessibility and the window server use:
/// points from the top-left corner of the main display.
struct WindowScreen: Equatable, Sendable {
    let id: CGDirectDisplayID
    let frame: CGRect
    /// Without the menu bar and the Dock.
    let visibleFrame: CGRect

    @MainActor
    static func current() -> [WindowScreen] {
        let screens = NSScreen.screens
        guard let top = screens.first?.frame.maxY else { return [] }
        return screens.map { screen in
            WindowScreen(
                id: screen.displayID ?? 0,
                frame: screen.frame.flipped(top: top),
                visibleFrame: screen.visibleFrame.flipped(top: top)
            )
        }
    }
}

extension CGRect {
    /// Between AppKit's bottom-left origin and the window server's top-left
    /// one; `top` is the main display's height. Its own inverse.
    func flipped(top: CGFloat) -> CGRect {
        CGRect(x: minX, y: top - maxY, width: width, height: height)
    }

    var center: CGPoint { CGPoint(x: midX, y: midY) }

    var area: CGFloat { isNull ? 0 : width * height }

    func isClose(to other: CGRect, tolerance: CGFloat = 8) -> Bool {
        abs(minX - other.minX) <= tolerance && abs(minY - other.minY) <= tolerance
            && abs(width - other.width) <= tolerance && abs(height - other.height) <= tolerance
    }
}

extension CGPoint {
    func distance(to other: CGPoint) -> CGFloat { hypot(x - other.x, y - other.y) }

    /// See `CGRect.flipped(top:)`.
    func flipped(top: CGFloat) -> CGPoint { CGPoint(x: x, y: top - y) }
}

extension [WindowScreen] {
    /// The display showing most of `frame`; the nearest one when none does.
    func containing(_ frame: CGRect) -> WindowScreen? {
        let best = self.max { $0.frame.intersection(frame).area < $1.frame.intersection(frame).area }
        if let best, best.frame.intersection(frame).area > 0 { return best }
        return self.min { $0.frame.center.distance(to: frame.center) < $1.frame.center.distance(to: frame.center) }
    }

    func containing(_ point: CGPoint) -> WindowScreen? {
        first { $0.frame.contains(point) }
    }
}

/// What the window server says about a window, front to back.
struct ServerWindow: Equatable, Sendable {
    var id: CGWindowID
    var pid: pid_t
    var layer: Int
    var alpha: Double = 1
    var frame: CGRect
    /// Only with Screen Recording.
    var title: String = ""
    var isOnScreen = true

    init(
        id: CGWindowID, pid: pid_t, layer: Int = 0, alpha: Double = 1, frame: CGRect, title: String = "",
        isOnScreen: Bool = true
    ) {
        self.id = id
        self.pid = pid
        self.layer = layer
        self.alpha = alpha
        self.frame = frame
        self.title = title
        self.isOnScreen = isOnScreen
    }

    init?(_ info: [String: Any]) {
        guard let id = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
              let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
              let bounds = info[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds)
        else { return nil }
        self.init(
            id: id, pid: pid, layer: (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0,
            alpha: (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1, frame: frame,
            title: info[kCGWindowName as String] as? String ?? "",
            isOnScreen: (info[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue ?? false
        )
    }

    /// Big and solid enough to be a real window rather than a helper surface.
    var looksLikeWindow: Bool {
        layer == 0 && alpha > 0.01 && frame.width >= 80 && frame.height >= 60
    }

    /// Above every app and over all of a display, like the window the Dock
    /// keeps there: there's nothing of it to see, and clicks go through.
    var isBackdrop: Bool { layer > 0 && frame.width >= 1000 && frame.height >= 600 }
}

extension [ServerWindow] {
    /// The app window under `point`, or nil when anything that isn't one (a
    /// menu, the Dock, another app's overlay) is above it. `ignoring` skips
    /// NotchTune's own click-through surfaces.
    func appWindow(at point: CGPoint, ignoring own: pid_t? = nil) -> ServerWindow? {
        for window in self where window.isOnScreen && window.alpha > 0.01 && window.frame.contains(point) {
            if window.isBackdrop || (window.pid == own && window.layer != 0) { continue }
            if window.layer < 0 { return nil }
            return window.looksLikeWindow ? window : nil
        }
        return nil
    }

    /// A menu is open anywhere: pop-up menus live at their own level.
    var hasOpenMenu: Bool {
        contains { $0.isOnScreen && $0.alpha > 0.01 && $0.layer == Int(CGWindowLevelForKey(.popUpMenuWindow)) }
    }
}
