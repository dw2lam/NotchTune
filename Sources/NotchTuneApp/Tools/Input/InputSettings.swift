import CoreGraphics
import Foundation

/// A modifier held to change what the wheel does.
enum HoldKey: String, CaseIterable, Sendable {
    case shift, option, control, command

    var flag: CGEventFlags {
        switch self {
        case .shift: .maskShift
        case .option: .maskAlternate
        case .control: .maskControl
        case .command: .maskCommand
        }
    }

    var symbol: String {
        switch self {
        case .shift: "⇧"
        case .option: "⌥"
        case .control: "⌃"
        case .command: "⌘"
        }
    }

    var title: String {
        switch self {
        case .shift: "Shift"
        case .option: "Option"
        case .control: "Control"
        case .command: "Command"
        }
    }

    static let allFlags: CGEventFlags = [.maskShift, .maskAlternate, .maskControl, .maskCommand]

    /// Any other modifier keeps its usual meaning.
    func isHeldAlone(in flags: CGEventFlags) -> Bool {
        flags.intersection(Self.allFlags) == flag
    }
}

/// Every option of the input features. Each is saved under its feature's
/// prefix; a saved value that makes no sense reads as the default.
struct InputSettings: Equatable, Sendable {
    // Smooth Scrolling
    var smooth = SmoothScroll.Options()
    // Linear Scrolling
    var linesPerNotch = 3
    // Scroll Direction
    var reverseVertical = true
    var reverseHorizontal = false
    // Sideways Scrolling
    var sidewaysKey = HoldKey.shift
    // Mouse Button Shortcuts
    /// Buttons 3…31, and the two directions of a side wheel (`MouseInput`).
    var buttonShortcuts: [Int64: ToolShortcut] = [:]
    var dragButton: Int64?
    var dragMovesDesktop = false
    // Middle Click
    /// 0 (off), 3 or 4.
    var tapFingers = 0
    // Extra Click Filter
    var clickWindow = 25
    // Key Debounce
    var keyDebounce = KeyDebounce.Options()
    // Super Key
    var superKey = SuperKey.Options()
    var superKeyLeavesAlone: [AppIdentity] = []
    /// Apps every mouse feature leaves alone.
    var mouseLeavesAlone: [AppIdentity] = []

    static let linesRange = 1...10
    static let clickWindowRange = 5...100

    static let sharedAppsKey = "tools.input.appsToLeaveAlone"

    private static func key(_ feature: ToolFeatureID, _ name: String) -> String { feature.defaultsPrefix + name }

    init() {}

    init(_ defaults: UserDefaults) {
        func int(_ feature: ToolFeatureID, _ name: String, in range: ClosedRange<Int>, or fallback: Int) -> Int {
            guard let value = defaults.object(forKey: Self.key(feature, name)) as? Int, range.contains(value)
            else { return fallback }
            return value
        }
        func bool(_ feature: ToolFeatureID, _ name: String, or fallback: Bool) -> Bool {
            defaults.object(forKey: Self.key(feature, name)) as? Bool ?? fallback
        }
        func string(_ feature: ToolFeatureID, _ name: String) -> String? {
            defaults.string(forKey: Self.key(feature, name))
        }
        let standard = InputSettings()
        smooth.step = int(.smoothScroll, "step", in: SmoothScroll.stepRange, or: standard.smooth.step)
        smooth.response = int(.smoothScroll, "response", in: 0...100, or: standard.smooth.response)
        smooth.coast = int(.smoothScroll, "coast", in: 0...100, or: standard.smooth.coast)
        linesPerNotch = int(.linearScroll, "lines", in: Self.linesRange, or: standard.linesPerNotch)
        reverseVertical = bool(.scrollDirection, "vertical", or: standard.reverseVertical)
        reverseHorizontal = bool(.scrollDirection, "horizontal", or: standard.reverseHorizontal)
        sidewaysKey = string(.sidewaysScroll, "key").flatMap(HoldKey.init) ?? standard.sidewaysKey
        buttonShortcuts = Self.decodeShortcuts(defaults.data(forKey: Self.key(.mouseButtons, "shortcuts")))
        let drag = Int64(int(.mouseButtons, "dragButton", in: 0...31, or: 0))
        dragButton = MouseInput.canDrag(drag) && buttonShortcuts[drag] == nil ? drag : nil
        dragMovesDesktop = bool(.mouseButtons, "dragMovesDesktop", or: standard.dragMovesDesktop)
        tapFingers = int(.middleClick, "tapFingers", in: 3...4, or: 0)
        clickWindow = int(.clickFilter, "window", in: Self.clickWindowRange, or: standard.clickWindow)
        keyDebounce.window = int(.keyDebounce, "window", in: KeyDebounce.windowRange, or: standard.keyDebounce.window)
        keyDebounce.keyWindows = KeyDebounce.Options.decode(string(.keyDebounce, "keys") ?? "")
        superKey.source = string(.superKey, "key").flatMap(SuperKey.Source.init) ?? standard.superKey.source
        superKey.modifiers = SuperKey.modifiers(string(.superKey, "modifiers"))
        superKey.tapAction = string(.superKey, "tap").flatMap(SuperKey.TapAction.init) ?? standard.superKey.tapAction
        superKeyLeavesAlone = AppIdentity.decode(defaults.stringArray(forKey: Self.key(.superKey, "appsToLeaveAlone")))
        mouseLeavesAlone = AppIdentity.decode(defaults.stringArray(forKey: Self.sharedAppsKey))
    }

    /// Nil clears it. A button does one thing: its shortcut, or the drag.
    mutating func assign(_ shortcut: ToolShortcut?, to input: Int64) {
        buttonShortcuts[input] = shortcut
        if shortcut != nil, dragButton == input { dragButton = nil }
    }

    /// Writes what differs from `old`.
    func save(to defaults: UserDefaults, replacing old: InputSettings) {
        func write<Value: Equatable>(
            _ path: KeyPath<InputSettings, Value>, _ key: String, _ stored: (Value) -> Any?
        ) {
            guard self[keyPath: path] != old[keyPath: path] else { return }
            defaults.set(stored(self[keyPath: path]), forKey: key)
        }
        write(\.smooth.step, Self.key(.smoothScroll, "step")) { $0 }
        write(\.smooth.response, Self.key(.smoothScroll, "response")) { $0 }
        write(\.smooth.coast, Self.key(.smoothScroll, "coast")) { $0 }
        write(\.linesPerNotch, Self.key(.linearScroll, "lines")) { $0 }
        write(\.reverseVertical, Self.key(.scrollDirection, "vertical")) { $0 }
        write(\.reverseHorizontal, Self.key(.scrollDirection, "horizontal")) { $0 }
        write(\.sidewaysKey, Self.key(.sidewaysScroll, "key")) { $0.rawValue }
        write(\.buttonShortcuts, Self.key(.mouseButtons, "shortcuts"), Self.encodeShortcuts)
        write(\.dragButton, Self.key(.mouseButtons, "dragButton")) { Int($0 ?? 0) }
        write(\.dragMovesDesktop, Self.key(.mouseButtons, "dragMovesDesktop")) { $0 }
        write(\.tapFingers, Self.key(.middleClick, "tapFingers")) { $0 }
        write(\.clickWindow, Self.key(.clickFilter, "window")) { $0 }
        write(\.keyDebounce.window, Self.key(.keyDebounce, "window")) { $0 }
        write(\.keyDebounce.keyWindows, Self.key(.keyDebounce, "keys"), KeyDebounce.Options.encode)
        write(\.superKey.source, Self.key(.superKey, "key")) { $0.rawValue }
        write(\.superKey.modifiers, Self.key(.superKey, "modifiers"), SuperKey.string)
        write(\.superKey.tapAction, Self.key(.superKey, "tap")) { $0.rawValue }
        write(\.superKeyLeavesAlone, Self.key(.superKey, "appsToLeaveAlone")) { $0.map(\.rawValue) }
        write(\.mouseLeavesAlone, Self.sharedAppsKey) { $0.map(\.rawValue) }
    }

    /// `{"3": {…}}`. An entry that doesn't parse is dropped, not trusted.
    static func decodeShortcuts(_ data: Data?) -> [Int64: ToolShortcut] {
        guard let data, let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        var result: [Int64: ToolShortcut] = [:]
        for (key, value) in raw {
            guard let input = Int64(key), MouseInput.canMap(input),
                  let entry = try? JSONSerialization.data(withJSONObject: value),
                  let shortcut = try? JSONDecoder().decode(ToolShortcut.self, from: entry), shortcut.isUsable
            else { continue }
            result[input] = shortcut
        }
        return result
    }

    static func encodeShortcuts(_ shortcuts: [Int64: ToolShortcut]) -> Data? {
        try? JSONEncoder().encode(Dictionary(uniqueKeysWithValues: shortcuts.map { (String($0.key), $0.value) }))
    }
}
