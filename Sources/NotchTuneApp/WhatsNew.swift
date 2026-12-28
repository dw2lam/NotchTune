import Foundation
import Observation

// MARK: - Registry

/// One card of a release's walkthrough in the notch.
struct WhatsNewPage: Identifiable, Equatable, Sendable {
    /// What the card's picture shows: a small mock of the feature, drawn
    /// with the notch's own pieces, or one symbol.
    enum Visual: Equatable, Sendable {
        case vitals
        case tabs
        case fans
        /// DotStudio's own icon.
        case dotStudio
        /// The dials, turning as the card comes up.
        case dials
        /// The countdown to the new year, with confetti over the card.
        case newYear
        case symbol(String, Tint)
    }

    /// The symbol's colour, from the island's status palette.
    enum Tint: Equatable, Sendable {
        case running
        case completed
        case attention
        case answer
    }

    /// Where the card's button takes the user.
    enum Action: Equatable, Sendable {
        /// Switch the open notch to that tab (turning it on if it was off).
        case openIslandTab(IslandTab)
        /// Open Settings on a tab, optionally at a section (`SettingsAnchor`).
        case openSettings(SettingsTab, anchor: String? = nil)
    }

    struct Button: Equatable, Sendable {
        let title: String
        let action: Action
    }

    let id: String
    let visual: Visual
    let title: String
    let body: String
    var button: Button? = nil

    /// The glyph the release notes list shows for this card.
    var listSymbol: String {
        switch visual {
        case .vitals: IslandTab.system.systemImage
        case .tabs: "rectangle.3.group"
        case .fans: "fan"
        case .dotStudio: IslandTab.dotStudio.systemImage
        case .dials: "dial.medium.fill"
        case .newYear: "party.popper.fill"
        case let .symbol(name, _): name
        }
    }
}

/// A release's walkthrough: the cards shown once after updating to it.
struct WhatsNewEntry: Identifiable, Equatable, Sendable {
    /// `CFBundleShortVersionString`, no "v" (tags are `v2.4.0`, this is "2.4.0").
    let version: String
    /// Counts up when the same version goes out again with cards of its own.
    var revision = 0
    let pages: [WhatsNewPage]

    var id: String { version }

    /// What's stored once it was seen: above the version for a later
    /// revision ("2.6.5.1"), and still below the next one.
    var seenVersion: String { revision == 0 ? version : "\(version).\(revision)" }
}

enum WhatsNew {
    /// Every release with a walkthrough, newest first. Add the next release
    /// at the top; keep copy short, plain and friendly.
    static let entries: [WhatsNewEntry] = [
        WhatsNewEntry(version: "2.6.10", pages: [
            WhatsNewPage(
                id: "new-year",
                visual: .newYear,
                title: "Happy New Year!",
                body: "Thanks for using NotchTune. We hope you have a very happy New Year, and may the best come with you."
            ),
            WhatsNewPage(
                id: "agent-chat",
                visual: .symbol("bubble.left.and.bubble.right.fill", .running),
                title: "Chat with your agents",
                body: "Click the speech bubble beside an agent to read what it said and write back, right from the notch.",
                button: .init(title: "Open Agents", action: .openIslandTab(.agents))
            ),
            WhatsNewPage(
                id: "idle-stack",
                visual: .symbol("square.stack.3d.up.fill", .answer),
                title: "Idle agents, stacked",
                body: "Agents that are done fold into one line, so the ones at work stand out. Open the stack, or clear it."
            ),
            WhatsNewPage(
                id: "tab-lens",
                visual: .symbol("magnifyingglass", .completed),
                title: "Tabs under glass",
                body: "The highlight lifts like a magnifying glass, slides over the tabs and settles on the one you pick."
            ),
            WhatsNewPage(
                id: "call-volume",
                visual: .symbol("phone.fill", .completed),
                title: "A volume for calls",
                body: "FaceTime and iPhone calls have their own slider in the volume mixer. Turn it on in the mixer's settings."
            ),
        ]),
        WhatsNewEntry(version: "2.6.9", pages: [
            WhatsNewPage(
                id: "round-dial",
                visual: .dials,
                title: "A rounder dial",
                body: "Brightness, volume and timers turn on a curved wheel with real depth, a bigger needle and a soft glow.",
                button: .init(title: "Open Appearance", action: .openSettings(.appearance))
            ),
            WhatsNewPage(
                id: "dial-clicks",
                visual: .symbol("hand.draw", .running),
                title: "Feel every tick",
                body: "With haptics on, each tick clicks as you drag. Swipe with two fingers and the dial rolls on, with a firm stop at each end.",
                button: .init(title: "Open Haptics", action: .openSettings(.appearance, anchor: SettingsAnchor.haptics))
            ),
        ]),
        WhatsNewEntry(version: "2.6.8", pages: [
            WhatsNewPage(
                id: "claude-limits",
                visual: .symbol("gauge.with.dots.needle.50percent", .running),
                title: "Claude's limits, set up",
                body: "If your 5-hour and 7-day limits never showed up, the Agents tab now says why and sets them up for you.",
                button: .init(title: "Open Agents", action: .openIslandTab(.agents))
            ),
            WhatsNewPage(
                id: "glass-per-display",
                visual: .symbol("display.2", .answer),
                title: "Glass for each display",
                body: "Pick Liquid Glass for your MacBook and your monitor on their own, or keep them in sync. The closed notch can be glass too.",
                button: .init(title: "Open Appearance", action: .openSettings(.appearance))
            ),
            WhatsNewPage(
                id: "windows-move",
                visual: .symbol("macwindow", .completed),
                title: "Windows move freely",
                body: "Drag a window from right beside the open notch, or slowly up to the display above, without it getting stuck."
            ),
        ]),
        WhatsNewEntry(version: "2.6.7", pages: [
            WhatsNewPage(
                id: "search",
                visual: .symbol("magnifyingglass", .running),
                title: "Find anything with ⌘K",
                body: "In the open notch, press ⌘K and type. Start a timer, switch Dark Mode, or go to any feature, tab or setting."
            ),
            WhatsNewPage(
                id: "vitals-layouts",
                visual: .vitals,
                title: "Four layouts for Vitals",
                body: "Keep the detailed tiles, or pick Overview, List or Summary. Each widget now has its own alerts to turn on or off.",
                button: .init(title: "Choose a Layout", action: .openSettings(.vitals, anchor: SettingsAnchor.vitalsLook))
            ),
            WhatsNewPage(
                id: "charging-looks",
                visual: .symbol("bolt.fill", .completed),
                title: "Charging, with a glow",
                body: "Show the charger on one line or two, with soft green light around the notch. The dial is still there too.",
                button: .init(title: "Open Appearance", action: .openSettings(.appearance, anchor: SettingsAnchor.levels))
            ),
            WhatsNewPage(
                id: "settings-rows",
                visual: .symbol("list.bullet", .attention),
                title: "Shorter Settings pages",
                body: "Every feature is one row now. Click it for its options, and drag the notch's own cards into the order you like."
            ),
        ]),
        WhatsNewEntry(version: "2.6.6", pages: [
            WhatsNewPage(
                id: "steady-dials",
                visual: .dials,
                title: "Wider dials that hold still",
                body: "Brightness and volume fill their popup from edge to edge, and nothing in the notch jumps while you use it."
            ),
            WhatsNewPage(
                id: "clipboard-screenshots",
                visual: .symbol("camera.viewfinder", .running),
                title: "Screenshots on the clipboard",
                body: "Have screenshots copied, ready to paste, instead of saved to a folder. Or have both. It's your pick in Settings.",
                button: .init(title: "Open Screenshot", action: .openSettings(.capture, anchor: ToolFeatureID.screenshot.rawValue))
            ),
            WhatsNewPage(
                id: "buttons-stay",
                visual: .symbol("gearshape.fill", .completed),
                title: "The top buttons stay",
                body: "The pencil, gear and power buttons no longer go missing when your pointer was on the notch before it opened."
            ),
        ]),
        WhatsNewEntry(version: "2.6.5", revision: 1, pages: [
            WhatsNewPage(
                id: "sleeker-popups",
                visual: .dials,
                title: "Popups that fit the notch",
                body: "Charging, brightness and volume keep to the notch: the icon on its left, the number on its right, the dial below."
            ),
            WhatsNewPage(
                id: "usage-page",
                visual: .symbol("gauge.with.dots.needle.50percent", .running),
                title: "Force click for your limits",
                body: "Press harder on the usage numbers at the top left for every limit and your tokens. Right click works too.",
                button: .init(title: "Open Usage & Limits", action: .openSettings(.agents, anchor: ToolFeatureID.agentUsage.rawValue))
            ),
            WhatsNewPage(
                id: "smaller-tabs",
                visual: .symbol("arrow.down.right.and.arrow.up.left", .completed),
                title: "Smaller and smoother",
                body: "Every tab takes up less of your screen, and the notch glides from one to the next."
            ),
            WhatsNewPage(
                id: "tabs-as-before",
                visual: .tabs,
                title: "Your old tabs are back",
                body: "The tabs look and work as they did before 2.6.2. Hold one to edit the notch, or click the pencil at the top."
            ),
        ]),
        WhatsNewEntry(version: "2.6.3", pages: [
            WhatsNewPage(
                id: "level-by-hand",
                visual: .dials,
                title: "Take hold of the dial",
                body: "Press a brightness or volume key, then click or drag the level in the notch. It stays out while you're on it.",
                button: .init(title: "Open Displays", action: .openSettings(.tools, anchor: ToolFeatureID.displays.rawValue))
            ),
            WhatsNewPage(
                id: "level-haptics",
                visual: .symbol("hand.tap.fill", .running),
                title: "Feel every step",
                body: "With haptics on, levels and dials tick under your finger as you turn them, firmer the higher they go.",
                button: .init(title: "Open Haptics", action: .openSettings(.appearance, anchor: SettingsAnchor.haptics))
            ),
        ]),
        WhatsNewEntry(version: "2.6.2", pages: [
            WhatsNewPage(
                id: "dotstudio",
                visual: .dotStudio,
                title: "DotStudio, in the notch",
                body: "Pause your wallpaper, change styles and set lyrics here, without DotStudio's menu bar icon. Update DotStudio to connect it."
            ),
            WhatsNewPage(
                id: "pencil",
                visual: .tabs,
                title: "A pencil to edit with",
                body: "Click the pencil at the top of the notch to move your tabs and cards, take them away, or add more."
            ),
            WhatsNewPage(
                id: "level-dial",
                visual: .dials,
                title: "A dial to turn",
                body: "Timers, brightness and volume share one soft, glowing dial. Prefer a bar? Pick Plush bar.",
                button: .init(title: "Dial or Plush Bar", action: .openSettings(.appearance, anchor: SettingsAnchor.levels))
            ),
            WhatsNewPage(
                id: "switcher-desktops",
                visual: .symbol("macwindow.on.rectangle", .running),
                title: "Apps on other desktops",
                body: "Pick an app in the App Switcher and you go to the desktop it's on. Minimized windows come back on the last desktop they were on.",
                button: .init(title: "Open App Switcher", action: .openSettings(.windows, anchor: ToolFeatureID.appSwitcher.rawValue))
            ),
        ]),
        WhatsNewEntry(version: "2.6.1", pages: [
            WhatsNewPage(
                id: "snap-sections",
                visual: .symbol("rectangle.split.3x1.fill", .running),
                title: "Snap three or four in a row",
                body: "Drag a window to the bottom edge for thirds. Hold ⇧ for fourths, or slide along the edge to take up more than one.",
                button: .init(title: "Open Window Layout", action: .openSettings(.windows, anchor: ToolFeatureID.windowLayout.rawValue))
            ),
            WhatsNewPage(
                id: "lid-closed",
                visual: .symbol("laptopcomputer", .completed),
                title: "Awake with the lid closed",
                body: "Click the laptop on the Keep Awake card and enter your password once. Every session then goes on with the lid closed.",
                button: .init(title: "Open Keep Awake", action: .openSettings(.tools, anchor: ToolFeatureID.keepAwake.rawValue))
            ),
            WhatsNewPage(
                id: "no-restart",
                visual: .symbol("checkmark.shield.fill", .attention),
                title: "Permissions without restarts",
                body: "Features start as soon as macOS allows them. If one can't, NotchTune says what to do and has a button for it."
            ),
        ]),
        WhatsNewEntry(version: "2.6.0", pages: [
            WhatsNewPage(
                id: "editor",
                visual: .tabs,
                title: "Edit the notch in the notch",
                body: "Click the pencil, or hold any card. Drag to move, use the minus to remove, or click a Vitals widget for its options.",
                button: .init(title: "Open Vitals", action: .openIslandTab(.system))
            ),
            WhatsNewPage(
                id: "library",
                visual: .symbol("plus.circle.fill", .completed),
                title: "Find something to add",
                body: "The + beside the check mark opens everything the notch can have. Roll through it, or type what you're looking for."
            ),
            WhatsNewPage(
                id: "gauge",
                visual: .symbol("sun.max.fill", .attention),
                title: "Brightness, in the notch",
                body: "Turn on Displays and your brightness and volume keys show a gauge in the notch. They work on many external monitors too.",
                button: .init(title: "Open Displays", action: .openSettings(.tools, anchor: ToolFeatureID.displays.rawValue))
            ),
            WhatsNewPage(
                id: "rectangle",
                visual: .symbol("rectangle.split.2x1.fill", .running),
                title: "Coming from Rectangle?",
                body: "Window Layout snaps the same way. One click copies your shortcuts and snap areas, and you can go back.",
                button: .init(title: "Open Window Layout", action: .openSettings(.windows, anchor: ToolFeatureID.windowLayout.rawValue))
            ),
        ]),
        WhatsNewEntry(version: "2.5.3", pages: [
            WhatsNewPage(
                id: "lighter",
                visual: .symbol("leaf.fill", .completed),
                title: "Lighter all day",
                body: "The closed notch rests while music plays and agents work, and checks that ran in the background all day are gone."
            ),
            WhatsNewPage(
                id: "answers",
                visual: .symbol("checkmark.bubble.fill", .answer),
                title: "Answers that get through",
                body: "One click answers a card, and requests hidden by a full-screen app come back. A stuck terminal no longer freezes the notch.",
                button: .init(title: "Open Agents", action: .openIslandTab(.agents))
            ),
            WhatsNewPage(
                id: "fan-helper",
                visual: .fans,
                title: "Fan control needs one update",
                body: "If you set your fan speeds here, click Update and enter your password once. Until then macOS runs the fans.",
                button: .init(title: "Open Fan Settings", action: .openSettings(.vitals, anchor: SettingsAnchor.fanControl))
            ),
        ]),
        WhatsNewEntry(version: "2.5.2", pages: [
            WhatsNewPage(
                id: "rex",
                visual: .symbol("terminal.fill", .running),
                title: "Works with Rex",
                body: "Agents you run in the Rex terminal show up in the notch, and a click takes you back to their pane.",
                button: .init(title: "Open Agents", action: .openIslandTab(.agents))
            ),
            WhatsNewPage(
                id: "fan-fixes",
                visual: .fans,
                title: "Fan buttons that answer",
                body: "Change fan speed right from the notch, without opening Settings first. A busy Mac keeps the speed you chose.",
                button: .init(title: "Open Vitals", action: .openIslandTab(.system))
            ),
            WhatsNewPage(
                id: "fixes",
                visual: .symbol("checkmark.seal.fill", .completed),
                title: "Dozens of fixes",
                body: "Files dragged off the Shelf stay on your Mac, timers ring after sleep, and Homebrew installs finish even if you quit."
            ),
        ]),
        WhatsNewEntry(version: "2.5.0", pages: [
            WhatsNewPage(
                id: "tools",
                visual: .symbol("wrench.and.screwdriver.fill", .attention),
                title: "Meet the Tools tab",
                body: "Timers, Keep Awake and quick toggles, one hover away. Your running countdown stays in the closed notch.",
                button: .init(title: "Open Tools", action: .openIslandTab(.tools))
            ),
            WhatsNewPage(
                id: "usage",
                visual: .symbol("gauge.with.dots.needle.50percent", .completed),
                title: "Know what's left this week",
                body: "Plan limits, resets, and what your tokens would cost, under your agents. It reads the logs already on your Mac.",
                button: .init(title: "Open Agents", action: .openIslandTab(.agents))
            ),
            WhatsNewPage(
                id: "shelf",
                visual: .symbol("tray.full.fill", .running),
                title: "Myspace is now the Shelf",
                body: "Your notes, reminders and files moved in. Clipboard history and downloads can join them when you turn them on.",
                button: .init(title: "Open the Shelf", action: .openIslandTab(.shelf))
            ),
            WhatsNewPage(
                id: "features",
                visual: .symbol("puzzlepiece.extension.fill", .answer),
                title: "Fifty more, all optional",
                body: "Lyrics, screenshots, window snapping, per-app volume and more. Search Settings to find any of them. One that's off runs nothing.",
                button: .init(title: "Browse Features", action: .openSettings(.features))
            ),
            WhatsNewPage(
                id: "permissions",
                visual: .symbol("hand.raised.fill", .completed),
                title: "Every permission, explained",
                body: "See what each feature needs and what's allowed. The steps match your macOS, including the new access in 27.3.",
                button: .init(title: "Open Permissions", action: .openSettings(.permissions))
            ),
        ]),
        WhatsNewEntry(version: "2.4.3", pages: [
            WhatsNewPage(
                id: "privacy",
                visual: .symbol("hand.raised.fill", .completed),
                title: "More control over access",
                body: "Calendar waits for you to grant access again in Settings. Agent hooks now limit transcript reads and save less data."
            ),
        ]),
        WhatsNewEntry(version: "2.4.2", pages: [
            WhatsNewPage(
                id: "figures",
                visual: .symbol("percent", .completed),
                title: "Values or percentages",
                body: "Show any Vitals tile as its real amount or a percentage, like memory in GB or %. Right-click a tile, or pick in Settings.",
                button: .init(title: "Open Vitals", action: .openIslandTab(.system))
            ),
        ]),
        WhatsNewEntry(version: "2.4.1", pages: [
            WhatsNewPage(
                id: "battery",
                visual: .symbol("battery.100percent.bolt", .completed),
                title: "Battery, in full detail",
                body: "Click the Battery tile for health, cycles, charge, current and voltage, and exactly how long until it's full.",
                button: .init(title: "Open Vitals", action: .openIslandTab(.system))
            ),
            WhatsNewPage(
                id: "speed-test",
                visual: .symbol("speedometer", .running),
                title: "A speed test in the notch",
                body: "Traffic now lives in the Network tile, with a built-in speed test that runs only when you ask.",
                button: .init(title: "Open Vitals", action: .openIslandTab(.system))
            ),
            WhatsNewPage(
                id: "tab-layout",
                visual: .tabs,
                title: "Arrange your tab bar",
                body: "Keep your tabs on the left, center them, or stretch them across the notch. Drag them into any order.",
                button: .init(title: "Arrange Tabs", action: .openSettings(.tabBar, anchor: SettingsAnchor.tabLayout))
            ),
        ]),
        WhatsNewEntry(version: "2.4.0", pages: [
            WhatsNewPage(
                id: "vitals",
                visual: .vitals,
                title: "Meet the Vitals tab",
                body: "CPU, GPU, memory, network, storage and battery, down to the watts your Mac draws. Click a tile for top apps; pick your widgets.",
                button: .init(title: "Open Vitals", action: .openIslandTab(.system))
            ),
            WhatsNewPage(
                id: "gadgets",
                visual: .symbol("airpodspro", .running),
                title: "Your AirPods, in the notch",
                body: "Battery for each bud and the case, noise control and clearer mic audio for calls, without opening Control Center.",
                button: .init(title: "Open Audio", action: .openIslandTab(.gadgets))
            ),
            WhatsNewPage(
                id: "reminders",
                visual: .symbol("bell.fill", .attention),
                title: "Reminders with your notes",
                body: "Tap the bell as you jot something down to make it a reminder, with a time if you like. What's next stays pinned at the top.",
                button: .init(title: "Open the Shelf", action: .openIslandTab(.shelf))
            ),
            WhatsNewPage(
                id: "tabs",
                visual: .tabs,
                title: "Your tabs, your order",
                body: "Turn notch tabs on or off and put them in any order. Click the pencil to rearrange or hide tabs.",
                button: .init(title: "Choose Tabs", action: .openSettings(.tabBar, anchor: SettingsAnchor.notchTabs))
            ),
            WhatsNewPage(
                id: "fans",
                visual: .fans,
                title: "Fan control",
                body: "Automatic, Full speed, a timed Boost, or presets with your own curves. A small helper installs once to set fan speeds.",
                button: .init(title: "Open Fan Settings", action: .openSettings(.vitals, anchor: SettingsAnchor.fanControl))
            ),
            WhatsNewPage(
                id: "launch",
                visual: .symbol("bolt.fill", .answer),
                title: "Quicker to start",
                body: "NotchTune launches faster, does less work while it waits for you, and stays out of the menu bar on small displays."
            ),
        ]),
    ]

    static func entry(for version: String, in entries: [WhatsNewEntry] = entries) -> WhatsNewEntry? {
        entries.first { compare($0.version, version) == .orderedSame }
    }

    /// The newest entry at or below `version` (a patch release with no notes
    /// of its own shows its minor release's), or the newest of all when the
    /// version is unknown (a dev build).
    static func latest(atOrBelow version: String?, in entries: [WhatsNewEntry] = entries) -> WhatsNewEntry? {
        let sorted = entries.sorted { compare($0.version, $1.version) == .orderedDescending }
        guard let version else { return sorted.first }
        return sorted.first { compare($0.version, version) != .orderedDescending }
    }

    // MARK: Versions

    /// Numeric, dot by dot ("2.10.0" > "2.9.3", "2.4" == "2.4.0"). Anything
    /// after a component's leading digits ("0-beta") is ignored.
    static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let a = components(lhs)
        let b = components(rhs)
        for index in 0..<max(a.count, b.count) {
            let x = index < a.count ? a[index] : 0
            let y = index < b.count ? b[index] : 0
            if x != y { return x < y ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    private static func components(_ version: String) -> [Int] {
        let trimmed = version.trimmingCharacters(in: .whitespaces)
        let bare = trimmed.hasPrefix("v") ? String(trimmed.dropFirst()) : trimmed
        return bare.split(separator: ".").map { Int($0.prefix(while: \.isNumber)) ?? 0 }
    }

    // MARK: Launch decision

    struct LaunchDecision: Equatable, Sendable {
        /// The entry to walk through once the notch is free.
        var show: String?
        /// The version to store as seen right away (when nothing shows).
        var recordNow: String?
    }

    /// What a launch does: after an update, the newest walkthrough the user
    /// hasn't seen (stored as seen once it is on screen); on a fresh install
    /// (onboarding's tour runs instead), nothing, the version only recorded;
    /// on the same version or a downgrade, nothing at all, unless the version
    /// went out again with new cards (`WhatsNewEntry.revision`).
    static func launchDecision(
        currentVersion: String?,
        lastSeenVersion: String?,
        isFreshInstall: Bool,
        entries: [WhatsNewEntry] = entries
    ) -> LaunchDecision {
        guard let version = currentVersion?.trimmingCharacters(in: .whitespaces), !version.isEmpty else {
            return LaunchDecision()
        }
        let current = entry(for: version, in: entries)?.seenVersion ?? version
        if let lastSeen = lastSeenVersion {
            guard compare(current, lastSeen) == .orderedDescending else { return LaunchDecision() }
            let unseen = entries
                .filter { compare($0.seenVersion, lastSeen) == .orderedDescending && compare($0.version, current) != .orderedDescending }
                .sorted { compare($0.version, $1.version) == .orderedDescending }
                .first
            return unseen.map { LaunchDecision(show: $0.version) } ?? LaunchDecision(recordNow: current)
        }
        // Nothing stored: a fresh install, or an update from a build that
        // predates What's New.
        if isFreshInstall { return LaunchDecision(recordNow: current) }
        return latest(atOrBelow: current, in: entries).map { LaunchDecision(show: $0.version) }
            ?? LaunchDecision(recordNow: current)
    }
}

/// "Last seen What's New version", in UserDefaults.
struct WhatsNewStore {
    static let lastSeenVersionKey = "whatsNew.lastSeenVersion"

    let defaults: UserDefaults

    var lastSeenVersion: String? {
        get { defaults.string(forKey: Self.lastSeenVersionKey) }
        nonmutating set {
            if let newValue {
                defaults.set(newValue, forKey: Self.lastSeenVersionKey)
            } else {
                defaults.removeObject(forKey: Self.lastSeenVersionKey)
            }
        }
    }

    /// Stores `version` as seen unless a newer one already is (a downgrade
    /// must not bring an old walkthrough back on the next upgrade).
    func markSeen(_ version: String) {
        if let lastSeen = lastSeenVersion, WhatsNew.compare(lastSeen, version) != .orderedAscending { return }
        lastSeenVersion = version
    }
}

// MARK: - Walkthrough state

/// The What's New walkthrough the notch shows (`IslandSurface.whatsNew`):
/// which release, which card, and whether it is still waiting for the
/// notch to be free. Holds no timers; `OverlayUICoordinator` delivers it.
@MainActor
@Observable
final class WhatsNewController {
    private(set) var entry: WhatsNewEntry?
    private(set) var pageIndex = 0
    /// Queued, waiting for the notch to be free (`deliverWhatsNew`).
    private(set) var isPending = false
    /// Queued by a launch after an update (rather than replayed from
    /// Settings): the version is stored as seen once it is on screen, and
    /// it only ever takes a closed notch.
    @ObservationIgnored private(set) var isFromLaunch = false

    var page: WhatsNewPage? {
        guard let entry, entry.pages.indices.contains(pageIndex) else { return nil }
        return entry.pages[pageIndex]
    }

    var isFirstPage: Bool { pageIndex == 0 }
    var isLastPage: Bool { pageIndex >= (entry?.pages.count ?? 1) - 1 }

    func queue(_ entry: WhatsNewEntry, page: Int = 0, fromLaunch: Bool = false) {
        self.entry = entry
        pageIndex = min(max(0, page), max(0, entry.pages.count - 1))
        isFromLaunch = fromLaunch
        isPending = true
    }

    /// An agent's card took the notch mid-walkthrough: come back after it,
    /// on the same card.
    func requeue() {
        guard entry != nil else { return }
        isPending = true
    }

    func didPresent() {
        isPending = false
        isFromLaunch = false
    }

    func next() {
        guard !isLastPage else { return }
        pageIndex += 1
    }

    func back() {
        guard pageIndex > 0 else { return }
        pageIndex -= 1
    }

    func go(to index: Int) {
        guard let entry, entry.pages.indices.contains(index) else { return }
        pageIndex = index
    }
}

/// When a queued walkthrough may take the notch.
enum WhatsNewDelivery {
    /// Only into a free notch: closed and settled, nothing full screen, no
    /// notice waiting, no agent needing an answer, no guided tour. A replay
    /// from Settings may also take over a notch the user opened, unless an
    /// agent's card is on it.
    static func canPresent(
        status: NotchStatus,
        surface: IslandSurface,
        isClosing: Bool,
        isFullscreen: Bool,
        hasNotice: Bool,
        attentionCount: Int,
        isTourActive: Bool,
        isReplay: Bool
    ) -> Bool {
        if isFullscreen || isClosing || hasNotice || attentionCount > 0 || isTourActive { return false }
        switch status {
        case .closed:
            return true
        case .opened:
            return isReplay && surface.sessionID == nil && surface != .notice
        }
    }
}

/// The walkthrough's keys (no modifiers): ← / → move between cards,
/// Return goes on (Done on the last), Esc closes.
enum WhatsNewKey: Equatable {
    case back
    case next
    case advance
    case close

    init?(keyCode: UInt16) {
        switch keyCode {
        case 123: self = .back      // kVK_LeftArrow
        case 124: self = .next      // kVK_RightArrow
        case 36, 76: self = .advance // kVK_Return, kVK_ANSI_KeypadEnter
        case 53: self = .close      // kVK_Escape
        default: return nil
        }
    }
}
