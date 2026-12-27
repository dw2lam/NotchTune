import SwiftUI

/// What makes a drawn wheel look round, on the levels' dial and the timers':
/// it's seen a little from above, so its ticks lie on a curve; turned away
/// they're smaller, thinner and closer together, and the light leaves them.
enum DialWheel {
    /// How much of the wheel faces us `x` from the middle: 1 there, 0 where
    /// it turns out of sight.
    static func facing(_ x: CGFloat, radius: CGFloat) -> CGFloat {
        let away = min(1, abs(x) / max(1, radius))
        return (1 - away * away).squareRoot()
    }

    /// A tick at `x`: as tall as `halfHeight` in front, and up to `rise`
    /// higher at the sides.
    static func tick(
        at x: CGFloat, middle: CGPoint, radius: CGFloat, halfHeight: CGFloat, width: CGFloat = 2.8, rise: CGFloat, in path: inout Path
    ) {
        let facing = facing(x, radius: radius), width = max(0.8, width * facing)
        path.addRoundedRect(
            in: CGRect(x: middle.x + x - width / 2, y: middle.y - rise * (1 - facing) - halfHeight, width: width, height: halfHeight * 2),
            cornerSize: CGSize(width: width / 2, height: width / 2)
        )
    }

    /// A tick is round as well: lit from above, and darker below.
    static func ridge(_ color: Color) -> LinearGradient {
        LinearGradient(
            stops: [.init(color: color.opacity(0.7), location: 0.08), .init(color: color, location: 0.38), .init(color: color.opacity(0.42), location: 0.92)],
            startPoint: .top, endPoint: .bottom
        )
    }

    /// The light on the wheel, as a mask over its ticks: full in front, next
    /// to nothing where they go out of sight.
    static func light(edge: CGFloat) -> some View {
        LinearGradient(
            stops: stride(from: -1.0, through: 1, by: 0.1).map { place in
                let facing = facing(place * sin(edge), radius: 1)
                return .init(color: .black.opacity(0.08 + 0.92 * pow(facing, 1.4)), location: (place + 1) / 2)
            },
            startPoint: .leading, endPoint: .trailing
        )
        // The glow reaches past the ticks.
        .padding(.vertical, -10)
    }
}

/// The wheel's own surface, black but for the needle's light on it: brightest
/// under the needle, gone well before the sides, and rounding off above and
/// below. It has no edge of its own to see.
struct DialSurface: View {
    let radius: CGFloat
    let rise: CGFloat
    /// Half as tall as it is in front.
    let halfHeight: CGFloat
    let tint: Color
    var isOff = false
    var isHeld = false

    var body: some View {
        Drum(radius: radius, rise: rise, halfHeight: halfHeight)
            .fill(LinearGradient(
                stops: [.init(color: tint.opacity(0.35), location: 0), .init(color: tint, location: 0.32),
                        .init(color: tint.opacity(0.62), location: 0.62), .init(color: tint.opacity(0.08), location: 1)],
                startPoint: .top, endPoint: .bottom
            ))
            .frame(height: halfHeight * 2)
            .blur(radius: 1.2)
            .mask { reach.padding(.vertical, -4) }
            .opacity(isOff ? 0.09 : isHeld ? 0.4 : 0.31)
    }

    /// How far the light goes: strongest in the middle, with no end to see.
    private var reach: some View {
        LinearGradient(
            stops: stride(from: -1.0, through: 1, by: 0.1).map { place in
                .init(color: .black.opacity(exp(-pow(abs(place) / 0.42, 1.3)) * (1 - pow(abs(place), 6))), location: (place + 1) / 2)
            },
            startPoint: .leading, endPoint: .trailing
        )
    }

    private struct Drum: Shape {
        let radius: CGFloat, rise: CGFloat, halfHeight: CGFloat

        func path(in rect: CGRect) -> Path {
            let across = stride(from: -1.0, through: 1, by: 0.05).map { place -> (x: CGFloat, y: CGFloat, half: CGFloat) in
                let x = place * rect.width / 2, facing = DialWheel.facing(x, radius: radius)
                return (rect.midX + x, rect.midY - rise * (1 - facing), halfHeight * (0.36 + 0.64 * facing))
            }
            return Path { path in
                path.addLines(across.map { CGPoint(x: $0.x, y: $0.y - $0.half) } + across.reversed().map { CGPoint(x: $0.x, y: $0.y + $0.half) })
                path.closeSubpath()
            }
        }
    }
}

/// The needle in front of a wheel. It stays where it is: the wheel moves.
struct DialNeedle: View {
    let size: CGSize
    let tint: Color
    var isOff = false
    var isHeld = false

    var body: some View {
        ZStack {
            // In front of the wheel, it keeps a little light from it.
            Capsule().fill(.black).frame(width: size.width + 5, height: size.height).blur(radius: 2.5).opacity(0.7)
            if !isOff {
                // Wide and soft, then close and stronger.
                Capsule().fill(tint).frame(width: size.width + 9, height: size.height).blur(radius: 9).opacity(isHeld ? 0.75 : 0.55)
                Capsule().fill(tint).frame(width: size.width + 2, height: size.height).blur(radius: 4.5).opacity(isHeld ? 1 : 0.85)
                Capsule().fill(.white).frame(width: size.width, height: size.height).blur(radius: 1.8).opacity(0.6)
            }
            Capsule()
                .fill(LinearGradient(colors: [.white, .white.opacity(0.84)], startPoint: .top, endPoint: .bottom))
                .opacity(isOff ? 0.7 : 1)
                .frame(width: size.width, height: size.height)
        }
        .frame(width: size.width, height: size.height)
    }
}
