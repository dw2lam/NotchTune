// Ported from Vorssaint (Services/Switcher/SpaceWindowBridge.swift, Core/SymbolicHotKeys.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import ApplicationServices
import CoreGraphics
import Foundation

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

    /// The Space showing on each display, or nil when macOS won't say.
    static func visibleSpaces() -> Set<UInt64>? {
        guard connection != 0, let copyDisplaySpaces,
              let displays = copyDisplaySpaces(connection)?.takeRetainedValue() as? [[String: Any]]
        else { return nil }
        let current = displays.compactMap { (($0["Current Space"] as? [String: Any])?["id64"] as? NSNumber)?.uint64Value }
        return current.isEmpty ? nil : Set(current)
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

    private typealias SetHotKey = @convention(c) (Int32, Bool) -> CGError
    private static let setHotKey = load("CGSSetSymbolicHotKeyEnabled", as: SetHotKey.self)
    private typealias HotKeyIsOn = @convention(c) (Int32) -> Bool
    private static let hotKeyIsOn = load("CGSIsSymbolicHotKeyEnabled", as: HotKeyIsOn.self)

    static var canChangeSystemShortcuts: Bool { setHotKey != nil && hotKeyIsOn != nil }

    static func isSystemShortcutOn(_ id: Int32) -> Bool { hotKeyIsOn?(id) ?? true }

    static func setSystemShortcut(_ id: Int32, on: Bool) -> Bool { setHotKey?(id, on) == .success }
}
