import SwiftUI

/// An alert, grown out of the notch: what it is on one side of the cutout,
/// the figure that matters on the other, and below them a meter that acts it
/// out over a line of words. A charger's light runs along it into the
/// battery; a low battery sinks and breathes.
struct SystemAlertRow: View {
    let alert: SystemAlert
    var layout = PopupLayout.row
    /// Seconds since it came out, for a picture; nil plays it.
    var time: Double?

    var charging = ChargingStyle.Look.meter

    @Environment(\.levelLook) private var look

    @MainActor
    static func size(for alert: SystemAlert, in layout: PopupLayout, charging: ChargingStyle.Look = .meter) -> PopupSize {
        if alert.isAboutCharging, charging != .meter { return ChargeRow.size(for: alert, charging, in: layout) }
        let height: CGFloat = alert.level == nil ? 26 : 44
        return switch layout {
        case let .wings(cutout, _): PopupSize(width: cutout + wing(for: alert, in: layout) * 2, height: height)
        case .row: PopupSize(width: PopupParts.rowSign + rowWords(of: alert) + wing(for: alert, in: layout), height: alert.level == nil ? 32 : 44)
        }
    }

    /// The figure's, and as much for the sign: the cutout is in the middle.
    @MainActor
    private static func wing(for alert: SystemAlert, in layout: PopupLayout) -> CGFloat {
        let least = layout == .row ? PopupParts.rowFigure : PopupParts.wing
        guard let figure = alert.figure else { return least }
        let width = IslandLiveActivity.textWidth("\(figure.value)", font: .systemFont(ofSize: 14.5, weight: .semibold))
            + IslandLiveActivity.textWidth(figure.unit, font: .systemFont(ofSize: 10.5, weight: .semibold))
        return max(least, ceil(width) + 22)
    }

    /// As wide as its words, within reason.
    @MainActor
    private static func rowWords(of alert: SystemAlert) -> CGFloat {
        let words = alert.words
        let first = IslandLiveActivity.textWidth(words.first, font: .systemFont(ofSize: 11, weight: .semibold))
        let both = first + (words.second.map { IslandLiveActivity.textWidth("  \($0)", font: .systemFont(ofSize: 11)) } ?? 0)
        // The second part goes if it doesn't fit, and takes its room with it.
        return min(260, max(150, ceil(both > 254 ? first : both) + 6))
    }

    private var meterWidth: CGFloat {
        guard alert.level != nil else { return 0 }
        return if case let .wings(cutout, _) = layout { PopupParts.meter(in: cutout + Self.wing(for: alert, in: layout) * 2) } else { Self.rowWords(of: alert) }
    }

    @ViewBuilder
    var body: some View {
        if alert.isAboutCharging, charging != .meter {
            ChargeRow(alert: alert, look: charging, layout: layout, time: time)
        } else {
            metered
        }
    }

    private var metered: some View {
        let words = alert.words
        return PopupFrame(
            layout: layout, size: Self.size(for: alert, in: layout), wing: Self.wing(for: alert, in: layout), meterWidth: meterWidth, meterHeight: 17
        ) {
            Playing(until: 1.7, time: time) { AlertSign(kind: alert.kind, tint: AlertPalette(alert.kind).color, time: $0) }
        } figure: {
            if let figure = alert.figure { Playing(until: 1.7, time: time) { self.figure(figure, at: $0) } }
        } meter: {
            if let level = alert.level {
                Playing(until: alert.isFlowing ? nil : AlertMotion.end, time: time) {
                    // Only what a hand did gets the dial; a warning is no wheel.
                    AlertMeter(alert: alert, level: level, time: $0, look: alert.kind.notchClass == .glance ? look : .bar)
                }
            }
        } words: {
            Playing(until: 1.7, time: time) {
                PopupWords(first: words.first, second: words.second).opacity(AlertMotion.ease($0, from: 0.3, over: 0.5))
            }
            .animation(.smooth(duration: 0.35), value: words.first)
            .animation(.smooth(duration: 0.35), value: words.second)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(alert.spoken)
    }

    /// Counts to its value: up, or down to what's left of a battery.
    private func figure(_ figure: SystemAlert.Figure, at time: Double) -> some View {
        let start = alert.kind == .lowBattery ? Double(min(100, figure.value + 30)) : 0
        let value = start + (Double(figure.value) - start) * AlertMotion.ease(time, from: 0.15, over: 0.95)
        return PopupFigure(value: "\(Int(value.rounded()))", unit: figure.unit)
    }
}

extension SystemAlert {
    /// What it says under its meter. Power that's coming in needs no name:
    /// how full it is, and when it'll be done.
    var words: (first: String, second: String?) {
        if isFlowing, let note, let detail { return (note, detail) }
        return (title, detail)
    }
}

/// `Moving`, or one moment of it for a picture.
private struct Playing<Content: View>: View {
    let until: Double?
    let time: Double?
    @ViewBuilder let content: (Double) -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let time {
            content(time)
        } else if reduceMotion {
            content(AlertMotion.still)
        } else {
            Moving(until: until, content: content)
        }
    }
}

// MARK: - Motion

/// Where everything in the meter is, so many seconds in.
struct AlertMotion {
    /// Everything has come to rest.
    static let still = 1000.0
    /// When all but the charger's light has.
    static let end = 4.6

    let kind: SystemAlert.Kind
    let level: Double
    let time: Double
    var isFlowing = false
    var watts: Double?

    static func ease(_ time: Double, from start: Double, over length: Double) -> Double {
        let share = min(1, max(0, (time - start) / length))
        return 1 - pow(1 - share, 3)
    }

    /// Off gently, and to a stop without going past it.
    static func glide(_ time: Double, from start: Double, over length: Double) -> Double {
        guard time > start else { return 0 }
        guard time - start < 6 else { return 1 }
        return Spring(response: length, dampingRatio: 1).value(target: 1.0, time: time - start)
    }

    /// The level as it's shown: rising to it, or sinking.
    var shown: Double {
        switch kind {
        case .lowBattery:
            let from = min(1, level + 0.3)
            return from + (level - from) * Self.glide(time, from: 0.15, over: 1)
        default:
            return min(1, max(0, level * Self.glide(time, from: 0.15, over: 0.8)))
        }
    }

    /// How lit it all is: a warning breathes twice.
    var glow: Double {
        guard kind != .charging, kind != .charged, time > 1.2, time < Self.end - 0.2 else { return 1 }
        let breath = sin(.pi * (time - 1.2) / 1.6)
        return 1 - 0.5 * breath * breath
    }

    /// Seconds for the light to run the whole length: 140 W takes under a
    /// second, 20 W more than two.
    var run: Double { 2.4 - 1.55 * min(1, max(0, (watts ?? 60) / 140)) }

    /// Where light is on its way along the meter, from before its start to
    /// past its end. A battery that's full gets one last sweep.
    var lights: [Double] {
        guard time < Self.still else { return [] }
        let first = 0.75
        if kind == .charged {
            let along = (time - 0.9) / 1.1
            return (0...1).contains(along) ? [along * 1.4 - 0.2] : []
        }
        guard isFlowing, time > first else { return [] }
        // One leaves as the last one is two thirds along.
        let gap = run * 0.68, latest = ((time - first) / gap).rounded(.down)
        return (0...2).compactMap { back in
            let number = latest - Double(back)
            guard number >= 0 else { return nil }
            let along = (time - first - number * gap) / run
            return along <= 1 ? along * 1.4 - 0.2 : nil
        }
    }

    /// How much of that light falls on this spot.
    func light(at share: Double) -> Double {
        min(1, lights.reduce(0) { sum, light in
            // A sharp front, and a tail.
            let away = share - light, width = away > 0 ? 0.035 : 0.13
            return sum + exp(-away * away / (width * width))
        })
    }
}

/// An alert's colours, from the start of the meter to the needle, and where
/// light falls on them.
struct AlertPalette {
    typealias RGB = SIMD3<Double>

    let base: RGB, end: RGB, bright: RGB

    init(_ kind: SystemAlert.Kind) {
        func rgb(_ red: Double, _ green: Double, _ blue: Double) -> RGB { RGB(red, green, blue) / 255 }
        let amber = rgb(231, 167, 98)
        switch kind {
        case .charging, .charged: (base, end, bright) = (rgb(84, 158, 106), rgb(128, 211, 150), rgb(214, 255, 226))
        case .lowBattery: (base, end, bright) = (rgb(214, 88, 76), rgb(245, 122, 106), rgb(255, 196, 184))
        case .disk, .memory, .cpu: (base, end, bright) = (rgb(196, 134, 72), amber, rgb(255, 226, 186))
        case .heat: (base, end, bright) = (amber, rgb(242, 92, 76), rgb(255, 208, 184))
        }
    }

    var color: Color { Self.color(end) }

    /// `along` the lit part, 0 at its start and 1 at the needle.
    func color(along: Double, light: Double) -> Color {
        let own = base + (end - base) * min(1, max(0, along))
        return Self.color(own + (bright - own) * light)
    }

    private static func color(_ rgb: RGB) -> Color { Color(red: rgb.x, green: rgb.y, blue: rgb.z) }
}

// MARK: - Drawing

/// The meter, drawn at one moment: the dial's ticks and needle, or the plush
/// bar.
private struct AlertMeter: View {
    let alert: SystemAlert
    let level: Double
    let time: Double
    let look: NotchLevelLook

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Room around it for its glow. No more than a row has above its meter:
    /// past the top of the screen, a canvas loses what's in it.
    private static let bleed = CGSize(width: 14, height: 5.5)

    var body: some View {
        let motion = AlertMotion(
            kind: alert.kind, level: level, time: time, isFlowing: alert.isFlowing && !reduceMotion, watts: alert.watts
        )
        let palette = AlertPalette(alert.kind)
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: Self.bleed.width, dy: Self.bleed.height)
            switch look {
            case .dial: Self.drawTicks(motion, palette, in: rect, &context)
            case .bar: Self.drawBar(motion, palette, in: rect, &context)
            }
        }
        .padding(.horizontal, -Self.bleed.width)
        .padding(.vertical, -Self.bleed.height)
        .accessibilityHidden(true)
    }

    private struct Tick {
        let path: Path
        let color: Color
        let light: Double
    }

    private static func capsule(at x: CGFloat, half: CGFloat, width: CGFloat, in rect: CGRect) -> Path {
        Path(roundedRect: CGRect(x: x - width / 2, y: rect.midY - half, width: width, height: half * 2), cornerRadius: width / 2)
    }

    private static func drawTicks(_ motion: AlertMotion, _ palette: AlertPalette, in rect: CGRect, _ context: inout GraphicsContext) {
        let shown = motion.shown, count = Int((rect.width / 5.3).rounded())
        let first = rect.minX + 1.5, length = rect.width - 3, needle = first + length * CGFloat(shown)
        var lit: [Tick] = [], unlit = Path()
        for index in 0...count {
            let share = Double(index) / Double(count), x = first + length * CGFloat(share), away = x - needle
            // The needle stands in for the one it's on.
            guard abs(away) > 2.6 || shown <= 0 else { continue }
            let near = exp(-away * away / 260)
            if away < 0 {
                let light = motion.light(at: share), along = shown > 0 ? share / shown : 1
                lit.append(Tick(
                    path: capsule(at: x, half: 3.8 + 2.6 * near, width: 2, in: rect),
                    color: palette.color(along: along, light: light), light: light
                ))
            } else {
                unlit.addPath(capsule(at: x, half: 3.4 + 2.2 * near, width: 2, in: rect))
            }
        }
        context.fill(unlit, with: .color(V6Palette.paper.opacity(0.2)))
        guard shown > 0.001 else { return }

        // Each tick glows by itself, close around it, on plain black.
        context.drawLayer { layer in
            layer.addFilter(.blur(radius: 3.4))
            for tick in lit { layer.fill(tick.path, with: .color(tick.color.opacity((0.45 + 0.55 * tick.light) * motion.glow))) }
        }
        for tick in lit { context.fill(tick.path, with: .color(tick.color.opacity(0.35 + 0.65 * motion.glow))) }

        let arriving = motion.light(at: shown), half: CGFloat = 8.5
        context.drawLayer { layer in
            layer.addFilter(.blur(radius: 5 + 2 * CGFloat(arriving)))
            layer.fill(
                capsule(at: needle, half: half, width: 4 + 2 * CGFloat(arriving), in: rect),
                with: .color(palette.color(along: 1, light: 0.35 * arriving).opacity((0.7 + 0.3 * arriving) * motion.glow))
            )
        }
        context.fill(capsule(at: needle, half: half, width: 3, in: rect), with: .color(.white))
    }

    private static func drawBar(_ motion: AlertMotion, _ palette: AlertPalette, in rect: CGRect, _ context: inout GraphicsContext) {
        let thickness: CGFloat = 9, shown = motion.shown, arriving = motion.light(at: shown)
        let track = CGRect(x: rect.minX, y: rect.midY - thickness / 2, width: rect.width, height: thickness)
        context.fill(Path(roundedRect: track, cornerRadius: thickness / 2), with: .color(V6Palette.paper.opacity(0.15)))
        guard shown > 0.002 else { return }
        let fill = PlushFill(level: shown, thickness: thickness).path(in: rect)
        let end = rect.minX + rect.width * CGFloat(shown)
        let own = GraphicsContext.Shading.linearGradient(
            Gradient(colors: [palette.color(along: 0, light: 0), palette.color(along: 1, light: 0.25 * arriving)]),
            startPoint: CGPoint(x: rect.minX, y: rect.midY), endPoint: CGPoint(x: end, y: rect.midY)
        )
        context.drawLayer { layer in
            layer.addFilter(.blur(radius: 5))
            layer.opacity = (0.34 + 0.3 * arriving) * motion.glow
            layer.fill(fill, with: own)
        }
        context.drawLayer { layer in
            layer.opacity = 0.35 + 0.65 * motion.glow
            layer.fill(fill, with: own)
        }
        guard !motion.lights.isEmpty else { return }
        context.drawLayer { layer in
            layer.clip(to: fill)
            for light in motion.lights {
                let x = rect.minX + rect.width * CGFloat(light), tail: CGFloat = 46, front: CGFloat = 12
                layer.fill(
                    Path(CGRect(x: x - tail, y: rect.minY, width: tail + front, height: rect.height)),
                    with: .linearGradient(
                        Gradient(stops: [
                            .init(color: .white.opacity(0), location: 0), .init(color: .white.opacity(0.62), location: 0.8),
                            .init(color: .white.opacity(0), location: 1),
                        ]),
                        startPoint: CGPoint(x: x - tail, y: rect.midY), endPoint: CGPoint(x: x + front, y: rect.midY)
                    )
                )
            }
        }
    }
}

/// What it leads with. A bolt lights up, and a check draws itself.
private struct AlertSign: View {
    let kind: SystemAlert.Kind
    let tint: Color
    let time: Double

    var body: some View {
        let flash = kind == .charging && time > 0.12 ? max(0, 1 - (time - 0.12) / 0.6) : 0
        ZStack {
            if kind == .charged {
                CheckStroke()
                    .trim(from: 0, to: AlertMotion.ease(time, from: 0.16, over: 0.34))
                    .stroke(tint, style: StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round))
                    .frame(width: 30, height: 30)
            } else {
                if flash > 0 { symbol.foregroundStyle(tint).blur(radius: 7).opacity(flash) }
                symbol.foregroundStyle(tint)
                if flash > 0 { symbol.foregroundStyle(.white.opacity(flash)) }
            }
        }
    }

    private var symbol: some View { Image(systemName: kind.symbol).font(.system(size: 15, weight: .semibold)) }
}

extension SystemAlert.Kind {
    var symbol: String {
        switch self {
        case .charging: "bolt.fill"
        case .charged: "checkmark"
        case .lowBattery: "battery.25percent"
        case .disk: "internaldrive.fill"
        case .memory: "memorychip.fill"
        case .cpu: "cpu.fill"
        case .heat: "thermometer.high"
        }
    }
}
