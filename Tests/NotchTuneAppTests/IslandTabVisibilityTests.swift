import Foundation
import Testing
@testable import NotchTuneApp

struct IslandTabVisibilityTests {
    private static let orderKey = "island.tabOrder"
    private static let hiddenKey = "island.hiddenTabs"

    /// Runs `body` with the tab defaults set as given, then puts back what was
    /// there. Synchronous on the main actor, so no other test's model can read
    /// the defaults in between.
    @MainActor
    private func withTabDefaults(order: [String]? = nil, hidden: [String]? = nil, _ body: () -> Void) {
        let defaults = UserDefaults.standard
        let savedOrder = defaults.object(forKey: Self.orderKey)
        let savedHidden = defaults.object(forKey: Self.hiddenKey)
        defer {
            for (key, saved) in [(Self.orderKey, savedOrder), (Self.hiddenKey, savedHidden)] {
                if let saved { defaults.set(saved, forKey: key) } else { defaults.removeObject(forKey: key) }
            }
        }
        if let order { defaults.set(order, forKey: Self.orderKey) } else { defaults.removeObject(forKey: Self.orderKey) }
        if let hidden { defaults.set(hidden, forKey: Self.hiddenKey) } else { defaults.removeObject(forKey: Self.hiddenKey) }
        body()
    }

    // MARK: - Pure rules

    @Test
    func onlyAgentsCantBeTurnedOff() {
        #expect(!IslandTab.agents.canBeTurnedOff)
        for tab in IslandTab.allCases where tab != .agents {
            #expect(tab.canBeTurnedOff)
        }
    }

    @Test
    func visibleTabsFollowTheOrder() {
        let order: [IslandTab] = [.mirror, .music, .agents, .reminders, .myspace, .system]
        #expect(IslandTab.visible(order: order, hidden: []) == order)
        #expect(IslandTab.visible(order: order, hidden: [.music, .myspace]) == [.mirror, .agents, .reminders, .system])
    }

    @Test
    func aHiddenMarkOnAgentsIsIgnoredSoTheTabsAreNeverEmpty() {
        let everything = Set(IslandTab.allCases)
        #expect(IslandTab.visible(order: IslandTab.allCases, hidden: everything) == [.agents])
        #expect(IslandTab.visible(order: [], hidden: everything) == [.agents])
        #expect(IslandTab.visible(order: [.music, .agents], hidden: [.agents]) == [.music, .agents])
    }

    @Test
    func aStoredHiddenListDropsUnknownNamesAndAgents() {
        #expect(IslandTab.hidden(stored: []) == [])
        #expect(IslandTab.hidden(stored: ["music", "calculator", "agents", "music", "mirror"]) == [.music, .mirror])
    }

    @Test
    func theRestingTabIsTheFirstVisibleOneButNeverMirror() {
        #expect(IslandTab.resting(order: IslandTab.allCases, hidden: []) == .agents)
        #expect(IslandTab.resting(order: [.music, .agents, .myspace, .reminders, .mirror, .system], hidden: []) == .music)
        #expect(IslandTab.resting(order: [.music, .reminders, .agents, .myspace, .mirror, .system], hidden: [.music]) == .reminders)
        // The camera only starts from a click on its tab.
        #expect(IslandTab.resting(order: [.mirror, .system, .agents, .music, .myspace, .reminders], hidden: []) == .system)
    }

    @Test
    func musicHiddenMeansNoAutoSwitchToMusicOnOpen() {
        func opens(reason: NotchOpenReason?, visible: Bool, fresh: Bool = true, idle: Bool = true, music: Bool = true) -> Bool {
            OverlayUICoordinator.opensOnMusic(
                isFreshOpen: fresh,
                reason: reason,
                isSessionSurface: false,
                agentsAreIdle: idle,
                hasMusicPresence: music,
                isMusicTabVisible: visible
            )
        }
        #expect(opens(reason: .hover, visible: true))
        #expect(opens(reason: .click, visible: true))
        #expect(!opens(reason: .hover, visible: false))
        #expect(!opens(reason: .click, visible: false))
        // The rest of the rule still holds.
        #expect(!opens(reason: .notification, visible: true))
        #expect(!opens(reason: .click, visible: true, fresh: false))
        #expect(!opens(reason: .click, visible: true, idle: false))
        #expect(!opens(reason: .click, visible: true, music: false))
    }

    @Test
    func myspaceHiddenMeansFileDropsAreNotAccepted() {
        #expect(OverlayPanelController.catchesFileDrops(isMyspaceVisible: true))
        #expect(!OverlayPanelController.catchesFileDrops(isMyspaceVisible: false))
        #expect(OverlayPanelController.canAcceptDroppedFiles(isMyspaceVisible: true, openReason: .drag, activeTab: .agents))
        #expect(!OverlayPanelController.canAcceptDroppedFiles(isMyspaceVisible: false, openReason: .drag, activeTab: .agents))
        #expect(!OverlayPanelController.canAcceptDroppedFiles(isMyspaceVisible: false, openReason: .click, activeTab: .myspace))
    }

    // MARK: - The model

    @Test @MainActor
    func launchStartsOnTheFirstVisibleTab() {
        withTabDefaults(order: ["music", "reminders", "agents", "myspace", "mirror", "system"], hidden: ["music"]) {
            let model = AppModel()
            // Gadgets came after this order was saved: appended.
            #expect(model.islandVisibleTabs == [.reminders, .agents, .myspace, .mirror, .system, .gadgets])
            #expect(model.islandActiveTab == .reminders)
        }
        withTabDefaults {
            #expect(AppModel().islandActiveTab == .agents)
        }
    }

    @Test @MainActor
    func hiddenTabsArePersistedAndAgentsNeverSticks() {
        withTabDefaults {
            let model = AppModel()
            model.islandHiddenTabs = [.agents, .music, .mirror]
            #expect(model.islandHiddenTabs == [.music, .mirror])
            #expect(model.isTabVisible(.agents))
            #expect(!model.isTabVisible(.music))
            #expect(UserDefaults.standard.stringArray(forKey: Self.hiddenKey) == ["music", "mirror"])
            #expect(AppModel().islandHiddenTabs == [.music, .mirror])
        }
    }

    @Test @MainActor
    func hidingTheActiveTabFallsBackToTheFirstVisibleTab() {
        withTabDefaults {
            let model = AppModel()
            model.islandTabOrder = [.music, .reminders, .agents, .myspace, .mirror, .system]
            model.islandActiveTab = .reminders
            model.islandHiddenTabs = [.reminders]
            #expect(model.islandActiveTab == .music)

            // Hiding a tab that isn't on screen leaves the tab alone.
            model.islandActiveTab = .myspace
            model.islandHiddenTabs = [.reminders, .system]
            #expect(model.islandActiveTab == .myspace)
        }
    }

    @Test @MainActor
    func nothingCanPutTheNotchOnAHiddenTab() {
        withTabDefaults {
            let model = AppModel()
            model.islandHiddenTabs = [.music, .reminders]
            model.islandActiveTab = .music
            #expect(model.islandActiveTab == .agents)
            model.islandActiveTab = .reminders
            #expect(model.islandActiveTab == .agents)
        }
    }

    @Test @MainActor
    func myspaceHiddenMeansTheNotchDoesntOpenForAFileDrag() {
        withTabDefaults {
            let model = AppModel()
            let controller = OverlayPanelController()
            controller.model = model
            model.islandHiddenTabs = [.myspace]
            model.notchStatus = .closed
            model.notchOpenReason = nil

            controller.presentFileDragTarget()

            #expect(model.notchStatus == .closed)
            #expect(model.notchOpenReason == nil)
            #expect(!controller.canAcceptDroppedFileURLs)
        }
    }

    @Test @MainActor
    func closingOnMirrorLandsOnTheFallbackTab() {
        withTabDefaults {
            let model = AppModel()
            model.islandTabOrder = [.mirror, .reminders, .agents, .music, .myspace, .system]
            model.notchOpen(reason: .click)
            model.islandActiveTab = .mirror
            model.notchClose()
            // A reopen mid-close leaves Mirror straight away.
            model.notchOpen(reason: .click)
            #expect(model.islandActiveTab == .reminders)
        }
    }
}
