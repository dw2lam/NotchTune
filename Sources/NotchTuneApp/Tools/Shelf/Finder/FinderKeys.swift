// Ported from Vorssaint (Sources/Vorssaint/Services/Finder/FinderCutPasteKeySupport.swift, FinderCutPaste.swift,
// FinderRenameSupport.swift, FinderPasteImageSupport.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import Carbon.HIToolbox
import UniformTypeIdentifiers

/// Where Finder's keyboard is.
enum FinderFocus: Sendable, Equatable {
    /// A window's files or the desktop.
    case files
    /// A name being edited, the search field, a dialog, or no answer: keys
    /// go through untouched.
    case elsewhere

    private static let textRoles: Set<String> = [
        kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, "AXSecureTextField", "AXSearchField", "AXWebArea",
    ]

    /// Asks Finder, for a quarter of a second at most. If macOS doesn't
    /// allow that, there's no answer and the keys stay Finder's.
    static func current(_ process: pid_t) -> FinderFocus {
        let app = AXUIElementCreateApplication(process)
        AXUIElementSetMessagingTimeout(app, 0.25)
        // Return in a dialog would press its button.
        if let window = element(app, kAXFocusedWindowAttribute) {
            guard string(window, kAXRoleAttribute) == kAXWindowRole,
                  string(window, kAXSubroleAttribute) == kAXStandardWindowSubrole,
                  (attribute(window, kAXModalAttribute) as? Bool) != true
            else { return .elsewhere }
        }
        guard let focused = element(app, kAXFocusedUIElementAttribute), let role = string(focused, kAXRoleAttribute)
        else { return .elsewhere }
        return isFileView(role: role, hasTextCursor: attribute(focused, kAXSelectedTextRangeAttribute) != nil)
            ? .files : .elsewhere
    }

    static func isFileView(role: String, hasTextCursor: Bool) -> Bool {
        !hasTextCursor && !textRoles.contains(role)
            && ![kAXButtonRole, kAXSheetRole, kAXMenuRole, kAXMenuItemRole, kAXPopUpButtonRole].contains(role)
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func string(_ element: AXUIElement, _ name: String) -> String? { attribute(element, name) as? String }

    private static func element(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = attribute(element, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }
}

/// Decides what a key does in Finder. Runs on the event tap's thread, so it
/// asks Finder something only for the four keys it knows.
final class FinderKeys: @unchecked Sendable {
    struct Options: Equatable, Sendable {
        var cutsAndPastes = true
        var renames = true
        var pastesImages = true
    }

    enum Action: Equatable, Sendable {
        case cut, move, rename, pasteImage
    }

    private let lock = NSLock()
    private var options = Options()
    /// The clipboard's change count when files were cut.
    private var cutAt: Int?
    /// ⌘X was pressed and Finder hasn't copied yet; what the count was.
    private var cuttingFrom: Int?

    private let changeCount: @Sendable () -> Int
    private let types: @Sendable () -> [String]
    private let focus: @Sendable () -> FinderFocus
    private let perform: @Sendable (Action) -> Void

    init(
        changeCount: @escaping @Sendable () -> Int, types: @escaping @Sendable () -> [String],
        focus: @escaping @Sendable () -> FinderFocus, perform: @escaping @Sendable (Action) -> Void
    ) {
        self.changeCount = changeCount
        self.types = types
        self.focus = focus
        self.perform = perform
    }

    func setOptions(_ options: Options) { lock.withLock { self.options = options } }

    func cutBegan(from count: Int) {
        lock.withLock {
            cutAt = nil
            cuttingFrom = count
        }
    }

    /// Nil: nothing was selected.
    func cutFinished(at count: Int?) {
        lock.withLock {
            cuttingFrom = nil
            cutAt = count
        }
    }

    var hasCut: Bool { lock.withLock { cutAt != nil } }

    func handle(_ type: CGEventType, _ event: CGEvent) -> CGEvent? {
        guard type == .keyDown, let action = action(for: event) else { return event }
        // Holding a key down does it once.
        if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 { perform(action) }
        return nil
    }

    func action(for event: CGEvent) -> Action? {
        let (options, cutAt, cuttingFrom) = lock.withLock { (self.options, self.cutAt, self.cuttingFrom) }
        let flags = event.flags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift])
        if Int(event.getIntegerValueField(.keyboardEventKeycode)) == kVK_F2 {
            return options.renames && flags.isEmpty && focus() == .files ? .rename : nil
        }
        guard flags == .maskCommand else { return nil }
        switch Self.letter(event) {
        case "x":
            return options.cutsAndPastes && focus() == .files ? .cut : nil
        case "v":
            let count = changeCount()
            let isCut = options.cutsAndPastes && (count == cutAt || (cuttingFrom.map { $0 != count } ?? false))
            if isCut { return focus() == .files ? .move : nil }
            return options.pastesImages && Self.isPicture(types()) && focus() == .files ? .pasteImage : nil
        default:
            return nil
        }
    }

    /// A picture itself, not a copied picture file.
    static func isPicture(_ types: [String]) -> Bool {
        !types.contains(NSPasteboard.PasteboardType.fileURL.rawValue) && !types.contains("NSFilenamesPboardType")
            && !PasteboardMark.isPrivate(types)
            && ClipboardReader.hasPictureOnly(types, text: nil)
    }

    /// The letter on the current layout.
    private static func letter(_ event: CGEvent) -> String {
        var length = 0
        var units = [UniChar](repeating: 0, count: 4)
        event.keyboardGetUnicodeString(maxStringLength: units.count, actualStringLength: &length, unicodeString: &units)
        return String(utf16CodeUnits: units, count: min(length, units.count)).lowercased()
    }
}

enum PastedImage {
    static func fileName(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "'Pasted Image 'yyyy-MM-dd' at 'HH.mm.ss"
        return formatter.string(from: date)
    }

    static func png(from board: NSPasteboard) -> Data? {
        let types = board.allTypeNames
        guard FinderKeys.isPicture(types) else { return nil }
        if let png = board.data(forType: .png) { return png }
        for name in types where UTType(name)?.conforms(to: .image) == true {
            guard let data = board.data(forType: .init(name)),
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
            else { continue }
            return ClipboardReader.encodePNG(image)
        }
        return nil
    }

    /// Writes next to what's there: a name that's taken gets a number, and
    /// nothing is ever replaced.
    static func write(_ png: Data, to folder: URL, name: String) throws -> URL {
        for number in 1..<1000 {
            let url = folder.appendingPathComponent(number == 1 ? "\(name).png" : "\(name) \(number).png")
            do {
                try png.write(to: url, options: .withoutOverwriting)
                return url
            } catch CocoaError.fileWriteFileExists {
                continue
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }
}
