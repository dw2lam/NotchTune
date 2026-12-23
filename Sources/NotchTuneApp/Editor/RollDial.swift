import SwiftUI

/// A choice you roll to: the options go round on a small drum and the one in
/// the middle counts, as it rolls past. Swipe, scroll, drag or click one.
struct RollDial<Value: Hashable>: View {
    let title: String
    let options: [(value: Value, label: String)]
    @Binding var selection: Value

    static var size: CGSize { CGSize(width: 244, height: 30) }
    private static var spacing: CGFloat { 84 }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var wheel: WheelModel

    init(_ title: String, options: [(value: Value, label: String)], selection: Binding<Value>) {
        self.title = title
        self.options = options
        _selection = selection
        let index = options.firstIndex { $0.value == selection.wrappedValue } ?? 0
        _wheel = State(initialValue: WheelModel(count: options.count, centered: index, spacing: Self.spacing, loops: true))
    }

    private var selectedIndex: Int { options.firstIndex { $0.value == selection } ?? 0 }

    var body: some View {
        let position = wheel.position
        ZStack {
            Capsule()
                .fill(.white.opacity(0.13))
                .frame(width: Self.spacing + 2, height: Self.size.height - 6)
            let middle = Int(position.rounded())
            ForEach(middle - 2...middle + 2, id: \.self) { place in
                if let index = wheel.card(at: place) {
                    label(options[index].label, away: Double(place) - position)
                        .onTapGesture { wheel.spin(toPlace: place) }
                }
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        // Not the capsule it's drawn in: on macOS 26 the line halfway up one
        // takes no clicks.
        .contentShape(Rectangle())
        .modifier(WheelDrag(wheel: wheel))
        .mask {
            LinearGradient(
                stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.1),
                        .init(color: .black, location: 0.9), .init(color: .clear, location: 1)],
                startPoint: .leading, endPoint: .trailing
            )
        }
        .background(.black.opacity(0.28), in: Capsule())
        .overlay { Capsule().strokeBorder(.white.opacity(0.09), lineWidth: 0.75).allowsHitTesting(false) }
        .background { WheelInput(wheel: wheel) }
        .onAppear {
            wheel.skipsMotion = reduceMotion
            wheel.onChange = { index in
                guard options.indices.contains(index) else { return }
                withAnimation(.smooth(duration: 0.2)) { selection = options[index].value }
            }
        }
        .onChange(of: selectedIndex) { _, index in
            // Changed somewhere else (Settings, a right-click).
            if index != wheel.centered { wheel.spin(to: index) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(options.indices.contains(selectedIndex) ? options[selectedIndex].label : "")
        .accessibilityAdjustableAction { wheel.step(by: $0 == .increment ? 1 : -1) }
    }

    private func label(_ text: String, away: Double) -> some View {
        let facing = max(0, cos(min(abs(away), 2) * .pi / 4))
        return Text(text)
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(.white.opacity(0.28 + 0.67 * max(0, 1 - abs(away))))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(width: Self.spacing - 8, height: Self.size.height)
            .contentShape(Rectangle())
            .scaleEffect(reduceMotion ? 1 : 0.78 + 0.22 * facing)
            .offset(x: away * Self.spacing * (0.8 + 0.2 * facing))
            .opacity(abs(away) < 1.9 ? 1 : 0)
    }
}
