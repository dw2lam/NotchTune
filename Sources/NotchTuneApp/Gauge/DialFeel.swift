import SwiftUI

/// What makes a drawn wheel feel like one: it holds at every tick and snaps
/// over to the next, its ticks are ridges, and its needle is a flap they push
/// aside as they go by. The same for levels and timers.
enum DialFeel {
    /// How much a tick holds: 0 not at all, 1 until it's half way to the next.
    private static let hold = 0.82

    /// Where the wheel is drawn, in ticks, when it's turned to `position`:
    /// slow around a tick and quick between two. On a tick, right there.
    static func clicking(_ position: Double) -> Double {
        position - hold * sin(2 * .pi * position) / (2 * .pi)
    }

    /// A ridge is lit from above and rounds off below.
    static func ridge(_ color: Color) -> LinearGradient {
        LinearGradient(
            stops: [.init(color: color.opacity(0.62), location: 0.1), .init(color: color, location: 0.4), .init(color: color.opacity(0.5), location: 0.9)],
            startPoint: .top, endPoint: .bottom
        )
    }

    /// How wide a ridge looks `x` from the middle: turned away, it's thinner.
    static func width(at x: CGFloat, halfWidth: CGFloat) -> CGFloat {
        let away = min(1, abs(x) / max(1, halfWidth))
        return 2.2 * max(0.42, (1 - away * away).squareRoot())
    }
}

/// The flap over the wheel. It takes part in the wheel's animation, so it's
/// pushed by every tick that passes, not once for the whole way.
struct DialNeedle: View, Animatable {
    /// The wheel's, in ticks; nil for one that only runs by itself.
    nonisolated var position: Double?
    let size: CGSize
    let tint: Color
    var isOff = false
    var isHeld = false

    @State private var push = Push()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Push: Equatable {
        var count = 0
        var way = 0.0
    }

    /// How far it's pushed, in degrees.
    private static let reach = 9.0

    nonisolated var animatableData: Double {
        get { position ?? 0 }
        set { if position != nil { position = newValue } }
    }

    private var tick: Int? { position.flatMap { $0.isFinite ? Int($0.rounded()) : nil } }

    var body: some View {
        let held = isHeld ? 1.0 : 0
        ZStack {
            // It's in front of the wheel, and keeps a little light from it.
            Capsule().fill(.black).frame(width: size.width + 5, height: size.height).blur(radius: 2.5).opacity(0.7)
            if !isOff {
                Capsule().fill(tint).frame(width: size.width + 1, height: size.height).blur(radius: 5.5).opacity(0.75 + held * 0.25)
                Capsule().fill(.white).frame(width: size.width, height: size.height).blur(radius: 2).opacity(0.5)
            }
            Capsule()
                .fill(LinearGradient(colors: [.white, .white.opacity(0.84)], startPoint: .top, endPoint: .bottom))
                .opacity(isOff ? 0.7 : 1)
                .frame(width: size.width, height: size.height)
        }
        .frame(width: size.width, height: size.height)
        .keyframeAnimator(initialValue: 0.0, trigger: push) { needle, lean in
            needle.rotationEffect(.degrees(lean), anchor: .top)
        } keyframes: { _ in
            LinearKeyframe(push.way * Self.reach, duration: 0.035)
            SpringKeyframe(0, duration: 0.32, spring: Spring(duration: 0.2, bounce: 0.5))
        }
        .onChange(of: tick) { old, new in
            guard let old, let new, !reduceMotion else { return }
            // The ticks go left as the level goes up, and take its end along.
            push = Push(count: push.count + 1, way: new > old ? 1 : -1)
        }
    }
}
