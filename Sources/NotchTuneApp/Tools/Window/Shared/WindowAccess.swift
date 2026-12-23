// Ported from Vorssaint (Services/WindowLayout/WindowLayoutService.swift,
// Services/EnhancedUserInterfaceSuspension.swift, Services/Switcher/WindowActivator.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import ApplicationServices

/// An Accessibility element. Every one gets a short messaging timeout: the
/// system's own is six seconds, and a hung app must cost a skipped step, not
/// a frozen one.
struct AXElement: @unchecked Sendable {
    let ref: AXUIElement

    init(_ ref: AXUIElement, timeout: Float = 0.35) {
        self.ref = ref
        AXUIElementSetMessagingTimeout(ref, timeout)
    }

    static func app(_ pid: pid_t, timeout: Float = 0.35) -> AXElement {
        AXElement(AXUIElementCreateApplication(pid), timeout: timeout)
    }

    func read(_ attribute: String) -> (value: CFTypeRef?, error: AXError) {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(ref, attribute as CFString, &value)
        return (error == .success ? value : nil, error)
    }

    func string(_ attribute: String) -> String? { read(attribute).value as? String }
    func bool(_ attribute: String) -> Bool? { (read(attribute).value as? NSNumber)?.boolValue }
    func url(_ attribute: String) -> URL? { read(attribute).value as? URL }

    func element(_ attribute: String) -> AXElement? {
        guard let value = read(attribute).value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return AXElement(value as! AXUIElement)
    }

    func elements(_ attribute: String) -> [AXElement]? {
        (read(attribute).value as? [AXUIElement])?.map { AXElement($0) }
    }

    private func axValue(_ attribute: String) -> AXValue? {
        guard let value = read(attribute).value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        return (value as! AXValue)
    }

    var origin: CGPoint? {
        var point = CGPoint.zero
        guard let value = axValue(kAXPositionAttribute), AXValueGetValue(value, .cgPoint, &point) else { return nil }
        return point
    }

    var size: CGSize? {
        var size = CGSize.zero
        guard let value = axValue(kAXSizeAttribute), AXValueGetValue(value, .cgSize, &size) else { return nil }
        return size
    }

    var frame: CGRect? {
        guard let origin, let size else { return nil }
        return CGRect(origin: origin, size: size)
    }

    var pid: pid_t? {
        var pid = pid_t(0)
        return AXUIElementGetPid(ref, &pid) == .success ? pid : nil
    }

    var role: String? { string(kAXRoleAttribute) }
    var subrole: String? { string(kAXSubroleAttribute) }

    @discardableResult
    func set(_ attribute: String, _ value: CFTypeRef) -> Bool {
        AXUIElementSetAttributeValue(ref, attribute as CFString, value) == .success
    }

    @discardableResult
    func setOrigin(_ origin: CGPoint) -> Bool {
        var origin = origin
        guard let value = AXValueCreate(.cgPoint, &origin) else { return false }
        return set(kAXPositionAttribute, value)
    }

    @discardableResult
    func setSize(_ size: CGSize) -> Bool {
        var size = size
        guard let value = AXValueCreate(.cgSize, &size) else { return false }
        return set(kAXSizeAttribute, value)
    }

    @discardableResult
    func perform(_ action: String) -> Bool {
        AXUIElementPerformAction(ref, action as CFString) == .success
    }

    /// The element at a point, asked of this app alone. The system-wide
    /// element would ask whichever app is there, and wait for a hung one.
    func element(at point: CGPoint) -> AXElement? {
        var element: AXUIElement?
        guard AXUIElementCopyElementAtPosition(ref, Float(point.x), Float(point.y), &element) == .success else {
            return nil
        }
        return element.map { AXElement($0) }
    }
}

/// A window of another app, by its owner and window-server number.
struct WindowHandle: Hashable, Sendable {
    let pid: pid_t
    let id: CGWindowID
    /// Nil in tests.
    var element: AXElement?

    static func == (a: Self, b: Self) -> Bool { a.pid == b.pid && a.id == b.id }

    func hash(into hasher: inout Hasher) {
        hasher.combine(pid)
        hasher.combine(id)
    }
}

struct WindowInfo: Equatable, Sendable {
    var handle: WindowHandle
    var title = ""
    var frame: CGRect
    var isMinimized = false
    var isFullscreen = false
    /// A document or dialog window, not a palette, popover or tooltip.
    var isStandard = true
}

/// Which corner or edge a window keeps when it won't take the size asked of
/// it: 0 left/top, 0.5 middle, 1 right/bottom.
struct WindowAnchor: Equatable, Sendable {
    var x: CGFloat
    var y: CGFloat

    static let topLeft = WindowAnchor(x: 0, y: 0)

    func frame(for size: CGSize, in target: CGRect) -> CGRect {
        CGRect(
            x: target.minX + (target.width - size.width) * x, y: target.minY + (target.height - size.height) * y,
            width: size.width, height: size.height
        )
    }
}

enum WindowButton: Sendable { case zoom, close }

/// Everything the window features do to other apps' windows. The calls wait
/// for the other app (each a fraction of a second at most), so make them
/// through `WindowWork`, off the main thread.
protocol WindowAccess: Sendable {
    /// Nil when the app didn't answer.
    func windows(of pid: pid_t) -> [WindowInfo]?
    func focusedWindow(of pid: pid_t) -> WindowInfo?
    func info(_ window: WindowHandle) -> WindowInfo?
    /// A window by its number, even one its app leaves out of its list
    /// because it's on another desktop. That search takes a moment.
    func find(_ id: CGWindowID, of pid: pid_t) -> WindowHandle?
    /// Moves and resizes; returns the frame the window ended up with.
    func setFrame(_ frame: CGRect, anchor: WindowAnchor, of window: WindowHandle) -> CGRect?
    /// One light step of a live move or resize.
    func nudge(_ window: WindowHandle, to frame: CGRect, resizing: Bool)
    @discardableResult func setMinimized(_ minimized: Bool, _ window: WindowHandle) -> Bool
    @discardableResult func setFullscreen(_ fullscreen: Bool, _ window: WindowHandle) -> Bool
    @discardableResult func close(_ window: WindowHandle) -> Bool
    @discardableResult func raise(_ window: WindowHandle) -> Bool
    /// The title-bar button under a point, with its window.
    func button(at point: CGPoint, pid: pid_t) -> (kind: WindowButton, frame: CGRect, window: WindowInfo)?
}

extension WindowAccess {
    func window(_ id: CGWindowID, of pid: pid_t) -> WindowInfo? {
        windows(of: pid)?.first { $0.handle.id == id }
    }
}

struct LiveWindowAccess: WindowAccess {
    private static let fullscreen = "AXFullScreen"
    private static let enhancedUserInterface = "AXEnhancedUserInterface"

    func windows(of pid: pid_t) -> [WindowInfo]? {
        let (value, error) = AXElement.app(pid).read(kAXWindowsAttribute)
        guard let elements = value as? [AXUIElement] else {
            // "No windows" is an answer; "couldn't reach it" isn't.
            return error == .noValue || error == .attributeUnsupported ? [] : nil
        }
        return elements.compactMap { describe(AXElement($0), pid: pid) }
    }

    func focusedWindow(of pid: pid_t) -> WindowInfo? {
        let app = AXElement.app(pid)
        guard let window = app.element(kAXFocusedWindowAttribute) ?? app.element(kAXMainWindowAttribute) else {
            return windows(of: pid)?.first { $0.isStandard && !$0.isMinimized }
        }
        return describe(window, pid: pid)
    }

    func info(_ window: WindowHandle) -> WindowInfo? {
        window.element.flatMap { describe($0, pid: window.pid) }
    }

    func find(_ id: CGWindowID, of pid: pid_t) -> WindowHandle? {
        window(id, of: pid)?.handle ?? WindowPrivate.element(of: id, pid: pid).map {
            WindowHandle(pid: pid, id: id, element: AXElement($0))
        }
    }

    private func describe(_ element: AXElement, pid: pid_t) -> WindowInfo? {
        guard let frame = element.frame else { return nil }
        let subrole = element.subrole
        let title = element.string(kAXTitleAttribute) ?? ""
        let isStandard = switch subrole {
        case kAXStandardWindowSubrole, kAXDialogSubrole, kAXSystemDialogSubrole: true
        // Some games and cross-platform apps name no subrole at all.
        case nil, kAXUnknownSubrole: !title.isEmpty && frame.width >= 200 && frame.height >= 100
        default: false
        }
        return WindowInfo(
            handle: WindowHandle(
                pid: pid, id: WindowPrivate.windowID(of: element.ref) ?? Self.windowID(matching: frame, pid: pid) ?? 0,
                element: element
            ),
            title: title, frame: frame, isMinimized: element.bool(kAXMinimizedAttribute) ?? false,
            isFullscreen: element.bool(Self.fullscreen) ?? false, isStandard: isStandard
        )
    }

    /// Without the private call, a window is the one of the same app in the
    /// same place.
    private static func windowID(matching frame: CGRect, pid: pid_t) -> CGWindowID? {
        let matches = WindowSystem.serverWindows(.optionAll).filter {
            $0.pid == pid && $0.layer == 0 && $0.frame.isClose(to: frame, tolerance: 2)
        }
        return matches.count == 1 ? matches[0].id : nil
    }

    func setFrame(_ frame: CGRect, anchor: WindowAnchor, of window: WindowHandle) -> CGRect? {
        guard let element = window.element else { return nil }
        return withPlainResizing(window.pid) {
            // Size, place, size again: an app limits the size to the display
            // the window is on, and the place to the size it has.
            var ended: CGRect?
            for _ in 0..<3 {
                element.setSize(frame.size)
                element.setOrigin(frame.origin)
                element.setSize(frame.size)
                guard let actual = element.frame else { return ended }
                ended = actual
                if actual.isClose(to: frame, tolerance: 2) { return actual }
                // The app kept a size of its own (a minimum, terminal cells):
                // keep that and line it up with the right edge.
                let anchored = anchor.frame(for: actual.size, in: frame)
                element.setOrigin(anchored.origin)
                ended = element.frame ?? actual
                if let ended, ended.isClose(to: anchored, tolerance: 2) { return ended }
            }
            return ended
        }
    }

    func nudge(_ window: WindowHandle, to frame: CGRect, resizing: Bool) {
        guard let element = window.element else { return }
        // Size first, so an edge the pointer isn't holding stays put.
        if resizing { element.setSize(frame.size) }
        element.setOrigin(frame.origin)
    }

    /// Apps that turned on their full accessibility interface (for a screen
    /// reader or a writing helper) animate frame changes and land wrong.
    /// Pause it around the change and put it back.
    private func withPlainResizing<T>(_ pid: pid_t, _ change: () -> T) -> T {
        let app = AXElement.app(pid)
        guard app.bool(Self.enhancedUserInterface) == true else { return change() }
        app.set(Self.enhancedUserInterface, kCFBooleanFalse)
        defer { app.set(Self.enhancedUserInterface, kCFBooleanTrue) }
        return change()
    }

    func setMinimized(_ minimized: Bool, _ window: WindowHandle) -> Bool {
        window.element?.set(kAXMinimizedAttribute, minimized as CFBoolean) ?? false
    }

    func setFullscreen(_ fullscreen: Bool, _ window: WindowHandle) -> Bool {
        window.element?.set(Self.fullscreen, fullscreen as CFBoolean) ?? false
    }

    func close(_ window: WindowHandle) -> Bool {
        window.element?.element(kAXCloseButtonAttribute)?.perform(kAXPressAction) ?? false
    }

    func raise(_ window: WindowHandle) -> Bool {
        guard let element = window.element else { return false }
        let raised = element.perform(kAXRaiseAction)
        element.set(kAXMainAttribute, kCFBooleanTrue)
        element.set(kAXFocusedAttribute, kCFBooleanTrue)
        return raised
    }

    func button(at point: CGPoint, pid: pid_t) -> (kind: WindowButton, frame: CGRect, window: WindowInfo)? {
        guard let element = AXElement.app(pid, timeout: 0.2).element(at: point),
              element.role == kAXButtonRole, let frame = element.frame
        else { return nil }
        let kind: WindowButton
        switch element.subrole {
        case kAXFullScreenButtonSubrole, kAXZoomButtonSubrole: kind = .zoom
        case kAXCloseButtonSubrole: kind = .close
        default: return nil
        }
        // Greyed out, as the green one of a window with a fixed size.
        guard element.bool(kAXEnabledAttribute) != false else { return nil }
        guard let window = element.element(kAXWindowAttribute) ?? element.element(kAXParentAttribute),
              let info = describe(window, pid: pid)
        else { return nil }
        return (kind, frame, info)
    }
}

/// Where calls that wait on other apps run.
enum WindowWork {
    private static let queue = DispatchQueue(
        label: "app.notchtune.windows", qos: .userInitiated, attributes: .concurrent
    )
    /// Frame changes to one window must land in order.
    private static let ordered = DispatchQueue(label: "app.notchtune.windows.ordered", qos: .userInteractive)

    static func run<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { done in queue.async { done.resume(returning: work()) } }
    }

    static func inOrder<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { done in ordered.async { done.resume(returning: work()) } }
    }

    static func inOrder(_ work: @escaping @Sendable () -> Void) { ordered.async(execute: work) }

    private final class Answers<Value: Sendable>: @unchecked Sendable {
        let lock = NSLock()
        var values: [pid_t: Value] = [:]
    }

    private static let batch: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 16
        queue.qualityOfService = .userInteractive
        return queue
    }()

    /// Asks every app at once and takes the answers that came within
    /// `budget`, so one hung app can't hold up the rest.
    static func ask<Value: Sendable>(
        _ pids: [pid_t], budget: TimeInterval, _ question: @escaping @Sendable (pid_t) -> Value?
    ) async -> [pid_t: Value] {
        guard !pids.isEmpty else { return [:] }
        return await run {
            let answers = Answers<Value>()
            let group = DispatchGroup()
            for pid in pids {
                group.enter()
                batch.addOperation {
                    defer { group.leave() }
                    guard let value = question(pid) else { return }
                    answers.lock.withLock { answers.values[pid] = value }
                }
            }
            _ = group.wait(timeout: .now() + budget)
            return answers.lock.withLock { answers.values }
        }
    }
}
