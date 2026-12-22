import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The window behind the command bar, the ring and the quick panel. Like the
/// notch's own panel it's `.nonactivatingPanel`: the user's app stays in
/// front and only the keyboard moves here. Ordering it out is what gives the
/// keyboard back (see `OverlayPanelController.handBackKeyFocus`).
final class LaunchPanel: NSPanel {
    /// Return true to swallow the key.
    var onKeyDown: ((NSEvent) -> Bool)?
    /// Before the field sees it: ⌘ and number shortcuts.
    var onKeyEquivalent: ((NSEvent) -> Bool)?
    var onEscape: (() -> Void)?

    init(size: CGSize) {
        super.init(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: true
        )
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        level = .popUpMenu
        animationBehavior = .none
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        appearance = NSAppearance(named: .darkAqua)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func keyDown(with event: NSEvent) {
        if onKeyDown?(event) != true { super.keyDown(with: event) }
    }

    override func cancelOperation(_ sender: Any?) { onEscape?() }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if onKeyEquivalent?(event) == true { return true }
        if super.performKeyEquivalent(with: event) { return true }
        // NotchTune isn't the active app, so its Edit menu may not answer.
        guard event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock) == .command,
              let selector = Self.editing[event.charactersIgnoringModifiers ?? ""] else { return false }
        return NSApp.sendAction(selector, to: nil, from: self)
    }

    private static let editing: [String: Selector] = [
        "a": #selector(NSText.selectAll(_:)), "c": #selector(NSText.copy(_:)),
        "v": #selector(NSText.paste(_:)), "x": #selector(NSText.cut(_:)), "z": Selector(("undo:")),
    ]
}

/// Shows and hides one `LaunchPanel`. While it's up, and only then, it
/// watches for a click elsewhere, another app coming forward and the
/// keyboard moving on, each of which closes it.
@MainActor
final class LaunchPanelHost {
    private let makeContent: () -> AnyView
    private let onDismiss: () -> Void
    private(set) var panel: LaunchPanel?
    private var monitors: [Any] = []
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    var configure: ((LaunchPanel) -> Void)?
    /// Whether a click elsewhere or another app leaves it up for now.
    var staysOpen: () -> Bool = { false }

    /// `onDismiss` is asked to close the panel's session; it calls `hide()`.
    init(content: @escaping () -> AnyView, onDismiss: @escaping () -> Void) {
        makeContent = content
        self.onDismiss = onDismiss
    }

    var isVisible: Bool { panel?.isVisible == true }

    /// Builds the window ahead of the first use. Drawing SwiftUI for the
    /// first time is the slow part of opening.
    func prepare(size: CGSize) {
        _ = ensurePanel(size)
        panel?.contentView?.layoutSubtreeIfNeeded()
    }

    func show(frame: NSRect) {
        let panel = ensurePanel(frame.size)
        panel.setFrame(frame, display: true)
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        guard !HarnessHeadless.isActive else { return }
        panel.makeKey()
        watch(panel)
    }

    func resize(to frame: NSRect) {
        guard let panel, panel.isVisible, panel.frame != frame else { return }
        panel.setFrame(frame, display: true)
    }

    func hide() {
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors = []
        for (center, observer) in observers { center.removeObserver(observer) }
        observers = []
        panel?.orderOut(nil)
    }

    /// Hides it and lets the window go.
    func close() {
        hide()
        panel?.contentView = nil
        panel?.close()
        panel = nil
    }

    private func dismissFromOutside() { if !staysOpen() { onDismiss() } }

    private func ensurePanel(_ size: CGSize) -> LaunchPanel {
        if let panel { return panel }
        let panel = LaunchPanel(size: size)
        let hosting = LaunchHostingView(rootView: makeContent())
        // The panel is sized by its owner, not by its content.
        hosting.sizingOptions = []
        panel.contentView = hosting
        panel.onEscape = { [weak self] in self?.onDismiss() }
        configure?(panel)
        self.panel = panel
        return panel
    }

    private func watch(_ panel: LaunchPanel) {
        guard monitors.isEmpty, observers.isEmpty else { return }
        // Clicks in other apps, then clicks in NotchTune's own windows.
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: { [weak self] _ in
            self?.dismissFromOutside()
        }) { monitors.append(monitor) }
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: clicks, handler: { [weak self, weak panel] event in
            // Menus and popovers opened from the panel are windows too.
            if let window = event.window, window !== panel, window.level < .popUpMenu { self?.dismissFromOutside() }
            return event
        }) { monitors.append(monitor) }

        let workspace = NSWorkspace.shared.notificationCenter
        observers.append((workspace, workspace.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
            MainActor.assumeIsolated { self?.dismissFromOutside() }
        }))
        observers.append((.default, NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: panel, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                // One turn later: a menu or a field editor swap hands it back.
                DispatchQueue.main.async { [weak self] in
                    guard let self, let panel = self.panel, panel.isVisible, !panel.isKeyWindow,
                          NSApp.keyWindow !== panel, panel.attachedSheet == nil else { return }
                    self.dismissFromOutside()
                }
            }
        }))
    }
}

/// Takes the first click without needing the window to be active.
private final class LaunchHostingView: NSHostingView<AnyView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The dark plate the floating panels are drawn on.
struct LaunchPlate: View {
    var cornerRadius: CGFloat = 18

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape.fill(Color(red: 0.075, green: 0.072, blue: 0.068))
            .overlay {
                shape.strokeBorder(
                    LinearGradient(
                        colors: [V6Palette.paper.opacity(0.24), V6Palette.paper.opacity(0.09)],
                        startPoint: .top, endPoint: .bottom
                    ),
                    lineWidth: 1
                )
            }
    }
}

/// Questions a disk may be slow to answer, away from the main thread and one
/// at a time: a share that has gone quiet holds up this queue and nothing else.
enum LaunchFiles {
    private static let queue = DispatchQueue(label: "app.notchtune.launch.files", qos: .userInitiated)

    static func ask<Answer: Sendable>(_ question: @escaping @Sendable () -> Answer) async -> Answer {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: question()) }
        }
    }
}

/// Icons for rows, read as they come on screen and dropped under pressure.
@MainActor
enum LaunchIcons {
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 160
        return cache
    }()

    static func file(_ path: String) -> NSImage {
        cached("path:" + path) { NSWorkspace.shared.icon(forFile: path) }
    }

    /// Other disks and shares, which may not answer.
    static func isDistant(_ path: String) -> Bool { path.hasPrefix("/Volumes/") }

    static func load(_ path: String) async -> NSImage {
        if let image = cache.object(forKey: "path:" + path as NSString) { return image }
        let image = await LaunchFiles.ask { NSWorkspace.shared.icon(forFile: path) }
        cache.setObject(image, forKey: "path:" + path as NSString)
        return image
    }

    /// The icon if it's known, else one for its kind.
    static func standIn(_ path: String) -> NSImage {
        if let image = cache.object(forKey: "path:" + path as NSString) { return image }
        let suffix = (path as NSString).pathExtension
        return type(UTType(filenameExtension: suffix)?.identifier ?? "", isFolder: suffix.isEmpty)
    }

    static func type(_ identifier: String, isFolder: Bool) -> NSImage {
        cached("type:\(identifier)\(isFolder)") {
            NSWorkspace.shared.icon(for: isFolder ? .folder : (UTType(identifier) ?? .data))
        }
    }

    static func clear() { cache.removeAllObjects() }

    private static func cached(_ key: String, _ make: () -> NSImage) -> NSImage {
        if let image = cache.object(forKey: key as NSString) { return image }
        let image = make()
        cache.setObject(image, forKey: key as NSString)
        return image
    }
}
