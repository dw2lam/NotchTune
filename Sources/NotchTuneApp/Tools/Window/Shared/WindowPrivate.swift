// Ported from Vorssaint (Services/Switcher/SpaceWindowBridge.swift, Core/SymbolicHotKeys.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import ApplicationServices
import CoreGraphics
import Foundation

/// One display's desktops from left to right, full-screen apps among them.
struct DesktopRow: Equatable, Sendable {
    var desktops: [UInt64]
    var current: UInt64
    /// On its way to another one. Nil when macOS won't say.
    var isSliding: Bool? = false
    /// Nil with one display, or when they all change desktop together.
    var frame: CGRect?
}

/// The few window-server calls with no public route. Each is looked up while
/// running, so a macOS that drops one loses a detail (noted at each use)
/// instead of the app failing to launch.
enum WindowPrivate {
    private static func load<T>(_ name: String, as type: T.Type) -> T? {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2) /* RTLD_DEFAULT */, name) else { return nil }
        return unsafeBitCast(symbol, to: type)
    }

    // MARK: Windows

    private typealias GetWindow = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private static let getWindow = load("_AXUIElementGetWindow", as: GetWindow.self)

    /// The window server's number for an Accessibility window. Without it,
    /// windows are matched by their frame.
    static func windowID(of element: AXUIElement) -> CGWindowID? {
        guard let getWindow else { return nil }
        var id = CGWindowID(0)
        return getWindow(element, &id) == .success && id != 0 ? id : nil
    }

    private static let connection: UInt32 = {
        typealias Function = @convention(c) () -> UInt32
        return load("CGSMainConnectionID", as: Function.self)?() ?? 0
    }()

    // MARK: Spaces

    private typealias CopySpaces = @convention(c) (UInt32, Int32, CFArray) -> Unmanaged<CFArray>?
    private static let copySpaces = load("CGSCopySpacesForWindows", as: CopySpaces.self)
    private typealias CopyDisplaySpaces = @convention(c) (UInt32) -> Unmanaged<CFArray>?
    private static let copyDisplaySpaces = load(
        "CGSCopyManagedDisplaySpaces", as: CopyDisplaySpaces.self
    )

    /// The Spaces a window is on: empty for a leftover surface, nil when
    /// macOS won't say.
    static func spaces(of window: CGWindowID) -> [UInt64]? {
        guard connection != 0, let copySpaces else { return nil }
        let answer = copySpaces(connection, 0x7, [NSNumber(value: window)] as CFArray)?.takeRetainedValue()
        return (answer as? [NSNumber])?.map(\.uint64Value)
    }

    private typealias IsSliding = @convention(c) (UInt32, CFString) -> Bool
    private static let isSliding = load("SLSManagedDisplayIsAnimating", as: IsSliding.self)

    /// Every display's desktops, or nil when macOS won't say.
    static func desktops() -> [DesktopRow]? {
        guard connection != 0, let copyDisplaySpaces,
              let displays = copyDisplaySpaces(connection)?.takeRetainedValue() as? [[String: Any]]
        else { return nil }
        func number(_ space: Any?) -> UInt64? { ((space as? [String: Any])?["id64"] as? NSNumber)?.uint64Value }
        let rows = displays.compactMap { display -> DesktopRow? in
            guard let current = number(display["Current Space"]) else { return nil }
            let name = display["Display Identifier"] as? String
            return DesktopRow(
                desktops: (display["Spaces"] as? [Any] ?? []).compactMap(number), current: current,
                isSliding: name.flatMap { name in isSliding.map { $0(connection, name as CFString) } },
                frame: displays.count > 1 ? name.flatMap(displayFrame) : nil
            )
        }
        return rows.isEmpty ? nil : rows
    }

    private static func displayFrame(_ name: String) -> CGRect? {
        guard let uuid = CFUUIDCreateFromString(nil, name as CFString) else { return nil }
        let id = CGDisplayGetDisplayIDFromUUID(uuid)
        return id == kCGNullDirectDisplay ? nil : CGDisplayBounds(id)
    }

    // MARK: Closed windows

    private typealias IsOrderedIn = @convention(c) (UInt32, CGWindowID, UnsafeMutablePointer<UInt8>) -> CGError
    private static let isOrderedIn = load("CGSWindowIsOrderedIn", as: IsOrderedIn.self)
    private typealias QueryWindows = @convention(c) (UInt32, CFArray, UInt64) -> Unmanaged<CFTypeRef>?
    private static let queryWindows = load("SLSWindowQueryWindows", as: QueryWindows.self)
    private typealias QueryResult = @convention(c) (CFTypeRef) -> Unmanaged<CFTypeRef>?
    private static let queryResult = load("SLSWindowQueryResultCopyWindows", as: QueryResult.self)
    private typealias NextWindow = @convention(c) (CFTypeRef) -> Bool
    private static let nextWindow = load("SLSWindowIteratorAdvance", as: NextWindow.self)
    private typealias WindowTags = @convention(c) (CFTypeRef) -> UInt64
    private static let windowTags = load("SLSWindowIteratorGetTags", as: WindowTags.self)

    /// A window its app closed but holds on to. It stays assigned to its
    /// desktop like one that's open there, only no longer shown. False when
    /// macOS won't say.
    static func isClosed(_ window: CGWindowID) -> Bool {
        // Before macOS 26 a minimized window isn't marked as such.
        guard #available(macOS 26, *), connection != 0, let isOrderedIn, let queryWindows, let queryResult,
              let nextWindow, let windowTags
        else { return false }
        var isShown: UInt8 = 1
        guard isOrderedIn(connection, window, &isShown) == .success, isShown == 0,
              let query = queryWindows(connection, [NSNumber(value: window)] as CFArray, 0)?.takeRetainedValue(),
              let found = queryResult(query)?.takeRetainedValue(), nextWindow(found)
        else { return false }
        let tags = windowTags(found), minimized: UInt64 = 1 << 60
        return tags != 0 && tags & minimized == 0
    }

    // MARK: Windows on other desktops

    private typealias MakeElement = @convention(c) (CFData) -> Unmanaged<AXUIElement>?
    private static let makeElement = load("_AXUIElementCreateWithRemoteToken", as: MakeElement.self)

    /// The Accessibility side of a window its app leaves out of its list, as
    /// many do for other desktops. Goes through the app's elements by number,
    /// so only for a window the user just picked.
    static func element(of window: CGWindowID, pid: pid_t, within budget: TimeInterval = 0.3) -> AXUIElement? {
        guard let makeElement else { return nil }
        let deadline = ProcessInfo.processInfo.systemUptime + budget
        // The app, an empty word, "coco", then the element's number.
        var token = Data(count: 20)
        token.withUnsafeMutableBytes {
            $0.storeBytes(of: pid, toByteOffset: 0, as: pid_t.self)
            $0.storeBytes(of: 0x636f_636f, toByteOffset: 8, as: Int32.self)
        }
        for number in UInt64(0)..<100_000 {
            let left = deadline - ProcessInfo.processInfo.systemUptime
            guard left > 0 else { return nil }
            token.withUnsafeMutableBytes { $0.storeBytes(of: number, toByteOffset: 12, as: UInt64.self) }
            guard let element = makeElement(token as CFData)?.takeRetainedValue() else { continue }
            AXUIElementSetMessagingTimeout(element, Float(min(0.05, left)))
            // Everything inside a window answers with that window's number.
            guard windowID(of: element) == window, AXElement(element).role == kAXWindowRole else { continue }
            return element
        }
        return nil
    }

    // MARK: Focus

    private typealias SetFront = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, CGWindowID, UInt32) -> CGError
    private static let setFront = load("_SLPSSetFrontProcessWithOptions", as: SetFront.self)
    private typealias PostRecord = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UnsafeMutablePointer<UInt8>) -> CGError
    private static let postRecord = load("SLPSPostEventRecordTo", as: PostRecord.self)
    private typealias ProcessForPID = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus
    private static let processForPID = load("GetProcessForPID", as: ProcessForPID.self)

    private static func process(_ pid: pid_t) -> ProcessSerialNumber? {
        guard let processForPID else { return nil }
        var process = ProcessSerialNumber()
        return processForPID(pid, &process) == noErr ? process : nil
    }

    static var canFocusWithoutRaising: Bool { setFront != nil && postRecord != nil && processForPID != nil }

    /// Brings `pid` forward with this one window on top, instead of all of
    /// its windows. False: activate the app the ordinary way.
    static func bringForward(_ window: CGWindowID, pid: pid_t, press: Bool) -> Bool {
        guard let setFront, var process = process(pid),
              setFront(&process, window, 0x200 /* user generated */) == .success
        else { return false }
        guard press, let postRecord else { return true }
        // A press far past the window's bottom-right corner makes it key
        // without landing on anything. A point just outside the frame would
        // hit the invisible resize border, and some apps turn a NaN point
        // into a click at their top-left corner.
        var record = record(kind: 0x01, window: window)
        record[0x3a] = 0x10
        var far = CGPoint(x: 300_000, y: 300_000)
        withUnsafeBytes(of: &far) { record.replaceSubrange(0x20..<0x20 + $0.count, with: $0) }
        return postRecord(&process, &record) == .success
    }

    /// Gives a window the keyboard and leaves the stacking order alone.
    static func focus(_ window: CGWindowID, pid: pid_t) -> Bool {
        guard let setFront, let postRecord, var process = process(pid) else { return false }
        _ = setFront(&process, window, 0x400 /* no windows */)
        var gained = record(kind: 0x0d, window: window)
        gained[0x8a] = 0x01
        return postRecord(&process, &gained) == .success
    }

    /// Tells a window it lost the keyboard: within one app, macOS moves focus
    /// only once the old window has heard so.
    static func unfocus(_ window: CGWindowID, pid: pid_t) {
        guard let postRecord, var process = process(pid) else { return }
        var lost = record(kind: 0x0d, window: window)
        lost[0x8a] = 0x02
        _ = postRecord(&process, &lost)
    }

    private static func record(kind: UInt8, window: CGWindowID) -> [UInt8] {
        var record = [UInt8](repeating: 0, count: 0x100)
        record[0x04] = 0xf8 // declared length
        record[0x08] = kind
        var id = window
        withUnsafeBytes(of: &id) { record.replaceSubrange(0x3c..<0x3c + $0.count, with: $0) }
        return record
    }

    // MARK: macOS's own shortcuts

    private typealias HotKeyValue = @convention(c) (
        Int32, UnsafeMutablePointer<UInt32>, UnsafeMutablePointer<UInt32>, UnsafeMutablePointer<UInt32>
    ) -> CGError
    private static let hotKeyValue = load("CGSGetSymbolicHotKeyValue", as: HotKeyValue.self)

    /// "Move left a space" or "Move right a space", with the keys the user
    /// has for it. Nil when it's off.
    static func desktopShortcut(toTheRight: Bool) -> (key: CGKeyCode, flags: CGEventFlags)? {
        let id: Int32 = toTheRight ? 81 : 79
        var character = UInt32(0), key = UInt32(0), modifiers = UInt32(0)
        guard let hotKeyValue, let hotKeyIsOn, hotKeyIsOn(id),
              hotKeyValue(id, &character, &key, &modifiers) == .success, key != 0
        else { return nil }
        return (CGKeyCode(truncatingIfNeeded: key), CGEventFlags(rawValue: UInt64(modifiers)))
    }

    private typealias SetHotKey = @convention(c) (Int32, Bool) -> CGError
    private static let setHotKey = load("CGSSetSymbolicHotKeyEnabled", as: SetHotKey.self)
    private typealias HotKeyIsOn = @convention(c) (Int32) -> Bool
    private static let hotKeyIsOn = load("CGSIsSymbolicHotKeyEnabled", as: HotKeyIsOn.self)

    static var canChangeSystemShortcuts: Bool { setHotKey != nil && hotKeyIsOn != nil }

    static func isSystemShortcutOn(_ id: Int32) -> Bool { hotKeyIsOn?(id) ?? true }

    static func setSystemShortcut(_ id: Int32, on: Bool) -> Bool { setHotKey?(id, on) == .success }
}
