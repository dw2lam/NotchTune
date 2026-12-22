// Ported from Vorssaint (Sources/Vorssaint/Services/MouseNavigation/
// MouseNavigationService.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Turns a side button into the front app's own Back or Forward command, by
/// pressing it in the app's menu bar.
final class SideButtonNavigator: @unchecked Sendable {
    /// A big menu can take over a second to answer. Later than this, the
    /// press has gone stale.
    static let patience: UInt64 = 2_000_000_000

    private let system: InputSystem
    private let frontmost: @Sendable () -> pid_t?
    /// Menus are read here, never on the tap's thread.
    private let queue = DispatchQueue(label: "app.notchtune.side-buttons", qos: .userInitiated)
    private let lock = NSLock()
    private var keys: [SideButton: MenuKey] = [:]
    private var strokes: [SideButton: (code: CGKeyCode, flags: CGEventFlags)] = [:]

    init(system: InputSystem, frontmost: @escaping @Sendable () -> pid_t?) {
        self.system = system
        self.frontmost = frontmost
    }

    /// Asked at the start and whenever the keyboard layout changes.
    @MainActor
    func readKeys(mainMenu: NSMenu?) {
        NavigationKeys.read(mainMenu) { [self] found in
            let layout = NavigationKeys.currentLayout(), keyboard = UInt32(LMGetKbdType())
            let strokes = Dictionary(uniqueKeysWithValues: [SideButton.back, .forward].compactMap { button in
                Self.stroke(found[button] ?? .standard(button), layout, keyboard).map { (button, $0) }
            })
            lock.withLock {
                keys = found
                self.strokes = strokes
            }
        }
    }

    /// The menu key's own press. Nil for keys with more than ⌘ and ⇧: a
    /// different shortcut in its place would be worse than none.
    private static func stroke(_ key: MenuKey, _ layout: Data?, _ keyboard: UInt32) -> (code: CGKeyCode, flags: CGEventFlags)? {
        guard key.modifiers <= 1, let layout,
              let found = NavigationKeys.keyCode(for: key.character.lowercased(), layout: layout, keyboard: keyboard)
        else { return nil }
        return (found.code, found.shift || key.modifiers == 1 ? [.maskCommand, .maskShift] : .maskCommand)
    }

    /// Where macOS moved the key, then the bracket the app was written with.
    func candidates(_ button: SideButton) -> [MenuKey] {
        let standard = MenuKey.standard(button)
        guard let moved = lock.withLock({ keys[button] }), moved != standard else { return [standard] }
        return [moved, standard]
    }

    func navigate(_ press: NavigationPress) {
        let started = system.uptime()
        queue.async { [self] in
            let isLate: @Sendable () -> Bool = { [system] in system.uptime() - started > Self.patience }
            // Behind another app's slow menu, the user has moved on.
            guard system.uptime() - started < Self.patience / 2, frontmost() == press.pid else { return }
            let app = AXUIElementCreateApplication(press.pid)
            AXUIElementSetMessagingTimeout(app, 0.35)
            // Open and save dialogs navigate with the same keys, but the
            // app's menu acts on the window behind them.
            if Self.isFileDialog(app) { return postKeys(press) }

            let bar: AXUIElement?
            do { bar = try AXMenuElement(app).read(kAXMenuBarAttribute) } catch { return }
            // An app without a menu bar has no such command either.
            let result = bar.map {
                MenuSearch.run(AXMenuElement($0), keys: candidates(press.button), isOutOfTime: isLate)
            } ?? .absent
            guard !isLate(), frontmost() == press.pid else { return }
            switch result {
            case let .found(item, keys):
                let outcome = AXUIElementPerformAction(item.element, kAXPressAction as CFString)
                // No answer can mean it already ran: never twice.
                if outcome != .success, outcome != .cannotComplete, keys != nil { postKeys(press) }
            case .absent:
                giveBack(press)
            case .unclear:
                break
            }
        }
    }

    private static func isFileDialog(_ app: AXUIElement) -> Bool {
        guard let window = AXMenuElement(app).attribute(kAXFocusedWindowAttribute, as: AXUIElement.self) else { return false }
        func isPanel(_ element: AXUIElement) -> Bool {
            ["open-panel", "save-panel"].contains(AXMenuElement(element).attribute(kAXIdentifierAttribute, as: String.self))
        }
        return isPanel(window) || (AXMenuElement(window).attribute(kAXChildrenAttribute, as: [AXUIElement].self) ?? [])
            .prefix(8).contains(where: isPanel)
    }

    private func postKeys(_ press: NavigationPress) {
        guard let stroke = lock.withLock({ strokes[press.button] }) else { return }
        KeyPress.post(stroke.code, stroke.flags, to: .app(press.pid), system)
    }

    /// An app with no such command may use the button itself, so it gets the
    /// click it would have had: whole, since the real release was taken.
    private func giveBack(_ press: NavigationPress) {
        let point = system.pointer()
        guard (system.appUnder(point) ?? press.pid) == press.pid, let up = press.down.copy() else { return }
        press.down.location = point
        press.down.timestamp = system.uptime()
        up.type = .otherMouseUp
        up.location = point
        up.timestamp = system.uptime()
        system.post(press.down, .session)
        system.post(up, .session)
    }
}

/// `MenuElement` over the accessibility API.
private struct AXMenuElement: MenuElement {
    struct NoAnswer: Error {}

    let element: AXUIElement

    init(_ element: AXUIElement) { self.element = element }

    func attribute<T>(_ name: String, as type: T.Type) -> T? { try? read(name) }

    /// Nil when the element has none; throws when it didn't say.
    func read<T>(_ name: String) throws -> T? {
        AXUIElementSetMessagingTimeout(element, 0.35)
        var value: CFTypeRef?
        switch AXUIElementCopyAttributeValue(element, name as CFString, &value) {
        case .success: return value as? T
        case .noValue, .attributeUnsupported: return nil
        default: throw NoAnswer()
        }
    }

    func menuKey() throws -> (character: String?, modifiers: Int?) {
        guard let character: String = try read(kAXMenuItemCmdCharAttribute) else { return (nil, nil) }
        let modifiers: NSNumber? = try read(kAXMenuItemCmdModifiersAttribute)
        return (character, modifiers?.intValue)
    }

    func isEnabled() throws -> Bool? { (try read(kAXEnabledAttribute) as NSNumber?)?.boolValue }

    func children() throws -> [AXMenuElement] {
        (try read(kAXChildrenAttribute) as [AXUIElement]? ?? []).map(AXMenuElement.init)
    }
}
