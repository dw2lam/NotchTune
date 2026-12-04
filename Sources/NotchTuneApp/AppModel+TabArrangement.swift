import Foundation

/// Arrange mode for the open notch's tab bar (press and hold a tab). Every
/// edit lands in `islandTabOrder` / `islandHiddenTabs`, the same saved state
/// Settings → Personalization edits.
extension AppModel {
    var islandTabArrangement: IslandTabArrangement {
        IslandTabArrangement(order: islandTabOrder, hidden: islandHiddenTabs)
    }

    var isArrangingIslandTabs: Bool {
        overlay.isArrangingTabs
    }

    /// Only from the open notch's tab bar; closing the notch ends it.
    func beginArrangingIslandTabs() {
        guard notchStatus == .opened, !overlay.isArrangingTabs else { return }
        overlay.isArrangingTabs = true
    }

    func endArrangingIslandTabs() {
        overlay.isArrangingTabs = false
    }

    /// Applies `edit` and saves what changed. Turning off the tab on screen
    /// falls back to the resting tab (`islandHiddenTabs`' didSet).
    func arrangeIslandTabs(_ edit: (inout IslandTabArrangement) -> Void) {
        var arrangement = islandTabArrangement
        edit(&arrangement)
        if arrangement.order != islandTabOrder {
            islandTabOrder = arrangement.order
        }
        if arrangement.hidden != islandHiddenTabs {
            islandHiddenTabs = arrangement.hidden
        }
    }
}
