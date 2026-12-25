import SwiftUI

/// What the open notch's editor shows under the tab bar.
enum NotchEditorPage: Equatable, Sendable {
    /// The tab's own cards: drag one to move it, the minus takes it away, a
    /// click on a Vitals widget opens its options.
    case cards
    /// Everything that can be added (`NotchLibraryView`).
    case library
    /// One Vitals widget's options, with the widget live above them.
    case tune(VitalsWidget)
}

/// Editing the notch from the notch: the pencil at the top, a right click on
/// a tab, or a card held. One mode
/// for the whole panel, so the tabs and the cards move, go and change
/// together. Every edit lands in the same saved state Settings edits:
/// `islandTabOrder` / `islandHiddenTabs`, `vitalsLayout` and the features'
/// switches.
extension AppModel {
    var isEditingNotch: Bool { overlay.isEditing }

    /// The tabs and cards themselves are being arranged (not the library or
    /// a widget's options).
    var isArrangingNotch: Bool { overlay.isEditing && overlay.editorPage == .cards }

    /// Only from the open notch; closing it ends the mode.
    func beginEditingNotch() {
        guard notchStatus == .opened else { return }
        overlay.isEditing = true
        overlay.editorPage = .cards
    }

    func endEditingNotch() {
        overlay.isEditing = false
    }

    /// Escape: out of the library or a widget's options first, then out of
    /// the editor.
    func stepBackInNotchEditor() {
        guard isEditingNotch else { return }
        if let library = overlay.library, !library.query.isEmpty {
            library.query = ""
        } else if overlay.editorPage != .cards {
            overlay.editorPage = .cards
        } else {
            endEditingNotch()
        }
    }

    // MARK: Library

    /// Opens the library at what fits the tab on screen.
    func openNotchLibrary() {
        guard notchStatus == .opened else { return }
        overlay.isEditing = true
        overlay.library = NotchLibrary(model: self)
        overlay.editorPage = .library
    }

    func toggleNotchLibrary() {
        if overlay.editorPage == .library, isEditingNotch {
            overlay.editorPage = .cards
        } else {
            openNotchLibrary()
        }
    }

    // MARK: Tabs

    /// A click on a tab while editing: its cards are next. In the library it
    /// rolls to what fits that tab.
    func selectTabWhileEditing(_ tab: IslandTab) {
        islandActiveTab = tab
        let page = SettingsTab(islandTab: tab)
        if let library = overlay.library, library.sections.contains(where: { $0.page == page }) {
            library.roll(to: page)
        } else {
            overlay.editorPage = .cards
        }
    }

    var islandTabArrangement: IslandTabArrangement {
        IslandTabArrangement(order: islandTabOrder, hidden: islandHiddenTabs, absent: islandAbsentTabs)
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

    // MARK: Cards

    /// What the Vitals tab is handed to be edited.
    var vitalsArrangeControl: VitalsArrangeControl {
        var control = VitalsArrangeControl(
            isArranging: isEditingNotch && islandActiveTab == .system,
            usesGlass: glassSettings.usesGlassControls
        ) { [weak self] arranging in
            if arranging {
                self?.beginEditingNotch()
            } else {
                self?.endEditingNotch()
            }
        }
        if case let .tune(widget) = overlay.editorPage, isEditingNotch { control.tuned = widget }
        control.tune = { [weak self] widget in
            guard let self, isEditingNotch else { return }
            overlay.editorPage = widget.map(NotchEditorPage.tune) ?? .cards
        }
        control.openLibrary = { [weak self] in self?.openNotchLibrary() }
        control.alerts = VitalsAlerts(tools)
        return control
    }

    /// What the tabs' cards are handed to be edited.
    var toolCardEditing: ToolCardEditing { ToolCardEditing(isActive: isArrangingNotch, model: self) }
}
