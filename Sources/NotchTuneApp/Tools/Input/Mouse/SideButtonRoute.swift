// Ported from Vorssaint (Sources/Vorssaint/Services/MouseNavigation/
// MouseNavigationSupport.swift, MouseNavigationKeys.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import Carbon.HIToolbox

/// Which apps want the raw side buttons, and what a menu calls Back.
enum SideButtonRoute {
    /// The press belongs to the other computer or the guest system.
    static let remoteScreens: Set<String> = [
        "com.parallels.desktop.console", "com.vmware.fusion", "com.utmapp.UTM", "org.virtualbox.app.VirtualBoxVM",
        "com.apple.ScreenSharing", "com.microsoft.rdc.macos", "com.codeweavers.CrossOver",
        "com.isaacmarovitz.Whisky", "com.moonlight-stream.Moonlight",
    ]

    /// Browsers other than Safari go back and forward by themselves.
    static func handlesButtonsItself(_ bundleID: String?, _ info: [String: Any]?) -> Bool {
        guard let bundleID else { return false }
        if remoteScreens.contains(bundleID) || bundleID.hasPrefix("org.mozilla.") { return true }
        return !bundleID.hasPrefix("com.apple.") && isBrowser(info)
    }

    /// An app that opens both web links and web pages.
    static func isBrowser(_ info: [String: Any]?) -> Bool {
        let schemes = (info?["CFBundleURLTypes"] as? [[String: Any]] ?? [])
            .flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }.map { $0.lowercased() }
        guard schemes.contains("https") else { return false }
        return (info?["CFBundleDocumentTypes"] as? [[String: Any]] ?? []).contains { type in
            (type["LSItemContentTypes"] as? [String] ?? []).contains { $0 == "public.html" || $0 == "public.xhtml" }
                || (type["CFBundleTypeExtensions"] as? [String] ?? []).contains { $0.lowercased() == "html" }
        }
    }
}

/// A menu command's key, as menus report it.
struct MenuKey: Equatable, Sendable {
    var character: String
    /// 0 is ⌘ alone; 1 adds ⇧, 2 ⌥, 4 ⌃, and 8 means no ⌘.
    var modifiers: Int = 0

    static func standard(_ button: SideButton) -> MenuKey { MenuKey(character: button == .back ? "[" : "]") }

    /// Menus show a key in upper case however the app wrote it.
    func matches(_ character: String?, _ modifiers: Int?) -> Bool {
        character?.uppercased() == self.character.uppercased() && modifiers == self.modifiers
    }

    init(character: String, modifiers: Int = 0) {
        self.character = character
        self.modifiers = modifiers
    }

    @MainActor
    init?(_ item: NSMenuItem) {
        let character = item.keyEquivalent
        guard character.count == 1, let scalar = character.unicodeScalars.first,
              !CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains(scalar) else { return nil }
        let mask = item.keyEquivalentModifierMask
        var modifiers = 0
        // An upper-case letter has always meant Shift.
        if mask.contains(.shift) || (character != character.lowercased()) { modifiers |= 1 }
        if mask.contains(.option) { modifiers |= 2 }
        if mask.contains(.control) { modifiers |= 4 }
        if !mask.contains(.command) { modifiers |= 8 }
        self.init(character: character, modifiers: modifiers)
    }
}

/// Where macOS put ⌘[ and ⌘] on the current keyboard. Layouts that can only
/// type brackets with Option get another key, and nothing says which; but
/// macOS makes the same move on a menu of ours, so a hidden one is asked.
@MainActor
enum NavigationKeys {
    static func read(_ mainMenu: NSMenu?, _ done: @escaping @MainActor ([SideButton: MenuKey]) -> Void) {
        guard let mainMenu else { return done([:]) }
        let host = NSMenuItem()
        host.isHidden = true
        let menu = NSMenu()
        let probes = [SideButton.back, .forward].map { button in
            let item = NSMenuItem(title: "", action: nil, keyEquivalent: MenuKey.standard(button).character)
            item.isHidden = true
            menu.addItem(item)
            return (button, item)
        }
        host.submenu = menu
        mainMenu.addItem(host)
        // The answer lands on the next turn of the run loop.
        DispatchQueue.main.async {
            // Whoever changed the menu since may have removed it already.
            host.menu?.removeItem(host)
            done(Dictionary(uniqueKeysWithValues: probes.compactMap { button, item in MenuKey(item).map { (button, $0) } }))
        }
    }

    /// The key that types a character with ⌘ held, on a keyboard layout.
    nonisolated static func keyCode(for character: String, layout: Data, keyboard: UInt32) -> (code: CGKeyCode, shift: Bool)? {
        for shift in [false, true] {
            for code in UInt16(0)...127 where produced(code, shift: shift, layout, keyboard) == character {
                return (CGKeyCode(code), shift)
            }
        }
        return nil
    }

    nonisolated private static func produced(_ code: UInt16, shift: Bool, _ layout: Data, _ keyboard: UInt32) -> String? {
        var dead: UInt32 = 0, length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        let modifiers = UInt32(((shift ? shiftKey : 0) | cmdKey) >> 8)
        let status = layout.withUnsafeBytes { raw -> OSStatus in
            UCKeyTranslate(raw.bindMemory(to: UCKeyboardLayout.self).baseAddress, code, UInt16(kUCKeyActionDown), modifiers,
                           keyboard, OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, characters.count, &length, &characters)
        }
        return status == noErr && length > 0 ? String(utf16CodeUnits: characters, count: length) : nil
    }

    static func currentLayout() -> Data? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        return Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
    }
}

/// One element of an app's menu bar.
protocol MenuElement {
    /// Nil properties are "none"; a throw means the app didn't answer.
    func menuKey() throws -> (character: String?, modifiers: Int?)
    func isEnabled() throws -> Bool?
    func children() throws -> [Self]
}

/// Looks for Back or Forward through an app's menus.
struct MenuSearch<Element: MenuElement> {
    enum Result {
        /// `keys` is what to press instead if the item refuses.
        case found(Element, keys: MenuKey?)
        /// The whole menu was read and has no such command.
        case absent
        /// It may have the command: it read disabled, or the search was cut
        /// short.
        case unclear
    }

    /// Bar, bar item, menu, item. Back and Forward are always a menu's own
    /// items; the same key inside a submenu is some editing command's.
    static var depth: Int { 3 }
    static var limit: Int { 600 }

    /// Most likely first.
    let keys: [MenuKey]
    let isOutOfTime: () -> Bool

    private var visited = 0
    private var isComplete = true
    private var enabled: [Element?]
    private var disabled: [Element] = []

    init(keys: [MenuKey], isOutOfTime: @escaping () -> Bool) {
        self.keys = keys
        self.isOutOfTime = isOutOfTime
        enabled = Array(repeating: nil, count: keys.count)
    }

    static func run(_ bar: Element, keys: [MenuKey], isOutOfTime: @escaping () -> Bool) -> Result {
        var search = Self(keys: keys, isOutOfTime: isOutOfTime)
        search.visit(bar, 0)
        return search.result
    }

    private var isSettled: Bool { enabled.first.map { $0 != nil } ?? true }

    private mutating func visit(_ element: Element, _ depth: Int) {
        guard !isSettled else { return }
        guard visited < Self.limit, !isOutOfTime() else { isComplete = false; return }
        visited += 1
        do {
            let key = try element.menuKey()
            if key.character != nil, let index = keys.firstIndex(where: { $0.matches(key.character, key.modifiers) }) {
                if try element.isEnabled() == true {
                    if enabled[index] == nil { enabled[index] = element }
                } else {
                    disabled.append(element)
                }
            }
        } catch { isComplete = false }
        guard depth < Self.depth else { return }
        do {
            for child in try element.children() {
                if isSettled { return }
                visit(child, depth + 1)
            }
        } catch { isComplete = false }
    }

    private var result: Result {
        for (index, element) in enabled.enumerated() {
            if let element { return .found(element, keys: keys[index]) }
        }
        // A menu can lag behind its app: right after Forward, Finder still
        // reports Back as disabled. Pressing a truly disabled item does
        // nothing, so one lone match is worth pressing; two could be two
        // different commands.
        if isComplete, disabled.count == 1 { return .found(disabled[0], keys: nil) }
        return disabled.isEmpty && isComplete ? .absent : .unclear
    }
}
