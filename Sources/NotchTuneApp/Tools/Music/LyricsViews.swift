import SwiftUI

/// The lyrics under the Music tab's controls. Takes no room without a track.
struct LyricsSection: View {
    var module: LyricsModule
    var isLive: Bool

    var body: some View {
        ZStack {
            if module.display == .hidden {
                Color.clear.frame(height: 0)
            } else {
                LyricsCard(module: module)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity)
        .onChange(of: isLive, initial: true) { _, live in module.setTabShowing(live) }
        .onDisappear { module.setTabShowing(false) }
    }
}

private struct LyricsCard: View {
    var module: LyricsModule
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ToolCard("Lyrics", symbol: "quote.bubble") {
            switch module.display {
            case .synced: LyricsTimingControls(module: module)
            case .plain: LyricsCaption("Not timed")
            default: EmptyView()
            }
        } content: {
            content
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: module.phase)
    }

    @ViewBuilder private var content: some View {
        let size = module.options.textSize
        switch module.display {
        case .hidden:
            EmptyView()
        case .loading:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Looking for lyrics…")
                    .font(.system(size: 12))
                    .foregroundStyle(V6Palette.paper.opacity(0.5))
            }
            .frame(maxWidth: .infinity)
            .frame(height: size.viewportHeight)
            .accessibilityElement(children: .combine)
        case .synced(let sheet):
            LyricsLines(sheet: sheet, current: module.current, size: size)
        case .plain(let text):
            ScrollView {
                Text(text)
                    .font(.system(size: max(12, size.points - 2), weight: .medium))
                    .lineSpacing(4)
                    .foregroundStyle(V6Palette.paper.opacity(0.78))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 14)
            }
            .scrollIndicators(.never)
            .frame(height: size.viewportHeight)
            .mask(LyricsFade(length: 22))
        case .instrumental:
            LyricsNote(symbol: "pianokeys", text: "Instrumental")
        case .none:
            LyricsNote(symbol: "text.badge.xmark", text: "No lyrics for this track")
        case .offline:
            LyricsNote(symbol: "network.slash", text: "Online lyrics are off", action: "Look Up on LRCLIB") {
                module.lookOnline()
            }
            .help("Sends the title, artist, album and length to lrclib.net")
        case .failed:
            LyricsNote(symbol: "wifi.exclamationmark", text: "LRCLIB didn’t answer", action: "Try Again") { module.retry() }
        }
    }
}

/// The sung line with the one before it and the next few. Only these are in
/// the view; it changes once per line.
struct LyricsLines: View {
    let sheet: LyricsSheet
    let current: Int?
    let size: LyricsTextSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Lines around `current`: the last one sung stays a moment longer.
    static func window(current: Int?, count: Int) -> Range<Int> {
        let first = max(0, min((current ?? 0) - 1, count - 1))
        return first..<min(count, first + 6)
    }

    static func opacity(_ index: Int, current: Int?) -> Double {
        guard let current else { return index == 0 ? 0.5 : max(0.2, 0.42 - Double(index) * 0.06) }
        if index == current { return 1 }
        if index < current { return 0.26 }
        return max(0.18, 0.5 - Double(index - current) * 0.09)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: size.spacing) {
            ForEach(Self.window(current: current, count: sheet.lines.count), id: \.self) { index in
                let text = sheet.lines[index].text
                Text(text.isEmpty ? "♪" : text)
                    .font(.system(size: size.points, weight: .semibold))
                    .foregroundStyle(V6Palette.paper.opacity(Self.opacity(index, current: current)))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transition(.asymmetric(insertion: .opacity, removal: .opacity.combined(with: .move(edge: .top))))
            }
        }
        .frame(height: size.viewportHeight, alignment: .top)
        .clipped()
        .mask(LyricsFade(length: 26))
        .animation(reduceMotion ? nil : .smooth(duration: 0.4), value: current)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Lyrics")
        .accessibilityValue(current.map { sheet.lines[$0].text } ?? "")
        .accessibilityAddTraits(.updatesFrequently)
    }
}

/// The sung line in the closed notch, beside the music bars. Always the same
/// width, so the pill doesn't breathe with every line.
struct LyricsClosedLine: View {
    static let width: CGFloat = 128
    let text: String
    @Environment(\.islandChromeMetrics) private var metrics
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .leading) {
            Text(text)
                .font(.system(size: metrics.notificationArtistFontSize, weight: .medium))
                .foregroundStyle(V6Palette.paper.opacity(0.85))
                .lineLimit(2)
                .minimumScaleFactor(0.85)
                .multilineTextAlignment(.leading)
                .frame(width: Self.width, alignment: .leading)
                .id(text)
                .transition(.opacity)
        }
        .frame(width: Self.width, alignment: .leading)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: text)
        .accessibilityLabel("Lyrics")
        .accessibilityValue(text)
    }
}

/// Fades the last points of a list out, like the lines yet to come.
private struct LyricsFade: View {
    let length: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            Color.black
            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: length)
        }
    }
}

private struct LyricsCaption: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(V6Palette.paper.opacity(0.4))
    }
}

/// Moves this track's lyrics earlier or later.
private struct LyricsTimingControls: View {
    var module: LyricsModule

    static func label(_ offset: Double) -> String {
        offset == 0 ? "In time" : offset.formatted(.number.sign(strategy: .always()).precision(.fractionLength(2))) + " s"
    }

    var body: some View {
        HStack(spacing: 0) {
            button("minus", "Show the lyrics earlier") { module.nudge(by: -LyricsOffsets.step) }
                .disabled(module.offset <= -LyricsOffsets.limit)
            Button { module.resetOffset() } label: {
                Text(Self.label(module.offset))
                    .font(.system(size: 10.5, weight: .medium))
                    .monospacedDigit()
                    .frame(width: 50)
                    .contentShape(Rectangle())
            }
            .disabled(module.offset == 0)
            .help(module.offset == 0 ? "Timing for this track" : "Back to the original timing")
            .accessibilityLabel("Lyrics timing")
            .accessibilityValue(Self.label(module.offset))
            button("plus", "Show the lyrics later") { module.nudge(by: LyricsOffsets.step) }
                .disabled(module.offset >= LyricsOffsets.limit)
        }
        .buttonStyle(NotchPlainButtonStyle())
        .foregroundStyle(V6Palette.paper.opacity(module.offset == 0 ? 0.42 : 0.72))
    }

    private func button(_ symbol: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 9.5, weight: .bold))
                .frame(width: 22, height: 16)
                .contentShape(Rectangle())
        }
        .help(title)
        .accessibilityLabel(title)
    }
}

/// One quiet line in place of lyrics, with a way on if there is one.
struct LyricsNote: View {
    let symbol: String
    let text: String
    var action: String?
    var run: () -> Void = {}

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(V6Palette.paper.opacity(0.4))
                .accessibilityHidden(true)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(V6Palette.paper.opacity(0.6))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let action {
                Button(action, action: run)
                    .buttonStyle(NotchPlainButtonStyle())
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(V6Palette.paper.opacity(0.9))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(V6Palette.paper.opacity(0.14)))
                    .fixedSize()
            }
        }
        .frame(minHeight: 24)
    }
}

// MARK: - Settings

struct LyricsSettings: View {
    @Bindable var module: LyricsModule

    static let disclosure = "Sends the playing track’s title, artist, album and length to lrclib.net, a free lyrics library, and nothing else. Each track is looked up once, when its lyrics would show. When off, you see only lyrics stored in Apple Music and ones already looked up."

    static func usage(_ usage: LyricsCache.Usage?) -> String {
        guard let usage, usage.tracks > 0 else { return "None yet. Looked-up lyrics are kept on this Mac." }
        let size = ByteCountFormatStyle(style: .file, spellsOutZero: false).format(Int64(usage.bytes))
        return "\(usage.tracks) \(usage.tracks == 1 ? "track" : "tracks"), \(size), kept on this Mac."
    }

    var body: some View {
        SettingsToggleRow(
            "Look up on LRCLIB",
            subtitle: Self.disclosure,
            isOn: $module.options.looksOnline
        )
        SettingsRowDivider()
        SettingsPickerRow(
            "Text size", selection: $module.options.textSize, style: .segmented,
            segments: LyricsTextSize.allCases.map { SettingsSegment($0, $0.title) }
        )
        SettingsRowDivider()
        SettingsToggleRow(
            "Lyrics without timing", subtitle: "Show the plain text when there’s no timed version.",
            isOn: $module.options.showsPlain
        )
        SettingsRowDivider()
        SettingsToggleRow(
            "Hide when there are none", subtitle: "Leave the Music tab as it is for tracks without lyrics.",
            isOn: $module.options.hidesWhenNone
        )
        if module.offersClosedLine {
            SettingsRowDivider()
            SettingsToggleRow(
                "Current line in the closed notch", subtitle: "Beside the music bars, while timed lyrics play.",
                isOn: $module.options.showsClosedLine
            )
        }
        SettingsRowDivider()
        SettingsRow("Saved lyrics", subtitle: Self.usage(module.cacheUsage)) {
            Button("Clear") { Task { await module.clearCache() } }
                .disabled((module.cacheUsage?.tracks ?? 0) == 0)
                .accessibilityLabel("Clear saved lyrics")
        }
        .task { await module.readCacheUsage() }
    }
}
