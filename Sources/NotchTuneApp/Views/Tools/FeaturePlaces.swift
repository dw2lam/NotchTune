import SwiftUI

/// Where each optional feature lives in Settings: one page, once. Features
/// that show in the notch sit on their tab's page, the rest on the pages
/// under Features. The Features page and the search read the same map.
struct FeatureSection: Identifiable, Equatable {
    let title: String
    let features: [ToolFeatureID]
    var id: String { title }

    init(_ title: String, _ features: [ToolFeatureID]) {
        self.title = title
        self.features = features
    }
}

extension SettingsTab {
    var featureSections: [FeatureSection] {
        switch self {
        case .tools:
            [FeatureSection("In the Notch", [.timers, .keepAwake, .quickToggles, .quitApps, .quickPanel, .displays]),
             FeatureSection("Away from the Notch", [.commandBar, .radialMenu, .cleaningMode, .extraBrightness, .bluetoothSleep])]
        case .shelf:
            [FeatureSection("On the Shelf", [.notes, .fileShelf, .clipboardHistory, .downloads, .snippets, .notificationFeed]),
             FeatureSection("Copy & Paste", [.plainPaste, .cleanURL, .clipboardAutoClear, .finderShortcuts])]
        case .agents:
            [FeatureSection("Usage", [.agentUsage])]
        case .music:
            [FeatureSection("Lyrics & Playback", [.lyrics, .equalizer, .musicBlocker])]
        case .gadgets:
            [FeatureSection("Volume & Devices", [.volumeMixer, .outputSwitcher, .micTools])]
        case .vitals:
            [FeatureSection("Alerts & Menu Bar", [.systemAlerts, .menuBarReadouts])]
        case .windows:
            [FeatureSection("Windows", [.windowLayout, .appSwitcher, .maximizeWindows, .focusFollowsMouse, .spacesOrder]),
             FeatureSection("Dock", [.dockPreview, .dockClicks]),
             FeatureSection("Quitting", [.quitProtection, .quitOnClose])]
        case .input:
            [FeatureSection("Scrolling", [.smoothScroll, .linearScroll, .scrollDirection, .sidewaysScroll]),
             FeatureSection("Pointer & Buttons", [.pointerAcceleration, .sideButtons, .mouseButtons, .middleClick, .clickFilter]),
             FeatureSection("Keyboard", [.superKey, .keyDebounce])]
        case .capture:
            [FeatureSection("From the Screen", [.screenshot, .screenRecording, .textRecognition, .colorPicker]),
             FeatureSection("Files", [.mediaTools])]
        case .apps:
            [FeatureSection("Install & Update", [.appUpdates, .diskImageInstaller]),
             FeatureSection("Clean Up", [.cleaner, .uninstaller, .messagingDownloads]),
             FeatureSection("For Developers", [.homebrew, .portManager])]
        case .general, .setup, .appearance, .display, .sound, .features, .permissions, .tabBar, .mirror, .dotStudio:
            []
        }
    }

    /// The page's features that exist in this version of the app.
    @MainActor
    func features(in host: ToolHost) -> [ToolFeatureID] {
        featureSections.flatMap(\.features).filter(host.available.contains)
    }
}

extension ToolFeatureID {
    private static let pages: [ToolFeatureID: SettingsTab] = SettingsTab.allCases.reduce(into: [:]) { pages, page in
        for feature in page.featureSections.flatMap(\.features) { pages[feature] = page }
    }

    /// The one Settings page with this feature's switch and options.
    var settingsPage: SettingsTab { Self.pages[self] ?? .features }
}

/// A page's features, a card per section.
struct FeatureSectionCards: View {
    var model: AppModel
    let page: SettingsTab

    private var host: ToolHost { model.tools }

    var body: some View {
        ForEach(page.featureSections) { section in
            let features = section.features.filter(host.available.contains)
            if !features.isEmpty {
                let isMovable = features.count > 1 && features.allSatisfy { $0.home.islandTab != nil && $0.home.islandTab == page.islandTab }
                SettingsCard(
                    title: section.title, subtitle: isMovable ? "In the order the notch shows them. Drag one to move it." : nil,
                    footer: hiddenTabNote(for: features)
                ) {
                    ToolFeatureRows(host: host, features: features, isMovable: isMovable)
                }
            }
        }
        .onAppear { host.permissions.refresh() }
    }

    /// Something here is on, but the tab it shows in is not.
    private func hiddenTabNote(for features: [ToolFeatureID]) -> String? {
        let tabs = features.filter(host.store.isEnabled).compactMap(\.home.islandTab)
        guard let hidden = tabs.first(where: { !model.isTabVisible($0) }) else { return nil }
        let place = page.islandTab == hidden ? "above" : "on the \(hidden.title) page"
        return "The \(hidden.title) tab is off, so what shows in it doesn't. Turn on Show in Notch \(place)."
    }
}

/// A page under Features: everything that works away from the notch.
struct FeatureAreaPane: View {
    var model: AppModel
    let page: SettingsTab

    var body: some View {
        SettingsPane(title: page.label(model.lang), subtitle: page.areaSummary, systemImage: page.icon) {
            FeatureSectionCards(model: model, page: page)
        }
    }
}

extension SettingsTab {
    /// One line on what the page's features are for.
    var areaSummary: String {
        switch self {
        case .windows: "Snap, switch and close windows, and get more from the Dock."
        case .input: "Fix how your mouse, trackpad and keyboard feel."
        case .capture: "Take something off the screen, or get a file ready to send."
        case .apps: "Install, update and remove apps, and clear out what they leave behind."
        default: ""
        }
    }
}

private struct SettingsNavigateKey: EnvironmentKey {
    static let defaultValue: @MainActor @Sendable (SettingsTab, String?) -> Void = { _, _ in }
}

extension EnvironmentValues {
    /// Shows another Settings page, at one of its sections or features.
    var settingsNavigate: @MainActor @Sendable (SettingsTab, String?) -> Void {
        get { self[SettingsNavigateKey.self] }
        set { self[SettingsNavigateKey.self] = newValue }
    }
}
