import SwiftUI

/// How the charger, and a battery that's full, come out of the notch.
struct ChargingStyle: Equatable, Sendable {
    enum Look: String, CaseIterable, Sendable {
        /// The meter every other alert has, in the look the levels have.
        case meter
        /// Flat: "Charging" gives way to when it'll be full.
        case oneLine
        /// The word and the wattage, with the level and the time below.
        case twoLines
    }

    /// Soft green light from behind the notch, all around its edge.
    enum Glow: String, CaseIterable, Sendable {
        case none, faint, soft, strong

        var title: String { rawValue.capitalized }

        var strength: Double {
            switch self {
            case .none: 0
            case .faint: 0.45
            case .soft: 0.8
            case .strong: 1.15
            }
        }
    }

    var look = Look.meter
    /// Not for the meter, which has a glow of its own.
    var glow = Glow.soft

    private static let lookKey = "island.chargingLook", glowKey = "island.chargingGlow"

    static func saved(in defaults: UserDefaults = .standard) -> ChargingStyle {
        ChargingStyle(
            look: defaults.string(forKey: lookKey).flatMap(Look.init) ?? .meter, glow: defaults.string(forKey: glowKey).flatMap(Glow.init) ?? .soft
        )
    }

    func save(in defaults: UserDefaults = .standard) {
        defaults.set(look.rawValue, forKey: Self.lookKey)
        defaults.set(glow.rawValue, forKey: Self.glowKey)
    }
}

extension SystemAlert {
    /// Only these have a look of their own to pick.
    var isAboutCharging: Bool { kind == .charging || kind == .charged }

    /// The same in as few words as fit beside the cutout: what it is, and
    /// then what comes of it.
    var brief: (first: String, second: String?) {
        guard kind == .charging else { return (title, detail) }
        guard isFlowing else { return ("Plugged in", (level ?? 0) >= 1 ? "Battery full" : "Not charging") }
        // It takes macOS a moment to call it charging.
        let first = title.hasSuffix("charging") || title == "Charging" ? title : "Charging"
        return (first, detail?.replacingOccurrences(of: "about ", with: "") ?? note.map { "\($0) full" })
    }
}

private extension SystemAlert {
    /// Under that, on a line of its own: not the same again.
    var below: (first: String, second: String?) { isFlowing ? words : (brief.second ?? title, nil) }
}

/// The charger without a meter: a bolt and a word to the left of the cutout,
/// the wattage to its right. On a screen without one they're closer together.
struct ChargeRow: View {
    let alert: SystemAlert
    let look: ChargingStyle.Look
    var layout = PopupLayout.row
    /// Seconds since it came out, for a picture; nil plays it.
    var time: Double?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let inset: CGFloat = 14
    private static let sign: CGFloat = 13, signGap: CGFloat = 6
    private static let font = NSFont.systemFont(ofSize: 13, weight: .semibold)

    /// The sign's side and the figure's.
    @MainActor
    private static func sides(of alert: SystemAlert, _ look: ChargingStyle.Look) -> (sign: CGFloat, figure: CGFloat) {
        // As wide as the longest of its words may get: it doesn't change size
        // with what it says.
        var longest = ["Fast charging", "Slow charging", alert.brief.first]
        if look == .oneLine { longest += ["Full in 0h 00m", alert.brief.second ?? ""] }
        let words = longest.map { IslandLiveActivity.textWidth($0, font: font) }.max() ?? 0
        let figure = alert.figure.map {
            IslandLiveActivity.textWidth("\($0.value)", font: .monospacedDigitSystemFont(ofSize: 14.5, weight: .semibold))
                + IslandLiveActivity.textWidth($0.unit, font: .systemFont(ofSize: 10.5, weight: .semibold))
        } ?? 0
        return (ceil(inset + sign + signGap + words + 4), ceil(inset + max(figure, 40) + 4))
    }

    @MainActor
    static func size(for alert: SystemAlert, _ look: ChargingStyle.Look, in layout: PopupLayout) -> PopupSize {
        let sides = sides(of: alert, look), below: CGFloat = look == .twoLines ? 21 : 1
        return switch layout {
        // The cutout is in the middle. On one line it's only wider than the
        // notch, less a hair: nothing at all would be the notch at rest.
        case let .wings(cutout, _): PopupSize(width: cutout + max(sides.sign, sides.figure) * 2, height: below)
        case .row: PopupSize(width: sides.sign + 16 + sides.figure, height: look == .twoLines ? 50 : 32)
        }
    }

    var body: some View {
        let size = Self.size(for: alert, look, in: layout)
        if let time {
            row(size, at: time)
        } else if reduceMotion {
            row(size, at: AlertMotion.still)
        } else {
            Moving(until: alert.isFlowing ? nil : 3) { row(size, at: $0) }
        }
    }

    private func row(_ size: PopupSize, at time: Double) -> some View {
        let top: CGFloat = if case let .wings(_, top) = layout { top } else { look == .twoLines ? 29 : size.height }
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                ChargeSign(kind: alert.kind, light: ChargeMotion.light(at: time, alert), time: time)
                    .frame(width: Self.sign)
                words(at: time).padding(.leading, Self.signGap)
                Spacer(minLength: 0)
                if let figure = alert.figure {
                    let shown = Double(figure.value) * AlertMotion.ease(time, from: 0.15, over: 0.95)
                    PopupFigure(value: "\(Int(shown.rounded()))", unit: figure.unit, widest: "\(figure.value)")
                }
            }
            .padding(.horizontal, Self.inset)
            .frame(width: size.width, height: top)
            if look == .twoLines {
                let words = alert.below
                PopupWords(first: words.first, second: words.second)
                    .padding(.horizontal, 16)
                    .opacity(AlertMotion.ease(time, from: 0.3, over: 0.5))
            }
        }
        .frame(width: size.width, height: layout == .row ? size.height : size.height + top, alignment: .top)
        .animation(.smooth(duration: 0.35), value: alert.brief.first)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(alert.spoken)
    }

    /// The second fades in where the first was.
    @ViewBuilder
    private func words(at time: Double) -> some View {
        let brief = alert.brief, over = look == .oneLine && brief.second != nil ? ChargeMotion.turn(at: time) : 0
        ZStack(alignment: .leading) {
            word(brief.first).opacity(max(0, 1 - over * 2))
            if look == .oneLine, let second = brief.second { word(second).opacity(max(0, over * 2 - 1)) }
        }
    }

    private func word(_ text: String) -> some View {
        Text(text)
            .font(Font(Self.font))
            .monospacedDigit()
            .foregroundStyle(V6Palette.paper.opacity(0.96))
            .lineLimit(1)
            .fixedSize()
            .contentTransition(.opacity)
    }
}

enum ChargeMotion {
    /// The bolt breathes with the power coming in: more of it, quicker.
    static func breath(_ watts: Double?) -> Double { 2.6 - 1.4 * min(1, max(0, (watts ?? 60) / 140)) }

    /// 1 at its brightest.
    static func light(at time: Double, _ alert: SystemAlert) -> Double {
        guard alert.isFlowing, time > 1.6, time < AlertMotion.still else { return 1 }
        let wave = sin(.pi * (time - 1.6) / breath(alert.watts))
        return 1 - wave * wave
    }

    /// From the first words, once they've been read, to the second.
    static func turn(at time: Double) -> Double {
        let share = min(1, max(0, (time - 1.9) / 0.45))
        return share * share * (3 - 2 * share)
    }
}

private struct ChargeSign: View {
    let kind: SystemAlert.Kind
    let light: Double
    let time: Double

    var body: some View {
        let tint = AlertPalette(kind).color
        if kind == .charged {
            CheckStroke()
                .trim(from: 0, to: AlertMotion.ease(time, from: 0.16, over: 0.34))
                .stroke(tint, style: StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
                .frame(width: 26, height: 26)
        } else {
            Image(systemName: kind.symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint)
                .opacity(0.68 + 0.32 * light)
        }
    }
}

/// The light behind the notch: the notch's own shape, out of focus, and a
/// little more of it under the middle. There's no line to it.
struct ChargeHalo<Surface: Shape>: View {
    let shape: Surface
    let size: CGSize
    let strength: Double
    let alert: SystemAlert
    /// For a picture; nil plays it.
    var time: Double?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let time {
            light(ChargeMotion.light(at: time, alert))
        } else if reduceMotion || !alert.isFlowing {
            light(1)
        } else {
            Moving(until: nil, rate: 30) { light(ChargeMotion.light(at: $0, alert)) }
        }
    }

    private func light(_ breath: Double) -> some View {
        let palette = AlertPalette(.charging)
        return ZStack(alignment: .top) {
            shape.fill(palette.color).blur(radius: 15).opacity(min(1, 0.75 * strength))
            shape.fill(palette.color).blur(radius: 7).opacity(min(1, 0.45 * strength))
            Ellipse()
                .fill(palette.color(along: 1, light: 0.25))
                .frame(width: size.width * 0.66, height: 24)
                .blur(radius: 13)
                .opacity(min(1, 0.7 * strength))
                .offset(y: size.height - 12)
        }
        .opacity(0.78 + 0.22 * breath)
        .accessibilityHidden(true)
    }
}

/// Runs a view on the seconds since it appeared, and stops the clock when
/// there's nothing left to move.
struct Moving<Content: View>: View {
    /// Nil for one that moves for as long as it's there.
    let until: Double?
    var rate = 60.0
    @ViewBuilder let content: (Double) -> Content

    @State private var start = Date.now
    @State private var isOver = false

    var body: some View {
        if isOver {
            content(AlertMotion.still)
        } else {
            TimelineView(.animation(minimumInterval: 1 / rate)) { content(max(0, $0.date.timeIntervalSince(start))) }
                .onAppear { start = .now }
                .task {
                    guard let until else { return }
                    try? await Task.sleep(for: .seconds(until))
                    if !Task.isCancelled { isOver = true }
                }
        }
    }
}
