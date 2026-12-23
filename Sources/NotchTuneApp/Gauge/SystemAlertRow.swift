import SwiftUI

/// An alert, hanging from the notch: what it is, the figure that matters,
/// and a meter that acts it out. A charger's light runs along it into the
/// battery; a low battery sinks and breathes.
struct SystemAlertRow: View {
    let alert: SystemAlert
    /// Seconds since it came out, for a picture; nil plays it.
    var time: Double?

    private static let sideInset: CGFloat = 18
    private static let markSize: CGFloat = 28
    private static let gap: CGFloat = 11

    static let tallest: CGFloat = 94
    static func height(for alert: SystemAlert) -> CGFloat { alert.level == nil ? FinishedPeekRow.height : tallest }

    /// As wide as its words, within reason.
    @MainActor
    static func width(for alert: SystemAlert) -> CGFloat {
        let title = IslandLiveActivity.textWidth(alert.title, font: .systemFont(ofSize: 13, weight: .semibold))
        let detail = IslandLiveActivity.textWidth(alert.detail ?? "", font: .systemFont(ofSize: 11))
        let figure = IslandLiveActivity.textWidth(alert.figure?.text ?? "", font: .systemFont(ofSize: 21, weight: .semibold))
        return min(380, max(300, ceil(max(title, detail) + figure) + sideInset * 2 + markSize + gap + 22))
    }

    var body: some View {
        let palette = AlertPalette(alert.kind)
        VStack(spacing: 9) {
            Playing(until: 1.7, time: time) { header(at: $0, palette) }
                .frame(height: 38)
            if let level = alert.level {
                Playing(until: alert.isFlowing ? nil : AlertMotion.end, time: time) {
                    AlertMeter(alert: alert, level: level, time: $0)
                }
                .frame(height: 20)
            }
        }
        .padding(.horizontal, Self.sideInset)
        .frame(width: Self.width(for: alert), height: Self.height(for: alert), alignment: .center)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(alert.spoken)
    }

    private func header(at time: Double, _ palette: AlertPalette) -> some View {
        HStack(spacing: Self.gap) {
            AlertMark(kind: alert.kind, tint: palette.color, time: time, size: Self.markSize)
            VStack(alignment: .leading, spacing: 2) {
                Text(alert.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(V6Palette.paper.opacity(0.96))
                    .contentTransition(.opacity)
                if let detail = alert.detail {
                    Text(detail)
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(V6Palette.paper.opacity(0.62))
                        .contentTransition(.opacity)
                        .transition(.opacity)
                        .opacity(AlertMotion.ease(time, from: 0.5, over: 0.5))
                }
            }
            .lineLimit(1)
            .truncationMode(.middle)
            .animation(.smooth(duration: 0.35), value: alert.title)
            .animation(.smooth(duration: 0.35), value: alert.detail)
            Spacer(minLength: 8)
            if let figure = alert.figure {
                VStack(alignment: .trailing, spacing: 0) {
                    figureText(figure, at: time)
                    if let note = alert.note {
                        Text(note)
                            .font(.system(size: 11, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(V6Palette.paper.opacity(0.62))
                            .opacity(AlertMotion.ease(time, from: 0.5, over: 0.5))
                    }
                }
                .fixedSize()
            }
        }
    }

    /// Counts to its value: up, or down to what's left of a battery.
    private func figureText(_ figure: SystemAlert.Figure, at time: Double) -> some View {
        let start = alert.kind == .lowBattery ? Double(min(100, figure.value + 30)) : 0
        let value = start + (Double(figure.value) - start) * AlertMotion.ease(time, from: 0.15, over: 0.95)
        return (
            Text("\(Int(value.rounded()))").font(.system(size: 21, weight: .semibold))
                + Text(figure.unit).font(.system(size: 13, weight: .semibold)).foregroundColor(V6Palette.paper.opacity(0.7))
        )
        .monospacedDigit()
        .foregroundStyle(V6Palette.paper.opacity(0.98))
    }
}

/// Runs a view on the seconds since it appeared, and stops the clock when
/// there's nothing left to move.
private struct Playing<Content: View>: View {
    /// Nil for one that moves for as long as it's there.
    let until: Double?
    let time: Double?
    @ViewBuilder let content: (Double) -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date.now
    @State private var isOver = false

    var body: some View {
        if let time {
            content(time)
        } else if reduceMotion || isOver {
            content(AlertMotion.still)
        } else {
            TimelineView(.animation(minimumInterval: 1 / 60)) { content(max(0, $0.date.timeIntervalSince(start))) }
                .onAppear { start = .now }
                .task {
                    guard let until else { return }
                    try? await Task.sleep(for: .seconds(until))
                    if !Task.isCancelled { isOver = true }
                }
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

    static func spring(_ time: Double, from start: Double, response: Double, damping: Double) -> Double {
        guard time > start else { return 0 }
        guard time - start < 6 else { return 1 }
        return Spring(response: response, dampingRatio: damping).value(target: 1.0, time: time - start)
    }

    /// The level as it's shown: rising to it, or sinking.
    var shown: Double {
        switch kind {
        case .lowBattery:
            let from = min(1, level + 0.3)
            return from + (level - from) * Self.spring(time, from: 0.15, response: 1, damping: 0.95)
        case .cpu:
            // Hard at work, it won't quite stand still.
            let tremble = time < Self.end ? sin(time * 31) * sin(time * 7.3) * 0.006 * min(1, max(0, (Self.end - time) / 0.6)) : 0
            return min(1, max(0, level * Self.spring(time, from: 0.15, response: 0.8, damping: 0.8) + tremble))
        default:
            return min(1, max(0, level * Self.spring(time, from: 0.15, response: 0.8, damping: 0.82)))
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

    @Environment(\.levelLook) private var look
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Room around it for its glow.
    private static let bleed: CGFloat = 14

    var body: some View {
        let motion = AlertMotion(
            kind: alert.kind, level: level, time: time, isFlowing: alert.isFlowing && !reduceMotion, watts: alert.watts
        )
        let palette = AlertPalette(alert.kind)
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: Self.bleed, dy: Self.bleed)
            switch look {
            case .dial: Self.drawTicks(motion, palette, in: rect, &context)
            case .bar: Self.drawBar(motion, palette, in: rect, &context)
            }
        }
        .padding(-Self.bleed)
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
                    path: capsule(at: x, half: 5.4 + 3 * near + 3 * CGFloat(light), width: 2, in: rect),
                    color: palette.color(along: along, light: light), light: light
                ))
            } else {
                unlit.addPath(capsule(at: x, half: 4.6 + 2.4 * near, width: 2, in: rect))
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

        let arriving = motion.light(at: shown), half = 11 + 1.6 * CGFloat(arriving)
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
        let thickness: CGFloat = 13, shown = motion.shown, arriving = motion.light(at: shown)
        let track = CGRect(x: rect.minX, y: rect.midY - thickness / 2, width: rect.width, height: thickness)
        context.fill(Path(roundedRect: track, cornerRadius: thickness / 2), with: .color(V6Palette.paper.opacity(0.15)))
        guard shown > 0.002 else { return }
        let fill = PlushFill(level: shown, squish: CGFloat(arriving) * 0.7, thickness: thickness).path(in: rect)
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
                let x = rect.minX + rect.width * CGFloat(light), tail: CGFloat = 58, front: CGFloat = 12
                layer.fill(
                    Path(CGRect(x: x - tail, y: rect.minY - bleed, width: tail + front, height: rect.height + bleed * 2)),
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

/// The round mark it leads with. A bolt strikes and sends two rings out; a
/// check draws itself.
private struct AlertMark: View {
    let kind: SystemAlert.Kind
    let tint: Color
    let time: Double
    let size: CGFloat

    private var symbol: String { kind.symbol }

    var body: some View {
        let grown = AlertMotion.spring(time, from: 0.02, response: 0.42, damping: 0.52)
        let flash = kind == .charging ? max(0, 1 - max(0, time - 0.12) / 0.45) * (time > 0.12 ? 1 : 0) : 0
        ZStack {
            if kind == .charging {
                ForEach(0..<2, id: \.self) { ring in
                    let out = AlertMotion.ease(time, from: 0.14 + 0.2 * Double(ring), over: 1)
                    if out > 0, out < 1 {
                        Circle().stroke(tint.opacity(0.6 * (1 - out)), lineWidth: 1.6 - out)
                            .frame(width: size + 26 * out, height: size + 26 * out)
                    }
                }
            }
            ZStack {
                Circle().fill(tint)
                Circle().fill(.white.opacity(0.75 * flash))
                if kind == .charged {
                    CheckStroke()
                        .trim(from: 0, to: AlertMotion.ease(time, from: 0.16, over: 0.34))
                        .stroke(V6Palette.ink.opacity(0.86), style: StrokeStyle(lineWidth: size * 0.1, lineCap: .round, lineJoin: .round))
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: size * (kind == .lowBattery ? 0.4 : 0.48), weight: .bold))
                        .foregroundStyle(V6Palette.ink.opacity(0.86))
                        .scaleEffect(1 + 0.3 * flash)
                }
            }
            .frame(width: size, height: size)
            .scaleEffect(max(0.01, 0.4 + 0.6 * grown))
        }
        .frame(width: size, height: size)
    }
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
