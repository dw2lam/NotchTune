// Ported from Vorssaint (Services/QuickTools/ScreenshotSelectionController.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Picks part of the screen: drag an area, or click a window. One clear
/// panel per display, drawn with a few Core Animation shapes that change
/// only when the pointer does. Nothing is captured while it's up.
@MainActor
final class CaptureSelection {
    enum Mode: Equatable { case area, window }

    struct Request {
        var mode: Mode
        /// Whether windows can be picked at all.
        var allowsWindows = true
        /// What the picture is for ("record", "copy text from"…).
        var verb = "capture"
        var hidesNotchTune = true
        var ownTools: Set<CGWindowID> = []
    }

    /// Only one can be up, whichever feature asked.
    private static var current: CaptureSelection?
    static var isActive: Bool { current != nil }

    private(set) var mode: Mode
    let request: Request
    let windows: [CaptureWindow]
    private var panels: [CaptureOverlayPanel] = []
    private var completion: ((CaptureTarget?) -> Void)?
    private var screenObserver: (any NSObjectProtocol)?

    init(request: Request, windows: [CaptureWindow], completion: @escaping (CaptureTarget?) -> Void) {
        self.request = request
        self.windows = windows
        mode = request.allowsWindows ? request.mode : .area
        self.completion = completion
    }

    /// Shows the picker. `completion` gets nil when it was cancelled.
    static func pick(_ request: Request, completion: @escaping (CaptureTarget?) -> Void) {
        current?.finish(nil)
        let windows = request.allowsWindows
            ? CaptureWindows.pickable(hidesNotchTune: request.hidesNotchTune, ownTools: request.ownTools) : []
        let selection = CaptureSelection(request: request, windows: windows, completion: completion)
        current = selection
        selection.show()
    }

    static func cancel() { current?.finish(nil) }

    private func show() {
        CaptureCursor.allowInBackground(true)
        for screen in NSScreen.screens where screen.captureDisplayID != 0 {
            let panel = CaptureOverlayPanel(screen: screen)
            let view = CaptureOverlayView(
                selection: self, display: screen.captureDisplayID, origin: CGDisplayBounds(screen.captureDisplayID).origin,
                size: screen.frame.size, topInset: screen.safeAreaInsets.top, scale: screen.backingScaleFactor
            )
            panel.contentView = view
            panels.append(panel)
            panel.orderFrontRegardless()
        }
        let pointed = NSScreen.captureUnderPointer?.captureDisplayID
        let key = panels.first { ($0.contentView as? CaptureOverlayView)?.display == pointed } ?? panels.first
        key?.makeKey()
        (key?.contentView as? CaptureOverlayView)?.pointerMoved(toScreenPoint: NSEvent.mouseLocation)
        NSCursor.crosshair.set()
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.finish(nil) } }
        if panels.isEmpty { finish(nil) }
    }

    func toggleMode() {
        guard request.allowsWindows else { return }
        mode = mode == .area ? .window : .area
        for panel in panels { (panel.contentView as? CaptureOverlayView)?.modeChanged() }
    }

    /// The pointer went to another display: its panel takes the keys and
    /// the others drop their highlight.
    func pointerEntered(_ view: CaptureOverlayView) {
        view.window?.makeKey()
        for panel in panels {
            if let other = panel.contentView as? CaptureOverlayView, other !== view { other.clearHighlight() }
        }
    }

    func finish(_ target: CaptureTarget?) {
        guard let completion else { return }
        self.completion = nil
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        for panel in panels {
            panel.orderOut(nil)
            panel.contentView = nil
        }
        panels = []
        CaptureCursor.allowInBackground(false)
        NSCursor.arrow.set()
        if Self.current === self { Self.current = nil }
        completion(target)
    }
}

/// The window server ignores cursor changes from an app in the background,
/// and picking must not activate NotchTune. This lifts that while the picker
/// is up. Looked up at run time: without it the pointer stays an arrow.
enum CaptureCursor {
    private typealias Connection = @convention(c) () -> UInt32
    private typealias SetProperty = @convention(c) (UInt32, UInt32, CFString, CFTypeRef) -> CGError

    static func allowInBackground(_ allowed: Bool) {
        let handle = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
        guard let connection = dlsym(handle, "CGSMainConnectionID"), let property = dlsym(handle, "CGSSetConnectionProperty") else { return }
        let id = unsafeBitCast(connection, to: Connection.self)()
        _ = unsafeBitCast(property, to: SetProperty.self)(
            id, id, "SetsCursorInBackground" as CFString, (allowed ? kCFBooleanTrue : kCFBooleanFalse) as CFTypeRef
        )
    }
}

final class CaptureOverlayPanel: NSPanel {
    private let screenFrame: NSRect

    init(screen: NSScreen) {
        screenFrame = screen.frame
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        acceptsMouseMovedEvents = true
        animationBehavior = .none
        setFrame(screen.frame, display: false)
    }

    override var canBecomeKey: Bool { true }

    /// AppKit would push it below the menu bar.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { screenFrame }
}

/// One display of the picker. Coordinates are points from its top left.
final class CaptureOverlayView: NSView {
    let display: CGDirectDisplayID
    private weak var selection: CaptureSelection?
    /// The display's place in the window server's space.
    private let origin: CGPoint
    private let topInset: CGFloat

    private let shade = CAShapeLayer()
    private let outline = CAShapeLayer()
    private let badge = CALayer()
    private let badgeText = CATextLayer()
    private let guide: NSHostingView<CaptureGuide>

    private var dragStart: CGPoint?
    private var lastDrag: CGPoint = .zero
    private var isMoving = false
    private var rect: CGRect = .zero
    private var highlighted: CaptureWindow?

    init(selection: CaptureSelection, display: CGDirectDisplayID, origin: CGPoint, size: CGSize, topInset: CGFloat, scale: CGFloat) {
        self.selection = selection
        self.display = display
        self.origin = origin
        self.topInset = topInset
        guide = NSHostingView(rootView: CaptureGuide(
            mode: selection.mode, allowsWindows: selection.request.allowsWindows, verb: selection.request.verb
        ))
        super.init(frame: CGRect(origin: .zero, size: size))
        wantsLayer = true
        shade.fillRule = .evenOdd
        shade.fillColor = CGColor(gray: 0, alpha: 0.32)
        outline.fillColor = nil
        outline.strokeColor = CGColor(gray: 1, alpha: 0.95)
        outline.lineWidth = 1.5
        outline.shadowColor = .black
        outline.shadowOpacity = 0.45
        outline.shadowRadius = 2
        outline.shadowOffset = .zero
        badge.backgroundColor = CGColor(gray: 0.08, alpha: 0.88)
        badge.cornerRadius = 9
        badge.cornerCurve = .continuous
        badge.isHidden = true
        badgeText.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        badgeText.fontSize = 11
        badgeText.alignmentMode = .center
        badgeText.foregroundColor = CGColor(gray: 1, alpha: 0.95)
        badge.addSublayer(badgeText)
        for layer in [shade, outline, badge, badgeText] { layer.contentsScale = scale }
        for sublayer in [shade, outline, badge] { layer?.addSublayer(sublayer) }
        addSubview(guide)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect, .cursorUpdate], owner: self
        ))
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(selection.mode == .area ? "Drag to pick an area. Return takes the whole screen, Escape cancels." : "Click a window to pick it. Escape cancels.")
        layoutGuide()
        redraw()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    /// The hint never takes a click.
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func cursorUpdate(with event: NSEvent) { setCursor() }

    private func setCursor() {
        (selection?.mode == .window ? NSCursor.pointingHand : NSCursor.crosshair).set()
    }

    private func layoutGuide() {
        let size = guide.fittingSize
        guide.frame = CGRect(x: ((bounds.width - size.width) / 2).rounded(), y: max(topInset, 24) + 40, width: size.width, height: size.height)
    }

    func modeChanged() {
        guard let selection else { return }
        guide.rootView = CaptureGuide(mode: selection.mode, allowsWindows: selection.request.allowsWindows, verb: selection.request.verb)
        layoutGuide()
        setCursor()
        if let window { pointerMoved(toScreenPoint: window.convertPoint(toScreen: window.mouseLocationOutsideOfEventStream)) }
    }

    // MARK: Pointer

    override func mouseEntered(with event: NSEvent) {
        selection?.pointerEntered(self)
        setCursor()
    }

    override func mouseExited(with event: NSEvent) {
        if dragStart == nil { clearHighlight() }
    }

    override func mouseMoved(with event: NSEvent) {
        highlight(at: convert(event.locationInWindow, from: nil))
    }

    func pointerMoved(toScreenPoint point: NSPoint) {
        guard let window else { return }
        let local = convert(window.convertPoint(fromScreen: point), from: nil)
        if bounds.contains(local) { highlight(at: local) } else { clearHighlight() }
    }

    func clearHighlight() {
        guard highlighted != nil else { return }
        highlighted = nil
        redraw()
    }

    /// Lights up the window under the pointer while windows are picked.
    func highlight(at point: CGPoint) {
        guard let selection, dragStart == nil else { return }
        let found = selection.mode == .window ? windowUnder(point) : nil
        guard found != highlighted else { return }
        highlighted = found
        redraw()
    }

    private func windowUnder(_ point: CGPoint) -> CaptureWindow? {
        guard let selection, selection.request.allowsWindows else { return nil }
        return CaptureGeometry.window(at: CGPoint(x: point.x + origin.x, y: point.y + origin.y), in: selection.windows)
    }

    override func mouseDown(with event: NSEvent) { beginDrag(at: convert(event.locationInWindow, from: nil)) }

    override func mouseDragged(with event: NSEvent) {
        drag(to: convert(event.locationInWindow, from: nil), square: event.modifierFlags.contains(.shift))
    }

    override func mouseUp(with event: NSEvent) { endDrag(at: convert(event.locationInWindow, from: nil)) }
    override func rightMouseDown(with event: NSEvent) { selection?.finish(nil) }

    func beginDrag(at point: CGPoint) {
        dragStart = point
        lastDrag = point
        rect = .zero
    }

    func drag(to point: CGPoint, square: Bool = false) {
        guard let start = dragStart, selection?.mode == .area else { return }
        if isMoving {
            let moved = CaptureGeometry.moved(rect, by: CGSize(width: point.x - lastDrag.x, height: point.y - lastDrag.y), in: bounds)
            dragStart = CGPoint(x: start.x + moved.minX - rect.minX, y: start.y + moved.minY - rect.minY)
            rect = moved
        } else {
            rect = CaptureGeometry.dragRect(from: start, to: point, square: square, in: bounds)
        }
        lastDrag = point
        guide.isHidden = true
        redraw()
    }

    func endDrag(at point: CGPoint) {
        guard dragStart != nil else { return }
        dragStart = nil
        isMoving = false
        if selection?.mode == .area, rect.width >= CaptureGeometry.minimumDrag, rect.height >= CaptureGeometry.minimumDrag {
            selection?.finish(.area(CaptureArea(display: display, rect: rect)))
        } else if let window = windowUnder(point) {
            selection?.finish(.window(window.id, frame: window.frame))
        } else {
            rect = .zero
            guide.isHidden = false
            redraw()
        }
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        switch Int(event.keyCode) {
        case kVK_Escape: selection?.finish(nil)
        case kVK_Return, kVK_ANSI_KeypadEnter: selection?.finish(.display(display))
        case kVK_Space where dragStart != nil: isMoving = true
        case kVK_Space where !event.isARepeat: selection?.toggleMode()
        default: break // No beep while picking.
        }
    }

    override func keyUp(with event: NSEvent) {
        if Int(event.keyCode) == kVK_Space { isMoving = false }
    }

    // MARK: Drawing

    private var litRect: CGRect? {
        if rect.width > 0, rect.height > 0 { return rect }
        return highlighted.map { $0.frame.offsetBy(dx: -origin.x, dy: -origin.y) }
    }

    private func redraw() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let path = CGMutablePath()
        path.addRect(bounds)
        let isWindow = rect.isEmpty && highlighted != nil
        if let lit = litRect {
            let shape = isWindow
                ? CGPath(roundedRect: lit, cornerWidth: min(10, lit.width / 2), cornerHeight: min(10, lit.height / 2), transform: nil)
                : CGPath(rect: lit, transform: nil)
            path.addPath(shape)
            outline.path = shape
        } else {
            outline.path = nil
        }
        shade.frame = bounds
        outline.frame = bounds
        shade.path = path
        guard let lit = litRect else {
            badge.isHidden = true
            return
        }
        badgeText.string = "\(Int(lit.width.rounded())) × \(Int(lit.height.rounded()))"
        let width = ceil(badgeText.preferredFrameSize().width) + 18
        // Under the selection, or inside it at the bottom of the screen.
        let y = lit.maxY + 8 + 20 <= bounds.maxY ? lit.maxY + 8 : lit.maxY - 28
        let x = min(max(4, lit.midX - width / 2), bounds.maxX - width - 4)
        badge.frame = CGRect(x: x.rounded(), y: y.rounded(), width: width, height: 20)
        badgeText.frame = CGRect(x: 0, y: 3, width: width, height: 15)
        badge.isHidden = false
    }
}

/// The hint at the top of each display.
struct CaptureGuide: View {
    let mode: CaptureSelection.Mode
    let allowsWindows: Bool
    let verb: String

    var body: some View {
        HStack(spacing: 14) {
            Text(mode == .area ? "Drag to \(verb) an area" : "Click a window to \(verb) it")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(V6Palette.paper)
            if allowsWindows { key("Space", mode == .area ? "Windows" : "Area") }
            key("↩", "Whole screen")
            key("esc", "Cancel")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Capsule().fill(Color.black.opacity(0.82)))
        .overlay(Capsule().strokeBorder(V6Palette.paper.opacity(0.14), lineWidth: 0.75))
        .fixedSize()
    }

    private func key(_ name: String, _ meaning: String) -> some View {
        HStack(spacing: 5) {
            Text(name)
                .font(.system(size: 10.5, weight: .semibold))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(V6Palette.paper.opacity(0.16)))
            Text(meaning).font(.system(size: 11.5))
        }
        .foregroundStyle(V6Palette.paper.opacity(0.72))
    }
}

/// A small window of the capture tools: never activates NotchTune, floats
/// over every Space, closes with Esc once clicked.
final class CaptureFloatingPanel: NSPanel {
    var onCancel: (() -> Void)?

    init(size: CGSize) {
        super.init(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        animationBehavior = .none
        isMovableByWindowBackground = false
    }

    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onCancel?() }

    /// Its window server number, to keep it out of captures.
    var captureID: CGWindowID? { windowNumber > 0 ? CGWindowID(windowNumber) : nil }

    /// Fades in, unless motion is reduced.
    func appear() {
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        alphaValue = reduce ? 1 : 0
        orderFrontRegardless()
        guard !reduce else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            animator().alphaValue = 1
        }
    }
}
