import SwiftUI

/// The turn of the year this release goes out before.
enum NewYear {
    static let year = 2027

    struct Left: Equatable {
        let days, hours, minutes, seconds: Int
    }

    /// Midnight where the user is.
    static func start(in calendar: Calendar = .current) -> Date {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        return gregorian.date(from: DateComponents(year: year, month: 1, day: 1)) ?? .distantPast
    }

    /// Nil once it's here. The last second counts until it's over.
    static func left(at now: Date, until start: Date = start()) -> Left? {
        let total = Int(start.timeIntervalSince(now).rounded(.up))
        guard total > 0 else { return nil }
        return Left(days: total / 86_400, hours: total / 3_600 % 24, minutes: total / 60 % 60, seconds: total % 60)
    }
}

/// Counts down to the new year, and shows it once it's here.
struct NewYearCountdown: View {
    var start = NewYear.start()

    private static let gold = LinearGradient(
        colors: [Color(red: 1, green: 0.93, blue: 0.72), Color(red: 1, green: 0.76, blue: 0.36)], startPoint: .top, endPoint: .bottom
    )

    var body: some View {
        // From a whole second before it, so a tick falls right on midnight.
        TimelineView(.periodic(from: start.addingTimeInterval(-86_400 * 40), by: 1)) { context in
            Self.face(NewYear.left(at: context.date, until: start))
        }
    }

    static func face(_ left: NewYear.Left?) -> some View {
        VStack(spacing: 7) {
            Text(verbatim: "\(NewYear.year)")
                .font(.system(size: left == nil ? 46 : 27, weight: .bold, design: .rounded))
                .foregroundStyle(gold)
                .shadow(color: Color(red: 1, green: 0.76, blue: 0.36).opacity(0.35), radius: 9)
            if let left {
                HStack(spacing: 5) {
                    unit(left.days, left.days == 1 ? "day" : "days")
                    unit(left.hours, "hrs")
                    unit(left.minutes, "min")
                    unit(left.seconds, "sec")
                }
            }
        }
        .animation(.smooth(duration: 0.3), value: left)
    }

    private static func unit(_ value: Int, _ name: String) -> some View {
        VStack(spacing: 1) {
            Text(verbatim: String(format: "%02d", value))
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText(countsDown: true))
                .foregroundStyle(V6Palette.paper.opacity(0.95))
            Text(name)
                .font(.system(size: 8, weight: .medium))
                .foregroundStyle(V6Palette.paper.opacity(0.5))
        }
        .frame(width: 34, height: 36)
        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// Two bursts from the card's lower corners as it comes up, and again as the
/// countdown ends. Nothing runs before or after.
struct NewYearConfetti: View {
    var newYear = NewYear.start()

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var fired: Date?

    var body: some View {
        TimelineView(.animation(paused: fired == nil)) { context in
            if let fired { Self.pieces(at: context.date.timeIntervalSince(fired)) }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task {
            guard !reduceMotion else { return }
            try? await Task.sleep(for: .milliseconds(350))
            await burst()
            let wait = newYear.timeIntervalSinceNow
            guard wait > 0, (try? await Task.sleep(for: .seconds(wait))) != nil else { return }
            await burst()
        }
    }

    private func burst() async {
        guard !Task.isCancelled else { return }
        fired = .now
        try? await Task.sleep(for: .seconds(Self.length))
        fired = nil
    }

    static let length = 4.2

    private struct Piece {
        let fromLeft: Bool
        let angle, speed, size, spin, delay, sway: Double
        let color: Color
        let isRound: Bool
    }

    /// The same every time: made once, no two alike.
    private static let all: [Piece] = {
        var seed: UInt64 = 2027
        func random(_ range: ClosedRange<Double>) -> Double {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return range.lowerBound + Double(seed >> 33) / Double(1 << 31) * (range.upperBound - range.lowerBound)
        }
        let colors: [Color] = [
            Color(red: 1, green: 0.82, blue: 0.42), Color(red: 1, green: 0.45, blue: 0.5), Color(red: 0.45, green: 0.72, blue: 1),
            Color(red: 0.5, green: 0.88, blue: 0.62), Color(red: 0.78, green: 0.6, blue: 1), .white,
        ]
        return (0..<90).map { index in
            Piece(
                fromLeft: index.isMultiple(of: 2), angle: random(38...84), speed: random(330...760), size: random(4...7),
                spin: random(-9...9), delay: random(0...0.22), sway: random(0...6.28), color: colors[index / 2 % colors.count],
                isRound: index % 5 == 0
            )
        }
    }()

    /// `reach`: how much farther than over a card they fly.
    static func pieces(at time: Double, reach far: Double = 1) -> some View {
        Canvas { context, size in
            for piece in all {
                let t = time - piece.delay
                guard t > 0 else { continue }
                // The air slows it down soon, then it sinks and sways.
                let drag = 2.6, reach = (1 - exp(-drag * t)) / drag, radians = piece.angle * .pi / 180
                let across = cos(radians) * piece.speed * far * reach + sin(t * 3 + piece.sway) * 7 * min(1, t)
                let x = piece.fromLeft ? across : size.width - across
                let y = size.height - sin(radians) * piece.speed * far * reach + 34 * t * t
                let fade = min(1, max(0, (length - time) / 0.9))
                guard fade > 0, y < size.height + 10 else { continue }
                var part = context
                part.opacity = fade
                part.translateBy(x: x, y: y)
                part.rotate(by: .radians(piece.sway + piece.spin * t))
                // Turning over as it falls: thin, then wide.
                part.scaleBy(x: 1, y: piece.isRound ? 1 : 0.25 + 0.75 * abs(cos(t * 5 + piece.sway)))
                let box = CGRect(x: -piece.size / 2, y: -piece.size / 2, width: piece.size, height: piece.isRound ? piece.size : piece.size * 1.5)
                part.fill(piece.isRound ? Path(ellipseIn: box) : Path(roundedRect: box, cornerRadius: 1), with: .color(piece.color))
            }
        }
    }
}
