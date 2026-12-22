import AppKit
import SwiftUI
import NotchTuneCore

/// Per-cell state for the closed-island agents grid. Drives tile rendering:
/// running = full color, idle = dim, waiting = opacity pulse.
enum AgentGridCellState: Equatable {
    case running
    case idle
    case waiting
}

/// One cell in the closed-island agents grid. `.session` carries the agent
/// tool's brand color and its current state. `.overflow` is a single trailing
/// cell shown when there are more sessions than the grid can display.
enum AgentGridCell: Equatable {
    case session(color: Color, state: AgentGridCellState)
    case overflow(Int)
}

/// Concrete payload for the closed island's right slot. The `AppModel`
/// computes one of these from live session state according to the user's
/// `islandRightSlot` preference; the view side is agnostic to which
/// setting produced it.
enum IslandRightSlotContent: Equatable {
    case count(Int)              // "×N" badge
    case agents([AgentGridCell]) // balanced grid, one tile per session
    case tool(ToolClosedActivity) // a running timer, download, …
}

// MARK: - Right-slot renderers

struct V6RightSlotView: View {
    let content: IslandRightSlotContent

    var body: some View {
        switch content {
        case .count(let n):
            Text("×\(n)")
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(V6Palette.paper.opacity(0.72))
        case .agents(let cells):
            AgentsGridBody(cells: cells)
        case .tool(let activity):
            ToolClosedActivityView(activity: activity)
        }
    }

    /// Intrinsic width used by the fluid-layout math. Values are slightly
    /// padded beyond the raw text measurement so the pill always reserves
    /// enough room for the `.fixedSize()` content to render on one line,
    /// without HStack compression forcing a wrap.
    static func intrinsicWidth(of content: IslandRightSlotContent) -> CGFloat {
        switch content {
        case .count(let n):
            let digits = Double(max(1, String(n).count))
            // "×" + digits at 11pt mono ≈ 7.2pt/char.
            return CGFloat(14.4 + max(0.0, digits - 1.0) * 7.2)
        case .agents(let cells):
            let n = cells.count
            guard n > 0 else { return 0 }
            let rows = balancedRows(n)
            let maxRow = rows.max() ?? 0
            let geom = cellGeometry(rowCount: rows.count)
            return CGFloat(maxRow) * geom.cell + CGFloat(max(0, maxRow - 1)) * geom.gap
        case .tool(let activity):
            return activity.intrinsicWidth()
        }
    }

    // MARK: Balanced layout algorithm
    //
    // For each n from 1 to 9, we hand-tune the per-row cell counts so the
    // matrix reads as a deliberate shape instead of a wrap-at-4-columns grid.
    // For n >= 10 the AppModel caps the list at 7 sessions + 1 overflow cell,
    // which lays out as [4,4] — so balancedRows(8) is what actually renders
    // for all high-count cases in production.
    static func balancedRows(_ n: Int) -> [Int] {
        switch n {
        case ..<1: return []
        case 1: return [1]
        case 2: return [2]
        case 3: return [3]
        case 4: return [2, 2]
        case 5: return [3, 2]
        case 6: return [3, 3]
        case 7: return [4, 3]
        case 8: return [4, 4]
        case 9: return [3, 3, 3]
        default: return [4, 4]
        }
    }

    /// Cell size shrinks when the matrix has 3 rows so total height still
    /// fits inside the pill's internal vertical budget (~20pt).
    static func cellGeometry(rowCount: Int) -> (cell: CGFloat, gap: CGFloat, radius: CGFloat) {
        if rowCount >= 3 { return (cell: 6, gap: 1.5, radius: 1.0) }
        return (cell: 8, gap: 2, radius: 1.5)
    }

    static func splitIntoRows(_ cells: [AgentGridCell], rowSizes: [Int]) -> [[AgentGridCell]] {
        var out: [[AgentGridCell]] = []
        var idx = 0
        for size in rowSizes {
            let end = min(idx + size, cells.count)
            out.append(Array(cells[idx..<end]))
            idx = end
            if idx >= cells.count { break }
        }
        return out
    }
}

// MARK: - Agents grid body

/// V1a Dense Grid renderer. 2D matrix of 8×8 rounded squares (6×6 when 3 rows),
/// each row horizontally centered around the widest row. Running = full color,
/// idle = 22% alpha, waiting = opacity 0.35 ↔ 1 breathing pulse.
private struct AgentsGridBody: View {
    let cells: [AgentGridCell]

    var body: some View {
        let rowSizes = V6RightSlotView.balancedRows(cells.count)
        let geom = V6RightSlotView.cellGeometry(rowCount: rowSizes.count)
        let rows = V6RightSlotView.splitIntoRows(cells, rowSizes: rowSizes)

        VStack(spacing: geom.gap) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: geom.gap) {
                    ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                        AgentsGridTileView(cell: cell, size: geom.cell, radius: geom.radius)
                    }
                }
            }
        }
        .fixedSize()
    }
}

private struct AgentsGridTileView: View {
    let cell: AgentGridCell
    let size: CGFloat
    let radius: CGFloat

    var body: some View {
        switch cell {
        case .session(let color, let state):
            switch state {
            case .running:
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(color)
                    .frame(width: size, height: size)
            case .idle:
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(color.opacity(0.22))
                    .frame(width: size, height: size)
            case .waiting:
                AgentsGridWaitingTile(color: color, size: size, radius: radius)
            }
        case .overflow(let n):
            ZStack {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(V6Palette.paper.opacity(0.14))
                Text("+\(n)")
                    .font(.system(size: max(5, size * 0.55), weight: .bold, design: .monospaced))
                    .foregroundStyle(V6Palette.paper)
            }
            .frame(width: size, height: size)
        }
    }
}

private struct AgentsGridWaitingTile: View {
    let color: Color
    let size: CGFloat
    let radius: CGFloat

    var body: some View {
        PulsingTile(color: NSColor(color), radius: radius)
            .frame(width: size, height: size)
    }
}

private struct PulsingTile: NSViewRepresentable {
    let color: NSColor
    let radius: CGFloat

    func makeNSView(context: Context) -> PulsingTileView { PulsingTileView() }

    func updateNSView(_ view: PulsingTileView, context: Context) {
        view.configure(color: color, radius: radius)
    }
}

/// Pulses in Core Animation, like `MusicWaveformBarsView`: an agent can wait
/// for hours.
final class PulsingTileView: NSView {
    private static let pulseKey = "pulse"
    private let tile = CALayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        tile.cornerCurve = .continuous
        layer?.addSublayer(tile)
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 0.35
        pulse.toValue = 1
        pulse.duration = 0.7
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.isRemovedOnCompletion = false
        tile.add(pulse, forKey: Self.pulseKey)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Test seam.
    var isPulsing: Bool { tile.animation(forKey: Self.pulseKey) != nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tile.frame = bounds
        CATransaction.commit()
    }

    func configure(color: NSColor, radius: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tile.backgroundColor = color.cgColor
        tile.cornerRadius = radius
        CATransaction.commit()
    }
}

// MARK: - Center label renderer

struct V6CenterLabelView: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(V6Palette.paper)
    }

    static func intrinsicWidth(of text: String) -> CGFloat {
        CGFloat(Double(text.count) * 7.3 + 10)
    }
}

// MARK: - Closed-pill layouts

/// The canonical v6 closed-island pill rendered inside a fixed-height frame.
/// Pure view — takes all parameters explicitly so it can be reused for the
/// live settings preview and the real island.
struct V6ClosedPill: View {
    @Environment(\.islandNotchEarRadius) private var notchEarRadius
    var mode: UnifiedBars.Mode
    var character: IslandCharacter = .dino
    var label: String?          // suppressed automatically in MacBook layout
    var rightSlot: IslandRightSlotContent?
    var layout: V6ClosedLayout
    var height: CGFloat = 32

    /// MacBook mode only — width of the physical notch cutout to wrap.
    var physicalNotchWidth: CGFloat = 0

    /// External mode only — minimum pill width (locked). Defaults to the
    /// width that fits just the glyph.
    var minWidth: CGFloat = 70

    /// Liquid Glass material for the pill background. `nil` renders solid ink.
    var glass: ResolvedGlass? = nil

    /// Freeze the animated glyph when the pill is hidden/off-screen.
    var glyphPaused: Bool = false

    /// Changes to trigger a one-shot jump on the glyph (idle-session nudge).
    var nudgeTrigger: UUID? = nil

    /// "Color by agent": the character's tint; `nil` keeps the paper ink.
    var glyphTint: Color? = nil

    /// MacBook mode only — when set, the wings widen to `liveWingWidth` and
    /// carry the activity's text + timer instead of the glyph/right slot.
    var liveActivity: IslandLiveActivity? = nil
    var liveLeftWingWidth: CGFloat = 0
    var liveRightWingWidth: CGFloat = 0

    /// Settings preview only: `false` skips the pill's own surface so the
    /// preview can draw one shared, width-animated surface behind content
    /// that cross-fades between states. The island always draws it.
    var showsSurface: Bool = true

    @Environment(\.islandChromeMetrics) private var metrics
    /// Counts the digits a stopwatch in the right slot has gained: its time
    /// draws itself, so nothing else has the pill make room for them.
    @State private var stopwatchDigits = 0

    private var stopwatchStart: Date? {
        guard case let .tool(activity)? = rightSlot, activity.endsAt == nil else { return nil }
        return activity.startedAt
    }

    var body: some View {
        let _ = stopwatchDigits
        Group {
            switch layout {
            case .external:
                if let liveActivity {
                    externalLiveActivityBody(liveActivity)
                } else {
                    externalBody
                }
            case .macbook:
                if let liveActivity, liveLeftWingWidth > 0 {
                    liveActivityBody(liveActivity)
                } else {
                    macbookBody
                }
            }
        }
        .task(id: stopwatchStart) {
            guard let stopwatchStart else { return }
            while let next = ToolClosedActivity.nextWidthChange(since: stopwatchStart, after: .now) {
                do { try await Task.sleep(for: .seconds(next.timeIntervalSinceNow)) } catch { return }
                stopwatchDigits += 1
            }
        }
    }

    /// Outer width of the surface this configuration draws — mirrors the
    /// frame math of the bodies below. The settings preview uses it to size
    /// its own animated surface (`showsSurface == false`).
    func outerWidth(metrics: IslandChromeMetrics) -> CGFloat {
        switch layout {
        case .external:
            if let liveActivity {
                return liveActivity.externalPillWidth(metrics: metrics, height: height, minWidth: minWidth)
            }
            let labelW = label.map { V6CenterLabelView.intrinsicWidth(of: $0) } ?? 0
            let rightW = rightSlot.map { V6RightSlotView.intrinsicWidth(of: $0) } ?? 0
            let labelBlock = label == nil ? 0 : 6 + labelW
            let rightBlock = rightSlot == nil ? 0 : Self.innerGap + rightW
            return max(minWidth, height + metrics.closedGlyphSize + labelBlock + rightBlock)
        case .macbook:
            if liveActivity != nil, liveLeftWingWidth > 0 {
                return liveLeftWingWidth + physicalNotchWidth
                    + max(liveRightWingWidth, metrics.notchedClosedMinimumWingReserve)
            }
            let rightWidth = rightSlot.map { V6RightSlotView.intrinsicWidth(of: $0) } ?? 0
            return metrics.notchedClosedWingReserve(rightSlotWidth: rightWidth) * 2 + physicalNotchWidth
        }
    }

    // MARK: External live activity (single line — menu bars are ~24pt)

    private func externalLiveActivityBody(_ activity: IslandLiveActivity) -> some View {
        let glyphW = metrics.closedGlyphSize
        let width = activity.externalPillWidth(metrics: metrics, height: height, minWidth: minWidth)

        return ZStack {
            if showsSurface {
                IslandSurfaceBackground(
                    shape: V6ClosedPillShape(topFilletRadius: 0, outwardEarRadius: notchEarRadius),
                    glass: glass
                )
            }

            HStack(spacing: 0) {
                UnifiedBars(mode: mode, size: glyphW, character: character, paused: glyphPaused, nudgeTrigger: nudgeTrigger, tint: glyphTint ?? UnifiedBars.paperInk)
                    .frame(width: glyphW, height: glyphW)

                LiveActivityInlineText(activity: activity, metrics: metrics)
                    .padding(.leading, 8)
                    .id(activity.sessionID + String(describing: activity.kind))
                    .transition(.opacity)

                Spacer(minLength: Self.innerGap)

                LiveActivityTrailingView(activity: activity, metrics: metrics)
                    .musicSkipSlot(height: height)
            }
            .padding(.horizontal, pad)
        }
        .frame(width: width, height: height)
        .animation(.smooth(duration: 0.45, extraBounce: 0.08), value: width)
    }

    // MARK: MacBook live activity (widened wings)

    private func liveActivityBody(_ activity: IslandLiveActivity) -> some View {
        let leftWing = liveLeftWingWidth
        let rightWing = max(liveRightWingWidth, metrics.notchedClosedMinimumWingReserve)
        let glyphW = metrics.closedGlyphSize

        return ZStack {
            if showsSurface {
                IslandSurfaceBackground(
                    shape: V6ClosedPillShape(topFilletRadius: 0, outwardEarRadius: notchEarRadius),
                    glass: glass
                )
            }

            HStack(spacing: 0) {
                HStack(spacing: metrics.notchedClosedContentGap) {
                    UnifiedBars(mode: mode, size: glyphW, character: character, paused: glyphPaused, nudgeTrigger: nudgeTrigger, tint: glyphTint ?? UnifiedBars.paperInk)
                        .frame(width: glyphW, height: glyphW)

                    LiveActivityTextBlock(activity: activity, metrics: metrics)
                        .id(activity.sessionID + String(describing: activity.kind))
                        .transition(.opacity.combined(with: .move(edge: .leading)))

                    Spacer(minLength: 0)
                }
                .padding(.leading, metrics.notchedClosedHorizontalPadding)
                .frame(width: leftWing, alignment: .leading)
                .clipped()

                Color.clear
                    .frame(width: physicalNotchWidth)

                HStack(spacing: 6) {
                    Spacer(minLength: 0)
                    LiveActivityTrailingView(activity: activity, metrics: metrics)
                        .transition(.opacity)
                        .musicSkipSlot(height: height)
                }
                .padding(.trailing, metrics.notchedClosedHorizontalPadding)
                .frame(width: rightWing, alignment: .trailing)
            }
        }
        .frame(width: leftWing + physicalNotchWidth + rightWing, height: height)
        .animation(.smooth(duration: 0.45, extraBounce: 0.08), value: leftWing + rightWing)
        .animation(.easeInOut(duration: 0.25), value: activity)
    }

    // Horizontal edge padding is identical left/right — canonical v6 pill
    // has r = h/2 semicircular bottoms, so edge inset = r keeps content
    // clear of the curve.
    private var pad: CGFloat { height / 2 }

    // Minimum breathing room between the center label (or glyph, when no
    // label) and the right-slot content so they never touch at small widths.
    private static let innerGap: CGFloat = 6

    // MARK: External (fluid)

    private var externalBody: some View {
        let glyphW: CGFloat = metrics.closedGlyphSize
        let labelW = label.map { V6CenterLabelView.intrinsicWidth(of: $0) } ?? 0
        let rightW = rightSlot.map { V6RightSlotView.intrinsicWidth(of: $0) } ?? 0

        let labelBlock = (label == nil ? 0 : 6 + labelW)
        let rightBlock = (rightSlot == nil ? 0 : Self.innerGap + rightW)
        let intrinsic = pad * 2 + glyphW + labelBlock + rightBlock
        let width = max(minWidth, intrinsic)

        return ZStack {
            if showsSurface {
                IslandSurfaceBackground(
                    shape: V6ClosedPillShape(topFilletRadius: 0, outwardEarRadius: notchEarRadius),
                    glass: glass
                )
            }

            HStack(spacing: 0) {
                UnifiedBars(mode: mode, size: glyphW, character: character, paused: glyphPaused, nudgeTrigger: nudgeTrigger, tint: glyphTint ?? UnifiedBars.paperInk)
                    .frame(width: glyphW, height: glyphW)

                if let label {
                    V6CenterLabelView(text: label)
                        .padding(.leading, 6)
                        .transition(.opacity.combined(with: .move(edge: .leading)))
                }

                Spacer(minLength: Self.innerGap)

                Group {
                    if let rightSlot {
                        V6RightSlotView(content: rightSlot)
                            .transition(.opacity.combined(with: .move(edge: .trailing)))
                    } else {
                        Color.clear.frame(width: 0, height: height)
                    }
                }
                .musicSkipSlot(height: height)
            }
            .padding(.horizontal, pad)
        }
        .frame(width: width, height: height)
        .animation(
            .smooth(duration: 0.4, extraBounce: 0.1),
            value: AnyHashable([
                AnyHashable(label ?? ""),
                AnyHashable(rightSlot.map(RightSlotKey.init) ?? .none),
                AnyHashable(mode),
                AnyHashable(character),
            ])
        )
    }

    // MARK: MacBook (outer width locked)

    private var macbookBody: some View {
        let rightWidth = rightSlot.map { V6RightSlotView.intrinsicWidth(of: $0) } ?? 0
        let wingReserve = metrics.notchedClosedWingReserve(rightSlotWidth: rightWidth)
        let outer = wingReserve + physicalNotchWidth + wingReserve
        let glyphW = metrics.closedGlyphSize

        return ZStack {
            if showsSurface {
                IslandSurfaceBackground(
                    shape: V6ClosedPillShape(topFilletRadius: 0, outwardEarRadius: notchEarRadius),
                    glass: glass
                )
            }

            HStack(spacing: 0) {
                HStack {
                    UnifiedBars(mode: mode, size: glyphW, character: character, paused: glyphPaused, nudgeTrigger: nudgeTrigger, tint: glyphTint ?? UnifiedBars.paperInk)
                        .frame(width: glyphW, height: glyphW)
                    Spacer(minLength: 0)
                }
                .padding(.leading, metrics.notchedClosedHorizontalPadding)
                .frame(width: wingReserve)

                Color.clear
                    .frame(width: physicalNotchWidth)

                Group {
                    if let rightSlot {
                        HStack {
                            Spacer(minLength: 0)
                            V6RightSlotView(content: rightSlot)
                        }
                    } else {
                        Color.clear
                    }
                }
                .musicSkipSlot(height: height)
                .padding(.trailing, metrics.notchedClosedHorizontalPadding)
                .frame(width: wingReserve)
            }
        }
        .frame(width: outer, height: height)
    }
}

enum V6ClosedLayout: Equatable {
    case external
    case macbook
}

// MARK: - Music track notification (closed)

struct MusicNotificationClipMetrics: Equatable {
    var width: CGFloat = 0
    var leftWingWidth: CGFloat = 0
}

enum MusicNotificationClipMetricsKey: PreferenceKey {
    static let defaultValue = MusicNotificationClipMetrics()
    static func reduce(value: inout MusicNotificationClipMetrics, nextValue: () -> MusicNotificationClipMetrics) {
        let next = nextValue()
        if next.width > 0 {
            value = next
        }
    }
}

// MARK: - Music notification marquee text

private struct MusicNotificationMarqueeText: View {
    let text: String
    let font: Font
    let nsFont: NSFont
    let foregroundStyle: Color
    let lineHeight: CGFloat
    let maxWidth: CGFloat
    /// Off while the music is paused: the title can sit there for hours.
    let scrolls: Bool
    /// Measured once at init — the text/font are immutable, so there's no reason
    /// to re-run Core Text measurement inside the per-frame scroll timeline.
    private let intrinsicWidth: CGFloat

    init(
        text: String, font: Font, nsFont: NSFont, foregroundStyle: Color,
        lineHeight: CGFloat, maxWidth: CGFloat, scrolls: Bool
    ) {
        self.text = text
        self.font = font
        self.nsFont = nsFont
        self.foregroundStyle = foregroundStyle
        self.lineHeight = lineHeight
        self.maxWidth = maxWidth
        self.scrolls = scrolls
        self.intrinsicWidth = text.isEmpty
            ? 0
            : ceil((text as NSString).size(withAttributes: [.font: nsFont]).width)
    }

    private var shouldScroll: Bool {
        scrolls && maxWidth > 0 && intrinsicWidth > maxWidth + 1
    }

    var body: some View {
        Group {
            if shouldScroll {
                scrollingLabel
            } else {
                label
                    .frame(maxWidth: max(maxWidth, 0), alignment: .leading)
            }
        }
        .frame(width: max(maxWidth, 0), height: lineHeight, alignment: .leading)
        .clipped()
    }

    private var scrollingLabel: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
            let gap: CGFloat = 20
            let overflow = intrinsicWidth - maxWidth
            let travel = overflow + gap
            let speed: CGFloat = 30
            let pause: Double = 1.1
            let scrollDuration = max(0.8, Double(travel / speed))
            let cycle = (pause + scrollDuration) * 2
            let t = timeline.date.timeIntervalSinceReferenceDate
                .truncatingRemainder(dividingBy: cycle)
            let offset: CGFloat = {
                if t < pause { return 0 }
                if t < pause + scrollDuration {
                    let progress = (t - pause) / scrollDuration
                    return -CGFloat(progress) * travel
                }
                if t < pause + scrollDuration + pause {
                    return -travel
                }
                let progress = (t - pause - scrollDuration - pause) / scrollDuration
                return -travel + CGFloat(progress) * travel
            }()

            HStack(spacing: gap) {
                label
                label
            }
            .offset(x: offset)
        }
    }

    private var label: some View {
        Text(text)
            .font(font)
            .foregroundStyle(foregroundStyle)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
    }
}

enum V6ClosedMusicSurfacePhase: Equatable {
    case notification
    case compact
}

enum V6ClosedMusicSurfaceMetrics {
    static let morphAnimation = Animation.easeInOut(duration: 0.58)
}

private struct MusicClosedAlbumArtThumbnail: View {
    let nsImage: NSImage
    let size: CGFloat
    let cornerRadius: CGFloat

    private var hasLoadedArt: Bool {
        nsImage.size.width > 0 && nsImage.size.height > 0
    }

    var body: some View {
        Group {
            if hasLoadedArt {
                Image(nsImage: nsImage)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
            } else if let player = MusicPlayerKind.selected(), let icon = MusicPlayerIcon.icon(for: player) {
                // No cover yet / none at all: the player's own app icon.
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
            } else {
                Image(systemName: "music.note")
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(V6Palette.paper.opacity(0.35))
                    .padding(4)
            }
        }
        .frame(width: size, height: size)
        .clipShape(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        )
    }
}

/// Unified closed music surface. Morphs between the transient track notification
/// (title/artist) and the persistent compact view (album art + waveform).
struct V6ClosedMusicSurface: View {
    @Environment(\.islandNotchEarRadius) private var notchEarRadius
    let track: PlayerTrack
    let albumArtNSImage: NSImage
    let isPlaying: Bool
    let phase: V6ClosedMusicSurfacePhase
    var layout: V6ClosedLayout
    var height: CGFloat
    var physicalNotchWidth: CGFloat = 0
    var panelContentWidth: CGFloat = .greatestFiniteMagnitude

    /// The line being sung, beside the waveform. `nil` leaves no room for one.
    var lyric: String? = nil

    /// Liquid Glass material for the surface background. `nil` renders solid ink.
    var glass: ResolvedGlass? = nil

    @Environment(\.islandChromeMetrics) private var metrics

    private var isNotification: Bool { phase == .notification }

    var body: some View {
        Group {
            switch layout {
            case .external: externalBody
            case .macbook:  macbookBody
            }
        }
        .animation(V6ClosedMusicSurfaceMetrics.morphAnimation, value: phase)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: lyric != nil)
    }

    // MARK: MacBook

    private var macbookBody: some View {
        let textWidth = metrics.notchedMusicNotificationLeftTextWidth(
            title: track.title,
            artist: track.artist,
            panelContentWidth: panelContentWidth,
            physicalNotchWidth: physicalNotchWidth
        )
        let notificationLeftWing = metrics.notchedMusicNotificationLeftWingReserve(
            title: track.title,
            artist: track.artist,
            panelContentWidth: panelContentWidth,
            physicalNotchWidth: physicalNotchWidth
        )
        let compactLeftWing = metrics.notchedCompactMusicLeftWingReserve()
        let compactRightWing = metrics.notchedCompactMusicRightWingReserve(showsLyric: lyric != nil)
        let notificationRightWing = metrics.notchedMusicNotificationRightWingReserve()
        let leftWing = isNotification ? notificationLeftWing : compactLeftWing
        let rightWing = isNotification ? notificationRightWing : compactRightWing
        let outer = leftWing + physicalNotchWidth + rightWing

        return ZStack(alignment: .topLeading) {
            IslandSurfaceBackground(
                shape: V6ClosedPillShape(topFilletRadius: 0, outwardEarRadius: notchEarRadius),
                glass: glass
            )

            HStack(spacing: 0) {
                macbookLeftWing(
                    leftWing: leftWing,
                    textWidth: textWidth
                )

                Color.clear
                    .frame(width: physicalNotchWidth)

                macbookRightWing(width: rightWing)
            }
            .frame(width: outer, height: height, alignment: .leading)
        }
        .frame(width: outer, height: height, alignment: .topLeading)
        .background(macbookClipReporter(
            width: outer,
            leftWing: leftWing
        ))
    }

    private var musicLeadingInset: some View {
        Color.clear
            .frame(width: metrics.notchedMusicLeadingPadding)
    }

    private var musicTrailingInset: some View {
        Color.clear
            .frame(width: metrics.notchedMusicTrailingPadding)
    }

    private func macbookLeftWing(leftWing: CGFloat, textWidth: CGFloat) -> some View {
        HStack(spacing: 0) {
            musicLeadingInset

            if isNotification {
                HStack(spacing: metrics.notchedClosedContentGap) {
                    sharedAlbumArt
                        .layoutPriority(1)

                    notificationTextBlock(maxWidth: textWidth)
                        .opacity(1)
                        .frame(width: textWidth, alignment: .leading)
                        .clipped()

                    Spacer(minLength: 0)
                }
            } else {
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    sharedAlbumArt
                        .layoutPriority(1)
                }
            }
        }
        .frame(width: leftWing, height: height, alignment: .leading)
    }

    @ViewBuilder
    private func macbookRightWing(width: CGFloat) -> some View {
        ZStack(alignment: .leading) {
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                playStateIcon
                musicTrailingInset
            }
            .frame(width: width, height: height, alignment: .leading)
            .opacity(isNotification ? 1 : 0)

            HStack(spacing: 0) {
                MusicWaveformView(isPlaying: isPlaying && !isNotification, color: track.avgAlbumColor)
                if let lyric {
                    LyricsClosedLine(text: lyric)
                        .padding(.leading, metrics.notchedClosedContentGap)
                }
                Spacer(minLength: 0)
                musicTrailingInset
            }
            .frame(width: width, height: height, alignment: .leading)
            .opacity(isNotification ? 0 : 1)
        }
        .frame(width: width, height: height, alignment: .leading)
        .musicSkipSlot(height: height, trailingInset: metrics.notchedMusicTrailingPadding)
    }

    @ViewBuilder
    private func macbookClipReporter(width: CGFloat, leftWing: CGFloat) -> some View {
        if isNotification {
            GeometryReader { geo in
                Color.clear.preference(
                    key: MusicNotificationClipMetricsKey.self,
                    value: MusicNotificationClipMetrics(
                        width: geo.size.width,
                        leftWingWidth: leftWing
                    )
                )
            }
        }
    }

    // MARK: External

    private var externalRenderedTextWidth: CGFloat {
        let chrome: CGFloat =
            metrics.notchedMusicLeadingPadding
            + metrics.albumArtSize
            + metrics.notchedClosedContentGap
            + metrics.notchedMusicTrailingPadding
            + metrics.playIconWidth
        let available = panelContentWidth - chrome
        let maxText = min(
            MusicTrackNotificationMetrics.maximumTextWidth,
            max(MusicTrackNotificationMetrics.minimumTextWidth, available)
        )
        return min(
            maxText,
            metrics.estimatedTextBlockWidth(
                title: track.title,
                artist: track.artist
            )
        )
    }

    private var externalBody: some View {
        HStack(spacing: metrics.notchedClosedContentGap) {
            musicLeadingInset

            sharedAlbumArt
                .layoutPriority(1)

            notificationTextBlock(maxWidth: externalRenderedTextWidth)
                .opacity(1)
                .frame(width: externalRenderedTextWidth, alignment: .leading)
                .clipped()
                .allowsHitTesting(true)

            if let lyric, !isNotification {
                LyricsClosedLine(text: lyric)
            }

            Spacer(minLength: 0)

            ZStack {
                playStateIcon
                    .opacity(isNotification ? 1 : 0)
                MusicWaveformView(isPlaying: isPlaying && !isNotification, color: track.avgAlbumColor)
                    .opacity(isNotification ? 0 : 1)
            }
            .musicSkipSlot(height: height)

            musicTrailingInset
        }
        .frame(height: height)
        .fixedSize(horizontal: true, vertical: true)
        .background {
            IslandSurfaceBackground(
                shape: V6ClosedPillShape(topFilletRadius: 0, outwardEarRadius: notchEarRadius),
                glass: glass
            )
        }
        .background(externalClipReporter)
    }

    @ViewBuilder
    private var externalClipReporter: some View {
        if isNotification {
            GeometryReader { geo in
                Color.clear.preference(
                    key: MusicNotificationClipMetricsKey.self,
                    value: MusicNotificationClipMetrics(
                        width: geo.size.width,
                        leftWingWidth: 0
                    )
                )
            }
        }
    }

    // MARK: Shared chrome

    private var sharedAlbumArt: some View {
        MusicClosedAlbumArtThumbnail(
            nsImage: albumArtNSImage,
            size: metrics.albumArtSize,
            cornerRadius: metrics.albumArtCornerRadius
        )
        // Paused (the pill lingers a few minutes): a play glyph on the art,
        // which is also where a click resumes playback.
        .overlay {
            if !isPlaying && !isNotification {
                ZStack {
                    Color.black.opacity(0.45)
                    Image(systemName: "play.fill")
                        .font(.system(size: metrics.albumArtSize * 0.42, weight: .bold))
                        .foregroundStyle(V6Palette.paper)
                }
                .clipShape(RoundedRectangle(cornerRadius: metrics.albumArtCornerRadius, style: .continuous))
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: isPlaying)
    }

    private func notificationTextBlock(maxWidth: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: metrics.notificationTextSpacing) {
            MusicNotificationMarqueeText(
                text: track.title,
                font: metrics.notificationTitleFont,
                nsFont: metrics.notificationTitleNSFont,
                foregroundStyle: V6Palette.paper,
                lineHeight: metrics.notificationTitleLineHeight,
                maxWidth: maxWidth,
                scrolls: isNotification || isPlaying
            )
            MusicNotificationMarqueeText(
                text: track.artist,
                font: metrics.notificationArtistFont,
                nsFont: metrics.notificationArtistNSFont,
                foregroundStyle: V6Palette.paper.opacity(0.55),
                lineHeight: metrics.notificationArtistLineHeight,
                maxWidth: maxWidth,
                scrolls: isNotification || isPlaying
            )
        }
        .frame(width: maxWidth, alignment: .leading)
    }

    private var playStateIcon: some View {
        Image(systemName: isPlaying ? "pause.fill" : "play.fill")
            .font(.system(size: metrics.playIconFontSize, weight: .bold))
            .foregroundStyle(track.avgAlbumColor)
            .frame(width: metrics.playIconWidth,
                   height: metrics.playIconWidth)
    }
}

struct MusicWaveformView: View {
    let isPlaying: Bool
    let color: Color

    @Environment(\.islandChromeMetrics) private var metrics
    @Environment(\.islandEqualizer) private var equalizer
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if !reduceMotion, let live = equalizer?.closedBars(isPlaying: isPlaying, color: NSColor(color)) {
                live
            } else {
                MusicWaveformBars(isPlaying: isPlaying, color: NSColor(color))
            }
        }
        .frame(width: metrics.waveformWidth, height: metrics.waveformHeight)
    }
}

private struct MusicWaveformBars: NSViewRepresentable {
    let isPlaying: Bool
    let color: NSColor

    func makeNSView(context: Context) -> MusicWaveformBarsView { MusicWaveformBarsView() }

    func updateNSView(_ view: MusicWaveformBarsView, context: Context) {
        view.configure(isPlaying: isPlaying, color: color)
    }
}

/// The bars run in Core Animation: as a SwiftUI `repeatForever` they drew the
/// notch again on every frame for as long as music played.
final class MusicWaveformBarsView: NSView {
    private static let waveKey = "wave"
    private static let scaleKeyPath = "transform.scale.y"
    private static let restingScale: CGFloat = 0.3
    private static let barWidth: CGFloat = 2.2
    private static let spacing: CGFloat = 2
    private static let durations: [Double] = [1.05, 0.82, 0.82, 1.05]
    private static let delays: [Double] = [0.16, 0, 0, 0.16]

    private let bars = (0..<4).map { _ in CALayer() }
    private var isPlaying = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        for bar in bars {
            bar.cornerRadius = 1
            bar.setValue(Self.restingScale, forKeyPath: Self.scaleKeyPath)
            layer?.addSublayer(bar)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Test seam.
    var wavingBarCount: Int { bars.count(where: { $0.animation(forKey: Self.waveKey)?.repeatCount == .infinity }) }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let step = Self.barWidth + Self.spacing
        let left = (bounds.width - step * CGFloat(bars.count) + Self.spacing) / 2
        for (index, bar) in bars.enumerated() {
            bar.bounds = CGRect(x: 0, y: 0, width: Self.barWidth, height: bounds.height)
            bar.position = CGPoint(x: left + CGFloat(index) * step + Self.barWidth / 2, y: bounds.midY)
        }
        CATransaction.commit()
    }

    func configure(isPlaying: Bool, color: NSColor) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for bar in bars where bar.backgroundColor != color.cgColor { bar.backgroundColor = color.cgColor }
        guard isPlaying != self.isPlaying else { return }
        self.isPlaying = isPlaying

        for (index, bar) in bars.enumerated() {
            let animation = CABasicAnimation(keyPath: Self.scaleKeyPath)
            if isPlaying {
                animation.fromValue = Self.restingScale
                animation.toValue = 1
                animation.duration = Self.durations[index]
                animation.beginTime = bar.convertTime(CACurrentMediaTime(), from: nil) + Self.delays[index]
                animation.autoreverses = true
                animation.repeatCount = .infinity
                animation.isRemovedOnCompletion = false
            } else {
                animation.fromValue = bar.presentation()?.value(forKeyPath: Self.scaleKeyPath) ?? Self.restingScale
                animation.toValue = Self.restingScale
                animation.duration = 0.2
                animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
            }
            bar.add(animation, forKey: Self.waveKey)
        }
    }
}

private enum RightSlotKey: Hashable {
    case count(Int)
    case agents(Int)
    case tool(ToolFeatureID)

    init(_ content: IslandRightSlotContent) {
        switch content {
        case .count(let n):    self = .count(n)
        case .agents(let cs):  self = .agents(cs.count)
        case .tool(let activity): self = .tool(activity.feature)
        }
    }
}

// MARK: - Settings-tab live preview

/// The real closed pill, configured for the Personalization preview stage.
/// Everything past `physicalNotchWidth` is optional so the preview can show
/// every state the island can be in (live activity, agent tint, glass)
/// without touching the runtime island's code paths.
struct IslandPreviewPill: View {
    let mode: UnifiedBars.Mode
    let character: IslandCharacter
    let label: String?
    let rightSlot: IslandRightSlotContent?
    let layout: V6ClosedLayout
    var height: CGFloat = 32
    let physicalNotchWidth: CGFloat
    var minWidth: CGFloat = 70
    var glass: ResolvedGlass? = nil
    var glyphTint: Color? = nil
    var nudgeTrigger: UUID? = nil
    var liveActivity: IslandLiveActivity? = nil
    var liveLeftWingWidth: CGFloat = 0
    var liveRightWingWidth: CGFloat = 0
    /// `false` when the preview draws its own animated surface behind.
    var showsSurface: Bool = true
    /// Freeze the glyph's clock (e.g. Settings window not on screen).
    var glyphPaused: Bool = false

    private var pill: V6ClosedPill {
        V6ClosedPill(
            mode: mode,
            character: character,
            label: label,
            rightSlot: rightSlot,
            layout: layout,
            height: height,
            physicalNotchWidth: physicalNotchWidth,
            minWidth: minWidth,
            glass: glass,
            glyphPaused: glyphPaused,
            nudgeTrigger: nudgeTrigger,
            glyphTint: glyphTint,
            liveActivity: liveActivity,
            liveLeftWingWidth: liveLeftWingWidth,
            liveRightWingWidth: liveRightWingWidth,
            showsSurface: showsSurface
        )
    }

    /// Outer width of the pill's surface for this configuration.
    func outerWidth(metrics: IslandChromeMetrics) -> CGFloat {
        pill.outerWidth(metrics: metrics)
    }

    var body: some View {
        pill
            .frame(maxWidth: .infinity, alignment: .center)
    }
}

// MARK: - Live activity pieces

/// Two-line text for the widened pill: title over what the agent is doing.
private struct LiveActivityTextBlock: View {
    let activity: IslandLiveActivity
    let metrics: IslandChromeMetrics

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.notificationTextSpacing) {
            Text(activity.title)
                .font(metrics.notificationTitleFont.weight(.semibold))
                .foregroundStyle(LiveActivityPalette.titleColor(for: activity.kind))
                .frame(height: metrics.notificationTitleLineHeight, alignment: .leading)

            if let subtitle = activity.subtitle {
                Text(subtitle)
                    .font(metrics.notificationArtistFont)
                    .foregroundStyle(V6Palette.paper.opacity(0.58))
                    .frame(height: metrics.notificationArtistLineHeight, alignment: .leading)
            }
        }
        .lineLimit(1)
        .truncationMode(.tail)
        .frame(maxWidth: IslandLiveActivity.maxTextWidth, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// One-line variant for the short external menu-bar pill.
private struct LiveActivityInlineText: View {
    let activity: IslandLiveActivity
    let metrics: IslandChromeMetrics

    var body: some View {
        HStack(spacing: 0) {
            Text(activity.title)
                .font(metrics.notificationTitleFont.weight(.semibold))
                .foregroundStyle(LiveActivityPalette.titleColor(for: activity.kind))
                .layoutPriority(1)
            if let subtitle = activity.subtitle {
                Text("  " + subtitle)
                    .font(metrics.notificationArtistFont)
                    .foregroundStyle(V6Palette.paper.opacity(0.55))
            }
        }
        .lineLimit(1)
        .truncationMode(.tail)
    }
}

enum LiveActivityPalette {
    static func titleColor(for kind: IslandLiveActivity.Kind) -> Color {
        switch kind {
        case .working:       return V6Palette.paper.opacity(0.92)
        case .needsApproval: return IslandDesignPalette.Status.waitingForApproval
        case .needsAnswer:   return IslandDesignPalette.Status.waitingForAnswer
        case .finished:      return IslandDesignPalette.Status.completed
        case .meeting:       return V6Palette.paper.opacity(0.92)
        }
    }

    /// A calendar's own colour, or the island's running blue without one.
    static func meetingColor(_ meeting: CalendarEventSnapshot?) -> Color {
        guard let color = meeting?.calendarColor else { return IslandDesignPalette.Status.running }
        return Color(red: color.red, green: color.green, blue: color.blue)
    }
}

/// Right wing: a live timer (working / waiting), a check mark (finished) or
/// a meeting countdown, plus "+N" when other sessions are live.
private struct LiveActivityTrailingView: View {
    let activity: IslandLiveActivity
    let metrics: IslandChromeMetrics
    @Environment(\.islandMusicChipArt) private var musicChipArt

    var body: some View {
        HStack(spacing: 5) {
            if activity.showsMusicChip, let musicChipArt {
                Image(nsImage: musicChipArt)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 16, height: 16)
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .transition(.scale.combined(with: .opacity))
                    .accessibilityLabel("Now playing")
            }

            if activity.otherCount > 0 {
                Text("+\(activity.otherCount)")
                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(V6Palette.paper.opacity(0.55))
                    .padding(.horizontal, 5)
                    .frame(height: 15)
                    .background(.white.opacity(0.1), in: Capsule())
            }

            switch activity.kind {
            case .working where activity.toolActivity != nil:
                if let tool = activity.toolActivity { ToolClosedActivityView(activity: tool) }
            case .finished:
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(IslandDesignPalette.Status.completed)
                    .symbolEffect(.bounce, value: activity.sessionID)
            case .meeting:
                if activity.meeting?.joinURL != nil {
                    Image(systemName: "video.fill")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(V6Palette.paper.opacity(0.55))
                        .accessibilityLabel("Has a call link")
                }
                Circle()
                    .fill(LiveActivityPalette.meetingColor(activity.meeting))
                    .frame(width: 6, height: 6)
                if let start = activity.meeting?.start {
                    // Minutes only: one redraw a minute, never per frame.
                    TimelineView(MeetingHeadsUpBanner.countdownSchedule(for: start)) { context in
                        Text(IslandLiveActivity.meetingCountdownText(start: start, now: context.date))
                            .font(.system(size: 10.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(V6Palette.paper.opacity(0.78))
                            .contentTransition(.numericText())
                    }
                }
            case .working, .needsApproval, .needsAnswer:
                if let since = activity.since {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(IslandLiveActivity.elapsedText(since: since, now: context.date))
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(timerColor)
                            .contentTransition(.numericText())
                    }
                }
            }
        }
        .fixedSize()
    }

    private var timerColor: Color {
        switch activity.kind {
        case .needsApproval: return IslandDesignPalette.Status.waitingForApproval
        case .needsAnswer:   return IslandDesignPalette.Status.waitingForAnswer
        default:             return V6Palette.paper.opacity(0.5)
        }
    }
}

private struct IslandMusicChipArtKey: EnvironmentKey {
    static let defaultValue: NSImage? = nil
}

extension EnvironmentValues {
    /// Album art for the live activity's music chip; nil hides the chip.
    var islandMusicChipArt: NSImage? {
        get { self[IslandMusicChipArtKey.self] }
        set { self[IslandMusicChipArtKey.self] = newValue }
    }
}

private struct IslandMusicSkipKey: EnvironmentKey {
    static let defaultValue: MusicSkipFeedback? = nil
}

extension EnvironmentValues {
    /// The swipe-to-skip in progress on the closed pill, if any. Trailing
    /// slots marked `musicSkipSlot` show the skip arrows in its place.
    var islandMusicSkip: MusicSkipFeedback? {
        get { self[IslandMusicSkipKey.self] }
        set { self[IslandMusicSkipKey.self] = newValue }
    }
}

extension View {
    /// Marks the pill's trailing slot (timer, right slot, waveform): after a
    /// swipe-to-skip its content fades out and the skip arrows fade in, in
    /// the same spot inside the pill.
    func musicSkipSlot(height: CGFloat, trailingInset: CGFloat = 0) -> some View {
        modifier(MusicSkipSlotModifier(height: height, trailingInset: trailingInset))
    }
}

private struct MusicSkipSlotModifier: ViewModifier {
    let height: CGFloat
    let trailingInset: CGFloat
    @Environment(\.islandMusicSkip) private var skip

    func body(content: Content) -> some View {
        content
            .opacity(skip == nil ? 1 : 0)
            .overlay(alignment: .trailing) {
                if let skip {
                    MusicSkipArrows(direction: skip.direction, height: height)
                        .padding(.trailing, trailingInset)
                        .id(skip.id)
                        .transition(.opacity)
                        .allowsHitTesting(false)
                }
            }
            .animation(.easeOut(duration: 0.16), value: skip?.id)
    }
}

/// The player's skip glyph (⏩ / ⏪) after a swipe-to-skip, its two triangles
/// lighting up in turn on a smooth eased wave in the direction the track
/// went. Core Animation runs the wave (no per-frame SwiftUI work); it sits
/// in the pill's trailing slot, so it has no backing of its own.
struct MusicSkipArrows: View {
    let direction: MusicSkipFeedback.Direction
    let height: CGFloat

    var body: some View {
        let glyph = MusicSkipArrowsLayout(height: height)
        MusicSkipArrowsLayerView(direction: direction, layout: glyph)
            .frame(width: glyph.width, height: height)
            .fixedSize()
            .accessibilityElement()
            .accessibilityLabel(direction == .next ? "Next track" : "Previous track")
    }
}

struct MusicSkipArrowsLayout: Equatable {
    let height: CGFloat
    var glyphSize: CGFloat { height * 0.34 }
    /// The triangles overlap slightly, like the player's ⏩.
    var step: CGFloat { glyphSize * 0.82 }
    var width: CGFloat { glyphSize + step + 2 }
}

private struct MusicSkipArrowsLayerView: NSViewRepresentable {
    let direction: MusicSkipFeedback.Direction
    let layout: MusicSkipArrowsLayout

    func makeNSView(context: Context) -> MusicSkipArrowsNSView { MusicSkipArrowsNSView() }

    func updateNSView(_ view: MusicSkipArrowsNSView, context: Context) {
        view.configure(direction: direction, layout: layout)
    }
}

final class MusicSkipArrowsNSView: NSView {
    /// One full wave (s); slot 1 trails slot 0 by `lag` of it.
    static let period: CFTimeInterval = 0.8
    private static let lag = 0.32

    private var triangles: [CALayer] = []
    private var configured: (MusicSkipFeedback.Direction, MusicSkipArrowsLayout)?

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Test seam.
    var runningAnimationKeys: [Set<String>] { triangles.map { Set($0.animationKeys() ?? []) } }

    func configure(direction: MusicSkipFeedback.Direction, layout: MusicSkipArrowsLayout) {
        if let configured, configured.0 == direction, configured.1 == layout, !triangles.isEmpty { return }
        configured = (direction, layout)
        rebuild()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if configured != nil { rebuild() }
    }

    private func rebuild() {
        guard let (direction, layout) = configured, let host = layer else { return }
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        triangles.forEach { $0.removeFromSuperlayer() }
        triangles = []
        // ⏪ is ⏩ mirrored, which also runs the wave right → left.
        host.sublayerTransform = direction == .next
            ? CATransform3DIdentity
            : CATransform3DMakeAffineTransform(
                CGAffineTransform(translationX: layout.width, y: 0).scaledBy(x: -1, y: 1)
            )

        guard let image = Self.triangleImage(pointSize: layout.glyphSize, scale: scale) else { return }
        let side = layout.glyphSize
        let originY = (layout.height - side) / 2
        let begin = host.convertTime(CACurrentMediaTime(), from: nil)
        for slot in 0..<2 {
            let triangle = CALayer()
            triangle.contents = image
            triangle.contentsGravity = .resizeAspect
            triangle.contentsScale = scale
            triangle.frame = CGRect(x: CGFloat(slot) * layout.step, y: originY, width: side, height: side)
            triangle.opacity = 0.3
            host.addSublayer(triangle)
            triangles.append(triangle)

            // sin² is a naturally eased bump: soft in, soft out.
            let samples = 16
            let bumps = (0...samples).map { index -> CGFloat in
                let phase = Double(index) / Double(samples)
                return CGFloat(pow(sin(phase * .pi), 2))
            }
            let glow = CAKeyframeAnimation(keyPath: "opacity")
            glow.values = bumps.map { 0.3 + 0.7 * $0 }
            let nudge = CAKeyframeAnimation(keyPath: "transform.translation.x")
            nudge.values = bumps.map { 1.5 * $0 }
            for animation in [glow, nudge] {
                animation.duration = Self.period
                animation.repeatCount = .infinity
                animation.beginTime = begin
                animation.timeOffset = Self.period * (1 - Double(slot) * Self.lag)
                animation.isRemovedOnCompletion = false
            }
            triangle.add(glow, forKey: "glow")
            triangle.add(nudge, forKey: "nudge")
        }
    }

    @MainActor private static var imageCache: [String: CGImage] = [:]

    @MainActor
    private static func triangleImage(pointSize: CGFloat, scale: CGFloat) -> CGImage? {
        let key = "\(pointSize)@\(scale)"
        if let cached = imageCache[key] { return cached }
        let configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .bold)
            .applying(.init(paletteColors: [NSColor(V6Palette.paper)]))
        guard let symbol = NSImage(systemSymbolName: "play.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration) else { return nil }
        let side = Int((pointSize * scale).rounded(.up))
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        )
        guard let rep else { return nil }
        rep.size = NSSize(width: pointSize, height: pointSize)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        // Fit the glyph's own aspect into the square, centred.
        let glyph = symbol.size
        let fit = min(pointSize / glyph.width, pointSize / glyph.height)
        let drawn = NSSize(width: glyph.width * fit, height: glyph.height * fit)
        symbol.draw(in: NSRect(
            x: (pointSize - drawn.width) / 2, y: (pointSize - drawn.height) / 2,
            width: drawn.width, height: drawn.height
        ))
        NSGraphicsContext.restoreGraphicsState()
        let image = rep.cgImage
        if imageCache.count > 16 { imageCache.removeAll() }
        imageCache[key] = image
        return image
    }
}
