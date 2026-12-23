import CoreGraphics

/// The notch tab bar's arrange mode as plain values: which tabs show, which
/// are turned off, and what each edit does to the saved order. It edits the
/// same `islandTabOrder` / `islandHiddenTabs` as Settings → Personalization,
/// so the notch and Settings always agree.
struct IslandTabArrangement: Equatable {
    var order: [IslandTab]
    var hidden: Set<IslandTab>
    /// Not on this Mac: they keep their place in the order and show nowhere.
    var absent: Set<IslandTab> = []

    /// The tabs on the bar, in order. Never empty: Agents can't be turned off.
    var shown: [IslandTab] {
        IslandTab.visible(order: order, hidden: hidden.union(absent))
    }

    /// The tabs turned off, in their saved order. Arrange mode lists them,
    /// dimmed, after the shown ones.
    var off: [IslandTab] {
        order.filter { isOff($0) && !absent.contains($0) }
    }

    /// Everything arrange mode draws, left to right.
    var bar: [IslandTab] {
        shown + off
    }

    func isOff(_ tab: IslandTab) -> Bool {
        tab.canBeTurnedOff && (hidden.contains(tab) || absent.contains(tab))
    }

    /// Agents never hides, and the last shown tab never does either, so the
    /// bar is never empty.
    func canHide(_ tab: IslandTab) -> Bool {
        tab.canBeTurnedOff && !isOff(tab) && shown.count > 1
    }

    func canMove(_ tab: IslandTab, by offset: Int) -> Bool {
        guard let index = shown.firstIndex(of: tab) else { return false }
        return shown.indices.contains(index + offset)
    }

    mutating func hide(_ tab: IslandTab) {
        guard canHide(tab) else { return }
        hidden.insert(tab)
    }

    /// Back on, at the end of the shown tabs (where its dimmed pill sat in
    /// arrange mode) rather than at its old place.
    mutating func show(_ tab: IslandTab) {
        guard isOff(tab) else { return }
        hidden.remove(tab)
        var rest = order.filter { $0 != tab }
        let lastShown = rest.lastIndex { !isOff($0) }
        rest.insert(tab, at: (lastShown ?? -1) + 1)
        order = rest
    }

    /// `tab` moved `offset` places among the shown tabs, stopping at the ends.
    /// Tabs that are off keep their places in the saved order.
    mutating func move(_ tab: IslandTab, by offset: Int) {
        guard let index = shown.firstIndex(of: tab) else { return }
        move(tab, toShownIndex: index + offset)
    }

    /// `tab` put at `index` among the shown tabs (clamped to the bar).
    mutating func move(_ tab: IslandTab, toShownIndex index: Int) {
        let shown = shown
        guard shown.contains(tab), !shown.isEmpty else { return }
        let target = shown[min(max(index, 0), shown.count - 1)]
        guard target != tab else { return }
        order = IslandTab.order(order, moving: tab, onto: target)
    }

    /// The tab the notch shows once `active` may have been turned off: the
    /// same tab while it's on, else the resting (fallback) tab.
    static func activeTab(_ active: IslandTab, order: [IslandTab], hidden: Set<IslandTab>) -> IslandTab {
        let arrangement = IslandTabArrangement(order: order, hidden: hidden)
        return arrangement.isOff(active) ? IslandTab.resting(order: order, hidden: hidden) : active
    }

    // MARK: - Drag geometry

    /// Left edge of slot `index` in a row of pills `widths` wide, `spacing` apart.
    static func slotMinX(index: Int, widths: [CGFloat], spacing: CGFloat) -> CGFloat {
        let count = min(max(index, 0), widths.count)
        return widths.prefix(count).reduce(0, +) + spacing * CGFloat(count)
    }

    /// Where a dragged pill `width` wide, centred at `centerX`, drops among
    /// the other pills: the slot whose centre is closest. The others keep
    /// their order; the result is an index into the row with the dragged pill
    /// in it. Its own width is constant, so the answer doesn't flicker as
    /// the row reflows under the pointer.
    static func dropIndex(
        centerX: CGFloat,
        width: CGFloat,
        otherWidths: [CGFloat],
        spacing: CGFloat
    ) -> Int {
        var best = 0
        var bestDistance = CGFloat.infinity
        for index in 0...otherWidths.count {
            let center = slotMinX(index: index, widths: otherWidths, spacing: spacing) + width / 2
            let distance = abs(center - centerX)
            if distance < bestDistance {
                best = index
                bestDistance = distance
            }
        }
        return best
    }
}
