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
                Capsule().fill(tint).frame(width: size.width + 1, height: size.height).blur(radius: 5.5).opacity(isHeld ? 1 : 0.75)
                Capsule().fill(.white).frame(width: size.width, height: size.height).blur(radius: 2).opacity(0.5)
            }
            Capsule()
                .fill(LinearGradient(colors: [.white, .white.opacity(0.84)], startPoint: .top, endPoint: .bottom))
                .opacity(isOff ? 0.7 : 1)
                .frame(width: size.width, height: size.height)
        }
        .frame(width: size.width, height: size.height)
    }
}
