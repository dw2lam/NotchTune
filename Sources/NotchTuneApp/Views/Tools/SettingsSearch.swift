import SwiftUI

/// What the search at the top of the Settings sidebar looks through: every
/// optional feature, every page, and the settings on them.
enum SettingsSearch {
    /// A setting that isn't a feature: a link to where it is.
    struct Entry: Identifiable, Equatable {
        let title: String
        let page: SettingsTab
        var anchor: String?
        /// Other words people look for it by.
        var words = ""
        var id: String { "\(page.rawValue)/\(title)" }
    }

    struct Results: Equatable {
        /// Features by page, the closest matches first.
        var features: [Group] = []
        var entries: [Entry] = []
        var isEmpty: Bool { features.isEmpty && entries.isEmpty }

        struct Group: Identifiable, Equatable {
            let page: SettingsTab
            let features: [ToolFeatureID]
            var id: SettingsTab { page }
        }
    }

    // MARK: Matching

    static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// Every word typed starts a word of `text`: "snap win" finds Window
    /// Layout, "cut" doesn't find every shortcut.
    static func matches(_ query: String, _ text: String) -> Bool {
        matches(words(query), words(text))
    }

    static func matches(_ query: [String], _ known: [String]) -> Bool {
        query.allSatisfy { typed in known.contains { $0.hasPrefix(typed) } }
    }

    private static let features = Dictionary(uniqueKeysWithValues: ToolFeatureID.allCases.map { id in
        (id, (title: words(id.title), all: words("\(id.title) \(id.info.summary) \(id.searchWords)")))
    })

    static func matches(_ id: ToolFeatureID, _ query: String) -> Bool {
        matches(words(query), features[id]?.all ?? [])
    }

    static func isQuery(_ text: String) -> Bool { !words(text).isEmpty }

    /// `absent`: pages for something this Mac doesn't have.
    static func results(
        for query: String, available: [ToolFeatureID], absent: Set<SettingsTab> = [], lang: LanguageManager
    ) -> Results {
        let typed = words(query)
        guard !typed.isEmpty else { return Results() }
        let found = Set(available.filter { matches(typed, features[$0]?.all ?? []) })
        let named = Set(found.filter { matches(typed, features[$0]?.title ?? []) })
        var byName: [Results.Group] = [], others: [Results.Group] = []
        for page in SettingsTab.allCases {
            let rows = page.featureSections.flatMap(\.features).filter(found.contains)
            guard !rows.isEmpty else { continue }
            let titles = rows.filter(named.contains)
            if titles.isEmpty {
                others.append(.init(page: page, features: rows))
            } else {
                byName.append(.init(page: page, features: titles + rows.filter { !named.contains($0) }))
            }
        }
        let entries = entries(lang).filter { !absent.contains($0.page) && matches(typed, words("\($0.title) \($0.words)")) }
        return Results(features: byName + others, entries: entries)
    }

    // MARK: Settings

    static func entries(_ lang: LanguageManager) -> [Entry] {
        SettingsTab.allCases.map { Entry(title: $0.label(lang), page: $0, words: $0.searchWords) } + settings.map { setting in
            Entry(title: setting.key.contains(".") ? lang.t(setting.key) : setting.key, page: setting.page,
                  anchor: setting.anchor, words: setting.words)
        }
    }

    /// `key` is the setting's own title in Localizable.strings, or the title
    /// itself where that one means little away from its page.
    private static let settings: [(key: String, page: SettingsTab, anchor: String?, words: String)] = [
        ("settings.general.launchAtLogin", .general, nil, "start startup open"),
        ("settings.general.relaunchAfterCrash", .general, nil, "restart"),
        ("settings.general.hideDockIcon", .general, nil, "show"),
        ("settings.general.completionReply", .general, nil, "answer agent done"),
        ("settings.general.hoverOpen", .general, nil, "pointer mouse notch"),
        ("settings.general.suppressFrontmostNotifications", .general, nil, "quiet notifications terminal"),
        ("settings.general.autoDownloadUpdates", .general, nil, "version check"),
        ("settings.general.whatsNew", .general, SettingsAnchor.whatsNew, "release notes version"),
        ("settings.general.setupAssistant", .general, nil, "welcome onboarding"),
        ("settings.general.tour", .general, nil, "help learn"),
        ("settings.about.quitApp", .general, nil, "exit close"),
        ("setup.section.hooks", .setup, nil, "claude code codex cursor gemini kimi install connect agent"),
        ("setup.section.diagnostics", .setup, "doctor", "repair fix problem health"),
        ("setup.usageBridge", .setup, nil, "limits statusline"),
        ("settings.general.showCodexUsage", .setup, nil, "limits"),
        ("setup.claudeConfigDir.section", .setup, nil, "folder path"),
        ("settings.appearance.character.row", .appearance, "character", "mascot pet sprite"),
        ("settings.appearance.characterMotion.title", .appearance, "character", "animation speed"),
        ("settings.appearance.colorByAgent.title", .appearance, nil, "colour"),
        ("settings.appearance.density.title", .appearance, nil, "compact size"),
        ("settings.appearance.topCurve.title", .appearance, nil, "shape corner"),
        ("settings.appearance.liveActivity.title", .appearance, nil, "closed pill"),
        ("settings.appearance.rightSlot.title", .appearance, nil, "closed pill"),
        ("settings.appearance.centerLabel.title", .appearance, nil, "closed pill text"),
        ("settings.appearance.keepVisible.title", .appearance, nil, "show always"),
        ("settings.appearance.autoHide.title", .appearance, nil, "disappear"),
        ("settings.appearance.glass.enabled", .appearance, nil, "transparent tint material blur"),
        ("Dial or plush bar", .appearance, SettingsAnchor.levels, "brightness volume charger level gauge look"),
        ("settings.appearance.haptics.title", .appearance, "haptics", "vibration trackpad feedback"),
        ("settings.display.position", .display, nil, "monitor screen external notch"),
        ("settings.display.hideOnSmall", .display, nil, "monitor screen"),
        ("settings.sound.notifications", .sound, nil, "alert chime volume"),
        ("settings.sound.mute", .sound, nil, "silent quiet"),
        ("settings.sound.customSounds", .sound, nil, "import file"),
        ("Tab layout", .tabBar, SettingsAnchor.tabLayout, "leading centered full width arrangement"),
        ("Tab order", .tabBar, SettingsAnchor.notchTabs, "arrange move reorder drag"),
        ("settings.appearance.sessionListPart.title", .agents, nil, "grouping sorting state usage timeout"),
        ("settings.calendar.title", .agents, SettingsAnchor.meetings, "calendar event heads up quiet"),
        ("Music player", .music, SettingsAnchor.music, "spotify apple"),
        ("Vitals layout", .vitals, SettingsAnchor.vitalsLook, "detailed overview list summary look design"),
        ("vitals.widgets.settings.title", .vitals, SettingsAnchor.vitalsWidgets, "cpu gpu memory network storage battery graphs temperature tiles alerts warning low charged hot disk full"),
        ("vitals.figures.title", .vitals, SettingsAnchor.vitalsFigures, "percent percentage value units"),
        ("settings.vitals.fanControl.title", .vitals, SettingsAnchor.fanControl, "speed rpm cooling boost presets curve helper"),
        ("settings.gadgets.mic.title", .gadgets, nil, "airpods quality stereo call instant"),
        ("settings.gadgets.model.title", .gadgets, nil, "3d"),
        ("settings.gadgets.followHead", .gadgets, nil, "airpods tracking"),
    ]
}

extension SettingsTab {
    /// Other words that should bring the page up.
    var searchWords: String {
        switch self {
        case .general: "about version login"
        case .setup: "agents hooks install claude codex"
        case .appearance: "theme look personalization"
        case .permissions: "privacy access accessibility screen recording microphone camera automation allow"
        case .features: "extensions tools optional turn on"
        case .tabBar: "tab bar tabs notch order layout"
        case .mirror: "camera webcam"
        case .shelf: "myspace notes reminders files clipboard"
        case .vitals: "system stats fans"
        case .gadgets: "airpods headphones speakers"
        case .dotStudio: "screensaver wallpaper pause resume shortcut lyrics connect menu bar icon"
        default: ""
        }
    }
}

extension ToolFeatureID {
    /// What people call it elsewhere, for the search, and the apps that do
    /// the same.
    var searchWords: String {
        ([ownSearchWords] + SimilarApp.all.filter { $0.feature == self }.map { $0.name.lowercased() }).joined(separator: " ")
    }

    private var ownSearchWords: String {
        switch self {
        case .timers: "pomodoro alarm focus stopwatch"
        case .keepAwake: "caffeine caffeinate sleep lid closed clamshell"
        case .quickToggles: "hidden files screen saver appearance"
        case .quitApps: "close force memory ram"
        case .cleaningMode: "clean screen block keys"
        case .commandBar: "spotlight launcher search emoji math raycast alfred"
        case .radialMenu: "ring pie launcher"
        case .quickPanel: "launcher favorites links"
        case .notes: "todo tasks memo"
        case .clipboardHistory: "copied pasteboard manager"
        case .clipboardAutoClear: "password privacy erase"
        case .plainPaste: "style match format"
        case .cleanURL: "url utm privacy"
        case .fileShelf: "drop tray airdrop park"
        case .downloads: "browser safari chrome progress"
        case .snippets: "expander expansion abbreviation autotext"
        case .finderShortcuts: "move files f2"
        case .agentUsage: "tokens cost price quota claude codex spend"
        case .volumeMixer: "sound per app louder boost"
        case .outputSwitcher: "sound headphones airpods device"
        case .micTools: "mute input device"
        case .musicBlocker: "itunes apple play key"
        case .lyrics: "karaoke words sing"
        case .equalizer: "visualizer spectrum audio bars"
        case .windowLayout: "snap tile resize halves thirds"
        case .appSwitcher: "alt tab cmd command windows"
        case .dockPreview: "thumbnails hover"
        case .dockClicks: "minimise minimize hide"
        case .maximizeWindows: "zoom full screen maximise"
        case .spacesOrder: "mission control desktops rearrange"
        case .quitOnClose: "red button last window"
        case .quitProtection: "cmd command q w accident confirm"
        case .focusFollowsMouse: "hover raise autoraise"
        case .smoothScroll: "inertia momentum"
        case .linearScroll: "acceleration steps"
        case .scrollDirection: "natural invert"
        case .sidewaysScroll: "horizontal shift"
        case .pointerAcceleration: "speed cursor tracking"
        case .sideButtons: "back forward navigation"
        case .mouseButtons: "remap gesture mx"
        case .middleClick: "trackpad tap"
        case .clickFilter: "double chatter bounce"
        case .keyDebounce: "double typing chatter bounce"
        case .superKey: "hyper caps modifier escape"
        case .screenshot: "annotate markup blur redact snip clipboard copy paste folder"
        case .screenRecording: "video capture gif"
        case .textRecognition: "ocr barcode scan"
        case .colorPicker: "colour eyedropper hex"
        case .mediaTools: "compress resize heic webp convert video"
        case .appUpdates: "upgrade version"
        case .cleaner: "junk disk space storage cache free"
        case .uninstaller: "delete leftovers"
        case .homebrew: "brew cask formula"
        case .portManager: "localhost server kill process"
        case .diskImageInstaller: "dmg mount"
        case .messagingDownloads: "whatsapp telegram slack signal"
        case .displays: "ddc screen external monitor dim keys"
        case .extraBrightness: "xdr hdr nits"
        case .bluetoothSleep: "headphones airpods disconnect"
        case .systemAlerts: "warning notification temperature"
        case .menuBarReadouts: "menubar stats cpu network"
        case .notificationFeed: "alerts center"
        }
    }
}

// MARK: - Results

/// Shown in place of the page while there's something in the search field:
/// each feature with its own switch, then links to the settings.
struct SettingsSearchPane: View {
    var model: AppModel
    let query: String

    @Environment(\.settingsNavigate) private var navigate

    private var host: ToolHost { model.tools }

    var body: some View {
        let results = SettingsSearch.results(
            for: query, available: host.available, absent: Set(model.islandAbsentTabs.map(SettingsTab.init(islandTab:))),
            lang: model.lang
        )
        SettingsPane(title: "Search", subtitle: Self.summary(results), systemImage: "magnifyingglass") {
            ForEach(results.features) { group in
                SettingsCard(title: group.page.label(model.lang)) {
                    ToolFeatureRows(host: host, features: group.features)
                }
            }
            if !results.entries.isEmpty {
                SettingsCard(title: "Settings") {
                    ForEach(results.entries) { entry in
                        if entry != results.entries.first { SettingsRowDivider() }
                        SettingsLinkRow(
                            title: entry.title,
                            detail: entry.title == entry.page.label(model.lang) ? nil : entry.page.label(model.lang),
                            systemImage: entry.page.icon, tint: entry.page.tint
                        ) { navigate(entry.page, entry.anchor) }
                    }
                }
            }
            if results.isEmpty {
                SettingsFooterText("Nothing matches “\(query)”. Try another word, or browse Features in the sidebar.")
            }
        }
        .onAppear { host.permissions.refresh() }
    }

    static func summary(_ results: SettingsSearch.Results) -> String {
        let features = results.features.reduce(0) { $0 + $1.features.count }, settings = results.entries.count
        let parts = [
            features == 0 ? nil : features == 1 ? "1 feature" : "\(features) features",
            settings == 0 ? nil : settings == 1 ? "1 setting" : "\(settings) settings",
        ].compactMap { $0 }
        return parts.isEmpty ? "No results" : parts.joined(separator: " and ")
    }
}

/// A row that goes somewhere: the page's tile, a name, and a chevron.
struct SettingsLinkRow: View {
    let title: String
    var subtitle: String?
    var detail: String?
    let systemImage: String
    let tint: SettingsTint
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                SettingsGlyphTile(systemName: systemImage, size: 24, tint: tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(SettingsMetrics.rowTitleFont)
                    if let subtitle {
                        Text(subtitle)
                            .font(SettingsMetrics.rowSubtitleFont)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if let detail {
                    Text(detail).font(SettingsMetrics.rowSubtitleFont).foregroundStyle(.secondary).fixedSize()
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(SettingsTheme.paper.opacity(isHovered ? 0.7 : 0.3))
            }
            .padding(.vertical, subtitle == nil ? 0 : 9)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}
