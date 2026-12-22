import SwiftUI

/// The Vitals tab's widgets in their saved order, and their press-and-hold
/// arrange mode.
///
/// A click on a widget is the widget's own (`onClick`: CPU, Memory and
/// Battery flip to their detail face), and the controls inside a widget
/// (fan chips, copy buttons, volumes) keep their clicks. Pressing and
/// holding a widget (`holdDuration`) arranges them, like the tab bar and the
/// iOS home screen: they jiggle (an outline only, with Reduce Motion), drag
/// one to reorder, a minus badge hides a widget, a click opens its options
/// (`VitalsTunePanel`) with the widget alone above them. Hidden widgets wait
/// under the grid as dimmed chips with a plus badge, over the way into the
/// library: as chips rather than full-size dimmed tiles so arrange mode
/// never outgrows the panel's height cap. Done (on the tab bar), Esc, a
/// click on empty space or the notch closing leave it. Every edit saves to
/// the same layout Settings edits.
///
/// One press gesture per widget tells the three apart:
/// - released before the hold fires → a click (if released over the widget);
/// - moved more than `dragSlop` before the hold fires → neither;
/// - the hold fires → arrange mode, never a click; keep dragging and the
///   same press moves the widget.
struct VitalsWidgetGrid<Widget: View>: View {
    nonisolated static var holdDuration: TimeInterval { IslandTabBar.holdDuration }
    nonisolated static var dragSlop: CGFloat { IslandTabBar.dragSlop }
    nonisolated static var spacing: CGFloat { 8 }
    static var space: String { "vitalsGrid" }

    var store: VitalsLayoutStore
    var arrange: VitalsArrangeControl?
    var lang: LanguageManager = .shared
    var onClick: (VitalsWidget) -> Void = { _ in }
    @ViewBuilder var widget: (VitalsWidget) -> Widget

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var frames: [VitalsWidget: CGRect] = [:]
    @State private var gridSize: CGSize = .zero
    @State private var press: Press?
    @State private var drag: Drag?
    /// Set while a press is down; resets on its own if SwiftUI cancels the
    /// gesture without an end.
    @GestureState private var pressing: VitalsWidget?

    private struct Press {
        let widget: VitalsWidget
        var hold: DispatchWorkItem?
        var holdFired = false
        var moved = false
    }

    private struct Drag {
        let widget: VitalsWidget
        /// Pointer less the widget's top-left corner when it was picked up.
        let grab: CGSize
        /// The widget's size when it was picked up.
        let size: CGSize
        var pointer: CGPoint
    }

    private var tuned: VitalsWidget? { arrange?.tuned }
    /// Every widget is out to be moved (not one with its options open).
    private var isArranging: Bool { arrange?.isArranging == true && tuned == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            grid
            if let tuned {
                VitalsTunePanel(widget: tuned, store: store, lang: lang) {
                    withAnimation(.smooth(duration: 0.3)) { arrange?.tune(nil) }
                }
                .transition(.opacity)
            } else if isArranging {
                arrangeFooter(store.layout)
                    .transition(.opacity)
            }
        }
    }

    private var grid: some View {
        let layout = store.layout
        let arranging = isArranging
        // The widget being changed has the tab to itself; as the grid's one
        // cell it grows from its place to the full width.
        let widgets = tuned.map { [$0] } ?? layout.shown

        return VitalsGridLayout(spacing: Self.spacing, lifted: lifted(in: widgets)) {
            ForEach(widgets) { item in
                cell(item, layout: layout, arranging: arranging)
                    .layoutValue(key: VitalsSpanKey.self, value: item.isFullWidth ? .full : .half)
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
            }
        }
        .coordinateSpace(.named(Self.space))
        .background {
            GeometryReader { geometry in
                Color.clear
                    .onAppear { gridSize = geometry.size }
                    .onChange(of: geometry.size) { _, size in gridSize = size }
            }
        }
        .onPreferenceChange(VitalsWidgetFramesKey.self) { frames = $0 }
        .animation(.smooth(duration: 0.25), value: arranging)
        .onChange(of: arranging) { _, isArranging in
            if !isArranging { drag = nil }
        }
        .onChange(of: pressing) { _, widget in
            // A press SwiftUI cancelled (no end): drop it once any end that
            // is still coming has had its turn.
            guard widget == nil else { return }
            DispatchQueue.main.async {
                press?.hold?.cancel()
                press = nil
                if drag != nil {
                    withAnimation(.smooth(duration: 0.25)) { drag = nil }
                }
            }
        }
        .onDisappear {
            press?.hold?.cancel()
            press = nil
        }
    }

    // MARK: - Cell

    @ViewBuilder
    private func cell(_ item: VitalsWidget, layout: VitalsLayout, arranging: Bool) -> some View {
        let isLifted = drag?.widget == item
        let seed = VitalsWidget.allCases.firstIndex(of: item) ?? 0

        widget(item)
            .overlay {
                // In arrange mode the widget is something to pick up, not to
                // use: this sheet takes the clicks its controls would get.
                if arranging || tuned != nil {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
                        .background(Color.white.opacity(isLifted ? 0.04 : 0.001), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .transition(.opacity)
                }
            }
            .background {
                GeometryReader { geometry in
                    Color.clear.preference(
                        key: VitalsWidgetFramesKey.self,
                        value: [item: geometry.frame(in: .named(Self.space))]
                    )
                }
            }
            .gesture(pressGesture(item))
            .overlay(alignment: .topLeading) {
                if arranging {
                    badge(item, layout: layout)
                        .transition(.scale(scale: 0.4).combined(with: .opacity))
                }
            }
            .modifier(VitalsWidgetJiggle(isActive: arranging && !reduceMotion && !isLifted, seed: seed, isWide: item.isFullWidth))
            .scaleEffect(isLifted ? 1.025 : 1)
            .shadow(color: .black.opacity(isLifted ? 0.5 : 0), radius: 10, y: 4)
            // The lifted widget tracks the pointer exactly.
            .transaction { transaction in
                if isLifted { transaction.animation = nil }
            }
            .zIndex(isLifted ? 1 : 0)
            .accessibilityElement(children: arranging ? .ignore : .contain)
            .accessibilityLabel(arranging ? title(item) : "")
            .accessibilityAddTraits(arranging ? .isButton : [])
            .accessibilityIdentifier("vitals-widget-\(item.rawValue)")
            .accessibilityActions {
                if arranging {
                    if layout.canMove(item, by: -1) {
                        Button(lang.t("vitals.widgets.moveEarlier")) { edit { $0.move(item, by: -1) } }
                    }
                    if layout.canMove(item, by: 1) {
                        Button(lang.t("vitals.widgets.moveLater")) { edit { $0.move(item, by: 1) } }
                    }
                    if layout.canHide(item) {
                        Button(lang.t("vitals.widgets.hide")) { edit { $0.hide(item) } }
                    }
                    Button("Options") { tune(item) }
                    Button(lang.t("vitals.widgets.done")) { setArranging(false) }
                } else if arrange != nil {
                    Button(lang.t("vitals.widgets.arrange")) { setArranging(true) }
                }
            }
    }

    private func title(_ item: VitalsWidget) -> String {
        lang.t(item.titleKey)
    }

    @ViewBuilder
    private func badge(_ item: VitalsWidget, layout: VitalsLayout) -> some View {
        if layout.canHide(item) {
            VitalsArrangeBadge(systemName: "minus") { edit { $0.hide(item) } }
        }
    }

    // MARK: - Hidden widgets and the library

    /// What a click does, the hidden widgets as dimmed chips (a click or the
    /// plus brings one back, at the end of the grid) and the way into the
    /// library.
    private func arrangeFooter(_ layout: VitalsLayout) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(lang.t("vitals.widgets.arrangeHint"))
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.42))
                .lineLimit(1)
                .frame(maxWidth: .infinity)
            if !layout.off.isEmpty {
                ChipFlowLayout(spacing: 8) {
                    ForEach(layout.off) { item in
                        hiddenChip(item)
                    }
                }
                .padding(.top, 4)
                .padding(.leading, 4)
            }
            AddCardSlot(title: "Add to the notch") {
                withAnimation(.smooth(duration: 0.3)) { arrange?.openLibrary() }
            }
        }
    }

    private func hiddenChip(_ item: VitalsWidget) -> some View {
        Button {
            edit { $0.show(item) }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: item.systemImage)
                    .font(.system(size: 9, weight: .semibold))
                Text(title(item))
                    .font(.system(size: 10.5, weight: .medium))
                    .lineLimit(1)
                    .fixedSize()
            }
            .foregroundStyle(.white.opacity(0.5))
            .padding(.leading, 13)
            .padding(.trailing, 10)
            .frame(height: 22)
            .background(Color.white.opacity(0.03), in: Capsule())
            .overlay {
                Capsule().strokeBorder(Color.white.opacity(0.2), style: StrokeStyle(lineWidth: 0.75, dash: [3, 2.5]))
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topLeading) {
            VitalsArrangeBadge(systemName: "plus") { edit { $0.show(item) } }
                .scaleEffect(0.85)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title(item))
        .accessibilityValue(lang.t("vitals.widgets.off"))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("vitals-hidden-\(item.rawValue)")
        .accessibilityAction { edit { $0.show(item) } }
        .accessibilityAction(named: lang.t("vitals.widgets.show")) { edit { $0.show(item) } }
        .transition(.scale(scale: 0.6).combined(with: .opacity))
    }

    // MARK: - Press, hold and drag

    private func pressGesture(_ item: VitalsWidget) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
            .updating($pressing) { _, state, _ in state = item }
            .onChanged { value in pressChanged(item, value) }
            .onEnded { value in pressEnded(item, value) }
    }

    private func pressChanged(_ item: VitalsWidget, _ value: DragGesture.Value) {
        if press?.widget != item {
            press?.hold?.cancel()
            var newPress = Press(widget: item)
            if !isArranging, tuned == nil, arrange != nil {
                let hold = DispatchWorkItem { holdFired(item) }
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

        guard isArranging, press?.moved == true else { return }
        if drag == nil {
            guard store.layout.isShown(item), let frame = frames[item] else { return }
            withAnimation(.smooth(duration: 0.18)) {
                drag = Drag(
                    widget: item,
                    grab: CGSize(width: value.startLocation.x - frame.minX, height: value.startLocation.y - frame.minY),
                    size: frame.size,
                    pointer: value.location
                )
            }
        }
        guard drag?.widget == item else { return }
        drag?.pointer = value.location
        reflow(item, pointer: value.location)
    }

    private func pressEnded(_ item: VitalsWidget, _ value: DragGesture.Value) {
        let ended = press
        press?.hold?.cancel()
        press = nil

        if drag?.widget == item {
            withAnimation(.smooth(duration: 0.25)) { drag = nil }
            return
        }
        // A hold is never also a click, nor is a press that slid away.
        guard let ended, ended.widget == item, !ended.holdFired, !ended.moved else { return }
        let isOver = frames[item].map { $0.insetBy(dx: -2, dy: -2).contains(value.location) } ?? true
        guard isOver else { return }

        // While it's edited, a click opens the widget's options.
        if isArranging {
            tune(item)
        } else if tuned == nil {
            onClick(item)
        }
    }

    private func tune(_ item: VitalsWidget) {
        NotchHaptics.play(.switches)
        withAnimation(.smooth(duration: 0.35, extraBounce: 0.08)) { arrange?.tune(item) }
    }

    private func holdFired(_ item: VitalsWidget) {
        guard press?.widget == item, press?.holdFired == false, press?.moved == false else { return }
        press?.holdFired = true
        press?.hold = nil
        NotchHaptics.play(.switches)
        setArranging(true)
    }

    private func setArranging(_ isArranging: Bool) {
        withAnimation(.smooth(duration: 0.25)) {
            arrange?.setArranging(isArranging)
        }
    }

    private func edit(_ change: (inout VitalsLayout) -> Void) {
        NotchHaptics.play(.switches)
        withAnimation(.smooth(duration: 0.25)) {
            store.update(change)
        }
    }

    /// Moves the lifted widget into the place under the pointer, so the
    /// others make room as the drag goes.
    private func reflow(_ item: VitalsWidget, pointer: CGPoint) {
        let layout = store.layout
        guard let to = VitalsGridPacking.dropIndex(
            dragged: item,
            at: pointer,
            shown: layout.shown,
            frames: frames,
            gridWidth: gridSize.width
        ) else { return }
        NotchHaptics.play(.tabs)
        withAnimation(.smooth(duration: 0.22)) {
            store.update { $0.move(item, toShownIndex: to) }
        }
    }

    /// The lifted widget's place: under the pointer, kept inside the grid.
    private func lifted(in widgets: [VitalsWidget]) -> VitalsGridLayout.Lifted? {
        guard let drag, let index = widgets.firstIndex(of: drag.widget) else { return nil }
        let x = drag.pointer.x - drag.grab.width
        let y = drag.pointer.y - drag.grab.height
        return VitalsGridLayout.Lifted(
            index: index,
            origin: CGPoint(
                x: min(max(x, 0), max(0, gridSize.width - drag.size.width)),
                y: min(max(y, 0), max(0, gridSize.height - drag.size.height))
            )
        )
    }
}

extension VitalsWidget {
    var titleKey: String { "vitals.widgets.\(rawValue)" }
}
