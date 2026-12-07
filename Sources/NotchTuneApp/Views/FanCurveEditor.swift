import SwiftUI

/// A small temperature × speed chart with draggable points. Speeds are
/// levels (0 = the fan's minimum, 1 = its maximum) shown in rpm when the
/// range is known. Edits show live while dragging and are committed when
/// the drag ends.
struct FanCurveEditor: View {
    var curve: FanCurve
    var minRPM: Double?
    var maxRPM: Double?
    var currentCelsius: Double?
    var lang: LanguageManager = .shared
    var onCommit: (FanCurve) -> Void

    @State private var livePoints: [FanCurvePoint]?
    @State private var selected: Int?

    static let chartHeight: CGFloat = 176
    private static let leadingAxis: CGFloat = 52
    private static let bottomAxis: CGFloat = 20
    private static let handle: CGFloat = 12

    private var points: [FanCurvePoint] {
        (livePoints ?? curve.points).sorted { $0.celsius < $1.celsius }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            GeometryReader { geometry in
                let plot = CGRect(
                    x: Self.leadingAxis,
                    y: Self.handle / 2,
                    width: max(1, geometry.size.width - Self.leadingAxis - Self.handle / 2),
                    height: max(1, geometry.size.height - Self.bottomAxis - Self.handle / 2)
                )
                ZStack(alignment: .topLeading) {
                    grid(plot)
                    curveLine(plot)
                    ForEach(Array(points.enumerated()), id: \.offset) { index, point in
                        handle(index: index, point: point, plot: plot)
                    }
                }
                .contentShape(Rectangle())
            }
            .frame(height: Self.chartHeight)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(lang.t("settings.fans.curve.accessibility"))
            .accessibilityValue(points.map { "\(Int($0.celsius))°C \(speedText($0.level))" }.joined(separator: ", "))

            HStack(spacing: 8) {
                Button(lang.t("settings.fans.curve.addPoint")) { addPoint() }
                    .disabled(points.count >= FanCurve.maxPoints)
                Button(lang.t("settings.fans.curve.removePoint")) { removePoint() }
                    .disabled(points.count <= FanCurve.minPoints)
                Spacer(minLength: 8)
                Text(readout)
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    // MARK: Drawing

    private func x(_ celsius: Double, _ plot: CGRect) -> CGFloat {
        let range = FanCurve.temperatureRange
        return plot.minX + plot.width * CGFloat((celsius - range.lowerBound) / (range.upperBound - range.lowerBound))
    }

    private func y(_ level: Double, _ plot: CGRect) -> CGFloat {
        plot.minY + plot.height * CGFloat(1 - level)
    }

    private func grid(_ plot: CGRect) -> some View {
        Canvas { context, _ in
            let faint = GraphicsContext.Shading.color(SettingsTheme.paper.opacity(0.08))
            for celsius in stride(from: 30.0, through: 100.0, by: 10.0) {
                var line = Path()
                line.move(to: CGPoint(x: x(celsius, plot), y: plot.minY))
                line.addLine(to: CGPoint(x: x(celsius, plot), y: plot.maxY))
                context.stroke(line, with: faint, lineWidth: 0.5)
                context.draw(
                    Text("\(Int(celsius))°").font(.system(size: 10).monospacedDigit()).foregroundColor(SettingsTheme.paper.opacity(0.45)),
                    at: CGPoint(x: x(celsius, plot), y: plot.maxY + 11)
                )
            }
            // The fan's floor and ceiling: dashed, labelled in rpm.
            for (level, title) in [(0.0, minRPM), (1.0, maxRPM)] {
                var line = Path()
                line.move(to: CGPoint(x: plot.minX, y: y(level, plot)))
                line.addLine(to: CGPoint(x: plot.maxX, y: y(level, plot)))
                context.stroke(line, with: .color(SettingsTheme.paper.opacity(0.28)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                let text = title.map { rpmText($0) } ?? (level == 0 ? "min" : "max")
                context.draw(
                    Text(text).font(.system(size: 10, weight: .medium).monospacedDigit()).foregroundColor(SettingsTheme.paper.opacity(0.55)),
                    at: CGPoint(x: plot.minX - 6, y: y(level, plot)),
                    anchor: .trailing
                )
            }
            for level in [0.25, 0.5, 0.75] {
                var line = Path()
                line.move(to: CGPoint(x: plot.minX, y: y(level, plot)))
                line.addLine(to: CGPoint(x: plot.maxX, y: y(level, plot)))
                context.stroke(line, with: faint, lineWidth: 0.5)
            }
            // Where the CPU is now.
            if let currentCelsius, FanCurve.temperatureRange.contains(currentCelsius) {
                var line = Path()
                line.move(to: CGPoint(x: x(currentCelsius, plot), y: plot.minY))
                line.addLine(to: CGPoint(x: x(currentCelsius, plot), y: plot.maxY))
                context.stroke(line, with: .color(SettingsTheme.caution.opacity(0.7)), lineWidth: 1)
            }
        }
        .allowsHitTesting(false)
    }

    private func curveLine(_ plot: CGRect) -> some View {
        Canvas { context, _ in
            let sorted = points
            guard let first = sorted.first, let last = sorted.last else { return }
            var path = Path()
            path.move(to: CGPoint(x: plot.minX, y: y(first.level, plot)))
            for point in sorted {
                path.addLine(to: CGPoint(x: x(point.celsius, plot), y: y(point.level, plot)))
            }
            path.addLine(to: CGPoint(x: plot.maxX, y: y(last.level, plot)))
            var fill = path
            fill.addLine(to: CGPoint(x: plot.maxX, y: plot.maxY))
            fill.addLine(to: CGPoint(x: plot.minX, y: plot.maxY))
            fill.closeSubpath()
            context.fill(fill, with: .linearGradient(
                Gradient(colors: [SettingsTheme.accent.opacity(0.22), SettingsTheme.accent.opacity(0.02)]),
                startPoint: CGPoint(x: 0, y: plot.minY),
                endPoint: CGPoint(x: 0, y: plot.maxY)
            ))
            context.stroke(path, with: .color(SettingsTheme.accent), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            if let currentCelsius, FanCurve.temperatureRange.contains(currentCelsius) {
                let level = FanCurve(sorted).level(at: currentCelsius)
                let dot = CGRect(x: x(currentCelsius, plot) - 4, y: y(level, plot) - 4, width: 8, height: 8)
                context.fill(Path(ellipseIn: dot), with: .color(SettingsTheme.caution))
            }
        }
        .allowsHitTesting(false)
    }

    private func handle(index: Int, point: FanCurvePoint, plot: CGRect) -> some View {
        let isSelected = selected == index
        return Circle()
            .fill(isSelected ? SettingsTheme.accent : SettingsTheme.paper)
            .overlay(Circle().strokeBorder(SettingsTheme.accent, lineWidth: 2))
            .frame(width: Self.handle, height: Self.handle)
            .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
            .frame(width: 28, height: 28)
            .contentShape(Circle())
            .position(x: x(point.celsius, plot), y: y(point.level, plot))
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        selected = index
                        move(index, to: value.location, plot: plot)
                    }
                    .onEnded { _ in
                        commit()
                    }
            )
            .help("\(Int(point.celsius))°C → \(speedText(point.level))")
    }

    // MARK: Editing

    private func move(_ index: Int, to location: CGPoint, plot: CGRect) {
        var edited = points
        guard edited.indices.contains(index) else { return }
        let range = FanCurve.temperatureRange
        let rawCelsius = range.lowerBound + Double((location.x - plot.minX) / plot.width) * (range.upperBound - range.lowerBound)
        // Between its neighbours, so the points keep their order.
        let lower = index > 0 ? edited[index - 1].celsius + FanCurve.minimumSpacing : range.lowerBound
        let upper = index < edited.count - 1 ? edited[index + 1].celsius - FanCurve.minimumSpacing : range.upperBound
        let celsius = min(upper, max(lower, rawCelsius.rounded()))
        let level = FanCurve.clampLevel(1 - Double((location.y - plot.minY) / plot.height))
        edited[index] = FanCurvePoint(celsius, (level * 100).rounded() / 100)
        livePoints = edited
    }

    private func commit() {
        guard let livePoints else { return }
        onCommit(FanCurve(livePoints).normalized())
        self.livePoints = nil
    }

    /// A new point in the middle of the widest gap, on the curve.
    private func addPoint() {
        let sorted = points
        guard sorted.count < FanCurve.maxPoints, sorted.count >= 2 else { return }
        let gaps = zip(sorted, sorted.dropFirst()).enumerated().map { ($0.offset, $0.element.1.celsius - $0.element.0.celsius) }
        guard let widest = gaps.max(by: { $0.1 < $1.1 }), widest.1 >= 2 * FanCurve.minimumSpacing else { return }
        let celsius = (sorted[widest.0].celsius + sorted[widest.0 + 1].celsius) / 2
        let point = FanCurvePoint(celsius.rounded(), FanCurve(sorted).level(at: celsius))
        var edited = sorted
        edited.insert(point, at: widest.0 + 1)
        selected = widest.0 + 1
        onCommit(FanCurve(edited).normalized())
    }

    private func removePoint() {
        var edited = points
        guard edited.count > FanCurve.minPoints else { return }
        let index = selected.flatMap { edited.indices.contains($0) ? $0 : nil } ?? edited.count / 2
        edited.remove(at: index)
        selected = nil
        onCommit(FanCurve(edited))
    }

    // MARK: Text

    private var readout: String {
        guard let selected, points.indices.contains(selected) else {
            return lang.t("settings.fans.curve.hint")
        }
        let point = points[selected]
        return "\(Int(point.celsius))°C → \(speedText(point.level))"
    }

    private func speedText(_ level: Double) -> String {
        if let minRPM, let maxRPM, maxRPM > minRPM {
            return rpmText(FanLevel.rpm(level, minRPM: minRPM, maxRPM: maxRPM))
        }
        return SystemMetricsFormat.percent(level)
    }

    private func rpmText(_ rpm: Double) -> String {
        SystemMetricsFormat.rpm((rpm / 10).rounded() * 10)
    }
}
