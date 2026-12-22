import AppKit
import Carbon.HIToolbox

/// How Rectangle is set up, read from its saved options, in this feature's
/// terms. Only what was changed is saved there: the rest are its defaults.
struct RectangleSetup: Equatable {
    static let bundleID = "com.knollsoft.Rectangle"

    var snap = SnapMode.always
    var edges = SnapEdges(top: .maximize, bottom: .thirds, sides: .halves, corners: true)
    var restoresSize = true
    var taps = false
    var repeats = LayoutRepeat.resize
    var gap: CGFloat = 0
    var excluded: [String] = []
    var shortcuts: [LayoutAction: ToolShortcut] = [:]
    /// Shortcuts of its own for layouts NotchTune doesn't have.
    var missing = 0

    init(_ read: (String) -> Any?) {
        func number(_ key: String) -> Int? { (read(key) as? NSNumber)?.intValue }
        /// Its three-way switches: 1 on, 2 off, nothing or 0 as it comes.
        func isOff(_ key: String) -> Bool { number(key) == 2 }
        func json<T: Decodable>(_ key: String, _ type: T.Type) -> T? {
            (read(key) as? String).flatMap { $0.data(using: .utf8) }.flatMap { try? JSONDecoder().decode(type, from: $0) }
        }

        let holds = NSEvent.ModifierFlags(rawValue: UInt(max(0, number("snapModifiers") ?? 0)))
        snap = isOff("windowSnapping") ? .off : (holds.contains(.option) ? .withOption : .always)
        restoresSize = !isOff("unsnapRestore")
        taps = number("hapticFeedbackOnSnap") == 1
        repeats = switch number("subsequentExecutionMode") ?? 0 {
        case 1, 4: .nextDisplay
        case 2: .nothing
        default: .resize
        }
        gap = min(max(CGFloat((read("gapSize") as? NSNumber)?.doubleValue ?? 0), 0), 64)
        excluded = (json("disabledApps", Set<String>.self) ?? []).union(json("fullIgnoreBundleIds", [String].self) ?? []).sorted()

        if let areas = json("landscapeSnapAreas", [Side: Area].self) {
            edges.top = switch (areas[.top]?.action, areas[.top]?.compound) {
            case (Action.maximize, _), (_, Area.topEighths): .maximize
            case (Action.topHalf, _): .topHalf
            case (_, Area.thirds): .thirds
            case (_, Area.fourths): .fourths
            case (_, Area.topSixths): .sixths
            default: .off
            }
            edges.bottom = switch (areas[.bottom]?.action, areas[.bottom]?.compound) {
            case (Action.bottomHalf, _): .bottomHalf
            case (_, Area.thirds), (_, Area.bottomEighths): .thirds
            case (_, Area.fourths): .fourths
            case (_, Area.bottomSixths): .sixths
            default: .off
            }
            let side = areas[.left]
            edges.sides = side?.compound == Area.leftHalves ? .halves : (side?.isEmpty ?? true ? .off : .half)
            edges.corners = [.topLeft, .topRight, .bottomLeft, .bottomRight].contains { !(areas[$0]?.isEmpty ?? true) }
        }

        let isCommon = (read("alternateDefaultShortcuts") as? NSNumber)?.boolValue ?? false
        for action in LayoutAction.allCases {
            guard let name = Self.names[action] else { continue }
            guard let saved = read(name) else {
                let isFirstSet = !isCommon || action == .maximizeHeight
                shortcuts[action] = isFirstSet ? Self.spectacle[action] : action.suggestedShortcut
                continue
            }
            // One that was cleared is saved as nothing.
            guard let shortcut = Self.shortcut(saved) else { continue }
            shortcuts[action] = shortcut
        }
        missing = Self.others.count { read($0).flatMap(Self.shortcut) != nil }
    }

    func applied(to options: WindowLayoutOptions) -> WindowLayoutOptions {
        var options = options
        options.snap = snap
        options.edges = edges
        options.restoresSize = restoresSize
        options.taps = taps
        options.repeats = repeats
        options.gaps = LayoutGaps(inner: gap, outer: gap)
        options.excluded = excluded
        return options
    }

    var summary: String {
        var text = "Your \(shortcuts.count) Rectangle shortcuts and its snap areas work here now."
        if missing > 0 { text += " \(missing) more are for layouts NotchTune doesn't have." }
        return text
    }

    // MARK: Its names for things

    private enum Side: Int, Codable {
        case topLeft = 1, top, topRight, left, right, bottomLeft, bottom, bottomRight, center
    }

    private struct Area: Codable {
        var compound: Int?
        var action: Int?
        var isEmpty: Bool { compound == nil && action == nil }
        static let leftHalves = -2, thirds = -4, topSixths = -7, bottomSixths = -8, fourths = -9
        static let topEighths = -11, bottomEighths = -12
    }

    private enum Action { static let maximize = 2, bottomHalf = 10, topHalf = 11 }

    private static func shortcut(_ saved: Any) -> ToolShortcut? {
        guard let saved = saved as? [String: Any], let code = (saved["keyCode"] as? NSNumber)?.intValue, (0..<256).contains(code),
              let flags = (saved["modifierFlags"] as? NSNumber)?.uintValue else { return nil }
        let shortcut = ToolShortcut(keyCode: UInt16(code), modifiers: NSEvent.ModifierFlags(rawValue: flags))
        return shortcut.isUsable ? shortcut : nil
    }

    private static let names: [LayoutAction: String] = {
        var names = Dictionary(uniqueKeysWithValues: LayoutAction.allCases.map { ($0, $0.rawValue) })
        names[.leftThird] = "firstThird"
        names[.rightThird] = "lastThird"
        names[.leftTwoThirds] = "firstTwoThirds"
        names[.rightTwoThirds] = "lastTwoThirds"
        return names
    }()

    /// The ones people set most often that have no match here.
    private static let others = [
        "moveLeft", "moveRight", "moveUp", "moveDown", "centerThreeFourths",
        "topLeftNinth", "topCenterNinth", "topRightNinth", "middleLeftNinth", "middleCenterNinth", "middleRightNinth",
        "bottomLeftNinth", "bottomCenterNinth", "bottomRightNinth", "specified", "reverseAll", "tileAll", "cascadeAll",
        "cascadeActiveApp", "largerWidth", "smallerWidth", "largerHeight", "smallerHeight", "centerProminently",
    ]

    /// What it comes with for those who didn't pick the common set.
    private static let spectacle: [LayoutAction: ToolShortcut] = {
        func keys(_ code: Int, _ flags: NSEvent.ModifierFlags) -> ToolShortcut { ToolShortcut(keyCode: UInt16(code), modifiers: flags) }
        return [
            .leftHalf: keys(kVK_LeftArrow, [.command, .option]), .rightHalf: keys(kVK_RightArrow, [.command, .option]),
            .topHalf: keys(kVK_UpArrow, [.command, .option]), .bottomHalf: keys(kVK_DownArrow, [.command, .option]),
            .maximize: keys(kVK_ANSI_F, [.command, .option]), .center: keys(kVK_ANSI_C, [.command, .option]),
            // In both sets. macOS lists it as its own, with 🌐, so it's
            // never suggested to anyone else.
            .maximizeHeight: keys(kVK_UpArrow, [.control, .option, .shift]),
            .larger: keys(kVK_RightArrow, [.control, .option, .shift]), .smaller: keys(kVK_LeftArrow, [.control, .option, .shift]),
            .topLeft: keys(kVK_LeftArrow, [.control, .command]), .topRight: keys(kVK_RightArrow, [.control, .command]),
            .bottomLeft: keys(kVK_LeftArrow, [.control, .command, .shift]),
            .bottomRight: keys(kVK_RightArrow, [.control, .command, .shift]),
            .previousDisplay: keys(kVK_LeftArrow, [.control, .option, .command]),
            .nextDisplay: keys(kVK_RightArrow, [.control, .option, .command]), .restore: keys(kVK_Delete, [.control, .option]),
        ]
    }()
}
