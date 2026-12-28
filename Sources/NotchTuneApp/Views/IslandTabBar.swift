import SwiftUI

/// The open notch's tab bar.
///
/// A click switches tabs. Pressing and holding a tab (`HoldPress`) edits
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
/// - slide sideways before the hold → preview the pill, select on release
///   inside the row, or cancel outside it;
/// - the hold fires → editing, never a tab switch; keep dragging and
///   the same press moves the tab.
struct IslandTabBar: View {
    nonisolated static let spacing: CGFloat = 4
    /// From this many tabs (on and off) the pills tighten their insets, so
    /// every icon and name, plus arrange mode's Done, stays on one line at
    /// the notch's width. Counted over every tab, not just the shown ones,
    /// so both modes size alike and nothing shifts on a long press.
    nonisolated static let crowdedCount = 7

    /// From this many on the bar, names alone: an icon beside each would push
    /// Done off it.
    nonisolated static let packedCount = 8

    /// A pill's side inset and icon-to-name gap.
    nonisolated static func pillPadding(crowded: Bool) -> CGFloat { crowded ? 7 : 12 }
    nonisolated static func iconGap(crowded: Bool) -> CGFloat { crowded ? 3 : 4 }
    private static let space = "islandTabBar"

    var model: AppModel
    var usesGlass: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Each pill's frame in the bar, for drag reflow and click hit tests.
    @State private var frames: [IslandTab: CGRect] = [:]
    @State private var press = HoldPress<IslandTab>()
    @State private var drag: Drag?
    /// Set while a press is down; resets on its own if SwiftUI cancels the
    /// gesture without an end.
    @GestureState private var touch: Touch?

    private struct Touch: Equatable {
        let origin: IslandTab
        let preview: IslandTab?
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
        let target = touch?.preview ?? model.islandActiveTab
        let lifted = touch.map { $0.preview != nil || $0.origin != model.islandActiveTab } ?? false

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
                    doneButton
                }
                .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }
        }
        .coordinateSpace(.named(Self.space))
        .onPreferenceChange(FramesKey<IslandTab>.self) { frames = $0 }
        // Use this layout pass's frames so the pill is in place on the
        // very first frame, including when the notch opens on another tab.
        .backgroundPreferenceValue(FramesKey<IslandTab>.self) { slots in
            if !editing, let slot = slots[target] {
                IslandTabSelection(
                    slot: slot, selected: target, held: lifted,
                    usesGlass: usesGlass, reduceMotion: reduceMotion,
                    tabs: tabs, slots: slots, crowded: crowded
                )
                .animation(reduceMotion ? nil : (touch?.preview == nil ? NotchMotion.steady : NotchMotion.turns), value: target)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .animation(.smooth(duration: 0.25), value: arranging)
        .animation(.smooth(duration: 0.25), value: editing)
        .onChange(of: arranging) { _, isArranging in
            if !isArranging { drag = nil }
        }
        .dropsCancelled(press, isDown: touch != nil, drop: putDown)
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
            packed: (model.isEditingNotch ? arrangement.bar : arrangement.shown).count >= Self.packedCount,
            fills: layout == .fullWidth
        )
            .reportsFrame(of: tab, in: .named(Self.space))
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
            .contextMenu {
                if !model.isEditingNotch { Button("Edit Notch") { model.beginEditingNotch() } }
            }
    }

    fileprivate static func label(_ tab: IslandTab, crowded: Bool, packed: Bool) -> some View {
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
        // Outside the editor the lens draws the labels in one coordinate
        // space. These retain their exact intrinsic widths and hit targets.
        Self.label(tab, crowded: crowded, packed: packed)
        .foregroundStyle(model.isEditingNotch ? foreground(isSelected: isSelected, arranging: arranging) : Color.clear)
        .opacity(isOff ? 0.45 : 1)
        .padding(.horizontal, Self.pillPadding(crowded: crowded))
        .padding(.vertical, 4)
        // Full width: each pill stretches to an equal share of the bar,
        // label centred, so the selection pill and outlines span it too.
        .frame(minWidth: fills ? 0 : nil, maxWidth: fills ? .infinity : nil, minHeight: IslandPanelView.tabHitTargetHeight)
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
            // In the editor the selected pill belongs to the tab itself
            // so it follows the finger through a reorder.
            if model.isEditingNotch && isSelected {
                IslandTabSelection.material(usesGlass: usesGlass)
            }
        }
        .contentShape(Capsule())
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

    /// A check mark: the word didn't fit beside a full bar of tabs.
    private var doneButton: some View {
        Button {
            NotchHaptics.play(.confirm)
            withAnimation(.smooth(duration: 0.25)) { model.endEditingNotch() }
        } label: {
            Image(systemName: "checkmark")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(V6Palette.ink)
                .frame(width: 24, height: 24)
                .background(V6Palette.paper.opacity(0.92), in: Circle())
                .frame(minHeight: IslandPanelView.tabHitTargetHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.defaultAction)
        .help(lang.t("island.tabs.done"))
        .accessibilityLabel(lang.t("island.tabs.done"))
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
                .modifier(LibraryButtonBackground(usesGlass: usesGlass))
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
            .updating($touch) { value, state, _ in
                state = Touch(origin: tab, preview: preview(value))
            }
            .onChanged { value in pressChanged(tab, value) }
            .onEnded { value in pressEnded(tab, value) }
    }

    // Only move the indicator while dragging. A pass over a tab must
    // never start its camera, change the panel height or load its cards.
    private func preview(_ value: DragGesture.Value) -> IslandTab? {
        guard !model.isEditingNotch else { return nil }
        return Self.slideTarget(at: value.location, travel: value.translation, frames: frames)
    }

    static func slideTarget(at point: CGPoint, travel: CGSize, frames: [IslandTab: CGRect]) -> IslandTab? {
        guard abs(travel.width) > max(HoldToEdit.slop, abs(travel.height)) else { return nil }
        return frames.first { _, frame in
            frame.insetBy(dx: -spacing / 2, dy: -4).contains(point)
        }?.key
    }

    private func pressChanged(_ tab: IslandTab, _ value: DragGesture.Value) {
        press.change(tab, by: value.translation, onHold: model.isEditingNotch ? nil : { model.beginEditingNotch() })
        guard model.isArrangingNotch, press.hasMoved else { return }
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
        let ended = press.end()
        guard drag?.tab != tab else { return putDown() }
        guard let ended, ended.id == tab, !ended.wasHeld else { return }
        if let destination = preview(value) {
            select(destination)
            return
        }
        let isOver = frames[tab].map { $0.insetBy(dx: -2, dy: -4).contains(value.location) } ?? true
        guard isOver else { return }

        if model.isEditingNotch, model.islandTabArrangement.isOff(tab) {
            edit { $0.show(tab) }
        } else {
            select(tab)
        }
    }

    private func putDown() {
        if drag != nil { withAnimation(.smooth(duration: 0.25)) { drag = nil } }
    }

    private func select(_ tab: IslandTab) {
        if model.islandActiveTab != tab {
            NotchHaptics.play(.tabs)
        }
        withAnimation(reduceMotion ? nil : NotchMotion.steady) {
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

/// A single capsule stays mounted behind the labels. SwiftUI can redirect
/// its position and width from the in-flight presentation when clicks arrive
/// close together. Only the material lifts, never the hit targets or text.
struct IslandTabSelection: View, Animatable {
    nonisolated var slot: CGRect
    let selected: IslandTab
    let held: Bool
    let usesGlass: Bool
    let reduceMotion: Bool
    let tabs: [IslandTab]
    let slots: [IslandTab: CGRect]
    let crowded: Bool

    // Sample the same moving rectangle for the glass and the lens, including
    // during a reversal or a move between two tabs of different widths.
    nonisolated var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { .init(slot.origin.x, slot.width) }
        set {
            slot.origin.x = newValue.first
            slot.size.width = newValue.second
        }
    }

    private struct Target: Equatable {
        let tab: IslandTab
        let held: Bool
    }

    var body: some View {
        if reduceMotion {
            draw(lift: 0)
        } else {
            KeyframeAnimator(initialValue: CGFloat.zero, trigger: Target(tab: selected, held: held)) { lift in
                draw(lift: lift)
            } keyframes: { _ in
                Self.lift(held: held)
            }
        }
    }

    func draw(lift: CGFloat) -> some View {
        let lens = TabLens(slot: slot, lift: lift)
        let rect = lens.frame
        return ZStack(alignment: .topLeading) {
            Self.material(usesGlass: usesGlass)
                .overlay {
                    Capsule().strokeBorder(
                        LinearGradient(colors: [.white.opacity(0.58), .white.opacity(0.1), .white.opacity(0.32)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing),
                        lineWidth: 0.9
                    )
                    .opacity(lift)
                }
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
                .shadow(color: .black.opacity(0.28 * lift), radius: 4 * lift, y: 3 * lift)
            // Draw each glyph once on either side of the rim. Enlarging the
            // whole row about the moving centre lets the lens cross a word
            // without showing the original letters underneath it.
            Canvas { context, _ in
                let aperture = Capsule().path(in: rect)
                var outside = context
                outside.clip(to: aperture, options: .inverse)
                outside.opacity = usesGlass ? 0.5 : 0.4
                context.clip(to: aperture)
                context.concatenate(lens.transform)
                for tab in tabs {
                    guard let frame = slots[tab], let label = context.resolveSymbol(id: tab) else { continue }
                    let center = CGPoint(x: frame.midX, y: frame.midY)
                    outside.draw(label, at: center)
                    if frame.intersects(rect) { context.draw(label, at: center) }
                }
            } symbols: {
                ForEach(tabs) { tab in
                    IslandTabBar.label(tab, crowded: crowded, packed: tabs.count >= IslandTabBar.packedCount)
                        .foregroundStyle(.white)
                        .fixedSize()
                        .tag(tab)
                }
            }
        }
    }

    /// Take the weight on mouse-down. Even a very short click or a keyboard
    /// change gets a full lift. Let it settle as horizontal travel finishes.
    @KeyframesBuilder<CGFloat>
    static func lift(held: Bool) -> some Keyframes<CGFloat> {
        CubicKeyframe(CGFloat(1), duration: 0.085, endVelocity: 0)
        LinearKeyframe(CGFloat(1), duration: 0.055)
        CubicKeyframe(CGFloat(held ? 1 : 0), duration: 0.21, startVelocity: 0, endVelocity: 0)
    }

    @ViewBuilder
    static func material(usesGlass: Bool) -> some View {
        if usesGlass, #available(macOS 26.0, *) {
            Color.clear.glassEffect(.regular, in: Capsule())
        } else {
            Capsule().fill(Color.white.opacity(0.12))
        }
    }
}

/// At rest the optical transform is the identity. Lift adds enough room
/// around even a tightly packed label for it to grow without clipping.
struct TabLens {
    let slot: CGRect
    let lift: CGFloat

    var frame: CGRect {
        slot.insetBy(dx: -5 * lift, dy: -3 * lift).offsetBy(dx: 0, dy: -1.5 * lift)
    }

    var transform: CGAffineTransform {
        let zoom = 1 + 0.16 * lift
        return CGAffineTransform(translationX: frame.midX, y: frame.midY)
            .scaledBy(x: zoom, y: zoom)
            .translatedBy(x: -slot.midX, y: -slot.midY)
    }
}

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

/// The plus: a glass disc on a glass panel, else a soft white one.
private struct LibraryButtonBackground: ViewModifier {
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
