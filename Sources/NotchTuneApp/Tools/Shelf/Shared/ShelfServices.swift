import AppKit
import Foundation

/// What the Shelf features share: one clipboard, one watcher, one way to
/// paste. Creating it does nothing.
@MainActor
final class ShelfServices {
    let board: ShelfPasteboard
    let watcher: PasteboardWatcher
    let keyboard: ShelfKeyboard
    let paster: TransientPaster
    let shortcuts: ToolShortcutCenter
    let makeTap: ShelfKeyTap.Factory
    /// Holds each feature's folder.
    let storage: URL
    /// Where the Myspace tab, which the Shelf replaced, kept its notes and files.
    var myspace: URL { storage.deletingLastPathComponent().appendingPathComponent("Myspace", isDirectory: true) }
    /// The app in front, for pasting into it.
    let frontmost: @MainActor () -> NSRunningApplication?

    private let permissions: PermissionCenter

    init(
        permissions: PermissionCenter,
        board: ShelfPasteboard = ShelfPasteboard(),
        keyboard: ShelfKeyboard = .system,
        shortcuts: ToolShortcutCenter? = nil,
        makeTap: @escaping ShelfKeyTap.Factory = ShelfKeyTap.system,
        storage: URL = ShelfPrivateStore.defaultRoot,
        frontmost: @escaping @MainActor () -> NSRunningApplication? = { NSWorkspace.shared.frontmostApplication }
    ) {
        self.permissions = permissions
        self.board = board
        self.keyboard = keyboard
        self.shortcuts = shortcuts ?? .shared
        self.makeTap = makeTap
        self.storage = storage
        self.frontmost = frontmost
        watcher = PasteboardWatcher(board: board, frontmost: { frontmost()?.bundleIdentifier })
        paster = TransientPaster(board: board, keyboard: keyboard) {
            await Self.canPaste(permissions, keyboard, frontmost()?.processIdentifier)
        }
        paster.beforePaste = { [watcher] in await watcher.checkAndWait() }
    }

    func keyTap(
        for feature: ToolFeatureID, events: [CGEventType], handler: @escaping ToolEventTap.Handler
    ) -> ShelfKeyTap {
        ShelfKeyTap(makeTap, events: events, owner: .init(feature: feature, permissions: permissions), handler: handler)
    }

    /// Whether ⌘V would reach the app in front. Never asks for anything.
    func canPaste() async -> Bool { await Self.canPaste(permissions, keyboard, frontmost()?.processIdentifier) }

    /// "Not at all" ends it here. When only some apps are allowed, the app
    /// itself is asked, away from the main thread in case it's slow.
    private static func canPaste(
        _ permissions: PermissionCenter, _ keyboard: ShelfKeyboard, _ process: pid_t?
    ) async -> Bool {
        if permissions.status(.accessibility) != .allowed { permissions.refresh() }
        switch permissions.status(.accessibility) {
        case .denied, .notAsked: return false
        default: break
        }
        guard let process else { return true }
        return await Task.detached(priority: .userInitiated) { keyboard.canReach(process) }.value
    }

    /// Where a paste is meant to go.
    struct Target: Equatable {
        var process: pid_t?
        /// It was a password field from the start.
        var isSecure: Bool
    }

    func target() async -> Target {
        let own = ProcessInfo.processInfo.processIdentifier
        // One of NotchTune's own windows just closed: the app behind it is next.
        for _ in 0..<10 where frontmost()?.processIdentifier == own && NSApp?.keyWindow == nil {
            try? await Task.sleep(for: .milliseconds(20))
        }
        return Target(process: frontmost()?.processIdentifier, isSecure: keyboard.isSecureInput())
    }

    /// Keys go to whatever is in front when they're pressed, so this is
    /// asked right before.
    func isStillIn(_ target: Target) -> Bool {
        frontmost()?.processIdentifier == target.process && (target.isSecure || !keyboard.isSecureInput())
    }

    static let pasteItYourself = "Copied. NotchTune isn’t allowed to paste there, so press ⌘V."

    /// The user's app is still in front while the notch is used, but the
    /// notch may have the keyboard: waits for it to be handed back. Nil
    /// when NotchTune itself is in front, so there's nowhere to paste, or
    /// the user has left the app they were in at the `start`.
    func returnKeyboardToFrontApp(_ context: ToolContext, from start: Target) async -> Target? {
        guard let app = frontmost(), app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              app.processIdentifier == start.process else { return nil }
        context.closeNotch()
        for _ in 0..<40 where NSApp?.keyWindow != nil {
            try? await Task.sleep(for: .milliseconds(20))
        }
        try? await Task.sleep(for: .milliseconds(90))
        guard NSApp?.keyWindow == nil, frontmost()?.processIdentifier == app.processIdentifier else { return nil }
        // Its password field, if that's where the user was, only now counts as one again.
        return Target(process: app.processIdentifier, isSecure: keyboard.isSecureInput())
    }
}

/// A feature's options, under its own prefix. A value that makes no sense
/// reads as the default.
struct ShelfOptions {
    let defaults: UserDefaults
    let prefix: String

    init(_ defaults: UserDefaults, _ feature: ToolFeatureID) {
        self.defaults = defaults
        prefix = feature.defaultsPrefix
    }

    func key(_ name: String) -> String { prefix + name }

    func bool(_ name: String, _ fallback: Bool) -> Bool {
        (defaults.object(forKey: key(name)) as? NSNumber)?.boolValue ?? fallback
    }

    func choice(_ name: String, of allowed: [Int], _ fallback: Int) -> Int {
        guard let value = (defaults.object(forKey: key(name)) as? NSNumber)?.intValue, allowed.contains(value)
        else { return fallback }
        return value
    }

    func string(_ name: String) -> String? { defaults.string(forKey: key(name)) }

    func strings(_ name: String, _ fallback: [String]) -> [String] {
        guard let list = defaults.array(forKey: key(name)) else { return fallback }
        return list.compactMap { $0 as? String }
    }

    func value<Value: RawRepresentable>(_ name: String, _ fallback: Value) -> Value where Value.RawValue == String {
        string(name).flatMap(Value.init) ?? fallback
    }

    func set(_ value: Any?, _ name: String) { defaults.set(value, forKey: key(name)) }
}
