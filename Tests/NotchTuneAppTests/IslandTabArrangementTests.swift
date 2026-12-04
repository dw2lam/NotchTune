import AppKit
import Foundation
import Testing
@testable import NotchTuneApp

/// The notch tab bar's arrange mode (press and hold a tab): reorder,
/// hide / show, and the rules that keep the bar usable.
struct IslandTabArrangementTests {
    private static let order: [IslandTab] = [.agents, .music, .myspace, .reminders, .mirror, .system]

    // MARK: - Reorder

    @Test
    func movingAmongShownTabsReorders() {
        var arrangement = IslandTabArrangement(order: Self.order, hidden: [])
        arrangement.move(.system, toShownIndex: 0)
        #expect(arrangement.order == [.system, .agents, .music, .myspace, .reminders, .mirror])
        arrangement.move(.system, by: 2)
        #expect(arrangement.order == [.agents, .music, .system, .myspace, .reminders, .mirror])
        arrangement.move(.agents, by: -1)
        #expect(arrangement.order == [.agents, .music, .system, .myspace, .reminders, .mirror])
        // Past either end stops at the end.
        arrangement.move(.music, toShownIndex: 99)
        #expect(arrangement.order.last == .music)
    }

    @Test
    func movesStepOverTurnedOffTabs() {
        // Myspace is off: Music moving right lands after Reminders, the next
        // tab actually on the bar, not after the invisible Myspace.
        var arrangement = IslandTabArrangement(order: Self.order, hidden: [.myspace])
        arrangement.move(.music, by: 1)
        #expect(arrangement.shown == [.agents, .reminders, .music, .mirror, .system])
        #expect(arrangement.isOff(.myspace))
        // A tab that's off doesn't move.
        let before = arrangement
        arrangement.move(.myspace, by: -1)
        #expect(arrangement == before)
    }

    @Test
    func canMoveStopsAtTheEndsOfTheShownTabs() {
        let arrangement = IslandTabArrangement(order: Self.order, hidden: [.system])
        #expect(!arrangement.canMove(.agents, by: -1))
        #expect(arrangement.canMove(.agents, by: 1))
        #expect(!arrangement.canMove(.mirror, by: 1))
        #expect(!arrangement.canMove(.system, by: -1))
    }

    // MARK: - Hide and show

    @Test
    func hidingPutsTheTabAtTheEndOfTheBarDimmed() {
        var arrangement = IslandTabArrangement(order: Self.order, hidden: [])
        arrangement.hide(.myspace)
        #expect(arrangement.hidden == [.myspace])
        #expect(arrangement.shown == [.agents, .music, .reminders, .mirror, .system])
        #expect(arrangement.off == [.myspace])
        #expect(arrangement.bar == [.agents, .music, .reminders, .mirror, .system, .myspace])
        // The saved order is untouched by hiding.
        #expect(arrangement.order == Self.order)
    }

    @Test
    func showingBringsTheTabBackAtTheEndOfTheShownTabs() {
        var arrangement = IslandTabArrangement(order: Self.order, hidden: [.music, .mirror])
        arrangement.show(.music)
        #expect(arrangement.hidden == [.mirror])
        // Where its dimmed pill was: after the last shown tab.
        #expect(arrangement.shown == [.agents, .myspace, .reminders, .system, .music])
        #expect(arrangement.bar == [.agents, .myspace, .reminders, .system, .music, .mirror])
        // Showing a tab that's on does nothing.
        let before = arrangement
        arrangement.show(.agents)
        #expect(arrangement == before)
    }

    @Test
    func agentsCantBeHidden() {
        var arrangement = IslandTabArrangement(order: Self.order, hidden: [])
        #expect(!arrangement.canHide(.agents))
        arrangement.hide(.agents)
        #expect(arrangement.hidden.isEmpty)
        #expect(arrangement.shown.contains(.agents))
    }

    @Test
    func theBarIsNeverEmpty() {
        var arrangement = IslandTabArrangement(order: Self.order, hidden: [])
        for tab in Self.order {
            arrangement.hide(tab)
        }
        #expect(arrangement.shown == [.agents])
        #expect(arrangement.off == [.music, .myspace, .reminders, .mirror, .system])
        #expect(arrangement.bar.count == IslandTab.allCases.count)
        // Even a stored hidden mark on Agents leaves it shown.
        let marked = IslandTabArrangement(order: Self.order, hidden: Set(IslandTab.allCases))
        #expect(marked.shown == [.agents])
        #expect(!marked.isOff(.agents))
        #expect(!marked.canHide(.agents))
    }

    // MARK: - Active tab

    @Test
    func hidingTheActiveTabFallsBackToTheRestingTab() {
        let order: [IslandTab] = [.music, .reminders, .agents, .myspace, .mirror, .system]
        #expect(IslandTabArrangement.activeTab(.reminders, order: order, hidden: [.reminders]) == .music)
        #expect(IslandTabArrangement.activeTab(.music, order: order, hidden: [.music]) == .reminders)
        // A tab that's still on stays put.
        #expect(IslandTabArrangement.activeTab(.myspace, order: order, hidden: [.music]) == .myspace)
        // Never onto Mirror.
        let mirrorFirst: [IslandTab] = [.mirror, .music, .agents, .myspace, .reminders, .system]
        #expect(IslandTabArrangement.activeTab(.music, order: mirrorFirst, hidden: [.music]) == .agents)
    }

    // MARK: - Drag geometry

    @Test
    func slotsAddUpWidthsAndSpacing() {
        let widths: [CGFloat] = [70, 60, 90]
        #expect(IslandTabArrangement.slotMinX(index: 0, widths: widths, spacing: 4) == 0)
        #expect(IslandTabArrangement.slotMinX(index: 1, widths: widths, spacing: 4) == 74)
        #expect(IslandTabArrangement.slotMinX(index: 2, widths: widths, spacing: 4) == 138)
        #expect(IslandTabArrangement.slotMinX(index: 3, widths: widths, spacing: 4) == 232)
    }

    @Test
    func aDraggedPillDropsInTheNearestSlot() {
        // Three other pills, 60pt each; the dragged one is 80pt wide.
        let others: [CGFloat] = [60, 60, 60]
        func drop(_ centerX: CGFloat) -> Int {
            IslandTabArrangement.dropIndex(centerX: centerX, width: 80, otherWidths: others, spacing: 4)
        }
        // Slot centres: 40, 104, 168, 232.
        #expect(drop(-30) == 0)
        #expect(drop(40) == 0)
        #expect(drop(71) == 0)
        #expect(drop(73) == 1)
        #expect(drop(168) == 2)
        #expect(drop(500) == 3)
    }

    // MARK: - The model

    @Test @MainActor
    func arrangingSavesToTheSameStateSettingsUses() {
        withTabDefaults {
            let model = AppModel()
            model.islandActiveTab = .music
            model.arrangeIslandTabs { $0.move(.system, toShownIndex: 0) }
            #expect(model.islandTabOrder.first == .system)
            #expect(UserDefaults.standard.stringArray(forKey: "island.tabOrder")?.first == "system")

            // Turning off the tab on screen falls back.
            model.arrangeIslandTabs { $0.hide(.music) }
            #expect(model.islandHiddenTabs == [.music])
            #expect(model.islandActiveTab == .system)
            #expect(UserDefaults.standard.stringArray(forKey: "island.hiddenTabs") == ["music"])

            // Agents can't go, through the arrangement or otherwise.
            model.arrangeIslandTabs { $0.hide(.agents) }
            #expect(model.isTabVisible(.agents))

            model.arrangeIslandTabs { $0.show(.music) }
            #expect(model.islandHiddenTabs.isEmpty)
            #expect(model.islandVisibleTabs.last == .music)
        }
    }

    @Test @MainActor
    func arrangeModeNeedsAnOpenNotchAndEndsWhenItCloses() {
        withTabDefaults {
            let model = AppModel()
            model.notchStatus = .closed
            model.beginArrangingIslandTabs()
            #expect(!model.isArrangingIslandTabs)

            model.notchStatus = .opened
            model.notchOpenReason = .click
            model.beginArrangingIslandTabs()
            #expect(model.isArrangingIslandTabs)

            // Turning into a notification card takes the tab bar away.
            model.notchOpenReason = .notification
            #expect(!model.isArrangingIslandTabs)

            model.notchOpenReason = .click
            model.beginArrangingIslandTabs()
            model.notchStatus = .closed
            #expect(!model.isArrangingIslandTabs)
        }
    }

    @Test @MainActor
    func arrangeModeSuspendsTheHoverCollapse() {
        withTabDefaults {
            let model = AppModel()
            model.notchStatus = .opened
            model.notchOpenReason = .hover
            let collapsesNormally = model.overlay.shouldAutoCollapseOnMouseLeave
            model.beginArrangingIslandTabs()
            #expect(!model.overlay.shouldAutoCollapseOnMouseLeave)
            model.endArrangingIslandTabs()
            #expect(collapsesNormally)
            #expect(model.overlay.shouldAutoCollapseOnMouseLeave == collapsesNormally)
            model.notchStatus = .closed
        }
    }

    @Test @MainActor
    func theWindowKeepsItsHeightWhileArranging() throws {
        try withTabDefaultsThrowing {
            let screen = try #require(NSScreen.screens.first)
            let model = AppModel()
            let controller = OverlayPanelController()
            controller.model = model
            model.notchStatus = .opened
            model.notchOpenReason = .click
            model.islandActiveTab = .music
            let musicHeight = controller.openedPanelSizeForTests(on: screen).height

            model.beginArrangingIslandTabs()
            #expect(controller.openedPanelSizeForTests(on: screen).height == musicHeight)
            // Hiding Music falls back to Agents, a different height, but the
            // window holds still until arrange mode ends.
            model.arrangeIslandTabs { $0.hide(.music) }
            #expect(model.islandActiveTab == .agents)
            #expect(controller.openedPanelSizeForTests(on: screen).height == musicHeight)

            model.endArrangingIslandTabs()
            let agentsHeight = controller.openedPanelSizeForTests(on: screen).height
            model.arrangeIslandTabs { $0.show(.music) }
            model.islandActiveTab = .music
            #expect(controller.openedPanelSizeForTests(on: screen).height == musicHeight)
            model.islandActiveTab = .agents
            #expect(controller.openedPanelSizeForTests(on: screen).height == agentsHeight)
            #expect(agentsHeight != musicHeight)
            model.notchStatus = .closed
        }
    }

    // MARK: - Defaults

    /// Runs `body` with the tab defaults cleared, then puts back what was
    /// there. Synchronous on the main actor, so no other test's model can
    /// read the defaults in between.
    @MainActor
    private func withTabDefaults(_ body: () -> Void) {
        try? withTabDefaultsThrowing(body)
    }

    @MainActor
    private func withTabDefaultsThrowing(_ body: () throws -> Void) throws {
        let keys = ["island.tabOrder", "island.hiddenTabs"]
        let defaults = UserDefaults.standard
        let saved = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, saved) {
                if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
            }
        }
        keys.forEach(defaults.removeObject(forKey:))
        try body()
    }
}
