import AppKit
import SwiftUI

/// The notch's tabs in macOS 27's own tab control. Everything about the
/// selected one is macOS's: pressed, it lifts off as Liquid Glass, it can be
/// held and slid along with the names bending through it, and it's laid down
/// on the tab it's let go over.
///
/// Holding a tab is taken by that, so here the notch is edited with a right
/// click on a tab, or by holding a card.
struct IslandNativeTabs: NSViewRepresentable {
    let tabs: [IslandTab]
    let selected: IslandTab
    var showsIcons = true
    /// Equal shares of the bar, instead of each as wide as its name.
    var fills = false
    var onEdit: () -> Void = {}
    let onSelect: (IslandTab) -> Void

    /// Only where the control has a role for tabs: without it the selected
    /// one doesn't lift.
    nonisolated static var isSupported: Bool {
        #if compiler(>=6.4)
        if #available(macOS 27.0, *) { return true }
        #endif
        return false
    }

    func makeNSView(context: Context) -> Control { Control() }

    func updateNSView(_ control: Control, context: Context) {
        control.onSelect = onSelect
        control.onEdit = onEdit
        control.show(tabs, showsIcons: showsIcons, fills: fills)
        control.select(selected)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Control, context: Context) -> CGSize? {
        let natural = nsView.fittingSize
        guard let room = proposal.width, room.isFinite else { return natural }
        return CGSize(width: fills ? room : min(natural.width, room), height: natural.height)
    }

    // MARK: -

    final class Control: NSSegmentedControl {
        fileprivate(set) var tabs: [IslandTab] = []
        fileprivate var onSelect: (IslandTab) -> Void = { _ in }
        fileprivate var onEdit: () -> Void = {}
        private var showsIcons = false

        override init(frame: NSRect) {
            super.init(frame: frame)
            trackingMode = .selectOne
            controlSize = .large
            font = .systemFont(ofSize: 11, weight: .medium)
            #if compiler(>=6.4)
            if #available(macOS 27.0, *) {
                role = .tabs
                borderShape = .capsule
            }
            #endif
            target = self
            action = #selector(picked)
            let menu = NSMenu()
            menu.addItem(withTitle: "Edit Notch", action: #selector(editNotch), keyEquivalent: "").target = self
            self.menu = menu
            setAccessibilityIdentifier("island-tabs")
            setAccessibilityCustomActions([
                NSAccessibilityCustomAction(name: "Edit Notch", target: self, selector: #selector(editFromAccessibility)),
            ])
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not from a nib") }

        /// The notch's panel isn't the key window when it's first clicked.
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        func show(_ tabs: [IslandTab], showsIcons: Bool, fills: Bool) {
            let distribution: NSSegmentedControl.Distribution = fills ? .fillEqually : .fit
            if segmentDistribution != distribution { segmentDistribution = distribution }
            guard tabs != self.tabs || showsIcons != self.showsIcons else { return }
            self.tabs = tabs
            self.showsIcons = showsIcons
            segmentCount = tabs.count
            let size = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
            for (index, tab) in tabs.enumerated() {
                setLabel(tab.title, forSegment: index)
                setImage(
                    showsIcons ? NSImage(systemSymbolName: tab.systemImage, accessibilityDescription: nil)?.withSymbolConfiguration(size) : nil,
                    forSegment: index
                )
            }
            invalidateIntrinsicContentSize()
        }

        /// Left alone when it's there already: it may be in the user's hand.
        func select(_ tab: IslandTab) {
            let index = tabs.firstIndex(of: tab) ?? -1
            guard selectedSegment != index else { return }
            selectedSegment = index
        }

        @objc private func picked() {
            guard tabs.indices.contains(selectedSegment) else { return }
            onSelect(tabs[selectedSegment])
        }

        @objc private func editNotch() { onEdit() }

        @objc private func editFromAccessibility() -> Bool {
            onEdit()
            return true
        }
    }
}
