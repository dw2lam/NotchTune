import SwiftUI

/// The show in the open notch as the year turns: fireworks over a soft glow,
/// "Happy New Year" in the middle, and confetti in front. It's all worked out
/// from the time, so nothing is kept or run between frames.
struct NewYearCelebrationView: View {
    let year: Int
    /// How far the show reaches up behind the notch.
    var headerHeight: CGFloat = 0
    var onClose: () -> Void = {}

    static let height: CGFloat = 330
    static let length = 16.0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date.now

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { context in
            // Standing still, it's the glow and the words.
            NewYearScene(
                year: year, time: reduceMotion ? 2 : context.date.timeIntervalSince(start),
                headerHeight: headerHeight, hasFireworks: !reduceMotion
            )
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onClose)
        .accessibilityElement()
        .accessibilityLabel("Happy New Year \(String(year))")
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Closes the notch")
    }
}

struct NewYearScene: View {
    let year: Int
    let time: Double
    var headerHeight: CGFloat = 0
    var hasFireworks = true

    private var isOver: Double { min(1, max(0, (NewYearCelebrationView.length - time) / 0.8)) }

    var body: some View {
        ZStack {
            Canvas { context, size in
                Self.drawGlow(in: context, size: size, time: time)
                if hasFireworks { NewYearFireworks.draw(in: context, size: size, time: time) }
            }
            .padding(.top, -headerHeight)
            words
            if hasFireworks {
                // From both corners, three times.
                ForEach([0.35, 5.6, 11.0], id: \.self) { at in
                    if time > at, time < at + NewYearConfetti.length {
                        NewYearConfetti.pieces(at: time - at, reach: 1.45)
                    }
                }
                .padding(.top, -headerHeight)
            }
        }
        .opacity(isOver)
    }

    private var words: some View {
        let arrival = 1 - exp(-6 * max(0, time - 0.15)) * cos(9 * max(0, time - 0.15))
        let shown = min(1, max(0, (time - 0.15) / 0.3))
        return VStack(spacing: 2) {
            Text("Happy New Year")
                .font(.system(size: 66, weight: .heavy, design: .rounded))
                .tracking(-1)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .foregroundStyle(LinearGradient(
                    colors: [.white, Color(red: 1, green: 0.9, blue: 0.66), Color(red: 1, green: 0.75, blue: 0.36)],
                    startPoint: .top, endPoint: .bottom
                ))
            Text(verbatim: "\(year)")
                .font(.system(size: 25, weight: .bold, design: .rounded))
                .tracking(7)
                .padding(.leading, 7)
                .foregroundStyle(Color(red: 1, green: 0.86, blue: 0.58).opacity(0.9))
        }
        // The sky stays off the letters.
        .shadow(color: .black.opacity(0.55), radius: 9)
        .shadow(color: Color(red: 1, green: 0.72, blue: 0.3).opacity(0.4 + 0.12 * sin(time * 1.7)), radius: 26)
        .scaleEffect(0.55 + 0.45 * arrival)
        .opacity(shown)
        .padding(.horizontal, 24)
        .offset(y: -headerHeight / 2 + 4)
    }

    /// Warm from below and a little cooler at the sides, breathing slowly.
    private static func drawGlow(in context: GraphicsContext, size: CGSize, time: Double) {
        let shown = min(1, time / 0.9)
        func glow(_ color: Color, x: Double, y: Double, radius: Double, _ strength: Double, _ pace: Double) {
            let center = CGPoint(x: size.width * x, y: size.height * y)
            let colors = [0.0, 0.25, 0.5, 0.75, 1].map { color.opacity(strength * shown * (1 + 0.18 * sin(time * pace)) * pow(1 - $0, 2)) }
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .radialGradient(
                Gradient(colors: colors), center: center, startRadius: 0, endRadius: size.width * radius
            ))
        }
        glow(Color(red: 1, green: 0.62, blue: 0.24), x: 0.5, y: 1.08, radius: 0.62, 0.36, 1.1)
        glow(Color(red: 0.55, green: 0.36, blue: 1), x: 0.08, y: 0.9, radius: 0.45, 0.24, 0.8)
        glow(Color(red: 0.24, green: 0.55, blue: 1), x: 0.92, y: 0.9, radius: 0.45, 0.24, 0.9)
    }
}

/// A set program: when, where and what goes up.
enum NewYearFireworks {
    private enum Kind { case ball, ring, willow }

    private struct Shell {
        let at, x, y: Double
        let color, tip: Color
        let kind: Kind
        var size = 1.0
    }

    private static let gold = Color(red: 1, green: 0.8, blue: 0.4), rose = Color(red: 1, green: 0.42, blue: 0.52)
    private static let sky = Color(red: 0.42, green: 0.72, blue: 1), mint = Color(red: 0.45, green: 0.93, blue: 0.68)
    private static let violet = Color(red: 0.76, green: 0.56, blue: 1), snow = Color(red: 1, green: 0.96, blue: 0.88)

    /// `at` is when it opens; it rises for `rise` before.
    private static let program: [Shell] = [
        Shell(at: 0.75, x: 0.2, y: 0.32, color: gold, tip: snow, kind: .ball, size: 1.1),
        Shell(at: 1.05, x: 0.8, y: 0.28, color: sky, tip: snow, kind: .ball, size: 1.1),
        Shell(at: 1.9, x: 0.5, y: 0.2, color: rose, tip: gold, kind: .ring, size: 1.15),
        Shell(at: 2.8, x: 0.12, y: 0.5, color: violet, tip: snow, kind: .ball, size: 0.8),
        Shell(at: 3.2, x: 0.88, y: 0.46, color: mint, tip: snow, kind: .ball, size: 0.8),
        Shell(at: 4.1, x: 0.33, y: 0.24, color: gold, tip: gold, kind: .willow, size: 1.2),
        Shell(at: 4.9, x: 0.7, y: 0.26, color: rose, tip: snow, kind: .ball),
        Shell(at: 5.9, x: 0.16, y: 0.3, color: sky, tip: mint, kind: .ring),
        Shell(at: 6.4, x: 0.84, y: 0.34, color: violet, tip: rose, kind: .ball, size: 1.1),
        Shell(at: 7.3, x: 0.52, y: 0.18, color: gold, tip: snow, kind: .ball, size: 1.2),
        Shell(at: 8.2, x: 0.25, y: 0.42, color: mint, tip: sky, kind: .ball, size: 0.85),
        Shell(at: 8.7, x: 0.75, y: 0.24, color: gold, tip: gold, kind: .willow, size: 1.2),
        Shell(at: 9.7, x: 0.1, y: 0.34, color: rose, tip: gold, kind: .ball),
        Shell(at: 10.1, x: 0.9, y: 0.3, color: sky, tip: snow, kind: .ring),
        // All at once.
        Shell(at: 11.2, x: 0.5, y: 0.22, color: gold, tip: snow, kind: .ball, size: 1.35),
        Shell(at: 11.45, x: 0.22, y: 0.3, color: violet, tip: rose, kind: .ball, size: 1.15),
        Shell(at: 11.6, x: 0.78, y: 0.3, color: mint, tip: sky, kind: .ball, size: 1.15),
        Shell(at: 12.2, x: 0.36, y: 0.2, color: rose, tip: snow, kind: .ring, size: 1.1),
        Shell(at: 12.35, x: 0.64, y: 0.2, color: sky, tip: snow, kind: .ring, size: 1.1),
        Shell(at: 12.9, x: 0.14, y: 0.26, color: gold, tip: gold, kind: .willow, size: 1.25),
        Shell(at: 13.05, x: 0.86, y: 0.26, color: gold, tip: gold, kind: .willow, size: 1.25),
    ]

    private static let rise = 0.7

    /// Between 0 and 1, the same for the same two numbers.
    private static func chance(_ shell: Int, _ spark: Int, _ salt: Double) -> Double {
        let value = sin(Double(shell) * 127.1 + Double(spark) * 311.7 + salt * 74.7) * 43_758.5453
        return value - value.rounded(.down)
    }

    static func draw(in sky: GraphicsContext, size: CGSize, time: Double) {
        var context = sky
        context.blendMode = .plusLighter
        for (index, shell) in program.enumerated() {
            let age = time - shell.at
            let center = CGPoint(x: size.width * shell.x, y: size.height * shell.y)
            if age < 0 {
                if age > -rise { drawRocket(shell, to: center, share: 1 + age / rise, in: context, size: size) }
            } else {
                burst(shell, index: index, age: age, center: center, in: context)
            }
        }
    }

    private static func drawRocket(_ shell: Shell, to center: CGPoint, share: Double, in context: GraphicsContext, size: CGSize) {
        func point(_ share: Double) -> CGPoint {
            let eased = 1 - pow(1 - min(1, max(0, share)), 2)
            return CGPoint(x: center.x + (1 - eased) * (0.5 - shell.x) * 60, y: size.height + 8 + (center.y - size.height - 8) * eased)
        }
        var trail = Path()
        trail.move(to: point(share - 0.16))
        trail.addLine(to: point(share))
        context.stroke(trail, with: .linearGradient(
            Gradient(colors: [snow.opacity(0), snow.opacity(0.85)]), startPoint: point(share - 0.16), endPoint: point(share)
        ), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
    }

    private static func burst(_ shell: Shell, index: Int, age: Double, center: CGPoint, in context: GraphicsContext) {
        let isWillow = shell.kind == .willow
        let life = isWillow ? 2.9 : 1.9
        guard age < life else { return }
        // It lights the sky around it as it opens.
        let flash = exp(-age * 3.6)
        if flash > 0.02 {
            let radius = 190 * shell.size
            context.fill(Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)), with: .radialGradient(
                Gradient(colors: [shell.color.opacity(0.5 * flash), shell.color.opacity(0.14 * flash), .clear]),
                center: center, startRadius: 0, endRadius: radius
            ))
        }
        let count = shell.kind == .ring ? 48 : isWillow ? 64 : 110
        let drag = isWillow ? 1.7 : 2.5, pull = isWillow ? 46.0 : 30.0
        for spark in 0..<count {
            let angle: Double, speed: Double
            if shell.kind == .ring {
                angle = Double(spark) / Double(count) * 2 * .pi
                speed = 262 * shell.size * (0.97 + 0.06 * chance(index, spark, 1))
            } else {
                angle = chance(index, spark, 0) * 2 * .pi
                // As a ball looks from the side: more at its edge.
                speed = (isWillow ? 180 : 285) * shell.size * sqrt(0.08 + 0.92 * chance(index, spark, 1))
            }
            func point(_ t: Double) -> CGPoint {
                let reach = speed * (1 - exp(-drag * t)) / drag
                return CGPoint(
                    x: center.x + cos(angle) * reach,
                    y: center.y + sin(angle) * reach * (shell.kind == .ring ? 0.8 : 1) + pull * t * t / 2
                )
            }
            let end = life * (0.72 + 0.28 * chance(index, spark, 2))
            guard age < end else { continue }
            let left = 1 - age / end
            var light = min(1, left * 1.7)
            // Some crackle before they go out.
            if left < 0.45, spark % 3 == 0 { light *= 0.35 + 0.65 * abs(sin(age * 34 + Double(spark))) }
            let head = point(age), tail = point(max(age * 0.55, age - (isWillow ? 0.3 : 0.11)))
            var path = Path()
            path.move(to: tail)
            path.addLine(to: head)
            let color = spark.isMultiple(of: 4) ? shell.tip : shell.color
            context.stroke(path, with: .linearGradient(
                Gradient(colors: [color.opacity(0), color.opacity(light)]), startPoint: tail, endPoint: head
            ), style: StrokeStyle(lineWidth: isWillow ? 1.3 : 1.7, lineCap: .round))
            // White hot at first.
            let dot = 0.75 + 0.75 * left
            context.fill(Path(ellipseIn: CGRect(x: head.x - dot, y: head.y - dot, width: dot * 2, height: dot * 2)),
                         with: .color((age < 0.35 ? snow : color).opacity(light)))
        }
    }
}

extension NewYear {
    /// The year to greet, all through its first day: a Mac asleep or busy at
    /// midnight gets the show when it's back. Once a year.
    static func due(at now: Date, lastGreeted: Int, calendar: Calendar = .current) -> Int? {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let day = gregorian.dateComponents([.year, .month, .day], from: now)
        guard let year = day.year, day.month == 1, day.day == 1, year > lastGreeted else { return nil }
        return year
    }

    static func next(after now: Date, calendar: Calendar = .current) -> Date {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        return gregorian.nextDate(after: now, matching: DateComponents(month: 1, day: 1, hour: 0), matchingPolicy: .nextTime) ?? .distantFuture
    }
}

extension AppModel {
    private static let greetedKey = "island.newYearGreeted"

    /// Waits for the new year. An hour at most at a time: the clock or the
    /// time zone can change meanwhile.
    func watchForNewYear() {
        newYearTask?.cancel()
        newYearTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                // The setup goes first.
                let isWaiting = self.firstLaunchCompleted && self.greetNewYear(at: .now) == false
                let wait = isWaiting ? 20 : min(3600, max(0.05, NewYear.next(after: .now).timeIntervalSinceNow))
                try? await Task.sleep(for: .seconds(wait), tolerance: .zero)
            }
        }
    }

    /// Nil when there's nothing to greet, false when the notch wasn't free.
    @discardableResult
    func greetNewYear(at now: Date) -> Bool? {
        guard let year = NewYear.due(at: now, lastGreeted: overlay.defaults.integer(forKey: Self.greetedKey)) else { return nil }
        guard overlay.presentNewYear(year) else { return false }
        overlay.defaults.set(year, forKey: Self.greetedKey)
        return true
    }
}
