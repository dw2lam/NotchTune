import SwiftUI

struct MusicCustomSliderView: View {
    @Environment(\.isEnabled) var isEnabled

    @Binding var value: CGFloat
    @Binding var isDragging: Bool

    @State private var isHovered = false
    /// Goes back to false however the drag ends, also when it's cut short.
    @GestureState private var isPressed = false

    let range: ClosedRange<CGFloat>
    var onEndedDragging: ((DragGesture.Value) -> Void)?

    static let height: CGFloat = 8

    var body: some View {
        GeometryReader { geometry in
            LevelMeter(
                level: value.musicMap(from: range, to: 0...1), tint: .white.opacity(0.85), height: Self.height,
                isHeld: isHovered || isDragging, springs: false
            )
            .opacity(isEnabled ? 1 : 0.25)
            .contentShape(Rectangle())
            .gesture(dragGesture(geometry))
        }
        .frame(height: Self.height)
        .onChange(of: isPressed) { _, isPressed in
            if !isPressed { endDragging() }
        }
        .onDisappear(perform: endDragging)
        .onHover { isHovered = $0 }
    }

    /// `onEnded` never comes when the notch closes or the slider goes away
    /// mid-drag.
    private func endDragging() {
        if isDragging { isDragging = false }
    }

    private func dragGesture(_ geometry: GeometryProxy) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($isPressed) { _, isPressed, _ in isPressed = true }
            .onChanged { drag in
                isDragging = true
                let clamped = drag.location.x.musicClamped(to: 0...geometry.size.width)
                value = clamped.musicMap(from: 0...geometry.size.width, to: range)
            }
            .onEnded { drag in
                isDragging = false
                onEndedDragging?(drag)
            }
    }
}
