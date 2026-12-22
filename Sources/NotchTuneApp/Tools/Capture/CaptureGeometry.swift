// Ported from Vorssaint (Services/QuickTools/ScreenshotSupport.swift, ScreenshotCapturePolicy.swift,
// Services/Recorder/RecorderSupport.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import CoreGraphics

/// Part of a display, in points from its top left corner.
struct CaptureArea: Equatable, Sendable {
    let display: CGDirectDisplayID
    let rect: CGRect
}

/// What the user picked. Window frames are in the window server's space:
/// points, from the top left corner of the main display.
enum CaptureTarget: Equatable, Sendable {
    case area(CaptureArea)
    case window(CGWindowID, frame: CGRect)
    case display(CGDirectDisplayID)
}

/// A window that can be picked, frontmost first in lists.
struct CaptureWindow: Equatable, Sendable {
    let id: CGWindowID
    let owner: pid_t
    let frame: CGRect
    var isUntitled = false
}

enum CaptureGeometry {
    /// Below this a drag was a click.
    static let minimumDrag: CGFloat = 5

    /// The rectangle between two corners, inside `bounds`. `square` keeps
    /// the sides equal (Shift).
    static func dragRect(from start: CGPoint, to end: CGPoint, square: Bool, in bounds: CGRect) -> CGRect {
        var dx = end.x - start.x, dy = end.y - start.y
        if square {
            let side = max(abs(dx), abs(dy))
            dx = dx < 0 ? -side : side
            dy = dy < 0 ? -side : side
        }
        let rect = CGRect(x: min(start.x, start.x + dx), y: min(start.y, start.y + dy), width: abs(dx), height: abs(dy))
        let clipped = rect.intersection(bounds)
        return clipped.isNull ? .zero : clipped
    }

    /// Moves a selection without leaving `bounds` (Space while dragging).
    static func moved(_ rect: CGRect, by delta: CGSize, in bounds: CGRect) -> CGRect {
        var result = rect.offsetBy(dx: delta.width, dy: delta.height)
        result.origin.x = min(max(result.minX, bounds.minX), max(bounds.minX, bounds.maxX - rect.width))
        result.origin.y = min(max(result.minY, bounds.minY), max(bounds.minY, bounds.maxY - rect.height))
        return result
    }

    /// The front window under a point.
    static func window(at point: CGPoint, in windows: [CaptureWindow]) -> CaptureWindow? {
        windows.first { $0.frame.contains(point) }
    }

    /// Outline windows other apps draw around the one in use (window
    /// managers do): untitled, another app's, and evenly 1–32 points larger.
    static func decorations(frontToBack windows: [CaptureWindow]) -> Set<CGWindowID> {
        var found: Set<CGWindowID> = []
        for (index, window) in windows.enumerated() where window.isUntitled {
            let neighbours = [index - 1, index + 1].filter(windows.indices.contains)
            if neighbours.contains(where: { surrounds(window, windows[$0]) }) { found.insert(window.id) }
        }
        return found
    }

    private static func surrounds(_ outline: CaptureWindow, _ window: CaptureWindow) -> Bool {
        guard outline.owner != window.owner else { return false }
        let margins = [
            window.frame.minX - outline.frame.minX, window.frame.minY - outline.frame.minY,
            outline.frame.maxX - window.frame.maxX, outline.frame.maxY - window.frame.maxY,
        ]
        guard let least = margins.min(), let most = margins.max() else { return false }
        // A point of slack absorbs rounding.
        return least >= 1 && most <= 32 && most - least <= 1
    }

    // MARK: Video sizes

    static let minimumVideoSide: CGFloat = 32

    /// Encoders reject or silently adjust odd sizes.
    static func evenSize(_ size: CGSize) -> CGSize {
        func even(_ side: CGFloat) -> CGFloat {
            guard side.isFinite else { return minimumVideoSide }
            let whole = max(minimumVideoSide, side.rounded(.down))
            return whole.truncatingRemainder(dividingBy: 2) == 0 ? whole : whole - 1
        }
        return CGSize(width: even(size.width), height: even(size.height))
    }

    /// The recorded area in whole, even pixels, kept on its display. Shrinks
    /// rather than shifts, so it never covers something that wasn't picked,
    /// unless it's smaller than a video can be.
    static func videoRect(_ rect: CGRect, scale: CGFloat, display: CGSize) -> CGRect {
        let bounds = CGRect(x: 0, y: 0, width: display.width * scale, height: display.height * scale)
        let pixels = CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale)
        let clamped = pixels.intersection(bounds)
        guard !clamped.isNull else { return CGRect(origin: .zero, size: evenSize(bounds.size)) }
        let size = evenSize(clamped.size)
        let origin = CGPoint(
            x: max(0, min(clamped.minX.rounded(.down), bounds.maxX - size.width)),
            y: max(0, min(clamped.minY.rounded(.down), bounds.maxY - size.height))
        )
        return CGRect(origin: origin, size: size)
    }

    /// `size` fitted within `longestSide`, never enlarged, even on both sides.
    static func fitted(_ size: CGSize, longestSide: Int?) -> CGSize {
        let longest = max(size.width, size.height, 1)
        let factor = longestSide.map { min(1, CGFloat($0) / longest) } ?? 1
        func even(_ side: CGFloat) -> CGFloat { max(2, (side * factor / 2).rounded() * 2) }
        return CGSize(width: even(size.width), height: even(size.height))
    }
}
