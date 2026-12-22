import SwiftUI

/// The open notch's tab bar.
///
/// A click switches tabs. Pressing and holding a tab (`holdDuration`) edits
/// the notch (`AppModel+NotchEditing`), like the iOS home screen: the tabs
/// and the cards under them jiggle (an outline only, with Reduce Motion),
/// drag a tab sideways to reorder, a minus badge turns one off and
/// turned-off tabs wait dimmed at the end with a plus badge. A click still
/// switches tabs, to edit the next one's cards, and the plus beside Done
/// opens the library. Done, Esc, a click on empty space or the notch closing
/// leave it. Every edit saves to the same order / hidden state Settings uses.
///
/// One press gesture per tab tells the three apart:
/// - released before the hold fires → a click (if released over the tab);
/// - moved more than `dragSlop` before the hold fires → neither (the hold is
///   cancelled, like a button the pointer slid off);
/// - the hold fires → editing, never a tab switch; keep dragging and
///   the same press moves the tab.
struct IslandTabBar: View {
    nonisolated static let holdDuration: TimeInterval = 0.5
    nonisolated static let dragSlop: CGFloat = 4
    nonisolated static let spacing: CGFloat = 4
    /// From this many tabs (on and off) the pills tighten their insets, so
    /// every icon and name, plus arrange mode's Done, stays on one line at
    /// the notch's width. Counted over every tab, not just the shown ones,
    /// so both modes size alike and nothing shifts on a long press.
    nonisolated static let crowdedCount = 7

    /// From this many, names alone: an icon beside each would push Done off
    /// the bar.
    nonisolated static let packedCount = 8

    /// A pill's side inset and icon-to-name gap.
    nonisolated static func pillPadding(crowded: Bool) -> CGFloat { crowded ? 7 : 12 }
    nonisolated static func iconGap(crowded: Bool) -> CGFloat { crowded ? 3 : 4 }
    private static let space = "islandTabBar"

    var model: AppModel
    var usesGlass: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Drives the sliding active-tab pill so it glides between tabs instead
    /// of cross-fading in place.
    @Namespace private var indicatorNamespace
    /// Each pill's frame in the bar, for drag reflow and click hit tests.
    @State private var frames: [IslandTab: CGRect] = [:]
    @State private var press: Press?
    @State private var drag: Drag?
    /// Set while a press is down; resets on its own if SwiftUI cancels the
    /// gesture without an end.
    @GestureState private var pressingTab: IslandTab?

    private struct Press {
        let tab: IslandTab
        var hold: DispatchWorkItem?
        var holdFired = false
        var moved = false
    }

    private struct Drag {
        let tab: IslandTab
        /// Pointer x less the pill's left edge when it was picked up.
        let grab: CGFloat
        var pointerX: CGFloat
    }

    private var lang: LanguageManager { model.lang }

    var body: some View {
        let arrangement = model.islandTabArrangement
        let arranging = model.isArrangingNotch
        let editing = model.isEditingNotch

        let tabs = editing ? arrangement.bar : arrangement.shown
        let crowded = arrangement.bar.count >= Self.crowdedCount
        let layout = model.islandTabBarLayout

        let container = layout == .centered
            ? AnyLayout(IslandCenteredTabRowLayout(spacing: Self.spacing, hasTrailingItem: editing))
            : AnyLayout(HStackLayout(spacing: Self.spacing))

        container {
            ForEach(tabs) { tab in
                tabItem(tab, arrangement: arrangement, arranging: arranging, crowded: crowded, layout: layout)
            }

            // Leading: the spare room sits after the tabs. Full width: the
            // pills soak it up themselves. Centred: the layout splits it.
            if layout == .leading {
                Spacer(minLength: 0)
            }

            if editing {
                HStack(spacing: 6) {
                    libraryButton
                    doneButton(crowded: crowded)
                }
                .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }
        }
        .coordinateSpace(.named(Self.space))
        .onPreferenceChange(IslandTabFramesKey.self) { frames = $0 }
        // One container so the sliding glass pill samples and blends as a
        // single native control while it travels between tabs.
        .islandGlassContainer(enabled: usesGlass, spacing: Self.spacing)
        .animation(.smooth(duration: 0.25), value: arranging)
        .animation(.smooth(duration: 0.25), value: editing)
        .onChange(of: arranging) { _, isArranging in
            if !isArranging { drag = nil }
        }
        .onChange(of: pressingTab) { _, tab in
            // A press SwiftUI cancelled (no end): drop it once any end that
            // is still coming has had its turn.
            guard tab == nil else { return }
            DispatchQueue.main.async {
                press?.hold?.cancel()
                press = nil
                if drag != nil {
                    withAnimation(.smooth(duration: 0.25)) { drag = nil }
                }
            }
        }
    }

    // MARK: - Tab

    @ViewBuilder
    private func tabItem(
        _ tab: IslandTab,
        arrangement: IslandTabArrangement,
        arranging: Bool,
        crowded: Bool,
        layout: IslandTabBarLayout
    ) -> some View {
        let isOff = arrangement.isOff(tab)
        let isSelected = model.islandActiveTab == tab && !isOff
        let isDragged = drag?.tab == tab
        let seed = IslandTab.allCases.firstIndex(of: tab) ?? 0

        pill(
            tab,
            isSelected: isSelected,
            isOff: isOff,
            arranging: arranging,
            isDragged: isDragged,
            crowded: crowded,
            packed: arrangement.bar.count >= Self.packedCount,
            fills: layout == .fullWidth
        )
            .background {
                GeometryReader { geometry in
                    Color.clear.preference(
                        key: IslandTabFramesKey.self,
                        value: [tab: geometry.frame(in: .named(Self.space))]
                    )
                }
            }
            .gesture(pressGesture(tab))
            .overlay(alignment: .topLeading) {
                if arranging {
                    badge(tab, arrangement: arrangement)
                        .offset(x: -4, y: -4)
                        .transition(.scale(scale: 0.4).combined(with: .opacity))
                }
            }
            .modifier(IslandTabJiggle(isActive: arranging && !reduceMotion && !isDragged, seed: seed))
            .scaleEffect(isDragged ? 1.06 : 1)
            .shadow(color: .black.opacity(isDragged ? 0.45 : 0), radius: 6, y: 2)
            .offset(x: isDragged ? dragOffset(tab, arrangement: arrangement) : 0)
            // The lifted pill tracks the pointer exactly: its slot moving under
            // it on a reorder and its offset changing cancel out in one frame.
            .transaction { transaction in
                if isDragged { transaction.animation = nil }
            }
            .zIndex(isDragged ? 1 : 0)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(tab.title)
            .accessibilityValue(isOff ? lang.t("settings.appearance.tabs.off") : "")
            .accessibilityHint(arranging ? "" : lang.t("island.tabs.arrangeHint"))
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityIdentifier("island-tab-\(tab.rawValue)")
            .accessibilityAction {
                if model.isEditingNotch, isOff { edit { $0.show(tab) } } else { select(tab) }
            }
            .accessibilityActions {
                if arranging {
                    if isOff {
                        Button(lang.t("settings.appearance.tabs.show")) { edit { $0.show(tab) } }
                    } else {
                        if arrangement.canMove(tab, by: -1) {
                            Button(lang.t("settings.appearance.tabs.moveLeft")) { edit { $0.move(tab, by: -1) } }
                        }
                        if arrangement.canMove(tab, by: 1) {
                            Button(lang.t("settings.appearance.tabs.moveRight")) { edit { $0.move(tab, by: 1) } }
                        }
                        if arrangement.canHide(tab) {
                            Button(lang.t("settings.appearance.tabs.hide")) { edit { $0.hide(tab) } }
                        }
                    }
                    Button(lang.t("island.tabs.done")) { model.endEditingNotch() }
                } else {
                    Button(lang.t("island.tabs.arrange")) { model.beginEditingNotch() }
                }
            }
    }

    private func pill(
        _ tab: IslandTab,
        isSelected: Bool,
        isOff: Bool,
        arranging: Bool,
        isDragged: Bool,
        crowded: Bool = false,
        packed: Bool = false,
        fills: Bool = false
    ) -> some View {
        indicator(
            HStack(spacing: Self.iconGap(crowded: crowded)) {
                if !packed {
                    Image(systemName: tab.systemImage)
                        .font(.system(size: 10, weight: .semibold))
                }
                Text(tab.title)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .fixedSize()
            }
            .foregroundStyle(foreground(isSelected: isSelected, arranging: arranging))
            .opacity(isOff ? 0.45 : 1)
            .padding(.horizontal, Self.pillPadding(crowded: crowded))
            .padding(.vertical, 4)
            // Full width: each pill stretches to an equal share of the bar,
            // label centred, so the selection pill and outlines span it too.
            .frame(maxWidth: fills ? .infinity : nil, minHeight: IslandPanelView.tabHitTargetHeight)
            .background {
                // Arrange mode outlines every pill so each reads as a thing
                // to pick up (with Reduce Motion, the outline is the whole
                // cue). Turned-off tabs get a dashed one.
                if arranging {
                    Capsule()
                        .fill(Color.white.opacity(isDragged ? 0.14 : (isSelected || isOff ? 0 : 0.035)))
                        .overlay {
                            Capsule().strokeBorder(
                                Color.white.opacity(isOff ? 0.16 : 0.13),
                                style: StrokeStyle(lineWidth: 0.75, dash: isOff ? [3, 2.5] : [])
                            )
                        }
                }
            },
            isSelected: isSelected
        )
        .contentShape(Capsule())
    }

    /// The active-tab pill. Only the active tab owns it, so it travels with the
    /// selection instead of fading in place:
    /// - glass: the active label itself becomes a Liquid Glass capsule; the
    ///   shared `glassEffectID` inside the tab bar's `GlassEffectContainer`
    ///   morphs the glass from the old tab to the new one. (The glass has to
    ///   sit on the label, not in `.background`, or the container composites
    ///   it over the text.)
    /// - legacy: a white-opacity capsule slid with `matchedGeometryEffect`.
    @ViewBuilder
    private func indicator<Label: View>(_ label: Label, isSelected: Bool) -> some View {
        if usesGlass, #available(macOS 26.0, *) {
            if isSelected {
                label
                    .glassEffect(.regular.interactive(), in: Capsule())
                    .glassEffectID("islandTabIndicator", in: indicatorNamespace)
            } else {
                label
            }
        } else {
            label.background {
                if isSelected {
                    Capsule()
                        .fill(Color.white.opacity(0.12))
                        .matchedGeometryEffect(id: "islandTabIndicator", in: indicatorNamespace)
                }
            }
        }
    }

    private func foreground(isSelected: Bool, arranging: Bool) -> Color {
        if isSelected { return .white }
        // Unselected labels sit straight on the glass; lift them a touch so they
        // stay legible over bright wallpapers. In arrange mode every tab is
        // something to handle, so they all read a little brighter.
        let base = usesGlass ? 0.5 : 0.4
        return .white.opacity(arranging ? base + 0.2 : base)
    }

    // MARK: - Badges and Done

    @ViewBuilder
    private func badge(_ tab: IslandTab, arrangement: IslandTabArrangement) -> some View {
        if arrangement.isOff(tab) {
            badgeButton(systemName: "plus") { edit { $0.show(tab) } }
        } else if arrangement.canHide(tab) {
            badgeButton(systemName: "minus") { edit { $0.hide(tab) } }
        }
    }

    private func badgeButton(systemName: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 7, weight: .heavy))
                .foregroundStyle(.white.opacity(0.92))
                .frame(width: 14, height: 14)
                .background(Color(white: 0.3), in: Circle())
                .overlay { Circle().strokeBorder(.black.opacity(0.55), lineWidth: 1) }
                // A finger-sized target around the small disc.
                .padding(3)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .offset(x: -3, y: -3)
        .accessibilityHidden(true)
    }

    private func doneButton(crowded: Bool) -> some View {
        Button {
            NotchHaptics.play(.confirm)
            withAnimation(.smooth(duration: 0.25)) { model.endEditingNotch() }
        } label: {
            Text(lang.t("island.tabs.done"))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, crowded ? 10 : 14)
                .frame(minHeight: 24)
                .modifier(DonePillBackground(usesGlass: usesGlass))
                .frame(minHeight: IslandPanelView.tabHitTargetHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.defaultAction)
        .accessibilityIdentifier("island-tabs-done")
    }

    /// Opens the library; while it's open, the same plus turned into a cross
    /// goes back.
    private var libraryButton: some View {
        let isOpen = model.overlay.editorPage == .library
        return Button {
            NotchHaptics.play(.switches)
            withAnimation(.smooth(duration: 0.3)) { model.toggleNotchLibrary() }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
                .rotationEffect(.degrees(isOpen ? 45 : 0))
                .frame(width: 24, height: 24)
                .modifier(DonePillBackground(usesGlass: usesGlass))
                .frame(minHeight: IslandPanelView.tabHitTargetHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isOpen ? "Back to the cards" : "Add to the notch")
        .accessibilityLabel(isOpen ? "Back to the cards" : "Add to the notch")
        .accessibilityIdentifier("island-library")
    }

    // MARK: - Press, hold and drag

    private func pressGesture(_ tab: IslandTab) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
            .updating($pressingTab) { _, state, _ in state = tab }
            .onChanged { value in pressChanged(tab, value) }
            .onEnded { value in pressEnded(tab, value) }
    }

    private func pressChanged(_ tab: IslandTab, _ value: DragGesture.Value) {
        if press?.tab != tab {
            press?.hold?.cancel()
            var newPress = Press(tab: tab)
            if !model.isEditingNotch {
                let hold = DispatchWorkItem { holdFired(tab) }
                newPress.hold = hold
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.holdDuration, execute: hold)
            }
            press = newPress
        }

        let travel = hypot(value.translation.width, value.translation.height)
        if travel > Self.dragSlop, press?.moved == false {
            press?.moved = true
            if press?.holdFired == false {
                press?.hold?.cancel()
                press?.hold = nil
            }
        }

        guard model.isArrangingNotch, press?.moved == true else { return }
        if drag == nil {
            let arrangement = model.islandTabArrangement
            guard arrangement.shown.contains(tab), let frame = frames[tab] else { return }
            withAnimation(.smooth(duration: 0.18)) {
                drag = Drag(tab: tab, grab: value.startLocation.x - frame.minX, pointerX: value.location.x)
            }
        }
        guard drag?.tab == tab else { return }
        drag?.pointerX = value.location.x
        reflow(tab)
    }

    private func pressEnded(_ tab: IslandTab, _ value: DragGesture.Value) {
        let ended = press
        press?.hold?.cancel()
        press = nil

        if drag?.tab == tab {
            withAnimation(.smooth(duration: 0.25)) { drag = nil }
            return
        }
        // A hold is never also a click.
        guard let ended, ended.tab == tab, !ended.holdFired else { return }
        let isOver = frames[tab].map { $0.insetBy(dx: -2, dy: -4).contains(value.location) } ?? true
        guard isOver else { return }

        if model.isEditingNotch, model.islandTabArrangement.isOff(tab) {
            edit { $0.show(tab) }
        } else {
            select(tab)
        }
    }

    private func holdFired(_ tab: IslandTab) {
        guard press?.tab == tab, press?.holdFired == false, press?.moved == false else { return }
        press?.holdFired = true
        press?.hold = nil
        NotchHaptics.play(.switches)
        withAnimation(.smooth(duration: 0.25)) {
            model.beginEditingNotch()
        }
    }

    private func select(_ tab: IslandTab) {
        if model.islandActiveTab != tab {
            NotchHaptics.play(.tabs)
        }
        withAnimation(.smooth(duration: 0.35, extraBounce: 0.1)) {
            if model.isEditingNotch {
                model.selectTabWhileEditing(tab)
            } else {
                model.islandActiveTab = tab
            }
        }
    }

    private func edit(_ change: (inout IslandTabArrangement) -> Void) {
        NotchHaptics.play(.switches)
        withAnimation(.smooth(duration: 0.25)) {
            model.arrangeIslandTabs(change)
        }
    }

    /// Moves the lifted tab into the slot under it, so the others make room
    /// as the drag goes.
    private func reflow(_ tab: IslandTab) {
        guard let drag else { return }
        let shown = model.islandTabArrangement.shown
        guard let from = shown.firstIndex(of: tab), let width = frames[tab]?.width else { return }
        let others = shown.filter { $0 != tab }.map { frames[$0]?.width ?? 0 }
        let left = rowLeft(drag, width: width, shown: shown)
        let to = IslandTabArrangement.dropIndex(
            centerX: left + width / 2,
            width: width,
            otherWidths: others,
            spacing: Self.spacing
        )
        guard to != from else { return }
        NotchHaptics.play(.tabs)
        withAnimation(.smooth(duration: 0.22)) {
            model.arrangeIslandTabs { $0.move(tab, toShownIndex: to) }
        }
    }

    /// How far the lifted pill sits from its slot: under the pointer, kept
    /// within the shown tabs.
    private func dragOffset(_ tab: IslandTab, arrangement: IslandTabArrangement) -> CGFloat {
        guard let drag, let width = frames[tab]?.width else { return 0 }
        let shown = arrangement.shown
        guard let index = shown.firstIndex(of: tab) else { return 0 }
        let widths = shown.map { frames[$0]?.width ?? 0 }
        let slot = IslandTabArrangement.slotMinX(index: index, widths: widths, spacing: Self.spacing)
        return rowLeft(drag, width: width, shown: shown) - slot
    }

    /// The lifted pill's left edge measured from the start of the shown
    /// tabs' row (not the bar: centred, the row starts further in), kept
    /// within that row.
    private func rowLeft(_ drag: Drag, width: CGFloat, shown: [IslandTab]) -> CGFloat {
        let widths = shown.map { frames[$0]?.width ?? 0 }
        let rowWidth = IslandTabArrangement.slotMinX(index: widths.count, widths: widths, spacing: Self.spacing)
            - Self.spacing
        let origin = shown.compactMap { frames[$0]?.minX }.min() ?? 0
        return min(max(drag.pointerX - drag.grab - origin, 0), max(0, rowWidth - width))
    }
}

// MARK: - Pieces

/// The centred tab bar: the tabs as one group in the middle of the bar, and
/// while editing the plus and Done (the last subview) at the trailing edge. The group
/// stays on the bar's centre when Done appears, so a long press doesn't
/// slide the tab under the pointer; it only shifts left when it would run
/// into Done.
struct IslandCenteredTabRowLayout: Layout {
    var spacing: CGFloat
    /// The last subview is Done, pinned to the trailing edge.
    var hasTrailingItem: Bool

    /// Where the tab group starts, from the bar's left edge: centred, moved
    /// left only as far as it takes to clear a trailing item (Done), never
    /// past the left edge.
    static func rowMinX(rowWidth: CGFloat, barWidth: CGFloat, trailingWidth: CGFloat?, spacing: CGFloat) -> CGFloat {
        let limit = barWidth - (trailingWidth.map { $0 + spacing } ?? 0)
        return max(0, min((barWidth - rowWidth) / 2, limit - rowWidth))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let natural = sizes.map(\.width).reduce(0, +) + spacing * CGFloat(max(sizes.count - 1, 0))
        return CGSize(
            width: proposal.width ?? natural,
            height: sizes.map(\.height).max() ?? 0
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let tabCount = hasTrailingItem ? max(subviews.count - 1, 0) : subviews.count
        let tabSizes = sizes.prefix(tabCount)
        let rowWidth = tabSizes.map(\.width).reduce(0, +) + spacing * CGFloat(max(tabCount - 1, 0))

        var trailingWidth: CGFloat?
        if hasTrailingItem, let done = sizes.last, let doneView = subviews.last {
            doneView.place(
                at: CGPoint(x: bounds.maxX - done.width, y: bounds.midY),
                anchor: .leading,
                proposal: ProposedViewSize(done)
            )
            trailingWidth = done.width
        }

        var x = bounds.minX + Self.rowMinX(
            rowWidth: rowWidth,
            barWidth: bounds.width,
            trailingWidth: trailingWidth,
            spacing: spacing
        )
        for index in 0..<tabCount {
            subviews[index].place(
                at: CGPoint(x: x, y: bounds.midY),
                anchor: .leading,
                proposal: ProposedViewSize(sizes[index])
            )
            x += sizes[index].width + spacing
        }
    }
}

/// Each pill's frame in the bar (internal so tests can read the laid-out
/// tabs).
struct IslandTabFramesKey: PreferenceKey {
    static let defaultValue: [IslandTab: CGRect] = [:]
    static func reduce(value: inout [IslandTab: CGRect], nextValue: () -> [IslandTab: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

/// The arrange-mode wobble: a small rotation on a per-tab rhythm so the bar
/// doesn't sway in lockstep. Driven by a paused-when-idle timeline, so
/// nothing ticks outside arrange mode.
private struct IslandTabJiggle: ViewModifier {
    var isActive: Bool
    var seed: Int

    func body(content: Content) -> some View {
        TimelineView(.animation(minimumInterval: nil, paused: !isActive)) { context in
            content.rotationEffect(.degrees(isActive ? Self.angle(at: context.date, seed: seed) : 0))
        }
    }

    static func angle(at date: Date, seed: Int) -> Double {
        let period = 0.28 + Double(seed % 3) * 0.025
        let phase = Double(seed) * 1.7
        return 1.1 * sin(2 * .pi * date.timeIntervalSinceReferenceDate / period + phase)
    }
}

/// Done: a glass capsule on a glass panel, else a soft white one.
private struct DonePillBackground: ViewModifier {
    var usesGlass: Bool

    func body(content: Content) -> some View {
        if usesGlass, LiquidGlass.isSupported {
            content.islandGlass(in: Capsule(), tint: .white.opacity(0.1))
        } else {
            content
                .background(Color.white.opacity(0.16), in: Capsule())
                .overlay { Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.75) }
        }
    }
}
