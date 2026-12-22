import SwiftUI

/// How a press on the notch's tabs and cards is told apart: held still this
/// long it edits the notch, moved further than this first it doesn't.
enum HoldToEdit {
    static let duration: TimeInterval = 0.5
    static let slop: CGFloat = 4
}

/// A press on one of several tabs or cards: let go, a click; held still, the
/// start of editing; moved first, neither. Kept in the view's `@State`;
/// nothing is drawn from it, so it isn't observed.
@MainActor
final class HoldPress<ID: Hashable> {
    struct Ended {
        let id: ID
        /// It has started the editing: never also a click.
        let wasHeld: Bool
        let hasMoved: Bool
    }

    private var id: ID?
    private var hold: DispatchWorkItem?
    private var wasHeld = false
    private(set) var hasMoved = false

    /// Every change of the gesture. `onHold` is read as the press begins; nil
    /// where holding does nothing.
    func change(_ id: ID, by travel: CGSize, onHold: (() -> Void)?) {
        if self.id != id {
            cancel()
            self.id = id
            if let onHold { wait(then: onHold) }
        }
        guard !hasMoved, hypot(travel.width, travel.height) > HoldToEdit.slop else { return }
        hasMoved = true
        hold?.cancel()
        hold = nil
    }

    /// What it was, once it's let go.
    func end() -> Ended? {
        defer { cancel() }
        return id.map { Ended(id: $0, wasHeld: wasHeld, hasMoved: hasMoved) }
    }

    func cancel() {
        hold?.cancel()
        hold = nil
        id = nil
        wasHeld = false
        hasMoved = false
    }

    private func wait(then onHold: @escaping () -> Void) {
        let hold = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.hold = nil
            wasHeld = true
            NotchHaptics.play(.switches)
            withAnimation(.smooth(duration: 0.25), onHold)
        }
        self.hold = hold
        DispatchQueue.main.asyncAfter(deadline: .now() + HoldToEdit.duration, execute: hold)
    }
}

extension View {
    /// Drops a press SwiftUI cancelled without an end (`isDown` comes from a
    /// `@GestureState`, which resets by itself), and one whose view went away.
    func dropsCancelled<ID>(_ press: HoldPress<ID>, isDown: Bool, drop: @escaping () -> Void) -> some View {
        onChange(of: isDown) { _, isDown in
            guard !isDown else { return }
            // Once any end that's still coming has had its turn.
            DispatchQueue.main.async {
                press.cancel()
                drop()
            }
        }
        .onDisappear { press.cancel() }
    }

    /// Tells the view that arranges it where this one is (`FramesKey`).
    func reportsFrame<ID: Hashable & Sendable>(
        of id: ID, in space: NamedCoordinateSpace, isOn: Bool = true
    ) -> some View {
        background {
            if isOn {
                GeometryReader { geometry in
                    Color.clear.preference(key: FramesKey<ID>.self, value: [id: geometry.frame(in: space)])
                }
            }
        }
    }
}

/// Where each tab or card is, for picking one up and finding its new place.
struct FramesKey<ID: Hashable & Sendable>: PreferenceKey {
    static var defaultValue: [ID: CGRect] { [:] }
    static func reduce(value: inout [ID: CGRect], nextValue: () -> [ID: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

/// Over a card while the notch is edited: it's something to pick up then, not
/// to use, so this takes the clicks its controls would get.
struct CardEditSheet: View {
    let cornerRadius: CGFloat
    let isLifted: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape
            .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
            .background(Color.white.opacity(isLifted ? 0.04 : 0.001), in: shape)
            .contentShape(shape)
            .transition(.opacity)
    }
}
