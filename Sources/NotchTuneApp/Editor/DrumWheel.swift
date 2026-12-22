import SwiftUI

/// Cards around a drum seen from the front: the one in the middle faces you,
/// the others turn away to the sides. Swipe, scroll, drag or click a card to
/// roll it; it always stops on one. `wheel` can go round with at least
/// `fewestToLoop` cards.
struct DrumWheel<ID: Hashable, Card: View>: View {
    let wheel: WheelModel
    let ids: [ID]
    let cardSize: CGSize
    /// A click on the card in the middle.
    var onPick: (ID) -> Void = { _ in }
    @ViewBuilder var card: (ID) -> Card

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Slot: Identifiable {
        let id: ID
        let place: Int
    }

    /// Degrees between two cards.
    private static var turn: Double { 25 }
    /// Cards drawn on either side of the middle.
    private static var reach: Int { 3 }
    /// The fewest cards it can go round with: fewer, and one would be on
    /// both sides at once.
    static var fewestToLoop: Int { 2 * reach + 1 }

    var body: some View {
        // Read here so rolling redraws the wheel and nothing around it.
        let position = wheel.position
        let middle = Int(position.rounded())
        let slots = (middle - Self.reach...middle + Self.reach).compactMap { place in
            wheel.card(at: place).flatMap { ids.indices.contains($0) ? Slot(id: ids[$0], place: place) : nil }
        }
        ZStack {
            // Known by their card, not their place, so a card keeps its view
            // as the ones around it change.
            ForEach(slots) { draw($0, away: Double($0.place) - position) }
        }
        .frame(maxWidth: .infinity)
        .frame(height: cardSize.height)
        .contentShape(Rectangle())
        .modifier(WheelDrag(wheel: wheel))
        .mask {
            LinearGradient(
                stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.1),
                        .init(color: .black, location: 0.9), .init(color: .clear, location: 1)],
                startPoint: .leading, endPoint: .trailing
            )
            .padding(.vertical, -20)
        }
        .onAppear { wheel.skipsMotion = reduceMotion }
        .onChange(of: reduceMotion) { _, reduce in wheel.skipsMotion = reduce }
    }

    private func draw(_ slot: Slot, away: Double) -> some View {
        let angle = away * Self.turn
        let radians = angle * .pi / 180
        // The radius that puts neighbours one spacing apart in the middle.
        let radius = Double(wheel.spacing) / (Self.turn * .pi / 180)
        let facing = max(0, cos(radians))
        return card(slot.id)
            .frame(width: cardSize.width, height: cardSize.height)
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(.black.opacity((1 - facing) * 0.75))
                    .allowsHitTesting(false)
            }
            .rotation3DEffect(.degrees(reduceMotion ? 0 : angle * 0.8), axis: (x: 0, y: 1, z: 0), perspective: 0.5)
            .scaleEffect(0.66 + 0.34 * facing)
            .offset(x: sin(max(-.pi / 2, min(.pi / 2, radians))) * radius)
            .zIndex(facing)
            .opacity(abs(angle) < 85 ? 1 : 0)
            .onTapGesture {
                if wheel.card(at: slot.place) == wheel.centered { onPick(slot.id) } else { wheel.spin(toPlace: slot.place) }
            }
    }
}
