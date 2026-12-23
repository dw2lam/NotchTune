import SwiftUI

/// The What's New walkthrough in the open notch (`IslandSurface.whatsNew`):
/// one card per new thing, with a small picture of it, a line or two, and
/// a way there. Page dots, Back / Next, Done, and a close button. Drawn
/// like the notch's other cards (the notice toast, completion toasts).
struct WhatsNewCardView: View {
    let entry: WhatsNewEntry
    let pageIndex: Int
    var onBack: () -> Void = {}
    var onNext: () -> Void = {}
    var onClose: () -> Void = {}
    var onSelectPage: (Int) -> Void = { _ in }
    var onAction: (WhatsNewPage.Action) -> Void = { _ in }
    /// Off only in tests, to measure whether the content fits `height`.
    var holdsCardHeight = true

    /// The card's own height; the panel adds `bottomInset` under it.
    static let height: CGFloat = 200
    static let bottomInset: CGFloat = 8
    static let visualSize = CGSize(width: 172, height: 112)

    private var page: WhatsNewPage? {
        entry.pages.indices.contains(pageIndex) ? entry.pages[pageIndex] : entry.pages.first
    }

    private var isLastPage: Bool { pageIndex >= entry.pages.count - 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .frame(height: 20)

            if let page {
                pageContent(page)
                    .id(page.id)
                    .transition(.opacity.combined(with: .offset(x: 6)))
                    .padding(.top, 10)
            }

            Spacer(minLength: 0)

            footer
                .frame(height: 24)
        }
        .padding(.horizontal, 14)
        .padding(.top, 11)
        .padding(.bottom, 12)
        .frame(height: holdsCardHeight ? Self.height : nil)
        .background {
            RoundedRectangle(cornerRadius: IslandRadius.card, style: .continuous)
                .fill(.white.opacity(0.055))
                .overlay {
                    RoundedRectangle(cornerRadius: IslandRadius.card, style: .continuous)
                        .strokeBorder(.white.opacity(0.08), lineWidth: 0.75)
                }
        }
        .animation(.smooth(duration: 0.28), value: pageIndex)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("What's New in NotchTune \(entry.version)")
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "sparkles")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(IslandDesignPalette.Status.running)
                .accessibilityHidden(true)
            Text("What's New")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(V6Palette.paper.opacity(0.86))
            Text(entry.version)
                .font(.system(size: 10.5, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(V6Palette.paper.opacity(0.38))

            Spacer(minLength: 8)

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(ToastIconButtonStyle())
            .help("Close")
            .accessibilityLabel("Close What's New")
        }
    }

    // MARK: Page

    private func pageContent(_ page: WhatsNewPage) -> some View {
        HStack(alignment: .center, spacing: 14) {
            WhatsNewVisual(visual: page.visual)
                .frame(width: Self.visualSize.width, height: Self.visualSize.height)
                .background {
                    RoundedRectangle(cornerRadius: IslandRadius.inner, style: .continuous)
                        .fill(.black.opacity(0.32))
                        .overlay {
                            RoundedRectangle(cornerRadius: IslandRadius.inner, style: .continuous)
                                .strokeBorder(.white.opacity(0.06), lineWidth: 0.75)
                        }
                }
                .clipShape(RoundedRectangle(cornerRadius: IslandRadius.inner, style: .continuous))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 5) {
                Text(page.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(V6Palette.paper.opacity(0.95))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Text(page.body)
                    .font(.system(size: 11.5))
                    .foregroundStyle(V6Palette.paper.opacity(0.62))
                    .lineSpacing(1.5)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                if let button = page.button {
                    Button {
                        onAction(button.action)
                    } label: {
                        HStack(spacing: 4) {
                            Text(button.title)
                            Image(systemName: "arrow.right")
                                .font(.system(size: 8.5, weight: .bold))
                        }
                    }
                    .buttonStyle(ToastButtonStyle(kind: .secondary, haptic: .jump))
                    .padding(.top, 5)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                ForEach(entry.pages.indices, id: \.self) { index in
                    Button {
                        onSelectPage(index)
                    } label: {
                        Capsule()
                            .fill(V6Palette.paper.opacity(index == pageIndex ? 0.86 : 0.22))
                            .frame(width: index == pageIndex ? 14 : 6, height: 6)
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(NotchPlainButtonStyle())
                    .accessibilityLabel("Page \(index + 1) of \(entry.pages.count)")
                    .accessibilityAddTraits(index == pageIndex ? [.isButton, .isSelected] : .isButton)
                }
            }

            Spacer(minLength: 8)

            if pageIndex > 0 {
                Button("Back", action: onBack)
                    .buttonStyle(ToastButtonStyle(kind: .secondary, haptic: .tabs))
                    .transition(.opacity)
            }

            Button(isLastPage ? "Done" : "Next", action: onNext)
                .buttonStyle(ToastButtonStyle(kind: .primary, haptic: isLastPage ? .confirm : .tabs))
        }
    }
}

// MARK: - Visuals

/// A card's picture: small, quiet mocks of the feature in the notch's own
/// look, or one symbol on a soft disc.
private struct WhatsNewVisual: View {
    let visual: WhatsNewPage.Visual

    var body: some View {
        switch visual {
        case .vitals: VitalsMock()
        case .tabs: TabsMock()
        case .fans: FansMock()
        case .dotStudio: DotStudioIcon(url: DotStudioIcon.app).frame(width: 84, height: 84)
        case .dials: DialsMock()
        case .glassTabs: GlassTabsMock()
        case let .symbol(name, tint): SymbolMock(systemName: name, tint: tint.color)
        }
    }
}

extension WhatsNewPage.Tint {
    var color: Color {
        switch self {
        case .running: IslandDesignPalette.Status.running
        case .completed: IslandDesignPalette.Status.completed
        case .attention: IslandDesignPalette.Status.waitingForApproval
        case .answer: IslandDesignPalette.Status.waitingForAnswer
        }
    }
}

private enum MockStyle {
    static let tileFill = Color.white.opacity(0.07)
    static let label = Font.system(size: 7.5, weight: .semibold)
    static let value = Font.system(size: 11, weight: .semibold, design: .rounded)
    static let detail = Font.system(size: 7.5, weight: .medium)
}

/// CPU and GPU (usage with temperature) over memory's split bar, as the
/// Vitals tab draws them.
private struct VitalsMock: View {
    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 5) {
                gaugeTile("CPU", percent: 31, celsius: 58, seed: 1)
                gaugeTile("GPU", percent: 18, celsius: 52, seed: 2)
            }
            memoryTile
        }
        .padding(8)
    }

    private func gaugeTile(_ label: String, percent: Int, celsius: Int, seed: Double) -> some View {
        let tint = IslandDesignPalette.Usage.tint(for: Double(percent))
        return VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(MockStyle.label)
                .foregroundStyle(V6Palette.paper.opacity(0.5))
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text("\(percent)%")
                    .font(MockStyle.value)
                    .foregroundStyle(V6Palette.paper.opacity(0.92))
                Text("\(celsius)°")
                    .font(MockStyle.detail)
                    .foregroundStyle(V6Palette.paper.opacity(0.45))
            }
            WhatsNewSparkline(seed: seed)
                .stroke(tint, style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
                .frame(height: 12)
        }
        .monospacedDigit()
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MockStyle.tileFill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private var memoryTile: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text("MEMORY")
                    .font(MockStyle.label)
                    .foregroundStyle(V6Palette.paper.opacity(0.5))
                Spacer(minLength: 4)
                Text("12 of 24 GB")
                    .font(MockStyle.detail)
                    .monospacedDigit()
                    .foregroundStyle(V6Palette.paper.opacity(0.6))
            }
            GeometryReader { proxy in
                let width = proxy.size.width
                HStack(spacing: 1) {
                    Capsule().fill(IslandDesignPalette.Status.running).frame(width: width * 0.3)
                    Capsule().fill(IslandDesignPalette.Status.waitingAggregate).frame(width: width * 0.12)
                    Capsule().fill(IslandDesignPalette.Status.waitingForApproval.opacity(0.8)).frame(width: width * 0.08)
                    Capsule().fill(.white.opacity(0.1))
                }
            }
            .frame(height: 5)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MockStyle.tileFill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

/// A fixed little load line (no live data in a picture).
private struct WhatsNewSparkline: Shape {
    let seed: Double

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let count = 14
        for index in 0..<count {
            let t = Double(index) / Double(count - 1)
            let wave = 0.5 + 0.3 * sin(t * 7 + seed * 2) + 0.15 * sin(t * 17 + seed)
            let point = CGPoint(x: rect.minX + rect.width * t, y: rect.maxY - rect.height * min(1, max(0, wave)))
            if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }
}

/// The brightness dial over a timer's, both turning up as the card appears.
private struct DialsMock: View {
    @State private var isUp = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isUp = isUp || reduceMotion
        VStack(spacing: 8) {
            LevelDial(level: isUp ? 0.75 : 0.3, tint: Color(red: 1, green: 213 / 255, blue: 138 / 255))
                .frame(width: 160, height: 34)
                .scaleEffect(0.86)
            TimerDial(value: isUp ? 1500 : 600, scale: .minutes, isCompact: true)
                .frame(width: 130, height: 34)
        }
        .animation(.spring(response: 1.1, dampingFraction: 0.72).delay(0.25), value: self.isUp)
        .onAppear { self.isUp = true }
    }
}

/// A tab bar with its selected tab lifted, carried over and set down.
private struct GlassTabsMock: View {
    private static let tabs: [IslandTab] = [.agents, .music, .system, .shelf]
    private static let cell = CGSize(width: 32, height: 26)

    @State private var step = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isLifted = step == 1 || step == 2, index = reduceMotion || step >= 2 ? 2 : 0
        HStack(spacing: 0) {
            ForEach(Array(Self.tabs.enumerated()), id: \.offset) { offset, tab in
                Image(systemName: tab.systemImage)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(V6Palette.paper.opacity(offset == index ? 0.95 : 0.6))
                    .scaleEffect(offset == index && isLifted ? 1.15 : 1)
                    .frame(width: Self.cell.width, height: Self.cell.height)
            }
        }
        .background(alignment: .leading) {
            Capsule()
                .fill(.white.opacity(isLifted ? 0.1 : 0.16))
                .overlay {
                    Capsule().strokeBorder(
                        LinearGradient(colors: [.white.opacity(0.7), .white.opacity(0.12), .white.opacity(0.4)], startPoint: .top, endPoint: .bottom),
                        lineWidth: 0.75
                    )
                    .opacity(isLifted ? 1 : 0)
                }
                .shadow(color: .black.opacity(isLifted ? 0.5 : 0), radius: 5, y: 3)
                .padding(isLifted ? -4 : 0)
                .frame(width: Self.cell.width, height: Self.cell.height)
                .offset(x: CGFloat(index) * Self.cell.width)
        }
        .padding(3)
        .background(.white.opacity(0.06), in: Capsule())
        .task {
            guard !reduceMotion else { return }
            for (wait, next) in [(500, 1), (260, 2), (620, 3)] {
                try? await Task.sleep(for: .milliseconds(wait))
                guard !Task.isCancelled else { return }
                withAnimation(.spring(response: 0.42, dampingFraction: 0.74)) { step = next }
            }
        }
    }
}

/// The notch's tab bar mid-edit: one tab lifted to move, one turned off.
private struct TabsMock: View {
    private let tabs: [IslandTab] = [.agents, .music, .system, .mirror]

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 4) {
                ForEach(tabs, id: \.self) { tab in
                    chip(tab)
                }
            }
            .padding(3)
            .background(Color.white.opacity(0.05), in: Capsule())

            HStack(spacing: 4) {
                Image(systemName: "hand.point.up.left")
                    .font(.system(size: 8.5, weight: .semibold))
                Text("Hold to rearrange or hide")
                    .font(.system(size: 8.5, weight: .medium))
            }
            .foregroundStyle(V6Palette.paper.opacity(0.45))
        }
    }

    private func chip(_ tab: IslandTab) -> some View {
        let isLifted = tab == .music
        let isHidden = tab == .mirror
        let isSelected = tab == .system
        return Image(systemName: tab.systemImage)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(V6Palette.paper.opacity(isHidden ? 0.28 : (isSelected ? 0.95 : 0.66)))
            .frame(width: 32, height: 24)
            .background {
                if isSelected || isLifted {
                    Capsule().fill(.white.opacity(isLifted ? 0.2 : 0.14))
                } else if isHidden {
                    Capsule().strokeBorder(.white.opacity(0.18), style: StrokeStyle(lineWidth: 0.75, dash: [2.5, 2]))
                }
            }
            .overlay(alignment: .topLeading) {
                if isLifted {
                    Image(systemName: "minus.circle.fill")
                        .font(.system(size: 9, weight: .bold))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(V6Palette.ink, V6Palette.paper.opacity(0.85))
                        .offset(x: -3, y: -3)
                }
            }
            .overlay(alignment: .topTrailing) {
                if isHidden {
                    Image(systemName: "eye.slash.fill")
                        .font(.system(size: 7, weight: .bold))
                        .foregroundStyle(V6Palette.paper.opacity(0.5))
                        .offset(x: 2, y: -3)
                }
            }
            .rotationEffect(.degrees(isLifted ? -5 : 0))
            .offset(y: isLifted ? -4 : 0)
            .shadow(color: .black.opacity(isLifted ? 0.5 : 0), radius: 4, y: 3)
    }
}

/// A fan row with its mode picker over a custom curve.
private struct FansMock: View {
    private let modes = ["Auto", "Max", "Boost", "Curve"]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: "fan")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(IslandDesignPalette.Status.running)
                Text("4,380 rpm")
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(V6Palette.paper.opacity(0.9))
                Spacer(minLength: 4)
                Text("58°")
                    .font(MockStyle.detail)
                    .foregroundStyle(V6Palette.paper.opacity(0.5))
            }
            .monospacedDigit()

            HStack(spacing: 2) {
                ForEach(modes, id: \.self) { mode in
                    Text(mode)
                        .font(.system(size: 7.5, weight: .semibold))
                        .foregroundStyle(V6Palette.paper.opacity(mode == "Curve" ? 0.95 : 0.55))
                        .frame(maxWidth: .infinity)
                        .frame(height: 15)
                        .background {
                            if mode == "Curve" {
                                Capsule().fill(.white.opacity(0.16))
                            }
                        }
                }
            }
            .padding(2)
            .background(Color.white.opacity(0.05), in: Capsule())

            FanCurveMock()
                .frame(height: 34)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
    }
}

/// Temperature → speed: a few points on a faint grid.
private struct FanCurveMock: View {
    private let points: [CGPoint] = [
        CGPoint(x: 0, y: 0.12), CGPoint(x: 0.35, y: 0.2), CGPoint(x: 0.62, y: 0.48), CGPoint(x: 0.82, y: 0.82), CGPoint(x: 1, y: 0.92),
    ]

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let mapped = points.map { CGPoint(x: $0.x * size.width, y: size.height * (1 - $0.y)) }
            ZStack {
                Path { path in
                    for row in 1..<3 {
                        let y = size.height * CGFloat(row) / 3
                        path.move(to: CGPoint(x: 0, y: y))
                        path.addLine(to: CGPoint(x: size.width, y: y))
                    }
                }
                .stroke(.white.opacity(0.06), lineWidth: 0.5)

                Path { path in
                    path.addLines(mapped)
                }
                .stroke(IslandDesignPalette.Status.running, style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))

                ForEach(mapped.indices.dropFirst().dropLast(), id: \.self) { index in
                    Circle()
                        .fill(V6Palette.paper)
                        .frame(width: 4, height: 4)
                        .position(mapped[index])
                }
            }
        }
    }
}

/// One symbol on a soft disc of its colour.
private struct SymbolMock: View {
    let systemName: String
    let tint: Color

    var body: some View {
        ZStack {
            Circle()
                .fill(tint.opacity(0.1))
                .frame(width: 76, height: 76)
            Circle()
                .fill(tint.opacity(0.16))
                .frame(width: 52, height: 52)
            Image(systemName: systemName)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(tint)
        }
    }
}
