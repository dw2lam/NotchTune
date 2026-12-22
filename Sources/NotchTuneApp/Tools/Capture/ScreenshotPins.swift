// Ported from Vorssaint (Services/QuickTools/ScreenshotPinController.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import Carbon.HIToolbox

/// Screenshots kept floating over the work. Drag to move, resize from the
/// edges, arrows nudge, double-click or Esc closes, right-click for more.
/// Costs a still window each; the only monitor exists while a pin lets
/// clicks through.
@MainActor
final class ScreenshotPins {
    private(set) var pins: [ScreenshotPinPanel] = []
    private var monitor: Any?

    func pin(_ picture: CaptureImage, copy: @escaping (CaptureImage) -> Void, save: @escaping (CaptureImage) -> Void) {
        guard let screen = NSScreen.captureUnderPointer?.visibleFrame else { return }
        let panel = ScreenshotPinPanel(picture: picture, frame: Self.frame(for: picture.pointSize, in: screen, index: pins.count))
        panel.copyPicture = { copy(picture) }
        panel.savePicture = { save(picture) }
        panel.owner = self
        pins.append(panel)
        panel.orderFrontRegardless()
    }

    /// Its real size, or as much of it as leaves room to work, each a little
    /// lower than the last so none hides another.
    static func frame(for size: CGSize, in screen: CGRect, index: Int) -> CGRect {
        let limit = min(screen.width, screen.height) * 0.55
        let ratio = min(1, limit / max(size.width, 1), limit / max(size.height, 1))
        let fitted = CGSize(width: max(90, size.width * ratio), height: max(60, size.height * ratio))
        let step = CGFloat(index % 5) * 26
        return CGRect(x: screen.midX - fitted.width / 2 + step, y: screen.midY - fitted.height / 2 - step, width: fitted.width, height: fitted.height)
    }

    func close(_ pin: ScreenshotPinPanel) {
        pin.orderOut(nil)
        pins.removeAll { $0 === pin }
        watchForReturn()
    }

    func closeAll() {
        for pin in pins { pin.orderOut(nil) }
        pins = []
        watchForReturn()
    }

    /// Without this a pin that lets clicks through could never be caught
    /// again: Option-click brings it back.
    func watchForReturn() {
        let needed = pins.contains(where: \.ignoresMouseEvents)
        if needed, monitor == nil {
            monitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                guard event.modifierFlags.contains(.option) else { return }
                MainActor.assumeIsolated {
                    let point = NSEvent.mouseLocation
                    for pin in self?.pins ?? [] where pin.frame.contains(point) { pin.ignoresMouseEvents = false }
                    self?.watchForReturn()
                }
            }
        } else if !needed, let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }
}

final class ScreenshotPinPanel: NSPanel {
    weak var owner: ScreenshotPins?
    var copyPicture: () -> Void = {}
    var savePicture: () -> Void = {}

    init(picture: CaptureImage, frame: CGRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel, .resizable], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        contentAspectRatio = CGSize(width: max(1, picture.image.width), height: max(1, picture.image.height))
        minSize = CGSize(width: 90, height: 60)
        contentView = PinView(image: picture.image)
    }

    override var canBecomeKey: Bool { true }

    func closePin() { owner?.close(self) }

    override func keyDown(with event: NSEvent) {
        let isCommand = event.modifierFlags.contains(.command)
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        var origin = frame.origin
        switch Int(event.keyCode) {
        case kVK_Escape: return closePin()
        case kVK_ANSI_W where isCommand: return closePin()
        case kVK_ANSI_C where isCommand: return copyPicture()
        case kVK_ANSI_S where isCommand: return savePicture()
        case kVK_LeftArrow: origin.x -= step
        case kVK_RightArrow: origin.x += step
        case kVK_UpArrow: origin.y += step
        case kVK_DownArrow: origin.y -= step
        default: return super.keyDown(with: event)
        }
        setFrameOrigin(origin)
    }

    private final class PinView: NSView {
        init(image: CGImage) {
            super.init(frame: .zero)
            wantsLayer = true
            layer?.contents = image
            layer?.contentsGravity = .resizeAspect
            layer?.cornerRadius = 7
            layer?.cornerCurve = .continuous
            layer?.masksToBounds = true
            layer?.borderWidth = 0.75
            layer?.borderColor = CGColor(gray: 0.6, alpha: 0.4)
            setAccessibilityElement(true)
            setAccessibilityRole(.image)
            setAccessibilityLabel("Pinned screenshot")
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        // Closing releases the window from inside this view's own event, so
        // a late menu choice may find it gone.
        private var pin: ScreenshotPinPanel? { window as? ScreenshotPinPanel }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { pin?.closePin(); return }
            pin?.makeKey()
            super.mouseDown(with: event)
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            let menu = NSMenu()
            func add(_ title: String, _ action: Selector, to menu: NSMenu) -> NSMenuItem {
                let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
                item.target = self
                return item
            }
            _ = add("Copy", #selector(copyIt), to: menu)
            _ = add("Save", #selector(saveIt), to: menu)
            menu.addItem(.separator())
            let opacity = NSMenu()
            for percent in [100, 85, 70, 50, 30] {
                let item = add("\(percent)%", #selector(setOpacity(_:)), to: opacity)
                item.tag = percent
                item.state = Int(((pin?.alphaValue ?? 1) * 100).rounded()) == percent ? .on : .off
            }
            menu.addItem(withTitle: "Opacity", action: nil, keyEquivalent: "").submenu = opacity
            let through = add("Let Clicks Through", #selector(letThrough), to: menu)
            through.toolTip = "Option-click the picture to catch it again."
            menu.addItem(.separator())
            _ = add("Close", #selector(closeIt), to: menu)
            _ = add("Close All Pins", #selector(closeThemAll), to: menu)
            return menu
        }

        @objc private func copyIt() { pin?.copyPicture() }
        @objc private func saveIt() { pin?.savePicture() }
        @objc private func setOpacity(_ item: NSMenuItem) { pin?.alphaValue = CGFloat(item.tag) / 100 }
        @objc private func letThrough() {
            pin?.ignoresMouseEvents = true
            pin?.owner?.watchForReturn()
        }
        @objc private func closeIt() { pin?.closePin() }
        @objc private func closeThemAll() { pin?.owner?.closeAll() }
    }
}
