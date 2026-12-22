import SwiftUI

/// How the tabs' cards take part in editing the notch. Nil in the
/// environment where they can't be edited (renders, previews).
struct ToolCardEditing: Equatable {
    /// The cards jiggle, drag and can be taken away.
    var isActive: Bool
    unowned let model: AppModel

    static func == (a: Self, b: Self) -> Bool { a.isActive == b.isActive && a.model === b.model }
}

private struct ToolCardEditingKey: EnvironmentKey {
    static let defaultValue: ToolCardEditing? = nil
}

extension EnvironmentValues {
    var toolCardEditing: ToolCardEditing? {
        get { self[ToolCardEditingKey.self] }
        set { self[ToolCardEditingKey.self] = newValue }
    }
}

/// The cards features add to a tab, stacked: press and hold one to edit the
/// notch, then drag to reorder or take one away with its minus, as on Vitals
/// (`VitalsWidgetGrid`).
struct EditableToolCards: View {
    static let spacing: CGFloat = 10

    var host: ToolHost
    let modules: [any ToolModule]
    var isLive: Bool

    @Environment(\.toolCardEditing) private var editing
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var frames: [ToolFeatureID: CGRect] = [:]
    @State private var press: Press?
    @State private var drag: Drag?
    /// Set while a press is down; resets by itself if the gesture is
    /// cancelled without an end.
    @GestureState private var pressing: ToolFeatureID?
    @Namespace private var space

    private struct Press {
        let id: ToolFeatureID
        var hold: DispatchWorkItem?
        var holdFired = false
        var moved = false
    }

    private struct Drag: Equatable {
        let id: ToolFeatureID
        /// Pointer less the card's top when it was picked up.
        let grab: CGFloat
        var pointer: CGFloat
    }

    private var isActive: Bool { editing?.isActive == true }

    var body: some View {
        // A feature can be on with nothing to show; with none, this takes no
        // room at all.
        let cards = modules.compactMap { module in
            module.notchSection(isLive: isLive).map { Card(id: module.id, section: $0) }
        }
        if !cards.isEmpty { stack(cards) }
    }

    private struct Card: Identifiable {
        let id: ToolFeatureID
        let section: AnyView
    }

    private func stack(_ cards: [Card]) -> some View {
        VStack(alignment: .leading, spacing: Self.spacing) {
            ForEach(cards) { card($0.id, $0.section) }
        }
        .coordinateSpace(.named(space))
        .onPreferenceChange(ToolCardFramesKey.self) { frames = $0 }
        .onChange(of: isActive) { _, active in if !active { drag = nil } }
        .onChange(of: pressing) { _, id in
            // A press that was cancelled: drop it once any end still coming
            // has had its turn.
            guard id == nil else { return }
            DispatchQueue.main.async {
                press?.hold?.cancel()
                press = nil
                if drag != nil { withAnimation(.smooth(duration: 0.25)) { drag = nil } }
            }
        }
        .onDisappear {
            press?.hold?.cancel()
            press = nil
        }
    }

    @ViewBuilder
    private func card(_ id: ToolFeatureID, _ section: AnyView) -> some View {
        let isLifted = drag?.id == id
        let seed = ToolFeatureID.allCases.firstIndex(of: id) ?? 0
        section
            .overlay {
                // Something to pick up, not to use: this takes the clicks.
                if isActive {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
                        .background(Color.white.opacity(isLifted ? 0.04 : 0.001), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .transition(.opacity)
                }
            }
            .background {
                if isActive {
                    GeometryReader { geometry in
                        Color.clear.preference(key: ToolCardFramesKey.self, value: [id: geometry.frame(in: .named(space))])
                    }
                }
            }
            .gesture(pressGesture(id), isEnabled: editing != nil)
            .overlay(alignment: .topLeading) {
                if isActive {
                    VitalsArrangeBadge(systemName: "minus") { remove(id) }
                        .transition(.scale(scale: 0.4).combined(with: .opacity))
                }
            }
            .modifier(VitalsWidgetJiggle(isActive: isActive && !reduceMotion && !isLifted, seed: seed, isWide: true))
            .scaleEffect(isLifted ? 1.02 : 1)
            .shadow(color: .black.opacity(isLifted ? 0.5 : 0), radius: 10, y: 4)
            .offset(y: isLifted ? liftedOffset(id) : 0)
            // The lifted card tracks the pointer exactly.
            .transaction { if isLifted { $0.animation = nil } }
            .zIndex(isLifted ? 1 : 0)
            .transition(.scale(scale: 0.9).combined(with: .opacity))
            .accessibilityActions {
                if isActive {
                    Button("Move Up") { move(id, by: -1) }
                    Button("Move Down") { move(id, by: 1) }
                    Button("Remove \(id.title)") { remove(id) }
                } else if let editing {
                    Button("Edit Notch") { editing.model.beginEditingNotch() }
                }
            }
    }

    // MARK: Press, hold and drag

    private func pressGesture(_ id: ToolFeatureID) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(space))
            .updating($pressing) { _, state, _ in state = id }
            .onChanged { pressChanged(id, $0) }
            .onEnded { _ in
                press?.hold?.cancel()
                press = nil
                if drag != nil { withAnimation(.smooth(duration: 0.25)) { drag = nil } }
            }
    }

    private func pressChanged(_ id: ToolFeatureID, _ value: DragGesture.Value) {
        if press?.id != id {
            press?.hold?.cancel()
            var newPress = Press(id: id)
            if !isActive {
                let hold = DispatchWorkItem {
                    guard press?.id == id, press?.moved == false else { return }
                    press?.holdFired = true
                    press?.hold = nil
                    NotchHaptics.play(.switches)
                    withAnimation(.smooth(duration: 0.25)) { editing?.model.beginEditingNotch() }
                }
                newPress.hold = hold
                DispatchQueue.main.asyncAfter(deadline: .now() + IslandTabBar.holdDuration, execute: hold)
            }
            press = newPress
        }
        if hypot(value.translation.width, value.translation.height) > IslandTabBar.dragSlop, press?.moved == false {
            press?.moved = true
            if press?.holdFired == false {
                press?.hold?.cancel()
                press?.hold = nil
            }
        }
        guard isActive, press?.moved == true else { return }
        if drag == nil, let frame = frames[id] {
            withAnimation(.smooth(duration: 0.18)) {
                drag = Drag(id: id, grab: value.startLocation.y - frame.minY, pointer: value.location.y)
            }
        }
        guard drag?.id == id else { return }
        drag?.pointer = value.location.y
        reflow(id)
    }

    /// The cards on screen, as tall as they are.
    private var placed: [(id: ToolFeatureID, height: CGFloat)] {
        modules.compactMap { module in frames[module.id].map { (module.id, $0.height) } }
    }

    /// The lifted card's top: under the pointer, kept inside the stack.
    private func liftedTop(_ id: ToolFeatureID) -> CGFloat {
        guard let drag, let height = frames[id]?.height else { return 0 }
        let total = placed.reduce(-Self.spacing) { $0 + $1.height + Self.spacing }
        return min(max(drag.pointer - drag.grab, 0), max(0, total - height))
    }

    private func liftedOffset(_ id: ToolFeatureID) -> CGFloat {
        guard let index = placed.firstIndex(where: { $0.id == id }) else { return 0 }
        return liftedTop(id) - Self.top(of: index, heights: placed.map(\.height), spacing: Self.spacing)
    }

    private func reflow(_ id: ToolFeatureID) {
        guard let from = placed.firstIndex(where: { $0.id == id }) else { return }
        let others = placed.filter { $0.id != id }
        let to = Self.slot(top: liftedTop(id), others: others.map(\.height), spacing: Self.spacing)
        guard to != from else { return }
        NotchHaptics.play(.tabs)
        place(id, at: to)
    }

    /// Where the card at `index` starts.
    nonisolated static func top(of index: Int, heights: [CGFloat], spacing: CGFloat) -> CGFloat {
        heights.prefix(index).reduce(0) { $0 + $1 + spacing }
    }

    /// The place among the others whose top is closest to a card held at
    /// `top`. It doesn't depend on where the card is now, so cards of
    /// different heights can't trade places back and forth.
    nonisolated static func slot(top: CGFloat, others: [CGFloat], spacing: CGFloat) -> Int {
        (0...others.count).min { a, b in
            abs(Self.top(of: a, heights: others, spacing: spacing) - top)
                < abs(Self.top(of: b, heights: others, spacing: spacing) - top)
        } ?? 0
    }

    // MARK: Editing

    private func place(_ id: ToolFeatureID, at index: Int) {
        var order = modules.map(\.id)
        order.removeAll { $0 == id }
        // Among the cards on screen: a feature can be on with none.
        let shown = placed.map(\.id).filter { $0 != id }
        let place = index < shown.count ? order.firstIndex(of: shown[index]) ?? order.count : order.count
        order.insert(id, at: place)
        withAnimation(.smooth(duration: 0.22)) { host.store.setCardOrder(order) }
    }

    private func move(_ id: ToolFeatureID, by offset: Int) {
        guard let from = placed.firstIndex(where: { $0.id == id }), placed.indices.contains(from + offset) else { return }
        place(id, at: from + offset)
    }

    private func remove(_ id: ToolFeatureID) {
        NotchHaptics.play(.decline)
        withAnimation(.smooth(duration: 0.25)) { host.store.setEnabled(id, false) }
    }
}

struct ToolCardFramesKey: PreferenceKey {
    static let defaultValue: [ToolFeatureID: CGRect] = [:]
    static func reduce(value: inout [ToolFeatureID: CGRect], nextValue: () -> [ToolFeatureID: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

/// The dashed place at the end of a tab's cards while it's edited: opens the
/// library at what fits there.
struct AddCardSlot: View {
    let title: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .bold))
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
            }
            .foregroundStyle(.white.opacity(isHovered ? 0.9 : 0.6))
            .frame(maxWidth: .infinity)
            .frame(height: 40)
            .background(.white.opacity(isHovered ? 0.06 : 0.02), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(.white.opacity(isHovered ? 0.34 : 0.2), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
            }
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(NotchPlainButtonStyle(haptic: .switches))
        .onHover { isHovered = $0 }
        .accessibilityIdentifier("notch-editor-add")
    }
}

/// `AddCardSlot` for a tab features add cards to.
struct AddToTabSlot: View {
    let home: ToolHome
    @Environment(\.toolCardEditing) private var editing

    var body: some View {
        AddCardSlot(title: home.islandTab.map { "Add to \($0.title)" } ?? "Add to the notch") {
            withAnimation(.smooth(duration: 0.3)) { editing?.model.openNotchLibrary() }
        }
        .transition(.opacity)
    }
}

extension View {
    /// A tab's own content while the notch is edited: it can't be moved or
    /// taken away, so it steps back and takes no clicks.
    func stepsBackWhileEditing() -> some View { modifier(StepsBackWhileEditing()) }

    /// Clicks that reach the space behind a tab's content leave the editor.
    func clickEndsEditing() -> some View { modifier(ClickEndsEditing()) }
}

private struct StepsBackWhileEditing: ViewModifier {
    @Environment(\.toolCardEditing) private var editing

    func body(content: Content) -> some View {
        let isEditing = editing?.isActive == true
        content
            .opacity(isEditing ? 0.35 : 1)
            .allowsHitTesting(!isEditing)
            .animation(.smooth(duration: 0.25), value: isEditing)
    }
}

private struct ClickEndsEditing: ViewModifier {
    @Environment(\.toolCardEditing) private var editing

    func body(content: Content) -> some View {
        content.background {
            if let editing, editing.isActive {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { withAnimation(.smooth(duration: 0.25)) { editing.model.endEditingNotch() } }
                    .accessibilityHidden(true)
            }
        }
    }
}
