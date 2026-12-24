import AppKit
import SwiftUI

/// The DotStudio tab: what plays, on what, then every style, the lyrics and
/// the rest of what its menu bar icon used to hold.
struct DotStudioPanelView: View {
    var link: DotStudioLink
    /// The notch is open on this tab.
    var isLive: Bool
    var horizontalPadding: CGFloat = 16

    var body: some View {
        VStack(alignment: .leading, spacing: NotchCardMetrics.spacing) {
            if link.phase == .connected, let state = link.state {
                ForEach(state.notices ?? []) { DotStudioNoticeRow(link: link, notice: $0) }
                DotStudioHero(link: link, state: state)
                DotStudioShelf(link: link, state: state)
                if let lyrics = state.lyrics { DotStudioLyricsCard(link: link, lyrics: lyrics) }
                DotStudioFooter(link: link, state: state)
            } else {
                DotStudioAway(link: link)
            }
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.top, 2)
        .padding(.bottom, 8)
        .fixedSize(horizontal: false, vertical: true)
        .background {
            GeometryReader { geometry in
                Color.clear.preference(key: ToolHomeContentHeightKey.self, value: geometry.size.height)
            }
        }
        .environment(\.dotStudioIsLive, isLive)
        .onChange(of: isLive, initial: true) { _, live in
            if live { link.send(.refresh) }
        }
        .task(id: isLive) {
            // Once the notch has closed over them.
            guard !isLive, (try? await Task.sleep(for: .seconds(1))) != nil else { return }
            link.stills.putAway()
            // Pausing is in the same place every time.
            link.target = .wallpaper
        }
        .onAppear { link.stills.beginShowing() }
        .onDisappear { link.stills.endShowing() }
    }
}

private struct DotStudioIsLiveKey: EnvironmentKey {
    static let defaultValue = true
}

private extension EnvironmentValues {
    /// The pictures are put away while the notch is closed, and come back
    /// with it.
    var dotStudioIsLive: Bool {
        get { self[DotStudioIsLiveKey.self] }
        set { self[DotStudioIsLiveKey.self] = newValue }
    }
}

// MARK: - What plays

/// The chosen target's screen, big, with its name and its own controls.
private struct DotStudioHero: View {
    @Bindable var link: DotStudioLink
    let state: DotStudioState

    private var style: DotStudioState.Style? { state.style(state.shown(on: link.target)) }

    var body: some View {
        HStack(spacing: 16) {
            DotStudioScreen(link: link, style: style, target: link.target, isDim: isDim)
                .overlay {
                    if link.target == .wallpaper, state.wallpaper.isOn {
                        DotStudioScreenSwitch(isPaused: state.wallpaper.isPaused) { link.pauseOrResumeWallpaper() }
                    }
                }
                .frame(width: 248, height: 155)
            VStack(alignment: .leading, spacing: 0) {
                DotStudioSegments(
                    label: "What it plays on", options: DotStudioTarget.allCases, title: \.title, selection: $link.target,
                    needsLook: state.setup == .ready ? nil : .screensaver
                )
                Spacer(minLength: 10)
                Text(style?.name ?? "Nothing yet")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(V6Palette.paper)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity)
                Text(link.failure ?? state.caption(for: link.target))
                    .font(.system(size: 11.5))
                    .foregroundStyle(link.failure == nil ? V6Palette.paper.opacity(0.55) : IslandDesignPalette.Status.waitingAggregate)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 3)
                Spacer(minLength: 10)
                controls
            }
            .frame(maxWidth: .infinity, minHeight: 155, alignment: .leading)
        }
        .padding(12)
        .background { DotStudioGlow(link: link, style: style) }
        .animation(.smooth(duration: 0.25), value: link.target)
        .animation(.smooth(duration: 0.25), value: style?.id)
    }

    private var isDim: Bool {
        link.target == .wallpaper && (!state.wallpaper.isOn || state.wallpaper.isPaused)
    }

    @ViewBuilder
    private var controls: some View {
        switch link.target {
        case .screensaver:
            if state.setup != .ready {
                Button("Finish Setup") { link.send(.open(.setup)) }
                    .buttonStyle(DotStudioButtonStyle(isProminent: true))
                    .help("DotStudio shows how to make it this Mac's screensaver")
            } else {
                // Keeps the two sides the same height.
                Color.clear.frame(height: DotStudioButtonStyle.height)
            }
        case .wallpaper:
            HStack(spacing: 6) {
                if state.wallpaper.isOn {
                    let paused = state.wallpaper.isPaused
                    Button { link.pauseOrResumeWallpaper() } label: {
                        HStack(spacing: 5) {
                            Image(systemName: paused ? "play.fill" : "pause.fill")
                            Text(paused ? "Resume" : "Pause")
                        }
                    }
                    .buttonStyle(DotStudioButtonStyle(isProminent: true))
                    .accessibilityLabel(paused ? "Resume wallpaper" : "Pause wallpaper")
                    Button { link.send(.stopWallpaper) { $0.wallpaper.isOn = false } } label: { Image(systemName: "stop.fill") }
                        .buttonStyle(DotStudioButtonStyle(isRound: true))
                        .help("Stop the wallpaper")
                        .accessibilityLabel("Stop wallpaper")
                } else if let style {
                    Button("Turn On") { link.play(style.id, on: .wallpaper) }
                        .buttonStyle(DotStudioButtonStyle(isProminent: true))
                }
                let follows = state.wallpaper.isOn && state.wallpaper.follows
                DotStudioChip(title: "Same as Screensaver", isOn: follows) {
                    link.send(.followScreensaver(!follows)) {
                        $0.wallpaper.follows = !follows
                        if !follows {
                            $0.wallpaper.isOn = true
                            $0.wallpaper.isPaused = false
                            $0.wallpaper.style = $0.screensaver.now
                        }
                    }
                }
            }
        }
    }
}

extension DotStudioState {
    func shown(on target: DotStudioTarget) -> UUID? {
        target == .screensaver ? screensaver.now : wallpaper.style
    }

    /// Whether its tile is marked: it plays there now, or is one of those
    /// that take turns.
    func plays(_ style: UUID, on target: DotStudioTarget) -> Bool {
        switch target {
        case .screensaver: screensaver.now == style || screensaver.lineup.contains(style) || screensaver.night == style
        case .wallpaper: wallpaper.isOn && wallpaper.style == style
        }
    }

    /// One line on how it plays there.
    func caption(for target: DotStudioTarget) -> String {
        switch target {
        case .screensaver:
            if setup != .ready { return "DotStudio isn't this Mac's screensaver yet." }
            if let lines = Self.lines(screensaver.displays, in: self) { return lines }
            let others = screensaver.lineup.count
            if let night = style(screensaver.night), night.id != screensaver.now {
                return others > 1 ? "Takes turns with \(others - 1) more, then \(night.name) at night" : "\(night.name) at night"
            }
            return others > 1 ? "Takes turns with \(others - 1) more" : "Plays when your Mac is idle"
        case .wallpaper:
            guard wallpaper.isOn else { return "Off" }
            if let status = wallpaper.status { return status }
            if wallpaper.isPaused { return "Paused" }
            return Self.lines(wallpaper.displays, in: self) ?? "Playing on your desktop"
        }
    }

    /// "Studio Display: Tidewater" for each display with its own.
    private static func lines(_ displays: [DisplayStyle]?, in state: DotStudioState) -> String? {
        guard let displays, !displays.isEmpty else { return nil }
        return displays.map { "\($0.name): \(state.style($0.style)?.name ?? "nothing")" }.joined(separator: "\n")
    }
}

/// A little screen with the style on it. As a wallpaper it has a menu bar
/// and a Dock over it.
private struct DotStudioScreen: View {
    let link: DotStudioLink
    let style: DotStudioState.Style?
    let target: DotStudioTarget
    let isDim: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        DotStudioPicture(link: link, style: style, isLarge: true)
            .saturation(isDim ? 0.25 : 1)
            .opacity(isDim ? 0.5 : 1)
            .overlay { if target == .wallpaper { desktop } }
            .clipShape(shape)
            .overlay { shape.strokeBorder(.white.opacity(0.1), lineWidth: 0.75) }
            .accessibilityHidden(true)
    }

    private var desktop: some View {
        VStack(spacing: 0) {
            Rectangle().fill(.black.opacity(0.28)).frame(height: 7)
            Spacer(minLength: 0)
            HStack(spacing: 3) {
                ForEach(0..<7, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous).fill(.white.opacity(0.55)).frame(width: 9, height: 9)
                }
            }
            .padding(3.5)
            .background(RoundedRectangle(cornerRadius: 5.5, style: .continuous).fill(.black.opacity(0.3)))
            .padding(.bottom, 5)
        }
    }
}

/// The little screen is a button too: a click pauses what plays on it, or
/// carries on.
private struct DotStudioScreenSwitch: View {
    let isPaused: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Color.clear
                .overlay {
                    Image(systemName: isPaused ? "play.fill" : "pause.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(V6Palette.paper)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 48, height: 48)
                        .background(Circle().fill(.black.opacity(isHovered ? 0.62 : 0.5)))
                        .scaleEffect(isHovered ? 1.05 : 1)
                        .opacity(isPaused || isHovered ? 1 : 0)
                }
                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(NotchPlainButtonStyle())
        .onHover { isHovered = $0 }
        .animation(.smooth(duration: 0.18), value: isHovered)
        .animation(.smooth(duration: 0.18), value: isPaused)
        // The button beside it says the same.
        .accessibilityHidden(true)
    }
}

/// The card, lit faintly by what's on the screen.
private struct DotStudioGlow: View {
    let link: DotStudioLink
    let style: DotStudioState.Style?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        ZStack {
            shape.fill(V6Palette.paper.opacity(0.055))
            if let glow = style.flatMap({ link.stills.still($0.id).glow }) {
                Image(decorative: glow, scale: 1).resizable().interpolation(.high).opacity(0.22).transition(.opacity)
            }
        }
        .clipShape(shape)
        .overlay { shape.strokeBorder(V6Palette.paper.opacity(0.07), lineWidth: 0.5) }
        .accessibilityHidden(true)
    }
}

/// A style's still, filling its frame; a quiet field of dots until it's here.
private struct DotStudioPicture: View {
    let link: DotStudioLink
    let style: DotStudioState.Style?
    var isLarge = false

    @Environment(\.dotStudioIsLive) private var isLive

    var body: some View {
        let still = style.map { link.stills.still($0.id) }
        let image = isLarge ? (still?.large ?? still?.tile) : still?.tile
        Color.clear
            .overlay {
                if let image {
                    Image(decorative: image, scale: 2)
                        .resizable()
                        .interpolation(.medium)
                        .scaledToFill()
                        .transition(.opacity)
                } else {
                    DotStudioDots()
                }
            }
            .clipped()
            .animation(.easeOut(duration: 0.25), value: image == nil)
            .onChange(of: isLive ? style?.id : nil, initial: true) { _, id in
                if let id { link.stills.show(id) }
            }
    }
}

private struct DotStudioDots: View {
    var body: some View {
        Canvas { context, size in
            let step: CGFloat = 9
            for x in stride(from: step / 2, to: size.width, by: step) {
                for y in stride(from: step / 2, to: size.height, by: step) {
                    let dot = CGRect(x: x - 1, y: y - 1, width: 2, height: 2)
                    context.fill(Path(ellipseIn: dot), with: .color(.white.opacity(0.12)))
                }
            }
        }
        .background(Color.white.opacity(0.03))
    }
}

// MARK: - Every style

/// The styles in a row, scenes or looks: a click plays one on what's chosen
/// above.
private struct DotStudioShelf: View {
    let link: DotStudioLink
    let state: DotStudioState

    @State private var kind: Kind?
    @State private var position: UUID?
    @State private var isHovered = false

    enum Kind: String, CaseIterable, Identifiable {
        case scene, look
        var id: String { rawValue }
        var title: String { self == .scene ? "Scenes" : "Looks" }
    }

    /// Five and a little of the next, so it's clear there's more.
    static let tile = CGSize(width: 101, height: 63)
    private static let spacing: CGFloat = 10

    private var shownKind: Kind {
        if let kind { return kind }
        return state.style(state.shown(on: link.target))?.kind == .look ? .look : .scene
    }

    var body: some View {
        let kinds = Set(state.styles.map(\.kind))
        let all = kinds.count > 1 ? state.styles.filter { ($0.kind == .look) == (shownKind == .look) } : state.styles
        VStack(alignment: .leading, spacing: 8) {
            if kinds.count > 1 {
                DotStudioSegments(
                    label: "Styles", options: Kind.allCases, title: \.title,
                    selection: Binding(get: { shownKind }, set: { kind = $0 })
                )
            }
            row(all)
        }
        .padding(.top, 2)
    }

    private func row(_ styles: [DotStudioState.Style]) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: Self.spacing) {
                ForEach(styles) { style in
                    DotStudioTile(link: link, style: style, isOn: state.plays(style.id, on: link.target), target: link.target)
                        .id(style.id)
                }
            }
            .scrollTargetLayout()
            // The marked tile's ring and the lift under the pointer.
            .padding(.vertical, 4)
            .padding(.horizontal, 4)
        }
        .scrollIndicators(.never)
        .scrollPosition(id: $position, anchor: .leading)
        .frame(height: Self.tile.height + 30)
        .mask { edges }
        .overlay(alignment: .leading) { page(styles, by: -4, symbol: "chevron.left") }
        .overlay(alignment: .trailing) { page(styles, by: 4, symbol: "chevron.right") }
        .onHover { isHovered = $0 }
        .padding(.horizontal, -4)
        .onChange(of: shownKind, initial: true) {
            // Around what plays now, with one before it in view.
            let now = styles.firstIndex { state.plays($0.id, on: link.target) } ?? 0
            position = styles.indices.contains(now) ? styles[max(0, now - 1)].id : nil
        }
    }

    private var edges: some View {
        LinearGradient(
            stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.012),
                    .init(color: .black, location: 0.95), .init(color: .clear, location: 1)],
            startPoint: .leading, endPoint: .trailing
        )
    }

    /// A mouse without sideways scrolling gets there too.
    @ViewBuilder
    private func page(_ styles: [DotStudioState.Style], by step: Int, symbol: String) -> some View {
        let here = position.flatMap { id in styles.firstIndex { $0.id == id } } ?? 0
        let canGo = step < 0 ? here > 0 : here + 5 < styles.count
        if isHovered, canGo {
            Button {
                let next = min(max(here + step, 0), styles.count - 1)
                withAnimation(.smooth(duration: 0.35)) { position = styles[next].id }
            } label: {
                Image(systemName: symbol)
            }
            .buttonStyle(DotStudioButtonStyle(isRound: true, isSolid: true))
            .padding(.bottom, 22)
            .padding(.horizontal, 6)
            .accessibilityLabel(step < 0 ? "Earlier styles" : "More styles")
        }
    }
}

private struct DotStudioTile: View {
    let link: DotStudioLink
    let style: DotStudioState.Style
    let isOn: Bool
    let target: DotStudioTarget

    @State private var isHovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        Button { link.play(style.id, on: target) } label: {
            VStack(spacing: 5) {
                DotStudioPicture(link: link, style: style)
                    .frame(width: DotStudioShelf.tile.width, height: DotStudioShelf.tile.height)
                    .clipShape(shape)
                    .overlay { shape.strokeBorder(.white.opacity(0.1), lineWidth: 0.5) }
                    .overlay {
                        if isOn {
                            RoundedRectangle(cornerRadius: 13.5, style: .continuous)
                                .strokeBorder(V6Palette.paper.opacity(0.95), lineWidth: 2)
                                .padding(-3.5)
                        }
                    }
                Text(style.name)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(V6Palette.paper.opacity(isOn ? 1 : (isHovered ? 0.85 : 0.6)))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(width: DotStudioShelf.tile.width)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(DotStudioTileStyle(isHovered: isHovered))
        .onHover { isHovered = $0 }
        .animation(.spring(duration: 0.3, bounce: 0.3), value: isOn)
        .help(target == .screensaver ? "Play \(style.name) as the screensaver" : "Set \(style.name) as the wallpaper")
        .accessibilityLabel(style.name)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

private struct DotStudioTileStyle: ButtonStyle {
    let isHovered: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : (isHovered ? 1.03 : 1))
            .animation(.spring(duration: 0.28, bounce: 0.4), value: configuration.isPressed)
            .animation(.spring(duration: 0.28, bounce: 0.3), value: isHovered)
            .notchHapticOnPress(configuration.isPressed)
    }
}

// MARK: - Lyrics

private struct DotStudioLyricsCard: View {
    let link: DotStudioLink
    let lyrics: DotStudioState.Lyrics

    var body: some View {
        ToolCard("Lyrics", symbol: "quote.bubble") {
            HStack(spacing: 6) {
                sizeStepper
                styleMenu
                moreMenu
            }
        } content: {
            HStack(spacing: 6) {
                // Where they show…
                DotStudioChip(title: "Screensaver", isOn: lyrics.onScreensaver) {
                    change(.init(onScreensaver: !lyrics.onScreensaver)) { $0.onScreensaver.toggle() }
                }
                if lyrics.canLockScreen {
                    DotStudioChip(title: "Lock Screen", isOn: lyrics.onLockScreen) {
                        change(.init(onLockScreen: !lyrics.onLockScreen)) { $0.onLockScreen.toggle() }
                    }
                }
                DotStudioChip(title: "Desktop", isOn: lyrics.onDesktop) {
                    change(.init(onDesktop: !lyrics.onDesktop)) { $0.onDesktop.toggle() }
                }
                Spacer(minLength: 8)
                // …and how, once they're in a window of their own.
                DotStudioChip(title: "Over Windows", isOn: lyrics.overWindows) {
                    change(.init(overWindows: !lyrics.overWindows)) { $0.overWindows.toggle() }
                }
                .disabled(!lyrics.onDesktop)
                .help(lyrics.onDesktop ? "Float the lyrics over your windows" : "For lyrics on the desktop")
                DotStudioChip(title: "Keep Awake", isOn: lyrics.keepsAwake) {
                    change(.init(keepsAwake: !lyrics.keepsAwake)) { $0.keepsAwake.toggle() }
                }
                .disabled(!lyrics.hasWindow)
                .help(lyrics.hasWindow ? "The screen stays on while lyrics show" : "For lyrics on the desktop or the lock screen")
            }
        }
    }

    /// Smaller, how big, larger. A click on the figure is back to 100%.
    private var sizeStepper: some View {
        let percent = Int((lyrics.size * 100).rounded())
        return HStack(spacing: 0) {
            step("textformat.size.smaller", "Smaller lyrics", by: -lyrics.step, isOut: lyrics.size <= lyrics.minSize + 0.001)
            Button { change(.init(size: 1)) { $0.size = 1 } } label: {
                Text("\(percent)%").monospacedDigit().frame(width: 38, height: 22).contentShape(Rectangle())
            }
            .disabled(percent == 100)
            .help(percent == 100 ? "The lyrics' text size" : "Back to 100%")
            .accessibilityLabel("Text size")
            .accessibilityValue("\(percent)%")
            step("textformat.size.larger", "Larger lyrics", by: lyrics.step, isOut: lyrics.size >= lyrics.maxSize - 0.001)
        }
        .buttonStyle(NotchPlainButtonStyle())
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(V6Palette.paper.opacity(0.85))
        .background(Capsule().fill(V6Palette.paper.opacity(0.1)))
    }

    private func step(_ symbol: String, _ label: String, by step: Double, isOut: Bool) -> some View {
        Button { resize(by: step) } label: {
            Image(systemName: symbol).opacity(isOut ? 0.35 : 1).frame(width: 28, height: 22).contentShape(Rectangle())
        }
        .disabled(isOut)
        .help(label)
        .accessibilityLabel(label)
    }

    private func change(_ change: DotStudioLyricsChange, now: @escaping (inout DotStudioState.Lyrics) -> Void) {
        link.send(.lyrics(change)) { state in
            guard var lyrics = state.lyrics else { return }
            now(&lyrics)
            state.lyrics = lyrics
        }
    }

    private var styleName: String { lyrics.styles.first { $0.id == lyrics.style }?.name ?? "Style" }

    private var styleMenu: some View {
        Menu {
            let pinned = lyrics.styles.filter { $0.isPinned == true }
            if !pinned.isEmpty { Section("Pinned") { ForEach(pinned) { item($0) } } }
            ForEach(families, id: \.self) { family in
                Section(family) {
                    ForEach(lyrics.styles.filter { $0.isPinned != true && ($0.family ?? "") == family }) { item($0) }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(styleName)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .bold)).opacity(0.6)
            }
            .modifier(DotStudioMenuLabel())
        }
        .modifier(DotStudioMenuStyle())
        .help("How the lyrics look")
        .accessibilityLabel("Lyrics style")
        .accessibilityValue(styleName)
    }

    /// In the order DotStudio lists them.
    private var families: [String] {
        var seen: Set<String> = []
        return lyrics.styles.filter { $0.isPinned != true }.map { $0.family ?? "" }.filter { seen.insert($0).inserted }
    }

    private func item(_ style: DotStudioState.Lyrics.Style) -> some View {
        Toggle(style.name, isOn: Binding(
            get: { style.id == lyrics.style },
            set: { _ in change(.init(style: style.id)) { $0.style = style.id } }
        ))
    }

    private var moreMenu: some View {
        Menu {
            if let displays = lyrics.displays, !displays.isEmpty, lyrics.hasWindow {
                Section("Displays") {
                    ForEach(displays) { display in
                        Toggle(display.name, isOn: Binding(
                            get: { display.isOn },
                            set: { link.send(.lyricsDisplay(key: display.key, on: $0)) }
                        ))
                    }
                }
            }
            Button("Lyrics Settings…") { link.send(.open(.lyrics)) }
        } label: {
            Image(systemName: "ellipsis").modifier(DotStudioMenuLabel(isRound: true, height: 22))
        }
        .modifier(DotStudioMenuStyle())
        .help("More for the lyrics")
        .accessibilityLabel("More lyrics options")
    }

    private func resize(by step: Double) {
        let size = min(max(lyrics.size + step, lyrics.minSize), lyrics.maxSize)
        change(.init(size: size)) { $0.size = size }
    }
}

// MARK: - The rest of the menu

private struct DotStudioFooter: View {
    let link: DotStudioLink
    let state: DotStudioState

    var body: some View {
        HStack(spacing: 6) {
            Button("Open DotStudio") { link.send(.open(.main)) }
                .buttonStyle(DotStudioButtonStyle())
            Button("Settings…") { link.send(.open(.settings)) }
                .buttonStyle(DotStudioButtonStyle())
            Spacer(minLength: 8)
            if state.update?.isReady == true {
                Button("Restart to Update") { link.send(.update) }
                    .buttonStyle(DotStudioButtonStyle(isProminent: true))
                    .help("DotStudio has an update ready: it closes and opens again")
            }
            Menu {
                if let update = state.update, !update.isReady {
                    Button("Check for Updates…") { link.send(.update) }.disabled(!update.canCheck)
                    Divider()
                }
                Button("Quit DotStudio") { link.send(.quit) }
            } label: {
                Image(systemName: "ellipsis").modifier(DotStudioMenuLabel(isRound: true))
            }
            .modifier(DotStudioMenuStyle())
            .help("Updates and quitting")
            .accessibilityLabel("More")
        }
    }
}

/// A new display and the like, with DotStudio's own answers.
private struct DotStudioNoticeRow: View {
    let link: DotStudioLink
    let notice: DotStudioState.Notice

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(notice.text)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(V6Palette.paper.opacity(0.92))
                if let detail = notice.detail {
                    Text(detail).font(.system(size: 11)).foregroundStyle(V6Palette.paper.opacity(0.55))
                }
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            ForEach(notice.buttons ?? []) { button in
                Button(button.title) { link.send(.answer(notice: notice.id, button: button.id)) }
                    .buttonStyle(DotStudioButtonStyle(isProminent: button.id == notice.buttons?.first?.id))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(V6Palette.paper.opacity(0.055)))
    }
}

// MARK: - Not connected

/// Why there's nothing to control right now, and the one thing to do about it.
private struct DotStudioAway: View {
    let link: DotStudioLink

    var body: some View {
        VStack(spacing: 10) {
            DotStudioIcon(url: link.installed?.url).frame(width: 52, height: 52)
            VStack(spacing: 3) {
                Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(V6Palette.paper.opacity(0.95))
                if let detail {
                    Text(detail).font(.system(size: 11.5)).foregroundStyle(V6Palette.paper.opacity(0.55))
                        .multilineTextAlignment(.center)
                }
            }
            if let button {
                Button(button) { link.phase == .silent ? link.connect() : link.openApp() }
                    .buttonStyle(DotStudioButtonStyle(isProminent: true))
            } else if link.phase == .connecting {
                ProgressView().controlSize(.small).frame(height: DotStudioButtonStyle.height)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 190)
    }

    private var title: String {
        switch link.phase {
        case .needsUpdate: "Update DotStudio to use it here"
        case .silent: "DotStudio isn't answering"
        case .connecting, .connected: "Connecting to DotStudio…"
        case .closed, .off: link.installed == nil ? "DotStudio isn't on this Mac" : "DotStudio isn't open"
        }
    }

    private var detail: String? {
        switch link.phase {
        case .needsUpdate: "This version can't be controlled from the notch yet."
        case .closed: link.installed == nil ? nil : "It opens in the background, without its window."
        default: nil
        }
    }

    private var button: String? {
        switch link.phase {
        case .needsUpdate, .closed: link.installed == nil ? nil : "Open DotStudio"
        case .silent: "Try Again"
        default: nil
        }
    }
}

/// DotStudio's own icon: the one of the app on this Mac, or a picture of it.
struct DotStudioIcon: View {
    let url: URL?

    static var app: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: DotStudioLink.bundleID) }
    private static let picture = Bundle.appResources.url(forResource: "dotstudio-icon", withExtension: "png").flatMap(NSImage.init(contentsOf:))

    /// macOS hands it over at 32 points, and drawn larger from that it's soft.
    private static func icon(of app: URL) -> NSImage {
        let icon = NSWorkspace.shared.icon(forFile: app.path)
        let sharp = icon.copy() as? NSImage ?? icon
        sharp.size = NSSize(width: 256, height: 256)
        return sharp
    }

    var body: some View {
        if let icon = url.map(Self.icon(of:)) ?? Self.picture {
            Image(nsImage: icon).resizable().interpolation(.high).scaledToFit().accessibilityHidden(true)
        }
    }
}

// MARK: - Pieces

/// A switch that reads as a word: lit when on.
private struct DotStudioChip: View {
    let title: String
    let isOn: Bool
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(isOn ? V6Palette.ink : V6Palette.paper.opacity(isHovered ? 0.95 : 0.75))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 11)
                .frame(height: DotStudioButtonStyle.height)
                .background(Capsule().fill(V6Palette.paper.opacity(isOn ? 0.9 : (isHovered ? 0.15 : 0.09))))
                .contentShape(Capsule())
        }
        .buttonStyle(NotchPlainButtonStyle())
        .opacity(isEnabled ? 1 : 0.4)
        .onHover { isHovered = $0 && isEnabled }
        .animation(.easeOut(duration: 0.15), value: isOn)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(isOn ? "On" : "Off")
    }
}

struct DotStudioButtonStyle: ButtonStyle {
    static let height: CGFloat = 26

    var isProminent = false
    var isRound = false
    /// Over a picture.
    var isSolid = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(isProminent ? V6Palette.ink : V6Palette.paper.opacity(0.9))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, isRound ? 0 : 12)
            .frame(width: isRound ? Self.height : nil, height: Self.height)
            .background {
                if isSolid { Capsule().fill(Color(white: 0.13).opacity(0.94)) }
                Capsule().fill(V6Palette.paper.opacity(isProminent ? 0.92 : 0.1))
            }
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.7 : 1)
            .notchHapticOnPress(configuration.isPressed)
    }
}

/// A menu's face, like the buttons beside it.
private struct DotStudioMenuLabel: ViewModifier {
    var isRound = false
    var height: CGFloat?

    func body(content: Content) -> some View {
        content
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(V6Palette.paper.opacity(0.85))
            .padding(.horizontal, isRound ? 0 : 10)
            .frame(width: isRound ? height ?? DotStudioButtonStyle.height : nil, height: height ?? (isRound ? DotStudioButtonStyle.height : 22))
            .background(Capsule().fill(V6Palette.paper.opacity(0.1)))
            .contentShape(Capsule())
    }
}

private struct DotStudioMenuStyle: ViewModifier {
    func body(content: Content) -> some View {
        content.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    }
}

/// A small segmented control in the notch's own ink.
struct DotStudioSegments<Value: Hashable & Identifiable>: View {
    let label: String
    let options: [Value]
    let title: KeyPath<Value, String>
    @Binding var selection: Value
    /// Something to see to behind this one.
    var needsLook: Value?

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                let isSelected = option == selection
                Button { selection = option } label: {
                    Text(option[keyPath: title])
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(V6Palette.paper.opacity(isSelected ? 0.95 : 0.5))
                        .padding(.horizontal, 11)
                        .frame(height: 22)
                        .background { if isSelected { Capsule().fill(V6Palette.paper.opacity(0.15)) } }
                        .overlay(alignment: .topTrailing) {
                            if option == needsLook, !isSelected {
                                Circle().fill(IslandDesignPalette.Status.waitingAggregate).frame(width: 5, height: 5).offset(x: -4, y: 4)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(NotchPlainButtonStyle())
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Capsule().fill(V6Palette.paper.opacity(0.06)))
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}
