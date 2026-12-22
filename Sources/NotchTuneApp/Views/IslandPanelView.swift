import SwiftUI
@preconcurrency import MarkdownUI
import NotchTuneCore

private struct NotificationContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct ContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// Auto-height container: renders content directly (auto-sizing).
/// When content exceeds maxHeight, wraps in ScrollView at fixed maxHeight.
private struct AutoHeightScrollView<Content: View>: View {
    let maxHeight: CGFloat
    @ViewBuilder let content: () -> Content
    @State private var contentHeight: CGFloat = 0

    private var isScrollable: Bool { contentHeight > maxHeight }

    var body: some View {
        // Always use ScrollView so the content gets unconstrained vertical
        // space for measurement.  Without this, a tight parent window can
        // cap the GeometryReader measurement, making long content appear
        // truncated instead of scrollable.
        ScrollView(.vertical) {
            content()
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(key: ContentHeightKey.self, value: geo.size.height)
                    }
                )
                .onPreferenceChange(ContentHeightKey.self) { height in
                    if height > 0 { contentHeight = height }
                }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(isScrollable ? .automatic : .hidden)
        .frame(height: contentHeight > 0 ? min(contentHeight, maxHeight) : nil)
    }
}

// MARK: - Row Height Estimation

extension AgentSession {
    /// Estimated row height matching `IslandSessionRow` layout for viewport sizing.
    func estimatedIslandRowHeight(at date: Date) -> CGFloat {
        let presence = islandPresence(at: date)
        // v8 list rows are full-width scan rows, not rounded cards.
        // Base: vertical padding (22) + headline (~17) + divider rounding.
        var height: CGFloat = 40
        guard presence != .inactive else { return height }
        if spotlightPromptLineText != nil { height += 17 }
        if spotlightActivityLineText != nil { height += 20 }
        // A finished turn's summary row (`TaskSummaryLine`, 14pt + spacing 4).
        if phase == .completed, taskSummary.map({ !$0.isEmpty }) == true { height += 18 }
        if let subagents = claudeMetadata?.activeSubagents, !subagents.isEmpty {
            height += 18
            height += CGFloat(subagents.count) * 18  // each subagent row (spacing 4 + text 14)
        }
        if let tasks = claudeMetadata?.activeTasks, !tasks.isEmpty {
            height += 17
            height += CGFloat(tasks.count) * 16  // each task row (spacing 3 + text 13)
        }
        return height
    }
}

// MARK: - Animations

// Open: the whole surface (background, outline, ears) grows out of the pill as
// one shape on a soft spring with a whisper of overshoot.
private let openAnimation  = Animation.spring(response: 0.42, dampingFraction: 0.8)
// Close: a fixed-length ease-in-out that lands EXACTLY on the notch at 0.4s
// (a spring's long settling tail left the corners peeking out beside the
// cutout just as the wings started to re-emerge).
private let closeAnimationDuration = CloseMorph.duration
private let closeAnimation = Animation.timingCurve(0.4, 0, 0.2, 1, duration: closeAnimationDuration)
private let popAnimation   = Animation.spring(response: 0.35, dampingFraction: 0.65)
private let openedSurfaceUnmountDelay = CloseMorph.surfaceUnmount

private struct ConditionalDrawingGroup: ViewModifier {
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.drawingGroup()
        } else {
            content
        }
    }
}

// MARK: - Main island view

struct IslandPanelView: View {
    nonisolated static let tabHitTargetHeight: CGFloat = 30
    private static let headerControlButtonSize: CGFloat = 22
    private static let headerControlSpacing: CGFloat = 8
    private static let headerControlCount = 2
    private static let headerHorizontalPadding: CGFloat = 18
    private static let headerTopPadding: CGFloat = 2
    private static let notchHeaderHorizontalPadding: CGFloat = 16
    private static let openedTabBarTopPadding: CGFloat = 10
    private static let openedTabBarBottomPadding: CGFloat = 8
    private static let notchLaneSafetyInset: CGFloat = 12
    private static let minimumRightUsageLaneWidth: CGFloat = 58

    var model: AppModel
    @Environment(\.openWindow) private var openWindow
    private var lang: LanguageManager { model.lang }

    @State private var isHovering = false
    @State private var showingQuitConfirmation = false
    @State private var isHoveringUsage = false
    /// Which provider the header usage cycler shows; clicking steps it.
    @AppStorage("island.usage.selectedProvider") private var selectedUsageProviderID = ""
    @State private var closedPillWidth: CGFloat = 0
    @State private var panelContentWidth: CGFloat = 484
    @State private var measuredMusicClipMetrics = MusicNotificationClipMetrics()
    @State private var keepsOpenedSurfaceMounted = false
    @State private var openedSurfaceMountGeneration: UInt64 = 0
    @State private var morphProgress: CGFloat = 0
    @State private var morphCompactTarget: MorphCompactTarget = .pill
    @State private var morphEmergeGeneration: UInt64 = 0

    /// Bumped after an opened-state window resize settles to force one fresh
    /// render of the glass backdrop (see `scheduleGlassResolve`).
    @State private var glassResolveTick = 0
    @State private var glassResolveDebounce: DispatchWorkItem?

    private var isOpened: Bool {
        model.notchStatus == .opened
    }

    private var usesOpenedVisualState: Bool {
        isOpened
    }

    private var shouldRenderOpenedSurface: Bool {
        usesOpenedVisualState || keepsOpenedSurfaceMounted
    }

    /// The closed-pill glyph isn't visible while the island is opened or while
    /// the pill is collapsed/hidden (fullscreen, auto-hidden) and not peeking.
    /// Freeze its per-frame animation in those states.
    private var closedGlyphPaused: Bool {
        usesOpenedVisualState || (model.shouldCollapseClosedNotch && !model.isPeeking)
    }

    private var isPopping: Bool {
        model.notchStatus == .popping
    }

    /// Single animation selection based on the current notch status.
    private var notchTransitionAnimation: Animation {
        switch model.notchStatus {
        case .opened:  return openAnimation
        case .closed:  return closeAnimation
        case .popping: return popAnimation
        }
    }

    /// Closed-island metrics for the active density. Also injected into the
    /// environment at the root so the pill views read the same set.
    private var chromeMetrics: IslandChromeMetrics {
        .metrics(for: model.islandDensity)
    }

    private var targetOverlayScreen: NSScreen? {
        let screens = NSScreen.screens
        if let targetScreenID = model.overlay.overlayPlacementDiagnostics?.targetScreenID,
           let screen = screens.first(where: { screenID(for: $0) == targetScreenID }) {
            return screen
        }

        // Diagnostics are not populated until the first placement pass. Mirror
        // the controller's resolution (explicit display choice, then the main
        // screen) so the closed height never briefly comes from a different
        // screen than the one the panel lands on.
        let selectionID = model.overlayDisplaySelectionID
        if selectionID != OverlayDisplayOption.automaticID,
           let screen = screens.first(where: { screenID(for: $0) == selectionID }) {
            return screen
        }

        return NSScreen.main ?? screens.first
    }

    private var isShowingMusicNotification: Bool {
        model.musicNotificationTrack != nil
    }

    private var isShowingCompactMusicView: Bool {
        model.shouldShowCompactMusicView && !isShowingMusicNotification
    }

    private var isShowingClosedMusicSurface: Bool {
        isShowingMusicNotification || isShowingCompactMusicView
    }

    /// What the closed notch shows (see `ClosedNotchState`).
    private var closedNotchState: ClosedNotchState {
        .resolve(
            showsMusicNotification: isShowingMusicNotification,
            showsCompactMusic: isShowingCompactMusicView,
            collapsesBehindNotch: model.shouldCollapseClosedNotch && !model.isPeeking,
            hasLiveActivity: liveActivityWingWidth > 0 || externalLiveActivityWidth > 0
        )
    }

    private var closedMusicSurfacePhase: V6ClosedMusicSurfacePhase {
        isShowingMusicNotification ? .notification : .compact
    }

    private var macbookPhysicalNotchWidth: CGFloat {
        targetOverlayScreen?.notchSize.width ?? closedNotchWidth
    }

    private var musicNotificationRightWingWidth: CGFloat {
        chromeMetrics.notchedMusicNotificationRightWingReserve()
    }

    /// Closed music surfaces draw their own pill; parent `GrowingNotchShape` uses
    /// agent wing metrics and misaligns / crops them if applied. Held back
    /// until the opened surface unmounts so a close still clips the panel
    /// content down into the notch instead of leaving it to spill past the
    /// shrinking background.
    private var usesClosedMusicSurfaceClip: Bool {
        isShowingClosedMusicSurface && !shouldRenderOpenedSurface
    }

    private var activeMusicClipMetrics: MusicNotificationClipMetrics {
        if measuredMusicClipMetrics.width > 0 {
            return measuredMusicClipMetrics
        }
        guard let track = model.musicNotificationTrack else { return .init() }
        let leftWing = chromeMetrics.notchedMusicNotificationLeftWingReserve(
            title: track.title,
            artist: track.artist,
            panelContentWidth: panelContentWidth,
            physicalNotchWidth: macbookPhysicalNotchWidth
        )
        let outer = chromeMetrics.estimatedMusicOuterWidth(
            for: isExternalDisplayPlacement ? .external : .macbook,
            track: track,
            physicalNotchWidth: macbookPhysicalNotchWidth,
            panelContentWidth: panelContentWidth
        )
        return MusicNotificationClipMetrics(width: outer, leftWingWidth: leftWing)
    }

    private var musicNotificationLeftWingWidth: CGFloat {
        activeMusicClipMetrics.leftWingWidth
    }

    /// Wing widths for the widened live-activity pill, or 0 when the pill is
    /// not showing a live activity (MacBook layout only). Asymmetric: the
    /// text wing grows, the timer wing stays tight; the notch-alignment offset
    /// keeps the gap centred on the physical cutout.
    private var liveActivityMaxWing: CGFloat {
        max(0, (panelContentWidth - macbookPhysicalNotchWidth) / 2)
    }

    private var macbookLiveActivity: IslandLiveActivity? {
        guard !isExternalDisplayPlacement, !isShowingClosedMusicSurface else { return nil }
        return model.islandLiveActivity
    }

    private var liveActivityLeftWingWidth: CGFloat {
        macbookLiveActivity?.leftWingWidth(metrics: chromeMetrics, maxWingWidth: liveActivityMaxWing) ?? 0
    }

    private var liveActivityRightWingWidth: CGFloat {
        guard let activity = macbookLiveActivity else { return 0 }
        return max(
            activity.rightWingWidth(metrics: chromeMetrics, maxWingWidth: liveActivityMaxWing),
            chromeMetrics.notchedClosedMinimumWingReserve
        )
    }

    private var liveActivityWingWidth: CGFloat { liveActivityLeftWingWidth }

    /// The lyrics feature's line for the music pill, when it's on.
    private var closedLyric: String? { (model.tools.module(.lyrics) as? LyricsModule)?.closedLine }

    private var compactClipLeftWingWidth: CGFloat {
        guard !isExternalDisplayPlacement else { return 0 }
        switch closedNotchState {
        case .musicNotification:
            return musicNotificationLeftWingWidth
        case .compactMusic:
            return chromeMetrics.notchedCompactMusicLeftWingReserve()
        case .hidden, .liveActivity, .pill:
            return liveActivityLeftWingWidth > 0 ? liveActivityLeftWingWidth : standardClosedWingReserve
        }
    }

    private var compactClipRightWingWidth: CGFloat {
        guard !isExternalDisplayPlacement else { return 0 }
        switch closedNotchState {
        case .musicNotification:
            return musicNotificationRightWingWidth
        case .compactMusic:
            return chromeMetrics.notchedCompactMusicRightWingReserve(showsLyric: closedLyric != nil)
        case .hidden, .liveActivity, .pill:
            return liveActivityRightWingWidth > 0 ? liveActivityRightWingWidth : standardClosedWingReserve
        }
    }

    /// The width the closed surface lays out against: the resting panel's.
    /// A notification card's window is narrower, and it stays that size
    /// through a close, which capped the wings short until the window grew.
    private func closedLayoutWidth(fallback: CGFloat) -> CGFloat {
        targetOverlayScreen.map { model.overlay.overlayPanelController.openedPanelWidth(for: $0) } ?? fallback
    }

    private var standardClosedWingReserve: CGFloat {
        let rightSlotWidth = model.islandClosedRightSlotContent()
            .map { V6RightSlotView.intrinsicWidth(of: $0) } ?? 0
        return chromeMetrics.notchedClosedWingReserve(rightSlotWidth: rightSlotWidth)
    }

    private var macbookNotchAlignmentOffsetX: CGFloat {
        guard !isExternalDisplayPlacement else { return 0 }
        switch closedNotchState {
        case .musicNotification:
            return -(musicNotificationLeftWingWidth - musicNotificationRightWingWidth) / 2
        case .compactMusic:
            let leftWing = chromeMetrics.notchedCompactMusicLeftWingReserve()
            let rightWing = chromeMetrics.notchedCompactMusicRightWingReserve(showsLyric: closedLyric != nil)
            return -(leftWing - rightWing) / 2
        case .hidden, .liveActivity, .pill:
            return -(compactClipLeftWingWidth - compactClipRightWingWidth) / 2
        }
    }

    private var externalLiveActivityWidth: CGFloat {
        guard isExternalDisplayPlacement,
              !isShowingClosedMusicSurface,
              let activity = model.islandLiveActivity else { return 0 }
        return min(
            activity.externalPillWidth(metrics: chromeMetrics, height: closedNotchHeight, minWidth: 70),
            panelContentWidth
        )
    }

    private var standardClosedPillClipWidth: CGFloat {
        if externalLiveActivityWidth > 0 {
            return externalLiveActivityWidth
        }
        if isExternalDisplayPlacement {
            return 360
        }
        if liveActivityLeftWingWidth > 0 {
            return liveActivityLeftWingWidth + macbookPhysicalNotchWidth + liveActivityRightWingWidth
        }
        let rightSlotWidth = model.islandClosedRightSlotContent()
            .map { V6RightSlotView.intrinsicWidth(of: $0) } ?? 0
        let wingReserve = chromeMetrics.notchedClosedWingReserve(rightSlotWidth: rightSlotWidth)
        return wingReserve * 2 + macbookPhysicalNotchWidth
    }

    private var closedSurfaceClipWidth: CGFloat {
        switch closedNotchState {
        case .musicNotification:
            if closedPillWidth > 0 { return closedPillWidth }
            if activeMusicClipMetrics.width > 0 { return activeMusicClipMetrics.width }
            return standardClosedPillClipWidth
        case .compactMusic:
            // The music pill only exists once the notch closes, so while a
            // close runs `closedPillWidth` still holds the agent pill's width.
            // Aiming there made the morph land short, then jump to size.
            if !isExternalDisplayPlacement {
                return chromeMetrics.notchedCompactMusicOuterWidth(
                    physicalNotchWidth: macbookPhysicalNotchWidth,
                    showsLyric: closedLyric != nil
                )
            }
            if closedPillWidth > 0, !shouldRenderOpenedSurface { return closedPillWidth }
            return min(
                chromeMetrics.estimatedExternalMusicWidth(track: model.playerManager.track, showsLyric: closedLyric != nil),
                panelContentWidth
            )
        case .liveActivity:
            return standardClosedPillClipWidth
        case .hidden, .pill:
            // Hidden can still hold a live activity (auto-hide, peek).
            if liveActivityWingWidth > 0 || externalLiveActivityWidth > 0 {
                return standardClosedPillClipWidth
            }
            return closedPillWidth > 0 ? closedPillWidth : standardClosedPillClipWidth
        }
    }

    private var closedSurfaceVerticalOffset: CGFloat {
        guard !usesOpenedVisualState else { return 0 }
        if model.isOverlayDisplayFullscreen { return -closedNotchHeight }
        return closedNotchState == .hidden ? -closedNotchHeight : 0
    }

    private var usesNotchAwareOpenedHeader: Bool {
        model.overlay.overlayPlacementDiagnostics?.mode == .notch
            || targetOverlayScreen?.isNotchedScreen ?? false
    }

    /// True when the closed island sits on an external (non-notched) display.
    /// The central black rectangle is otherwise aligned with the physical
    /// notch, so center content is only useful here.
    private var isExternalDisplayPlacement: Bool {
        if let mode = model.overlay.overlayPlacementDiagnostics?.mode {
            return mode == .topBar
        }
        // Fallback when diagnostics haven't been populated yet.
        return !(targetOverlayScreen?.isNotchedScreen ?? false)
    }

    private var openedHeaderButtonsWidth: CGFloat {
        Self.headerControlStripWidth(
            controlCount: Self.headerControlCount,
            buttonSize: Self.headerControlButtonSize,
            spacing: Self.headerControlSpacing
        ) + modelWeeklyUsageWidth
    }

    /// Room the per-model weekly caps take ahead of the header buttons.
    private var modelWeeklyUsageWidth: CGFloat {
        let font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .bold)
        return modelWeeklyUsage.reduce(0) { total, window in
            var text = "\(window.label) \(window.roundedUsedPercentage)%"
            if let resetsAt = window.resetsAt, let remaining = Self.compactRemaining(until: resetsAt) {
                text += " \(remaining)"
            }
            return total + IslandLiveActivity.textWidth(text, font: font) + 4 + Self.headerControlSpacing
        }
    }

    nonisolated static func headerControlStripWidth(
        controlCount: Int,
        buttonSize: CGFloat,
        spacing: CGFloat
    ) -> CGFloat {
        guard controlCount > 0 else { return 0 }
        return (buttonSize * CGFloat(controlCount))
            + (spacing * CGFloat(controlCount - 1))
    }

    private var openedHeaderHorizontalPadding: CGFloat {
        usesNotchAwareOpenedHeader ? Self.notchHeaderHorizontalPadding : Self.headerHorizontalPadding
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .top) {
                Color.clear

                notchContent(availableSize: geometry.size)
                    .frame(maxWidth: .infinity, alignment: .top)

                // File-drag approach hint: an unmistakable tray chip peeking out
                // under the notch (the pill's own 7% swell hides behind the
                // physical notch on MacBooks).
                if model.isFileDragHintReady {
                    HStack(spacing: 6) {
                        Image(systemName: "tray.and.arrow.down.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.85))
                        Text("Drop to hold")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.75))
                    }
                    .padding(.horizontal, 11)
                    .frame(height: 24)
                    .background(Color.black.opacity(0.92), in: Capsule())
                    .overlay(Capsule().stroke(.white.opacity(0.16), lineWidth: 0.75))
                    .frame(maxWidth: .infinity)
                    .padding(.top, closedNotchHeight + 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .animation(.spring(response: 0.32, dampingFraction: 0.72), value: model.isFileDragHintReady)
                    .allowsHitTesting(false)
                }

                // Guided-tour coach bubble: below the pill while closed, pinned
                // near the window's bottom edge (just under the open panel)
                // while open. The overlay window is always opened-size, so both
                // positions fit without a second panel.
                if model.tour.isActive {
                    TourCoachView(model: model)
                        .frame(
                            maxWidth: .infinity,
                            maxHeight: .infinity,
                            alignment: usesOpenedVisualState ? .bottom : .top
                        )
                        .padding(.bottom, usesOpenedVisualState ? 10 : 0)
                        .padding(.top, usesOpenedVisualState ? 0 : closedNotchHeight + 16)
                        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: model.tour.phase)
                        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: model.notchStatus)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // The Liquid Glass material drops to its plain-blur fallback
            // whenever the panel window animates its frame (dynamic content
            // height, tab switches) and only resolves back on a re-render —
            // previously that re-render was the user's next click. Re-resolve
            // it ourselves once the opened window's geometry settles.
            .onChange(of: geometry.size.height) { _, newHeight in
                scheduleGlassResolve(for: newHeight)
            }
        }
        .ignoresSafeArea()
        .opacity(model.isOverlayDisplayFullscreen ? 0 : 1)
        .allowsHitTesting(!model.isOverlayDisplayFullscreen)
        .preferredColorScheme(.dark)
        .environment(\.islandChromeMetrics, chromeMetrics)
        .environment(\.islandControlGlass, model.glassSettings.usesGlassControls)
        .environment(\.islandNotchEarRadius, closedEarRadius)
        .environment(\.islandMusicChipArt, model.islandMusicChipArt)
        .environment(\.islandCharacterMotion, model.islandCharacterMotion)
        .alert(model.lang.t("island.quit.confirmTitle"), isPresented: $showingQuitConfirmation) {
            Button(model.lang.t("island.quit.confirmAction"), role: .destructive) {
                model.quitApplication()
            }
            Button(model.lang.t("settings.general.cancel"), role: .cancel) {}
        } message: {
            Text(model.lang.t("island.quit.confirmMessage"))
        }
        .onAppear {
            syncOpenedSurfaceMount(with: model.notchStatus, immediate: true)
            morphProgress = model.notchStatus == .opened ? 1 : 0
            
            model.openSettingsWindow = { [openWindow] in
                openWindow(id: "settings")
            }
            model.openOnboardingWindow = { [openWindow] in
                openWindow(id: "onboarding")
            }
        }
        .onChange(of: model.notchStatus) { oldStatus, status in
            syncOpenedSurfaceMount(with: status)
            switch status {
            case .opened:
                // Open grows out of the pill the user is looking at.
                setMorphCompactTarget(.pill)
                withAnimation(openAnimation) { morphProgress = 1 }
            case .closed, .popping:
                // Close lands straight on what the notch is showing: the
                // music or agent pill at its own size, in one motion. Only
                // with nothing to show does it tuck into the hardware notch
                // (pops don't come from open).
                if oldStatus == .opened {
                    let tucks = closedNotchState.closesIntoHardwareNotch
                    setMorphCompactTarget(tucks ? .hardwareNotch : .pill)
                    if tucks {
                        scheduleWingsEmerge()
                    }
                }
                withAnimation(closeAnimation) { morphProgress = 0 }
                // The panel stops accepting mouse events once it closes, so
                // SwiftUI never delivers the matching hover exit — without
                // this the closed pill stays stuck at the hover scale.
                isHovering = false
            }
        }
        .onChange(of: model.musicNotificationTrack) { _, track in
            guard let track else {
                measuredMusicClipMetrics = .init()
                withAnimation(.easeInOut(duration: 0.58)) {
                    closedPillWidth = standardClosedPillClipWidth
                }
                return
            }
            seedClosedPillWidthForMusicNotification(track: track)
        }
    }

    @ViewBuilder
    private func notchContent(availableSize: CGSize) -> some View {
        // Window is always at opened size — use opened insets unconditionally.
        let panelShadowHorizontalInset = IslandChromeMetrics.openedShadowHorizontalInset
        let panelShadowBottomInset = IslandChromeMetrics.openedShadowBottomInset
        let layoutWidth = max(0, availableSize.width - (panelShadowHorizontalInset * 2))
        let layoutHeight = max(0, availableSize.height - panelShadowBottomInset)
        let resolvedPanelContentWidth = layoutWidth > 0 ? closedLayoutWidth(fallback: layoutWidth) : panelContentWidth

        let outerHorizontalPadding: CGFloat = 0
        let outerBottomPadding: CGFloat = 0
        let openedWidth = model.overlay.presentedContentWidth ?? max(0, layoutWidth - outerHorizontalPadding)
        let openedHeight = max(closedNotchHeight, layoutHeight - outerBottomPadding)
        // Read once per pass: each of these walks the wing math, which resolves
        // `model.islandLiveActivity` several times over.
        let compact = morphCompact
        let alignmentOffsetX = macbookNotchAlignmentOffsetX

        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                // Glass backdrop sits OUTSIDE the morph clip so the material
                // renders clear from the first frame (the animating clip is what
                // makes Liquid Glass flip between blur fallback and clear).
                if shouldRenderOpenedSurface {
                    openGlassBackground(width: openedWidth, height: openedHeight)
                        .allowsHitTesting(false)
                        // Identity change = fresh material render; resolves the
                        // blur fallback left behind by an animated window resize.
                        .id(glassResolveTick)
                }

                ZStack(alignment: .top) {
                    if shouldRenderOpenedSurface {
                        openedSurfaceContent(width: openedWidth, height: openedHeight)
                            .allowsHitTesting(usesOpenedVisualState)
                    }

                    v6ClosedSurface(panelContentWidth: resolvedPanelContentWidth)
                        // Always on the notch: resetting x while open made the
                        // pill slide sideways as it faded back in.
                        .offset(x: alignmentOffsetX, y: closedSurfaceVerticalOffset)
                        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: alignmentOffsetX)
                        .opacity(usesOpenedVisualState ? 0 : 1)
                        .animation(
                            usesOpenedVisualState
                                ? .easeOut(duration: 0.05)
                                // Comes back as the morph reaches the pill, and
                                // is solid before the backdrop behind it
                                // unmounts (`openedSurfaceUnmountDelay`), or
                                // the notch blinks empty between the two.
                                : .easeOut(duration: CloseMorph.pillFadeDuration).delay(CloseMorph.pillFadeDelay),
                            value: usesOpenedVisualState
                        )
                        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: model.isPeeking)
                        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: model.shouldCollapseClosedNotch)
                        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: isShowingMusicNotification)
                        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: closedLyric != nil)
                        .animation(.easeInOut(duration: 0.58), value: closedMusicSurfacePhase)
                        .allowsHitTesting(!usesOpenedVisualState)
                }
                .frame(maxWidth: .infinity, alignment: .top)
                .modifier(NotchSurfaceClipModifier(
                    usesMusicNotificationClip: usesClosedMusicSurfaceClip,
                    musicClipMetrics: activeMusicClipMetrics,
                    musicNotchGapWidth: isExternalDisplayPlacement ? 0 : macbookPhysicalNotchWidth,
                    morphProgress: morphProgress,
                    compactW: compact.width,
                    compactH: compact.height,
                    expandedW: openedWidth,
                    expandedH: openedHeight,
                    compactR: compact.radius,
                    compactLeftWingWidth: compact.leftWing,
                    compactNotchGapWidth: compact.notchGap,
                    compactEarRadius: compact.ear,
                    expandedEarRadius: openedEarRadius
                ))
            }
        }
        .scaleEffect(
            x: usesOpenedVisualState || !isHovering ? 1 : chromeMetrics.closedHoverScale.width,
            y: usesOpenedVisualState || !isHovering ? 1 : chromeMetrics.closedHoverScale.height,
            anchor: .top
        )
        // A soft spring instead of a linear ease so the pill "swells" toward the
        // cursor with a little surface-tension settle — the liquid peek before
        // it flows open.
        .animation(.spring(response: 0.32, dampingFraction: 0.68), value: isHovering)
        .padding(.horizontal, panelShadowHorizontalInset)
        .padding(.bottom, panelShadowBottomInset)
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(.spring(response: 0.32, dampingFraction: 0.68)) {
                isHovering = hovering
            }
        }
        .onTapGesture {
            if model.notchStatus != .opened {
                model.notchOpen(reason: .click)
            }
        }
        // `initial: true`: the panel is created at its final width, so without
        // it this never fired and every wing cap that reads `panelContentWidth`
        // stayed on the 484pt seed (live-activity and music titles truncated
        // far short of their budget).
        .onChange(of: layoutWidth, initial: true) { _, newWidth in
            if newWidth > 0 {
                panelContentWidth = closedLayoutWidth(fallback: newWidth)
            }
        }
    }

    /// Debounced: bump `glassResolveTick` ~0.3s after the last opened-state
    /// height change so the glass backdrop re-renders exactly once per settle
    /// (the resize animation streams height changes every frame).
    private func scheduleGlassResolve(for newHeight: CGFloat) {
        glassResolveDebounce?.cancel()
        guard model.notchStatus == .opened, morphProgress == 1 else { return }

        let work = DispatchWorkItem {
            guard model.notchStatus == .opened else { return }
            glassResolveTick &+= 1
        }
        glassResolveDebounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    private func syncOpenedSurfaceMount(with status: NotchStatus, immediate: Bool = false) {
        openedSurfaceMountGeneration &+= 1
        let generation = openedSurfaceMountGeneration

        switch status {
        case .opened:
            keepsOpenedSurfaceMounted = true
        case .closed, .popping:
            guard !immediate else {
                keepsOpenedSurfaceMounted = false
                return
            }

            DispatchQueue.main.asyncAfter(deadline: .now() + openedSurfaceUnmountDelay) {
                guard openedSurfaceMountGeneration == generation,
                      model.notchStatus != .opened else {
                    return
                }
                keepsOpenedSurfaceMounted = false
            }
        }
    }

    // MARK: - v6 closed surface

    /// Closed island per v6 spec. Renders the flat-top pill with the
    /// UnifiedBars glyph, respecting the user's right-slot / center-label
    /// preferences. AppModel is @Observable so any change to sessions /
    /// preferences re-renders this automatically; UnifiedBars runs its own
    /// TimelineView internally for bar animation.
    @ViewBuilder
    private func v6ClosedSurface(panelContentWidth: CGFloat) -> some View {
        // A ZStack, not a Group: a Group hands the caller's modifiers to each
        // branch, so the music pill (only allowed once the island closes) got
        // a fresh `.opacity(1)` on insertion and popped in at the very start
        // of the close instead of fading in with the delayed tuck.
        ZStack(alignment: .top) {
            if isShowingClosedMusicSurface {
                let layout: V6ClosedLayout = isExternalDisplayPlacement ? .external : .macbook
                let surfaceTrack = isShowingMusicNotification
                    ? musicNotificationDisplayTrack(model.musicNotificationTrack ?? model.playerManager.track)
                    : model.playerManager.track
                V6ClosedMusicSurface(
                    track: surfaceTrack,
                    albumArtNSImage: model.playerManager.track.nsAlbumArt,
                    isPlaying: model.playerManager.isPlaying,
                    phase: closedMusicSurfacePhase,
                    layout: layout,
                    height: closedNotchHeight,
                    physicalNotchWidth: layout == .macbook ? macbookPhysicalNotchWidth : 0,
                    panelContentWidth: panelContentWidth,
                    lyric: closedLyric,
                    glass: model.glassSettings.closedGlass(layout: layout)
                )
                .environment(\.islandEqualizer, model.tools.module(.equalizer) as? EqualizerModule)
                .id("closed-music-surface-\(surfaceTrack.title)|\(surfaceTrack.artist)|\(model.playerManager.track.artworkVersion)")
                .background(closedSurfaceWidthReader)
            } else {
                let layout: V6ClosedLayout = isExternalDisplayPlacement ? .external : .macbook
                let liveActivity = model.islandLiveActivity
                V6ClosedPill(
                    mode: model.islandClosedMode,
                    character: model.islandCharacter,
                    label: layout == .external ? model.islandClosedLabel() : nil,
                    rightSlot: model.islandClosedRightSlotContent(),
                    layout: layout,
                    height: closedNotchHeight,
                    physicalNotchWidth: layout == .macbook ? macbookPhysicalNotchWidth : 0,
                    minWidth: 70,
                    glass: model.glassSettings.closedGlass(layout: layout),
                    glyphPaused: closedGlyphPaused,
                    nudgeTrigger: model.nudgeTrigger,
                    glyphTint: model.islandClosedGlyphTint,
                    liveActivity: liveActivity,
                    liveLeftWingWidth: layout == .macbook ? liveActivityLeftWingWidth : 0,
                    liveRightWingWidth: layout == .macbook ? liveActivityRightWingWidth : 0
                )
                .scaleEffect(
                    x: isPopping ? chromeMetrics.closedPopScale.width : 1,
                    y: isPopping ? chromeMetrics.closedPopScale.height : 1,
                    anchor: .top
                )
                .animation(popAnimation, value: isPopping)
                .background(closedSurfaceWidthReader)
            }
        }
        // Swipe-to-skip feedback: the pill's own trailing slot (timer, right
        // slot, waveform) trades its content for the skip arrows.
        .environment(\.islandMusicSkip, usesOpenedVisualState ? nil : model.musicSkipFeedback)
        .onPreferenceChange(MusicNotificationClipMetricsKey.self) { metrics in
            guard isShowingMusicNotification, metrics.width > 0 else { return }
            measuredMusicClipMetrics = metrics
            updateClosedPillWidth(metrics.width, fromMusicNotification: true)
        }
        // File drag in the approach zone: grow slightly to signal the shelf is
        // ready to catch the file (the character hop rides nudgeTrigger).
        .scaleEffect(
            x: model.isFileDragHintReady ? chromeMetrics.closedFileDragHintScale.width : 1,
            y: model.isFileDragHintReady ? chromeMetrics.closedFileDragHintScale.height : 1,
            anchor: .top
        )
        .animation(.spring(response: 0.32, dampingFraction: 0.62), value: model.isFileDragHintReady)
    }

    private var closedSurfaceWidthReader: some View {
        GeometryReader { geo in
            Color.clear
                .onAppear {
                    updateClosedPillWidth(geo.size.width)
                }
                .onChange(of: geo.size.width) { _, newWidth in
                    updateClosedPillWidth(newWidth)
                }
        }
    }

    private func musicNotificationDisplayTrack(_ notificationTrack: PlayerTrack) -> PlayerTrack {
        let liveTrack = model.playerManager.track
        guard liveTrack.matchesMetadata(notificationTrack) else { return notificationTrack }
        var merged = notificationTrack
        merged.albumArt = liveTrack.albumArt
        merged.nsAlbumArt = liveTrack.nsAlbumArt
        merged.avgAlbumColor = liveTrack.avgAlbumColor
        return merged
    }

    private func seedClosedPillWidthForMusicNotification(track: PlayerTrack) {
        let layout: V6ClosedLayout = isExternalDisplayPlacement ? .external : .macbook
        let estimatedWidth = chromeMetrics.estimatedMusicOuterWidth(
            for: layout,
            track: track,
            physicalNotchWidth: macbookPhysicalNotchWidth,
            panelContentWidth: panelContentWidth
        )
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            closedPillWidth = estimatedWidth
        }
    }

    private func updateClosedPillWidth(_ width: CGFloat, fromMusicNotification: Bool = false) {
        guard width > 0 else { return }
        // The controller centres the hit area on the notch, so an asymmetric
        // live-activity pill needs the wider wing mirrored on both sides.
        if liveActivityLeftWingWidth > 0 {
            model.measuredClosedSurfaceWidth = 2 * max(liveActivityLeftWingWidth, liveActivityRightWingWidth)
                + macbookPhysicalNotchWidth
        } else {
            model.measuredClosedSurfaceWidth = width
        }
        if isShowingMusicNotification && !fromMusicNotification {
            return
        }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            closedPillWidth = width
        }
    }

    // MARK: - Opened surface

    private var openedSurfaceShape: OpenedIslandSurfaceShape {
        OpenedIslandSurfaceShape(topProfile: usesNotchAwareOpenedHeader ? .notch : .topBar)
    }

    /// The Liquid Glass backdrop. Rendered full-size and OUTSIDE the morph clip
    /// so the material renders clear from the first frame instead of flipping
    /// between the blur fallback and clear as the clip animates open. Opacity is
    /// identity (1.0) on open (no offscreen compositing → no frosted fallback),
    /// fading out only on close.
    @ViewBuilder
    private func openGlassBackground(width openedWidth: CGFloat, height openedHeight: CGFloat) -> some View {
        let surfaceShape = morphShape(openedWidth: openedWidth, openedHeight: openedHeight)
        IslandSurfaceBackground(shape: surfaceShape, glass: model.glassSettings.openGlass)
            .overlay {
                surfaceShape
                    .stroke(Color.white.opacity(0.07), lineWidth: 1)
            }
            .frame(width: openedWidth, height: openedHeight)
            .overlay {
                if model.islandActiveTab == .music, let tintArt = model.musicTabTintArt {
                    // Pin the (aspect-fill, oversized) cover to the panel's
                    // frame BEFORE clipping: `clipShape` lays its path out in
                    // the clipped view's own bounds, and the morph shape has
                    // fixed panel dimensions, so clipping the overflowing
                    // image directly shifted the tint up into a hard band.
                    Color.clear
                        .overlay {
                            Image(nsImage: tintArt)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .blur(radius: 20)
                                .opacity(0.12)
                        }
                        .clipShape(surfaceShape)
                        .allowsHitTesting(false)
                }
            }
            // No fade either way: the surface starts as the pill's own
            // outline and shrinks back onto it exactly, so it is always either
            // the panel or hidden under the solid pill. (A fade here left a
            // translucent ghost behind the pill at the tail of the close.)
    }

    /// The one outline the surface morphs through: closed pill (anchored on
    /// the physical notch) → opened panel, with the outward top curve.
    private func morphShape(openedWidth: CGFloat, openedHeight: CGFloat) -> GrowingNotchShape {
        let compact = morphCompact
        return GrowingNotchShape(
            progress: morphProgress,
            compactW: compact.width,
            compactH: compact.height,
            expandedW: openedWidth,
            expandedH: openedHeight,
            compactR: compact.radius,
            expandedR: OpenedIslandSurfaceShape.openedBottomRadius,
            compactLeftWingWidth: compact.leftWing,
            compactNotchGapWidth: compact.notchGap,
            compactEarRadius: compact.ear,
            expandedEarRadius: openedEarRadius,
            topOverscan: Self.surfaceTopOverscan
        )
    }

    // MARK: - Morph compact target

    enum MorphCompactTarget {
        /// The closed pill with its wings (open starts here; resting state).
        case pill
        /// The physical cutout (close ends here on a MacBook).
        case hardwareNotch
    }

    /// The close tucks into a rect a hair INSIDE the hardware notch (and
    /// with rounder corners than it) so no edge, corner or ear is left
    /// peeking out beside the cutout at the end of the animation.
    private static let hardwareNotchTuckInset: CGFloat = 2
    private static let hardwareNotchTuckBottomRadius: CGFloat = 12

    /// When the wings start growing back out after a close tucks in: just
    /// as the close spring settles onto the notch.
    private static let wingsEmergeDelay: TimeInterval = closeAnimationDuration + 0.03
    private static let wingsEmergeAnimation = Animation.spring(response: 0.38, dampingFraction: 0.82)

    /// Compact geometry for the current target. External displays have no
    /// hardware notch, so they always use the pill.
    private var morphCompact: (
        width: CGFloat, height: CGFloat, leftWing: CGFloat, notchGap: CGFloat, radius: CGFloat, ear: CGFloat
    ) {
        if morphCompactTarget == .hardwareNotch, !isExternalDisplayPlacement {
            let inset = Self.hardwareNotchTuckInset
            // leftWing = -inset keeps the notch gap centred on the cutout
            // (gap stays the full notch width) while the body is 2·inset
            // narrower; ears go to zero so nothing flares past the notch.
            return (
                macbookPhysicalNotchWidth - inset * 2,
                closedNotchHeight - inset,
                -inset,
                macbookPhysicalNotchWidth,
                Self.hardwareNotchTuckBottomRadius,
                0
            )
        }
        return (
            closedSurfaceClipWidth,
            closedNotchHeight,
            compactClipLeftWingWidth,
            isExternalDisplayPlacement ? 0 : macbookPhysicalNotchWidth,
            closedNotchHeight / 2,
            closedEarRadius
        )
    }

    /// Swap the compact target without animating the swap itself (the
    /// open / close spring that follows carries the motion).
    private func setMorphCompactTarget(_ target: MorphCompactTarget) {
        morphEmergeGeneration &+= 1
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { morphCompactTarget = target }
    }

    private func scheduleWingsEmerge() {
        let generation = morphEmergeGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.wingsEmergeDelay) {
            guard generation == morphEmergeGeneration,
                  model.notchStatus != .opened,
                  morphCompactTarget == .hardwareNotch else { return }
            withAnimation(Self.wingsEmergeAnimation) { morphCompactTarget = .pill }
        }
    }

    /// How far the surface background reaches above the screen's top edge
    /// (see `GrowingNotchShape.topOverscan`).
    private static let surfaceTopOverscan: CGFloat = 6

    private var closedEarRadius: CGFloat {
        model.islandNotchTopCurve ? IslandChromeMetrics.closedEarRadius : 0
    }

    private var openedEarRadius: CGFloat {
        model.islandNotchTopCurve ? IslandChromeMetrics.openedEarRadius : 0
    }

    /// The opened panel content (header + tab content). Lives INSIDE the morph
    /// clip so it grows/collapses with the open/close animation; the glass
    /// backdrop behind it stays full-size.
    @ViewBuilder
    private func openedSurfaceContent(width openedWidth: CGFloat, height openedHeight: CGFloat) -> some View {
        let surfaceShape = openedSurfaceShape
        VStack(spacing: 0) {
            openedHeaderContent
                .frame(height: closedNotchHeight)
                // A click up here is outside the tab bar: it leaves arrange
                // mode (and still reaches the header's own buttons).
                .simultaneousGesture(
                    TapGesture().onEnded {
                        withAnimation(.smooth(duration: 0.25)) {
                            model.endArrangingIslandTabs()
                            model.endArrangingVitals()
                        }
                    },
                    including: model.isArrangingIslandTabs || model.isArrangingVitals ? .all : .subviews
                )

            openedContent
                .frame(width: openedWidth)
                .frame(maxHeight: max(0, openedHeight - closedNotchHeight), alignment: .top)
                .clipped()
        }
        .id(usesNotchAwareOpenedHeader)
        .frame(width: openedWidth, height: openedHeight, alignment: .top)
        .clipShape(surfaceShape)
        .scaleEffect(usesOpenedVisualState ? 1 : 0.97, anchor: .top)
        .opacity(usesOpenedVisualState ? 1 : 0)
        .animation(
            usesOpenedVisualState
                // Emerge softly *with* the expansion (earlier start, longer
                // easeOut) so the content surfaces as the panel spreads instead
                // of popping in once it has settled.
                ? .easeOut(duration: 0.22).delay(0.07)
                : .easeInOut(duration: 0.20),
            value: usesOpenedVisualState
        )
    }

    // MARK: - Closed state

    private var closedNotchWidth: CGFloat {
        (targetOverlayScreen ?? NSScreen.screens.first(where: { $0.isNotchedScreen }))?.notchSize.width ?? NSScreen.externalDisplayNotchWidth
    }

    /// Single source of truth shared with the controller's `notchRect`:
    /// `NSScreen.closedIslandHeight(density:)`.
    private var closedNotchHeight: CGFloat {
        (targetOverlayScreen ?? NSScreen.screens.first(where: { $0.isNotchedScreen }))?
            .closedIslandHeight(density: model.islandDensity) ?? 24
    }

    @ViewBuilder
    private var openedHeaderContent: some View {
        if usesNotchAwareOpenedHeader {
            GeometryReader { geometry in
                let providers = openedUsageProviders
                let metrics = openedHeaderMetrics(for: geometry.size.width)

                HStack(spacing: 0) {
                    // Every usage chip lives together in the left lane. The
                    // lane ends exactly at the physical notch's left edge
                    // (openedHeaderMetrics), so overflow fades out there and
                    // the chips scroll — swipe to move between them.
                    usageLaneView(providers, alignment: .leading)
                        .frame(width: metrics.leftUsageWidth, alignment: .leading)

                    Color.clear
                        .frame(width: metrics.centerGapWidth)

                    openedHeaderButtons
                        .frame(width: metrics.rightLaneWidth, alignment: .trailing)
                }
                .padding(.horizontal, openedHeaderHorizontalPadding)
                .padding(.top, Self.headerTopPadding)
            }
        } else {
            HStack(spacing: 12) {
                openedUsageSummary
                    .frame(maxWidth: .infinity, alignment: .leading)

                openedHeaderButtons
            }
            .padding(.leading, openedHeaderHorizontalPadding)
            .padding(.trailing, openedHeaderHorizontalPadding)
            .padding(.top, Self.headerTopPadding)
        }
    }

    private var openedHeaderButtons: some View {
        HStack(spacing: Self.headerControlSpacing) {
            // Figma-style: a downloaded update waits behind one click.
            if let version = model.updateChecker.readyVersion {
                Button {
                    model.updateChecker.installAndRelaunch()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.down.circle.fill")
                        Text(model.lang.t("island.update.ready"))
                    }
                }
                .buttonStyle(IslandCompactButtonStyle(tint: IslandDesignPalette.Status.completed, haptic: .confirm))
                .fixedSize()
                .help(model.lang.t("island.update.ready.help", version))
                .accessibilityLabel(model.lang.t("island.update.ready.help", version))
                .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }

            ForEach(modelWeeklyUsage) { window in
                usageWindowText(window, showsReset: true)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.trailing, 4)
                    .help("\(window.label) weekly limit")
            }

            headerIconButton(
                systemName: "gearshape.fill",
                tint: .white.opacity(0.62),
                accessibilityLabel: "Settings"
            ) {
                model.showSettings()
            }

            headerIconButton(
                systemName: "power",
                tint: .white.opacity(0.62),
                accessibilityLabel: model.lang.t("island.quit.confirmTitle")
            ) {
                showingQuitConfirmation = true
            }
        }
        .islandGlassContainer(
            enabled: model.glassSettings.usesGlassControls,
            spacing: Self.headerControlSpacing
        )
    }

    private func headerIconButton(
        systemName: String,
        tint: Color,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 10, weight: .semibold))
                .frame(width: Self.headerControlButtonSize, height: Self.headerControlButtonSize)
        }
        .buttonStyle(IslandGlassIconButtonStyle(
            fallbackFill: .white.opacity(0.08),
            foreground: model.glassSettings.usesGlassControls ? .white.opacity(0.78) : tint
        ))
        // Required: the old `?? systemName` fallback made VoiceOver read the
        // gear as "gearshape.fill".
        .accessibilityLabel(accessibilityLabel)
    }

    private var openedContent: some View {
        Group {
            if model.overlay.presentedOpenReason == .drag {
                fileDragTargetContent
                    .transition(.opacity)
            } else if model.overlay.presentedSurface == .notice {
                noticeBanner
                    .transition(.opacity)
            } else if model.overlay.presentedSurface == .whatsNew, let entry = model.whatsNew.entry {
                WhatsNewCardView(
                    entry: entry,
                    pageIndex: model.whatsNew.pageIndex,
                    onBack: { model.whatsNew.back() },
                    onNext: { model.advanceWhatsNew() },
                    onClose: { model.closeWhatsNew() },
                    onSelectPage: { model.whatsNew.go(to: $0) },
                    onAction: { model.performWhatsNewAction($0) }
                )
                .padding(.horizontal, sessionListSideInset)
                .transition(.opacity)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    // Notifications are toasts, not a browsing surface: no
                    // tab bar, the card starts right under the notch.
                    if !isNotificationMode {
                        islandTabBar
                            .padding(.horizontal, sessionListSideInset)
                            .padding(.top, Self.openedTabBarTopPadding)
                            .padding(.bottom, Self.openedTabBarBottomPadding)

                        noticeBanner
                            .padding(.bottom, OverlayPanelController.noticeBannerBottomInset)
                    }

                    switch model.islandActiveTab {
                    case .agents:
                        agentsContent
                            .frame(maxWidth: .infinity)
                    case .music:
                        VStack(spacing: 0) {
                            MusicPanelView(
                                playerManager: model.playerManager,
                                horizontalPadding: toolHorizontalPadding
                            )
                            ToolSlot(host: model.tools, home: .music, isLive: model.notchStatus == .opened)
                                .padding(.horizontal, toolHorizontalPadding)
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                                    model.measuredMusicSlotHeight = $0
                                }
                        }
                        .transition(Self.tabContentTransition)
                        .frame(maxWidth: .infinity)
                    case .mirror:
                        MirrorPanelView(
                            camera: model.mirror,
                            isLive: model.notchStatus == .opened,
                            horizontalPadding: usesNotchAwareOpenedHeader
                                ? Self.notchHeaderHorizontalPadding
                                : 16,
                            relayout: { model.overlay.refreshOverlayPlacementIfVisible() }
                        )
                        .transition(Self.tabContentTransition)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    case .system:
                        // Scrolls only when a layout outgrows the panel's
                        // height cap (a short screen, an odd widget order);
                        // otherwise the panel is sized to fit it.
                        ScrollView(.vertical) {
                            SystemPanelView(
                                sampler: model.systemMetrics,
                                layoutStore: model.vitalsLayout,
                                isLive: model.notchStatus == .opened,
                                horizontalPadding: usesNotchAwareOpenedHeader
                                    ? Self.notchHeaderHorizontalPadding
                                    : 16,
                                lang: lang,
                                arrange: model.vitalsArrangeControl
                            )
                            .environment(model.fans)
                        }
                        .scrollBounceBehavior(.basedOnSize)
                        .transition(Self.tabContentTransition)
                        .frame(maxWidth: .infinity)
                        .onPreferenceChange(SystemContentHeightKey.self) { height in
                            if height > 0 {
                                model.measuredSystemContentHeight = height
                            }
                        }
                    case .gadgets:
                        // Scrolls past the panel's height cap, like Vitals.
                        ScrollView(.vertical) {
                            GadgetsPanelView(
                                feature: model.gadgets,
                                tools: model.tools,
                                isLive: model.notchStatus == .opened,
                                horizontalPadding: usesNotchAwareOpenedHeader
                                    ? Self.notchHeaderHorizontalPadding
                                    : 16,
                                lang: lang
                            )
                        }
                        .scrollBounceBehavior(.basedOnSize)
                        .transition(Self.tabContentTransition)
                        .frame(maxWidth: .infinity)
                        .onPreferenceChange(GadgetsContentHeightKey.self) { height in
                            if height > 0 {
                                model.measuredGadgetsContentHeight = height
                            }
                        }
                    case .tools, .shelf:
                        let tab = model.islandActiveTab
                        ScrollView(.vertical) {
                            ToolHomePanelView(
                                host: model.tools,
                                home: tab == .shelf ? .shelf : .tools,
                                isLive: model.notchStatus == .opened,
                                horizontalPadding: toolHorizontalPadding
                            )
                        }
                        .id(tab)
                        .scrollBounceBehavior(.basedOnSize)
                        .transition(Self.tabContentTransition)
                        .frame(maxWidth: .infinity)
                        .onPreferenceChange(ToolHomeContentHeightKey.self) { height in
                            if height > 0 {
                                model.measuredToolContentHeights[tab] = height
                            }
                        }
                    }
                }
                .overlay(alignment: .top) {
                    if model.isArrangingIslandTabs && !isNotificationMode {
                        arrangeModeContentCover
                    }
                }
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: model.overlay.presentedOpenReason)
        .animation(.smooth(duration: 0.35, extraBounce: 0.1), value: model.islandActiveTab)
        .animation(.smooth(duration: 0.25), value: model.isArrangingIslandTabs)
    }

    private var toolHorizontalPadding: CGFloat {
        usesNotchAwareOpenedHeader ? Self.notchHeaderHorizontalPadding : 16
    }

    /// Usage and limits, under the sessions.
    private var agentsToolSlot: some View {
        ToolSlot(host: model.tools, home: .agents, isLive: model.notchStatus == .opened)
            .padding(.horizontal, sessionListSideInset)
            .padding(.vertical, 6)
    }

    /// The notice, while there is one (nothing, padding included, otherwise).
    @ViewBuilder
    private var noticeBanner: some View {
        if let notice = model.overlay.presentedNotice {
            NoticeBanner(
                notice: notice,
                onAction: { model.performNoticeAction() },
                onDismiss: { model.dismissNotice() }
            )
            .padding(.horizontal, sessionListSideInset)
            .transition(.opacity)
        }
    }

    private var fileDragTargetContent: some View {
        VStack(spacing: 8) {
            Image(systemName: "tray.and.arrow.down.fill")
                .font(.system(size: 23, weight: .light))
                .foregroundStyle(.white.opacity(0.46))
                .symbolEffect(.pulse)

            Text("Throw anything in")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.68))

            Text("Release to put it on the Shelf")
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.3))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.white.opacity(0.018))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(
                    .white.opacity(0.13),
                    style: StrokeStyle(lineWidth: 0.75, dash: [6, 5])
                )
                .padding(7)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Drop files to put them on the Shelf")
    }

    /// The tab bar, with its press-and-hold arrange mode (`IslandTabBar`).
    private var islandTabBar: some View {
        IslandTabBar(model: model, usesGlass: model.glassSettings.usesGlassControls)
    }

    /// While the tabs are being arranged, the tab's content below the bar
    /// dims and stops taking clicks; a click there leaves arrange mode.
    private var arrangeModeContentCover: some View {
        VStack(spacing: 0) {
            Color.clear
                .frame(height: Self.openedTabBarTopPadding + Self.tabHitTargetHeight + Self.openedTabBarBottomPadding)
                .allowsHitTesting(false)
            Color.black.opacity(0.32)
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(.smooth(duration: 0.25)) { model.endArrangingIslandTabs() }
                }
                .accessibilityHidden(true)
        }
        .transition(.opacity)
    }

    private var showsInstallHooksHint: Bool {
        !model.hasAnyInstalledAgent && !isNotificationMode && !HarnessHeadless.isShowcase
    }

    /// The bridge didn't start, once its notice has been waved off (the
    /// notice says the same thing, with the same button).
    private var showsBridgeDownHint: Bool {
        model.bridgeStartFailed && model.notice?.action != .retryBridge && !isNotificationMode
    }

    /// The populated list renders the hint itself (see `sessionList`) so the
    /// measured height that sizes the panel includes it.
    private var showsSessionRows: Bool {
        !model.shouldShowSessionBootstrapPlaceholder && !model.islandListSessions.isEmpty
    }

    private var agentsContent: some View {
        VStack(spacing: 8) {
            if !showsSessionRows {
                meetingBanner(top: 8, bottom: 0)
            }

            if showsBridgeDownHint, !showsSessionRows {
                bridgeDownHint
                    .padding(.horizontal, sessionListSideInset)
                    .padding(.top, 8)
            } else if showsInstallHooksHint, !showsSessionRows {
                installHooksHint
                    .padding(.horizontal, sessionListSideInset)
                    .padding(.top, 8)
            }

            if model.shouldShowSessionBootstrapPlaceholder {
                sessionBootstrapPlaceholder
                    .padding(.horizontal, sessionListSideInset)
                    .padding(.top, 8)
            } else if model.islandListSessions.isEmpty {
                // Fills the room there is, and scrolls once the cards under
                // it need more than the screen has.
                GeometryReader { room in
                    ScrollView(.vertical) {
                        VStack(spacing: 8) {
                            emptyState
                                .padding(.horizontal, sessionListSideInset)
                                .padding(.top, 8)
                            if !isNotificationMode {
                                agentsToolSlot
                                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                                        model.measuredAgentsSlotHeight = $0
                                    }
                            }
                        }
                        .frame(minHeight: room.size.height)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                }
            } else {
                sessionList
            }
        }
        .padding(.bottom, 0)
        .transition(Self.tabContentTransition)
    }

    /// The next meeting, while its calendar heads-up is on (nothing, padding
    /// included, otherwise).
    @ViewBuilder
    private func meetingBanner(top: CGFloat, bottom: CGFloat) -> some View {
        if let meeting = model.calendar.headsUp, !isNotificationMode {
            MeetingHeadsUpBanner(
                meeting: meeting,
                onJoin: meeting.joinURL == nil ? nil : { model.calendar.joinHeadsUp() },
                onDismiss: { model.calendar.dismissHeadsUp() }
            )
            .padding(.horizontal, sessionListSideInset)
            .padding(.top, top)
            .padding(.bottom, bottom)
            .transition(.opacity)
        }
    }

    /// Tab swaps fade while gently scaling up from the top edge, so a tab reads
    /// as growing into place rather than hard-cutting to the next one.
    private static let tabContentTransition: AnyTransition = .opacity.combined(
        with: .scale(scale: 0.97, anchor: .top)
    )

    /// Persistent hint at the top of the expanded island while no agent
    /// hooks are installed. Decoupled from session presence — process
    /// discovery routinely surfaces sessions even on a freshly cleaned
    /// install, so the empty-state branch alone never reaches users who
    /// already run an agent.
    private var bridgeDownHint: some View {
        Button {
            model.retryBridgeStart()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "bolt.horizontal.circle")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(IslandDesignPalette.Status.waitingAggregate)
                Text("NotchTune can't hear your agents: its local bridge is down. Tap to try again.")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.4))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: IslandRadius.inner, style: .continuous)
                    .fill(.white.opacity(0.055))
                    .overlay(
                        RoundedRectangle(cornerRadius: IslandRadius.inner, style: .continuous)
                            .stroke(.white.opacity(0.08), lineWidth: 0.5)
                    )
            )
        }
        .buttonStyle(NotchPlainButtonStyle())
    }

    private var installHooksHint: some View {
        Button {
            model.showOnboarding()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text(model.lang.t("island.hint.installHooks"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.4))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: IslandRadius.inner, style: .continuous)
                    .fill(Color.accentColor.opacity(0.14))
                    .overlay(
                        RoundedRectangle(cornerRadius: IslandRadius.inner, style: .continuous)
                            .stroke(Color.accentColor.opacity(0.35), lineWidth: 0.5)
                    )
            )
        }
        .buttonStyle(NotchPlainButtonStyle())
    }

    private var sessionBootstrapPlaceholder: some View {
        VStack(spacing: 12) {
            Spacer()
            ProgressView()
                .progressViewStyle(.circular)
                .tint(.white.opacity(0.7))
                .scaleEffect(0.8)
            Text(model.lang.t("island.checkingTerminals"))
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.white.opacity(0.58))
            Text(model.lang.t("island.terminalOwnership"))
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.28))
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Spacer()
            Text(model.lang.t("island.noTerminals"))
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.white.opacity(0.4))
            Text(model.recentSessions.isEmpty
                ? model.lang.t("island.startAgent")
                : model.lang.t("island.recentSessions"))
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.25))
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private var actionableSessionID: String? {
        model.overlay.presentedSurface.sessionID
    }

    /// The card on the panel, which stays until a close has finished.
    private var presentedCardSession: AgentSession? {
        actionableSessionID.flatMap { model.state.session(id: $0) }
    }

    /// Whether the panel was opened by a notification (show only actionable session + footer).
    private var isNotificationMode: Bool {
        model.overlay.presentedOpenReason == .notification && actionableSessionID != nil
    }

    /// Screen-fraction budget for the current notification surface (see
    /// `NotificationSurfaceMetrics`); the window controller clamps to the same
    /// number so the view and the panel agree.
    private var notificationContentHeightCap: CGFloat {
        let screenHeight = targetOverlayScreen?.frame.height ?? 900
        return NotificationSurfaceMetrics.maxContentHeight(
            screenHeight: screenHeight,
            notchHeight: closedNotchHeight,
            phase: presentedCardSession?.phase
        )
    }

    private var sessionListSideInset: CGFloat {
        usesNotchAwareOpenedHeader ? Self.notchHeaderHorizontalPadding : 16
    }

    private var sessionList: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let referenceDate = context.date

            if isNotificationMode {
                // Notification mode: the card sizes itself (measured below and
                // fed back into the window height). Past the screen-fraction
                // budget it scrolls internally instead of growing the window.
                let cap = notificationContentHeightCap
                let content = sessionListContent(referenceDate: referenceDate)
                    .padding(.vertical, 2)
                    .background(
                        GeometryReader { geo in
                            Color.clear.preference(
                                key: NotificationContentHeightKey.self,
                                value: geo.size.height
                            )
                        }
                    )
                    .onPreferenceChange(NotificationContentHeightKey.self) { height in
                        if height > 0 {
                            model.measuredNotificationContentHeight = height
                        }
                    }

                // Always the same ScrollView (only its height and indicators
                // change): switching between a scrolling and a plain branch
                // re-created the card whenever it crossed the cap, wiping its
                // state (a collapse undone, an "Other" pick dropped).
                let measured = model.measuredNotificationContentHeight
                ScrollView(.vertical) {
                    content
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicators(measured > cap ? .automatic : .hidden)
                .frame(height: measured > 0 ? min(measured, cap) : nil)
                .onHover { hovering in
                    if hovering {
                        model.notePointerInsideIslandSurface()
                    } else {
                        model.handlePointerExitedIslandSurface()
                    }
                }
            } else {
               // The window is capped at the screen (agentsContentHeightCap);
               // past it the list scrolls instead of being clipped. Always the
               // same ScrollView — only its height changes — so crossing the
               // cap never re-creates the rows.
               let agentsCap = model.agentsContentHeightCap ?? .infinity
               let agentsMeasured = model.measuredAgentsContentHeight
               ScrollView(.vertical) {
               VStack(spacing: 0) {
                   // Inside the measured stack: outside it, the window was
                   // sized without the hint and the last rows were clipped.
                   meetingBanner(top: 8, bottom: 4)

                   if showsBridgeDownHint {
                       bridgeDownHint
                           .padding(.horizontal, sessionListSideInset)
                           .padding(.top, 8)
                           .padding(.bottom, 8)
                   } else if showsInstallHooksHint {
                       installHooksHint
                           .padding(.horizontal, sessionListSideInset)
                           .padding(.top, 8)
                           .padding(.bottom, 8)
                   }

                   sessionPanelHeader(referenceDate: referenceDate)

                   VStack(spacing: 0) {
                       sessionRowsContent(referenceDate: referenceDate)
                   }

                   sessionPanelFooter

                   if !isNotificationMode {
                       agentsToolSlot
                   }
               }
               .padding(.vertical, 2)
               .fixedSize(horizontal: false, vertical: true)
               .background(
                   GeometryReader { geo in
                       Color.clear.preference(
                           key: AgentsContentHeightKey.self,
                           value: geo.size.height
                       )
                   }
               )
               .onPreferenceChange(AgentsContentHeightKey.self) { height in
                   if height > 0 {
                       model.measuredAgentsContentHeight = height
                   }
               }
               }
               .scrollBounceBehavior(.basedOnSize)
               .scrollIndicators(agentsMeasured > agentsCap ? .automatic : .hidden)
               .frame(height: agentsMeasured > 0 ? min(agentsMeasured, agentsCap) : nil)
            }
            }
            }

            private struct AgentsContentHeightKey: PreferenceKey {
            static let defaultValue: CGFloat = 0
            static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
            value = max(value, nextValue())
            }
            }
    @ViewBuilder
    private func sessionListContent(referenceDate: Date) -> some View {
        VStack(spacing: 0) {
            if !isNotificationMode {
                sessionPanelHeader(referenceDate: referenceDate)
            }

            if isNotificationMode, let session = presentedCardSession, session.phase == .completed {
                CompletionToastView(
                    session: session,
                    referenceDate: referenceDate,
                    queuePosition: model.completionToastQueuePosition,
                    totalSessionCount: model.allSessions.count,
                    isFlashing: model.completionFlashSessionID == session.id,
                    isInteractive: model.notchStatus == .opened,
                    lang: model.lang,
                    onJump: { model.jumpToSession(session) },
                    onReply: TerminalTextSender.canReply(to: session, enabled: model.completionReplyEnabled)
                        ? { model.replyToSession(session, text: $0) } : nil,
                    unsentReply: model.unsentReplies[session.id],
                    onRotate: { model.rotateCompletionToast(forward: $0) },
                    onShowAll: { model.expandNotificationToSessionList(clearExpansion: true) }
                )
                .id(notificationCardIdentity(for: session))
            } else if isNotificationMode, let session = presentedCardSession {
                IslandSessionRow(
                    session: session,
                    referenceDate: referenceDate,
                    stateIndicator: model.islandSessionStateIndicator,
                    completedStaleThreshold: model.completedStaleThreshold.seconds,
                    isActionable: true,
                    showsWaitingTime: model.nudgeSettings.isEnabled,
                    waitingSince: model.attentionStartedAt[session.id],
                    useDrawingGroup: model.notchStatus == .opened,
                    isInteractive: model.notchStatus == .opened,
                    presentation: .notification,
                    sideInset: sessionListSideInset,
                    isFlashing: model.completionFlashSessionID == session.id,
                    lang: model.lang,
                    queuePosition: model.attentionQueuePosition,
                    onApprove: { model.approveFromCard(session, action: $0) },
                    onAnswer: { model.answerFromCard(session, answer: $0) },
                    onReply: TerminalTextSender.canReply(to: session, enabled: model.completionReplyEnabled)
                        ? { model.replyToSession(session, text: $0) } : nil,
                    unsentReply: model.unsentReplies[session.id],
                    onJump: { model.jumpToSession(session) }
                )
                .id(notificationCardIdentity(for: session))

                if model.allSessions.count >= 1 {
                    Button {
                        let isCompletion = session.phase == .completed
                        model.expandNotificationToSessionList(clearExpansion: isCompletion)
                    } label: {
                        Text(model.lang.t("island.showAll", model.allSessions.count))
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.36))
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.horizontal, sessionListSideInset)
                            .padding(.top, 6)
                            .padding(.bottom, 2)
                    }
                    .buttonStyle(NotchPlainButtonStyle())
                }
            } else {
                ForEach(model.islandSessionSections) { section in
                    VStack(alignment: .leading, spacing: 0) {
                        if model.islandSessionGroup != .none {
                            sessionSectionHeader(section)
                        }

                        ForEach(section.sessions) { session in
                            IslandSessionRow(
                                session: session,
                                referenceDate: referenceDate,
                                stateIndicator: model.islandSessionStateIndicator,
                                completedStaleThreshold: model.completedStaleThreshold.seconds,
                                isActionable: session.phase.requiresAttention || session.id == actionableSessionID,
                                showsWaitingTime: model.nudgeSettings.isEnabled,
                                waitingSince: model.attentionStartedAt[session.id],
                                useDrawingGroup: model.notchStatus == .opened,
                                isInteractive: model.notchStatus == .opened,
                                sideInset: sessionListSideInset,
                                isFlashing: model.completionFlashSessionID == session.id,
                                lang: model.lang,                                onApprove: { model.approvePermission(for: session.id, requestID: session.permissionRequest?.id, action: $0) },
                                onAnswer: { model.answerQuestion(for: session.id, requestID: session.questionPrompt?.id, answer: $0) },
                                onReply: TerminalTextSender.canReply(to: session, enabled: model.completionReplyEnabled)
                                    ? { model.replyToSession(session, text: $0) } : nil,
                                unsentReply: model.unsentReplies[session.id],
                                onJump: { model.jumpToSession(session) },
                                onDismiss: session.isRemote ? { model.dismissSession(session.id) } : nil,
                                onDismissStuck: { model.dismissSession(session.id) }
                            )
                        }
                    }
                }
            }

            if !isNotificationMode {
                sessionPanelFooter
            }
        }
    }

    private func notificationCardIdentity(for session: AgentSession) -> String {
        switch session.phase {
        case .waitingForApproval:
            return "\(session.id)|approval|\(session.permissionRequest?.id.uuidString ?? "none")"
        case .waitingForAnswer:
            return "\(session.id)|question|\(session.questionPrompt?.id.uuidString ?? "none")"
        case .completed:
            return "\(session.id)|completed|\(session.updatedAt.timeIntervalSinceReferenceDate)"
        case .running:
            return "\(session.id)|running"
        }
    }

    @ViewBuilder
    private func sessionRowsContent(referenceDate: Date) -> some View {
        ForEach(model.islandSessionSections) { section in
            VStack(alignment: .leading, spacing: 0) {
                if model.islandSessionGroup != .none {
                    sessionSectionHeader(section)
                }

                ForEach(section.sessions) { session in
                    IslandSessionRow(
                        session: session,
                        referenceDate: referenceDate,
                        stateIndicator: model.islandSessionStateIndicator,
                        completedStaleThreshold: model.completedStaleThreshold.seconds,
                        isActionable: session.phase.requiresAttention || session.id == actionableSessionID,
                        showsWaitingTime: model.nudgeSettings.isEnabled,
                        waitingSince: model.attentionStartedAt[session.id],
                        useDrawingGroup: model.notchStatus == .opened,
                        isInteractive: model.notchStatus == .opened,
                        sideInset: sessionListSideInset,
                        isFlashing: model.completionFlashSessionID == session.id,
                        lang: model.lang,                        onApprove: { model.approvePermission(for: session.id, requestID: session.permissionRequest?.id, action: $0) },
                        onAnswer: { model.answerQuestion(for: session.id, requestID: session.questionPrompt?.id, answer: $0) },
                        onReply: TerminalTextSender.canReply(to: session, enabled: model.completionReplyEnabled)
                            ? { model.replyToSession(session, text: $0) } : nil,
                        unsentReply: model.unsentReplies[session.id],
                        onJump: { model.jumpToSession(session) },
                        onDismiss: session.isRemote ? { model.dismissSession(session.id) } : nil,
                        onDismissStuck: { model.dismissSession(session.id) }
                    )
                }
            }
        }
    }

    private func sessionPanelHeader(referenceDate: Date) -> some View {
        let overview = sessionOverviewItems(referenceDate: referenceDate)

        return HStack(spacing: 8) {
            ViewThatFits(in: .horizontal) {
                sessionOverviewView(overview, compact: false)
                sessionOverviewView(overview, compact: true)
            }

            Spacer(minLength: 0)
        }
        .padding(.leading, sessionListSideInset)
        .padding(.trailing, sessionListSideInset)
        .frame(height: 24)
        .padding(.bottom, 2)
    }

    private var sessionPanelFooter: some View {
        Color.clear
            .frame(height: 8)
    }

    private func sessionOverviewItems(referenceDate: Date) -> [SessionOverviewItem] {
        let sessions = model.islandListSessions
        guard !sessions.isEmpty else { return [] }

        let threshold = model.completedStaleThreshold.seconds
        let waiting = sessions.filter(\.phase.requiresAttention).count
        let running = sessions.filter { $0.phase == .running }.count
        let done = sessions.filter {
            $0.phase == .completed
                && !isIdleSessionOverviewItem($0, referenceDate: referenceDate, threshold: threshold)
        }.count
        let idle = sessions.filter {
            isIdleSessionOverviewItem($0, referenceDate: referenceDate, threshold: threshold)
        }.count

        return [
            SessionOverviewItem(id: "total", title: lang.t("island.sessionOverview.total"), compactTitle: "", count: sessions.count, tint: nil),
            SessionOverviewItem(id: "waiting", title: lang.t("island.sessionOverview.waiting"), compactTitle: lang.t("island.sessionOverview.waitingCompact"), count: waiting, tint: IslandDesignPalette.Status.waitingAggregate),
            SessionOverviewItem(id: "running", title: lang.t("island.sessionOverview.running"), compactTitle: lang.t("island.sessionOverview.runningCompact"), count: running, tint: IslandDesignPalette.Status.running),
            SessionOverviewItem(id: "done", title: lang.t("island.sessionOverview.done"), compactTitle: lang.t("island.sessionOverview.done"), count: done, tint: IslandDesignPalette.Status.completed),
            SessionOverviewItem(id: "idle", title: lang.t("island.sessionOverview.idle"), compactTitle: lang.t("island.sessionOverview.idle"), count: idle, tint: IslandDesignPalette.Status.idle),
        ].filter { $0.id == "total" || $0.count > 0 }
    }

    private func isIdleSessionOverviewItem(
        _ session: AgentSession,
        referenceDate: Date,
        threshold: TimeInterval
    ) -> Bool {
        guard session.phase == .completed else { return false }
        return session.isStaleCompletedForIsland(at: referenceDate, threshold: threshold)
            || session.islandPresence(at: referenceDate) == .inactive
    }

    private func sessionOverviewView(_ items: [SessionOverviewItem], compact: Bool) -> some View {
        HStack(spacing: compact ? 7 : 9) {
            ForEach(items) { item in
                sessionOverviewMetric(item, compact: compact)
            }
        }
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
    }

    private func sessionOverviewMetric(_ item: SessionOverviewItem, compact: Bool) -> some View {
        HStack(spacing: 4) {
            if let tint = item.tint {
                Circle()
                    .fill(tint)
                    .frame(width: 5.5, height: 5.5)
            }

            Text(sessionOverviewMetricTitle(item, compact: compact))
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(item.tint == nil ? V6Palette.paper.opacity(0.34) : V6Palette.paper.opacity(0.48))
        }
    }

    private func sessionOverviewMetricTitle(_ item: SessionOverviewItem, compact: Bool) -> String {
        if item.id == "total" {
            return compact ? "\(item.count)" : "\(item.count) \(item.title)"
        }

        return "\(item.count) \(compact ? item.compactTitle : item.title)"
    }

    private func sessionSectionHeader(_ section: IslandSessionSection) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(sectionTint(for: section))
                .frame(width: 7, height: 7)
            Text(sessionSectionTitle(for: section))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(sectionLabelColor(for: section))
            Text("\(section.sessions.count)")
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .foregroundStyle(V6Palette.paper.opacity(0.4))
            Spacer(minLength: 0)
        }
        .padding(.leading, sessionListSideInset)
        .padding(.trailing, sessionListSideInset)
        .padding(.top, 10)
        .padding(.bottom, 4)
    }

    private func sectionTint(for section: IslandSessionSection) -> Color {
        guard let first = section.sessions.first else { return IslandDesignPalette.Status.idle }
        if section.id == "state-idle" { return IslandDesignPalette.Status.idle }
        return IslandDesignPalette.Status.tint(for: first.phase)
    }

    private func sessionSectionTitle(for section: IslandSessionSection) -> String {
        if section.title.hasPrefix("island.") {
            return lang.t(section.title)
        }
        return section.title
    }

    private func sectionLabelColor(for section: IslandSessionSection) -> Color {
        switch section.id {
        case "state-approval":
            return IslandDesignPalette.Status.waitingForApproval.opacity(0.86)
        case "state-answer":
            return IslandDesignPalette.Status.waitingForAnswer.opacity(0.86)
        default:
            return V6Palette.paper.opacity(0.7)
        }
    }

    // MARK: - Helpers

    @ViewBuilder
    private var openedUsageSummary: some View {
        let providers = openedUsageProviders

        if providers.isEmpty == false {
            usageCycler(providers)
        } else {
            Color.clear
        }
    }

    /// The Usage & Limits card on the Agents tab already shows the plan
    /// limits; the header needn't repeat them right above it.
    private var usageCardShowsLimits: Bool {
        model.islandActiveTab == .agents
            && (model.tools.module(.agentUsage) as? AgentUsageModule)?.showsLimits == true
    }

    private var openedUsageProviders: [UsageProviderPresentation] {
        guard model.islandUsageDisplay == .compact, !usageCardShowsLimits else {
            return []
        }

        var providers: [UsageProviderPresentation] = []

        if let snapshot = model.claudeUsageSnapshot,
           snapshot.isEmpty == false {
            var windows: [UsageWindowPresentation] = []

            if let fiveHour = snapshot.fiveHour {
                windows.append(
                    UsageWindowPresentation(
                        id: "claude-5h",
                        label: "5h",
                        usedPercentage: fiveHour.usedPercentage,
                        resetsAt: fiveHour.resetsAt
                    )
                )
            }

            if let sevenDay = snapshot.sevenDay {
                windows.append(
                    UsageWindowPresentation(
                        id: "claude-7d",
                        label: "7d",
                        usedPercentage: sevenDay.usedPercentage,
                        resetsAt: sevenDay.resetsAt
                    )
                )
            }

            if windows.isEmpty == false {
                providers.append(
                    UsageProviderPresentation(
                        id: "claude",
                        title: "Claude",
                        windows: windows
                    )
                )
            }
        }

        if model.showCodexUsage,
           let snapshot = model.codexUsageSnapshot,
           snapshot.isEmpty == false {
            let windows = snapshot.windows.map { window in
                UsageWindowPresentation(
                    id: "codex-\(window.key)",
                    label: window.label,
                    usedPercentage: window.usedPercentage,
                    resetsAt: window.resetsAt
                )
            }

            if windows.isEmpty == false {
                providers.append(
                    UsageProviderPresentation(
                        id: "codex",
                        title: "Codex",
                        windows: windows
                    )
                )
            }
        }

        if let snapshot = model.geminiUsageSnapshot,
           snapshot.isEmpty == false {
            let windows = snapshot.windows.map { window in
                UsageWindowPresentation(
                    id: "gemini-\(window.label)",
                    label: window.label,
                    usedPercentage: window.usedPercentage,
                    resetsAt: window.resetsAt
                )
            }

            if windows.isEmpty == false {
                providers.append(
                    UsageProviderPresentation(
                        id: "gemini",
                        title: "Gemini",
                        windows: windows
                    )
                )
            }
        }

        return providers
    }

    private func splitUsageProviders(
        _ providers: [UsageProviderPresentation]
    ) -> (left: [UsageProviderPresentation], right: [UsageProviderPresentation]) {
        switch providers.count {
        case 0:
            return ([], [])
        case 1:
            return ([providers[0]], [])
        case 2:
            return ([providers[0]], [providers[1]])
        default:
            let splitIndex = Int(ceil(Double(providers.count) / 2.0))
            return (
                Array(providers.prefix(splitIndex)),
                Array(providers.dropFirst(splitIndex))
            )
        }
    }

    @ViewBuilder
    private func usageLaneView(
        _ providers: [UsageProviderPresentation],
        alignment: Alignment
    ) -> some View {
        if providers.isEmpty {
            Color.clear
                .frame(maxWidth: .infinity)
        } else {
            usageCycler(providers)
                .frame(maxWidth: .infinity, alignment: alignment)
        }
    }

    /// One provider's windows at a time ("5h 0% | 7d 83%"); a click steps to
    /// the next provider, so the header never has to widen for more agents.
    @ViewBuilder
    private func usageCycler(_ providers: [UsageProviderPresentation]) -> some View {
        let index = providers.firstIndex { $0.id == selectedUsageProviderID } ?? 0
        let provider = providers[index]

        Button {
            let next = providers[(index + 1) % providers.count]
            withAnimation(.easeInOut(duration: 0.32)) {
                selectedUsageProviderID = next.id
            }
        } label: {
            HStack(spacing: 7) {
                // Crossfade in place: both providers share one ZStack slot, so
                // the outgoing one fades out under the incoming one instead of
                // the two sitting side by side mid-transition.
                ZStack(alignment: .leading) {
                    ViewThatFits(in: .horizontal) {
                        usageProviderLine(provider, leading: .appIcon, showsResets: true)
                        usageProviderLine(provider, leading: .appIcon)
                        usageProviderLine(provider, leading: .appIcon, peakOnly: true)
                    }
                    .id(provider.id)
                    .transition(.opacity)
                }

                if providers.count > 1 {
                    HStack(spacing: 3) {
                        ForEach(providers.indices, id: \.self) { dot in
                            Circle()
                                .fill(.white.opacity(dot == index ? 0.62 : 0.2))
                                .frame(width: 4, height: 4)
                        }
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                Capsule().fill(.white.opacity(isHoveringUsage ? 0.07 : 0))
            )
            .contentShape(Capsule())
            .clipped()
        }
        .buttonStyle(NotchPlainButtonStyle(haptic: .tabs))
        .onHover { isHoveringUsage = $0 }
        .help(providers.count > 1
            ? "\(usageHelpText(for: provider)) — click for \(providers[(index + 1) % providers.count].title)"
            : usageHelpText(for: provider))
        .accessibilityIdentifier("island-usage-cycler")
    }

    private func usageWindowText(_ window: UsageWindowPresentation, showsReset: Bool) -> some View {
        HStack(spacing: 4) {
            Text(window.label)
                .foregroundStyle(.white.opacity(0.62))
            Text("\(window.roundedUsedPercentage)%")
                .foregroundStyle(usageColor(for: window.usedPercentage))
            if showsReset, let resetsAt = window.resetsAt,
               let remaining = Self.compactRemaining(until: resetsAt) {
                Text(remaining)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.34))
            }
        }
        .font(.system(size: 11.5, weight: .bold, design: .monospaced))
    }

    /// "4h43m", "1d5h", "12m" — the reset countdown after a usage window.
    /// The date comes from an agent's own files, so a damaged one can be any
    /// number. No usage window is a year long.
    nonisolated static func compactRemaining(until date: Date, now: Date = .now) -> String? {
        let left = date.timeIntervalSince(now)
        guard left >= 1, left < 366 * 86_400 else { return nil }
        let seconds = Int(left)
        let days = seconds / 86_400
        let hours = (seconds % 86_400) / 3_600
        let minutes = (seconds % 3_600) / 60
        if days > 0 { return hours > 0 ? "\(days)d\(hours)h" : "\(days)d" }
        if hours > 0 { return "\(hours)h\(minutes)m" }
        return "\(max(1, minutes))m"
    }

    /// Per-model weekly caps ("Fable 32% 1d5h") for the header's right lane.
    private var modelWeeklyUsage: [UsageWindowPresentation] {
        guard model.islandUsageDisplay == .compact, !usageCardShowsLimits,
              let windows = model.claudeUsageSnapshot?.modelWeekly else { return [] }
        return windows.map {
            UsageWindowPresentation(
                id: "claude-model-\($0.model)",
                label: $0.displayName,
                usedPercentage: $0.window.usedPercentage,
                resetsAt: $0.window.resetsAt
            )
        }
    }

    private func usageProviderLine(
        _ provider: UsageProviderPresentation,
        leading: UsageChipLeading,
        showsResets: Bool = false,
        peakOnly: Bool = false
    ) -> some View {
        HStack(spacing: 6) {
            if leading == .appIcon,
               let icon = AgentAppIconProvider.icon(forProviderTitle: provider.title) {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 15, height: 15)
                    .accessibilityLabel(provider.title)
            } else {
                Text(provider.title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.74))
            }

            let windows = peakOnly ? Array(provider.peakWindow.map { [$0] } ?? []) : provider.windows
            ForEach(Array(windows.enumerated()), id: \.element.id) { offset, window in
                if offset > 0 {
                    Rectangle()
                        .fill(.white.opacity(0.18))
                        .frame(width: 1, height: 11)
                }
                usageWindowText(window, showsReset: showsResets)
            }
        }
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
    }

    /// Last-resort usage presentation when even short titles overflow the lane:
    /// the chips scroll horizontally and fade out at the right edge. ViewThatFits
    /// only reaches this option when neither fixed row fits.
    private func scrollableUsageLane(_ providers: [UsageProviderPresentation]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            compactUsageSummaryView(providers, leading: .appIcon)
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .mask(
            HStack(spacing: 0) {
                Rectangle().fill(.black)
                LinearGradient(
                    gradient: Gradient(colors: [.black, .clear]),
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: 28)
            }
        )
    }

    private func openedHeaderMetrics(for totalWidth: CGFloat) -> OpenedHeaderMetrics {
        let horizontalPadding = openedHeaderHorizontalPadding
        let contentWidth = max(0, totalWidth - (horizontalPadding * 2))
        guard usesNotchAwareOpenedHeader,
              let screen = targetOverlayScreen else {
            let rightLaneWidth = min(contentWidth, openedHeaderButtonsWidth + (contentWidth / 2))
            let leftUsageWidth = max(0, contentWidth - rightLaneWidth)
            return OpenedHeaderMetrics(
                leftUsageWidth: leftUsageWidth,
                centerGapWidth: 0,
                rightUsageWidth: max(0, rightLaneWidth - openedHeaderButtonsWidth - Self.headerControlSpacing),
                rightLaneWidth: rightLaneWidth
            )
        }

        let panelMinX = screen.frame.midX - (totalWidth / 2)
        let panelMaxX = panelMinX + totalWidth
        let contentMinX = panelMinX + horizontalPadding
        let contentMaxX = panelMaxX - horizontalPadding

        let fallbackNotchHalfWidth = screen.notchSize.width / 2
        let notchLeftEdge = screen.frame.midX - fallbackNotchHalfWidth
        let notchRightEdge = screen.frame.midX + fallbackNotchHalfWidth
        let leftVisibleMaxX = screen.auxiliaryTopLeftArea?.maxX ?? notchLeftEdge
        let rightVisibleMinX = screen.auxiliaryTopRightArea?.minX ?? notchRightEdge

        let rawLeftWidth = max(0, min(contentMaxX, leftVisibleMaxX) - contentMinX)
        let rawRightWidth = max(0, contentMaxX - max(contentMinX, rightVisibleMinX))

        return Self.calculateOpenedHeaderMetrics(
            contentWidth: contentWidth,
            rawLeftWidth: rawLeftWidth,
            rawRightWidth: rawRightWidth,
            laneSafetyInset: Self.notchLaneSafetyInset,
            headerButtonsWidth: openedHeaderButtonsWidth,
            controlSpacing: Self.headerControlSpacing,
            minimumRightUsageLaneWidth: Self.minimumRightUsageLaneWidth
        )
    }

    nonisolated static func calculateOpenedHeaderMetrics(
        contentWidth: CGFloat,
        rawLeftWidth: CGFloat,
        rawRightWidth: CGFloat,
        laneSafetyInset: CGFloat,
        headerButtonsWidth: CGFloat,
        controlSpacing: CGFloat,
        minimumRightUsageLaneWidth: CGFloat
    ) -> OpenedHeaderMetrics {
        let leftUsageWidth = max(0, rawLeftWidth - laneSafetyInset)
        let rightAvailableWidth = max(0, rawRightWidth - laneSafetyInset)
        let proposedRightUsageWidth = max(
            0,
            rightAvailableWidth - headerButtonsWidth - controlSpacing
        )
        let rightUsageWidth = proposedRightUsageWidth >= minimumRightUsageLaneWidth
            ? proposedRightUsageWidth
            : 0
        let rightLaneWidth = min(
            contentWidth,
            headerButtonsWidth
                + (rightUsageWidth > 0 ? controlSpacing + rightUsageWidth : 0)
        )
        let centerGapWidth = max(0, contentWidth - leftUsageWidth - rightLaneWidth)

        return OpenedHeaderMetrics(
            leftUsageWidth: leftUsageWidth,
            centerGapWidth: centerGapWidth,
            rightUsageWidth: rightUsageWidth,
            rightLaneWidth: rightLaneWidth
        )
    }

    private func compactUsageSummaryView(
        _ providers: [UsageProviderPresentation],
        leading: UsageChipLeading
    ) -> some View {
        HStack(spacing: 7) {
            ForEach(providers) { provider in
                compactUsageChip(provider, leading: leading)
            }
        }
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
    }

    private func screenID(for screen: NSScreen) -> String {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        if let number = screen.deviceDescription[key] as? NSNumber {
            return "display-\(number.uint32Value)"
        }

        return screen.localizedName
    }

    private enum UsageChipLeading {
        case fullName
        /// The agent's real app icon (NSWorkspace, from the installed bundle);
        /// providers without an installed app keep their full name.
        case appIcon
    }

    private func compactUsageChip(_ provider: UsageProviderPresentation, leading: UsageChipLeading) -> some View {
        HStack(spacing: 5) {
            if leading == .appIcon,
               let icon = AgentAppIconProvider.icon(forProviderTitle: provider.title) {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 15, height: 15)
                    .accessibilityLabel(provider.title)
            } else {
                Text(provider.title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.74))
            }

            Text(provider.peakWindowLabel)
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.42))

            Text("\(provider.peakUsagePercentage)%")
                .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                .foregroundStyle(usageColor(for: provider.peakUsedPercentage))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .islandChipBackground(Capsule(), usesGlass: model.glassSettings.usesGlassControls) { chip in
            chip
                .background(.white.opacity(0.055), in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(.white.opacity(0.06), lineWidth: 1)
                )
        }
        .help(usageHelpText(for: provider))
    }

    private func usageHelpText(for provider: UsageProviderPresentation) -> String {
        provider.windows.map { window in
            var parts = ["\(window.label) \(window.roundedUsedPercentage)%"]
            if let resetsAt = window.resetsAt,
               let remaining = remainingDurationString(until: resetsAt) {
                parts.append(remaining)
            }
            return parts.joined(separator: " ")
        }
        .joined(separator: " · ")
    }

    private func usageColor(for percentage: Double) -> Color {
        IslandDesignPalette.Usage.tint(for: percentage)
    }

    private func remainingDurationString(until date: Date) -> String? {
        let interval = date.timeIntervalSinceNow
        guard interval > 0 else {
            return nil
        }

        let formatter: DateComponentsFormatter
        if interval >= 86_400 {
            formatter = Self.dayRemainingFormatter
        } else if interval >= 3_600 {
            formatter = Self.hourMinuteRemainingFormatter
        } else {
            formatter = Self.minuteRemainingFormatter
        }

        return formatter.string(from: interval)
    }

    // Built once: these run for every usage window on every header render
    // (the usage cycler's `.help`), and formatters are costly to create.
    private static let dayRemainingFormatter = makeRemainingFormatter(units: [.day], maximumUnitCount: 1)
    private static let hourMinuteRemainingFormatter = makeRemainingFormatter(units: [.hour, .minute], maximumUnitCount: 2)
    private static let minuteRemainingFormatter = makeRemainingFormatter(units: [.minute], maximumUnitCount: 1)

    private static func makeRemainingFormatter(
        units: NSCalendar.Unit,
        maximumUnitCount: Int
    ) -> DateComponentsFormatter {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .abbreviated
        formatter.allowedUnits = units
        formatter.maximumUnitCount = maximumUnitCount
        return formatter
    }
}

private struct UsageProviderPresentation: Identifiable {
    let id: String
    let title: String
    let windows: [UsageWindowPresentation]

    var peakWindow: UsageWindowPresentation? {
        windows.max { lhs, rhs in
            lhs.usedPercentage < rhs.usedPercentage
        }
    }

    var peakWindowLabel: String {
        peakWindow?.label ?? ""
    }

    var peakUsedPercentage: Double {
        peakWindow?.usedPercentage ?? 0
    }

    var peakUsagePercentage: Int {
        peakWindow?.roundedUsedPercentage ?? 0
    }

}

private struct UsageWindowPresentation: Identifiable {
    let id: String
    let label: String
    let usedPercentage: Double
    let resetsAt: Date?

    var roundedUsedPercentage: Int {
        Int(usedPercentage.rounded())
    }
}

struct OpenedHeaderMetrics: Equatable {
    let leftUsageWidth: CGFloat
    let centerGapWidth: CGFloat
    let rightUsageWidth: CGFloat
    let rightLaneWidth: CGFloat
}

private struct SessionOverviewItem: Identifiable {
    let id: String
    let title: String
    let compactTitle: String
    let count: Int
    let tint: Color?
}

// MARK: - Session row (opened state)

private enum IslandSessionRowPresentation {
    case list
    case notification
}

private struct IslandSessionRow: View {
    let session: AgentSession
    let referenceDate: Date
    var stateIndicator: IslandSessionStateIndicator = .animatedDot
    var completedStaleThreshold: TimeInterval = AgentSession.staleCompletedDisplayThreshold
    var isActionable: Bool = false
    var showsWaitingTime: Bool = false
    var waitingSince: Date?
    var useDrawingGroup: Bool = true
    var isInteractive: Bool = true
    var presentation: IslandSessionRowPresentation = .list
    var sideInset: CGFloat = 16
    var isFlashing: Bool = false
    var lang: LanguageManager = .shared
    /// Where this card sits among the sessions waiting on the user.
    var queuePosition: AttentionQueuePosition?
    var onApprove: ((ApprovalAction) -> Void)?
    var onAnswer: ((QuestionPromptResponse) -> Void)?
    var onReply: ((String) -> Void)?
    /// A reply that failed to send, back for the field.
    var unsentReply: String?
    let onJump: () -> Void
    var onDismiss: (() -> Void)?
    /// The row's context menu, offered when the session looks stuck.
    var onDismissStuck: (() -> Void)?

    @State private var isHighlighted = false
    @State private var detailOverride: Bool?
    @Environment(\.islandControlGlass) private var usesGlassControls
    @State private var replyText: String = ""

    var body: some View {
        rowBody(referenceDate: referenceDate)
    }

    private func rowBody(referenceDate: Date) -> some View {
        let rawPresence = session.islandPresence(at: referenceDate)
        let isStaleCompleted = session.isStaleCompletedForIsland(
            at: referenceDate,
            threshold: completedStaleThreshold
        )
        let defaultShowsDetail = !isStaleCompleted && (rawPresence != .inactive || isActionable)
        let showsDetail = detailOverride ?? defaultShowsDetail
        let presence = isStaleCompleted
            ? .inactive
            : ((showsDetail && rawPresence == .inactive) ? .active : rawPresence)
        return VStack(alignment: .leading, spacing: 0) {
            rowSummary(presence: presence, showsDetail: showsDetail)

            if showsDetail {
                rowAuxiliaryDetails(presence: presence)

                if shouldShowEmbeddedDetailBody {
                    embeddedDetailBody
                        .padding(.leading, detailLeadingInset)
                        .padding(.trailing, sideInset)
                        .padding(.bottom, 13)
                }
            }
        }
        .background {
            if presentation == .list {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(rowFillColor(for: presence))
                    .padding(.horizontal, max(4, sideInset - 8))
                    .padding(.vertical, 1)
            } else {
                rowFillColor(for: presence)
            }
        }
        .overlay {
            if isFlashing {
                RoundedRectangle(cornerRadius: presentation == .list ? 12 : 0, style: .continuous)
                    .fill((Color(hex: session.tool.brandColorHex) ?? .blue).opacity(0.18))
                    .padding(.horizontal, presentation == .list ? max(4, sideInset - 8) : 0)
            }
        }
        .overlay(alignment: .top) {
            if presentation == .notification {
                Rectangle()
                    .fill(.white.opacity(0.045))
                    .frame(height: 1)
            }
        }
        .overlay(alignment: .leading) {
            if showsLeadingStatusBar {
                RoundedRectangle(cornerRadius: 999, style: .continuous)
                    .fill(statusTint(for: presence))
                    .frame(width: 3)
                    .padding(.vertical, showsDetail ? 10 : 8)
                    .padding(.leading, 14)
            }
        }
        .opacity(isStaleCompleted ? 0.7 : 1)
        .modifier(ConditionalDrawingGroup(enabled: useDrawingGroup && !isActionable))
        .contentShape(Rectangle())
        .animation(.easeInOut(duration: 0.15), value: isHighlighted)
        .onTapGesture(perform: handlePrimaryTap)
        .contextMenu {
            if let onDismissStuck, session.isDismissibleLocally(at: referenceDate) {
                Button(lang.t("island.dismissSession"), action: onDismissStuck)
            }
        }
        .onHover { hovering in
            guard isInteractive, allowsRowHoverHighlight else { return }
            isHighlighted = hovering
        }
        .onChange(of: isInteractive) { _, interactive in
            if !interactive {
                detailOverride = nil
            }
        }
    }

    @ViewBuilder
    private func rowSummary(presence: IslandSessionPresence, showsDetail: Bool) -> some View {
        if presentation == .list {
            listRowSummary(presence: presence, showsDetail: showsDetail)
        } else {
            notificationRowSummary(presence: presence, showsDetail: showsDetail)
        }
    }

    /// Hover list row: status indicator centred on a title + one-line
    /// subtitle, flat agent tag and age pill on the title line. No dividers,
    /// no chevron — the whole row jumps to the terminal.
    private func listRowSummary(presence: IslandSessionPresence, showsDetail: Bool) -> some View {
        HStack(alignment: .center, spacing: Self.listIndicatorGap) {
            if showsLeadingStatusIndicator {
                statusIndicator(for: presence)
                    .frame(width: Self.listIndicatorWidth)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .center, spacing: 8) {
                    Text(summaryHeadlineText)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(titleColor(for: presence))
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Spacer(minLength: 10)

                    HStack(spacing: 6) {
                        listAgentTag
                        if session.isRemote {
                            listPill("SSH")
                        }
                        if let terminal = session.spotlightTerminalBadge {
                            listPill(terminal)
                        }
                        listPill(session.spotlightAgeBadge, minWidth: 38)
                        if let onDismiss {
                            DismissButton(action: onDismiss)
                        }
                    }
                    .fixedSize()
                }

                if showsDetail {
                    listSubtitleLines(presence: presence)
                }
            }
        }
        .padding(.leading, rowLeadingInset)
        .padding(.trailing, sideInset)
        .padding(.vertical, 9)
        .help(session.spotlightTerminalLabel ?? "")
    }

    @ViewBuilder
    private func listSubtitleLines(presence: IslandSessionPresence) -> some View {
        let subtle = V6Palette.paper.opacity(presence == .inactive ? 0.36 : 0.5)

        if session.phase == .running, let prompt = session.spotlightPromptText {
            Text(listPromptLine(prompt))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(V6Palette.paper.opacity(0.74))
                .lineLimit(1)
                .truncationMode(.tail)
        }

        if let subtitle = listSubtitleText {
            Text(session.phase == .running ? listActivityLine(subtitle) : AttributedString(subtitle))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(subtle)
                .lineLimit(1)
                .truncationMode(.tail)
        }

        if session.phase == .completed,
           let taskSummary = TaskSummaryParts(summary: session.taskSummary, lang: lang) {
            TaskSummaryLine(parts: taskSummary)
                .opacity(presence == .inactive ? 0.75 : 1)
        }
    }

    /// "You:" in the dim ink, the prompt itself a step brighter.
    private func listPromptLine(_ prompt: String) -> AttributedString {
        var label = AttributedString("You: ")
        label.foregroundColor = V6Palette.paper.opacity(0.42)
        return label + AttributedString(CompletionPreviewText.plain(prompt))
    }

    /// "Editing AppModel.swift" with the verb in the running tint.
    private func listActivityLine(_ phrase: String) -> AttributedString {
        let parts = phrase.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard let verb = parts.first else { return AttributedString(phrase) }
        var head = AttributedString(String(verb))
        head.foregroundColor = IslandDesignPalette.Status.running
        guard parts.count > 1 else { return head }
        return head + AttributedString(" " + parts[1])
    }

    private static let listIndicatorWidth: CGFloat = 20
    private static let listIndicatorGap: CGFloat = 12

    /// One plain-text line: what a running agent is doing right now, or the
    /// first line of its last reply. Attention rows carry their own card.
    private var listSubtitleText: String? {
        if session.phase.requiresAttention, shouldShowEmbeddedDetailBody {
            return nil
        }

        let raw: String?
        if session.phase == .running,
           let tool = session.currentToolName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !tool.isEmpty {
            raw = IslandLiveActivity.activityPhrase(tool: tool, session: session)
        } else {
            raw = session.spotlightActivityLineText ?? expandedActivityLineText
        }

        guard let raw else { return nil }
        let plain = CompletionPreviewText.plain(raw)
        return plain.isEmpty ? nil : plain
    }

    private var listAgentTag: some View {
        let tint = Color(hex: session.tool.brandColorHex) ?? V6Palette.paper
        return Text(session.completionReplyRecipientName)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }

    private func listPill(_ title: String, minWidth: CGFloat = 0) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(V6Palette.paper.opacity(0.55))
            .frame(minWidth: max(0, minWidth - 14))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }

    private func notificationRowSummary(presence: IslandSessionPresence, showsDetail: Bool) -> some View {
        HStack(alignment: .top, spacing: 10) {
            if showsLeadingStatusIndicator {
                statusIndicator(for: presence)
                    .frame(width: 20, alignment: .top)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(summaryHeadlineText)
                    .font(summaryTitleFont)
                    .foregroundStyle(titleColor(for: presence))
                    .lineLimit(1)
                    .truncationMode(.tail)

                if showsDetail,
                   let promptLine = summaryPromptLineText {
                    Text(promptLine)
                        .font(.system(size: 11.2, weight: .medium))
                        .foregroundStyle(summaryPromptColor(for: presence))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            Spacer(minLength: 10)

            // Same flat tags as the session list, so a card and its row match.
            HStack(spacing: 6) {
                if let queuePosition {
                    listPill(lang.t("approval.queuePosition", queuePosition.index + 1, queuePosition.count))
                }
                listAgentTag
                if session.isRemote {
                    listPill("SSH")
                }
                if let terminalBadge = session.spotlightTerminalBadge {
                    listPill(terminalBadge)
                }
                listPill(session.spotlightAgeBadge, minWidth: 38)
                detailToggleButton(isOpen: showsDetail)
                if let onDismiss {
                    DismissButton(action: onDismiss)
                }
            }
        }
        .padding(.leading, rowLeadingInset)
        .padding(.trailing, sideInset)
        .padding(.top, 11)
        .padding(.bottom, showsDetail ? 8 : 11)
    }

    @ViewBuilder
    private func rowAuxiliaryDetails(presence: IslandSessionPresence) -> some View {
        if showsWaitingTime, session.phase.requiresAttention {
            HStack(spacing: 5) {
                Image(systemName: "hourglass")
                    .font(.system(size: 9, weight: .semibold))
                TimelineView(.periodic(from: .now, by: 1)) { timeline in
                    Text("Waiting \(subagentElapsed(since: waitingSince ?? session.updatedAt, at: timeline.date))")
                        .font(.system(size: 10.5, weight: .medium))
                }
            }
            .foregroundStyle(statusTint(for: presence).opacity(0.9))
            .padding(.leading, detailLeadingInset)
            .padding(.trailing, sideInset)
            .padding(.bottom, 10)
        }

        if presentation == .notification,
           !shouldShowEmbeddedDetailBody,
           let activityLine = session.spotlightActivityLineText ?? expandedActivityLineText {
            Text(activityLine)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(activityColor(for: presence).opacity(0.94))
                .lineLimit(2)
                .padding(.leading, detailLeadingInset)
                .padding(.trailing, sideInset)
                .padding(.bottom, 10)
        }

        if let subagents = session.claudeMetadata?.activeSubagents,
           !subagents.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.system(size: 9, weight: .medium))
                    Text(lang.t("subagents.title", subagents.count))
                        .font(.system(size: 10.5, weight: .medium))
                }
                .foregroundStyle(.cyan.opacity(0.8))

                ForEach(subagents, id: \.agentID) { sub in
                    HStack(spacing: 6) {
                        Circle()
                            .fill(sub.summary != nil
                                ? IslandDesignPalette.Status.completed
                                : IslandDesignPalette.Status.running)
                            .frame(width: 6, height: 6)
                        Text(sub.agentType ?? sub.agentID)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white.opacity(0.8))
                            .lineLimit(1)
                        if let desc = sub.taskDescription {
                            Text("(\(desc))")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.white.opacity(0.5))
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        if sub.summary != nil {
                            Text(lang.t("subagents.completed"))
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.white.opacity(0.4))
                        } else if let started = sub.startedAt {
                            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                                Text(subagentElapsed(since: started, at: timeline.date))
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.4))
                            }
                        }
                    }
                }
            }
            .padding(.leading, detailLeadingInset)
            .padding(.trailing, sideInset)
            .padding(.bottom, 10)
        }

        if let tasks = session.claudeMetadata?.activeTasks,
           !tasks.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                Text(taskSummary(tasks))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.45))
                ForEach(tasks) { task in
                    HStack(spacing: 5) {
                        taskStatusIcon(task.status)
                        Text(task.title)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(task.status == .completed
                                ? .white.opacity(0.4)
                                : .white.opacity(0.7))
                            .strikethrough(task.status == .completed)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.leading, detailLeadingInset)
            .padding(.trailing, sideInset)
            .padding(.bottom, 10)
        }
    }

    private var agentBadge: some View {
        let tint = Color(hex: session.tool.brandColorHex) ?? V6Palette.paper
        return Text(agentBadgeTitle)
            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
            .foregroundStyle(tint.opacity(notificationChromeOpacity))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .islandChipBackground(Capsule(), usesGlass: usesGlassControls, tint: tint) { chip in
                chip
                    .background(tint.opacity(notificationBadgeFillOpacity), in: Capsule())
                    .overlay(Capsule().stroke(tint.opacity(notificationBadgeStrokeOpacity), lineWidth: 1))
            }
    }

    private func sideBadge(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
            .foregroundStyle(V6Palette.paper.opacity(sideBadgeForegroundOpacity))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .islandChipBackground(Capsule(), usesGlass: usesGlassControls) { chip in
                chip.background(.white.opacity(presentation == .notification ? 0.045 : 0.06), in: Capsule())
            }
    }

    private var sideBadgeForegroundOpacity: Double {
        if usesGlassControls {
            return presentation == .notification ? 0.66 : 0.76
        }
        return presentation == .notification ? 0.52 : 0.7
    }

    private var summaryPromptLineText: String? {
        if presentation == .notification {
            if session.phase == .completed {
                return notificationCompletedPromptLineText
            }
            return session.notificationHeaderPromptLineText
        }

        return session.spotlightPromptLineText ?? expandedPromptLineText
    }

    private var summaryHeadlineText: String {
        if presentation == .notification, session.phase == .completed {
            return notificationWorkspaceHeadlineText
        }

        return session.spotlightHeadlineText
    }

    private var notificationWorkspaceHeadlineText: String {
        let workspace = session.spotlightWorkspaceName.trimmedForNotificationCard
        let title = workspace.isEmpty ? session.tool.displayName : workspace
        guard let branch = session.spotlightWorktreeBranch?.trimmedForNotificationCard,
              !branch.isEmpty else {
            return title
        }

        return "\(title) (\(branch))"
    }

    private var notificationCompletedPromptLineText: String? {
        if let prompt = session.latestUserPromptText?.trimmedForNotificationCard, !prompt.isEmpty {
            return "You: \(prompt)"
        }

        if let prompt = session.initialUserPromptText?.trimmedForNotificationCard, !prompt.isEmpty {
            return "You: \(prompt)"
        }

        return nil
    }

    private var agentBadgeTitle: String {
        switch session.tool {
        case .claudeCode:
            "claude"
        case .geminiCLI:
            "gemini"
        case .qwenCode:
            "qwen"
        case .kimiCLI:
            "kimi"
        default:
            session.tool.shortName.lowercased()
        }
    }

    private var rowLeadingInset: CGFloat {
        if presentation == .notification {
            return sideInset
        }

        return switch stateIndicator {
        case .bar:
            max(28, sideInset)
        case .tint:
            sideInset
        case .animatedDot, .glyph:
            sideInset
        }
    }

    private var detailLeadingInset: CGFloat {
        if presentation == .notification {
            return sideInset
        }

        return switch stateIndicator {
        case .bar:
            max(28, sideInset)
        case .tint:
            sideInset
        case .animatedDot, .glyph:
            sideInset + Self.listIndicatorWidth + Self.listIndicatorGap
        }
    }

    private var showsLeadingStatusIndicator: Bool {
        presentation == .list && stateIndicator != .tint && stateIndicator != .bar
    }

    private var showsLeadingStatusBar: Bool {
        presentation == .list && stateIndicator == .bar
    }

    private var summaryTitleFont: Font {
        .system(size: presentation == .notification ? 13.2 : (isActionable ? 13.8 : 13.2), weight: .semibold)
    }

    private func summaryPromptColor(for presence: IslandSessionPresence) -> Color {
        if presentation == .notification {
            return V6Palette.paper.opacity(session.phase == .completed ? 0.38 : 0.46)
        }

        return V6Palette.paper.opacity(presence == .inactive ? 0.34 : 0.52)
    }

    private func summaryAgeColor(for presence: IslandSessionPresence) -> Color {
        if presentation == .notification {
            return V6Palette.paper.opacity(0.36)
        }

        return V6Palette.paper.opacity(presence == .inactive ? 0.32 : 0.45)
    }

    private var notificationChromeOpacity: Double {
        presentation == .notification ? 0.82 : 1
    }

    private var notificationBadgeFillOpacity: Double {
        presentation == .notification ? 0.08 : 0.13
    }

    private var notificationBadgeStrokeOpacity: Double {
        presentation == .notification ? 0.24 : 0.35
    }

    private func titleColor(for presence: IslandSessionPresence) -> Color {
        if stateIndicator == .tint && presence != .inactive {
            return statusTint(for: presence)
        }

        if presentation == .notification, session.phase == .completed {
            return .white.opacity(0.78)
        }

        return headlineColor(for: presence)
    }

    private var actionableBorderColor: Color {
        if isActionable {
            return actionableStatusTint.opacity(isHighlighted ? 0.45 : 0.28)
        }
        return isHighlighted ? .white.opacity(0.24) : .white.opacity(0.04)
    }

    private var actionableStatusTint: Color {
        IslandDesignPalette.Status.tint(for: session.phase)
    }

    @ViewBuilder
    private var actionableBody: some View {
        switch session.phase {
        case .waitingForApproval:
            approvalActionBody
        case .waitingForAnswer:
            questionActionBody
        case .completed:
            completionActionBody
        case .running:
            EmptyView()
        }
    }

    private var shouldShowEmbeddedDetailBody: Bool {
        if session.phase.requiresAttention {
            return true
        }
        if session.phase == .completed {
            return isActionable && completionHasExpandedBody
        }
        return presentation == .notification && session.phase == .running && runningDetailText != nil
    }

    private var completionHasExpandedBody: Bool {
        !completionMessageText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || onReply != nil
    }

    @ViewBuilder
    private var embeddedDetailBody: some View {
        switch session.phase {
        case .waitingForApproval, .waitingForAnswer, .completed:
            actionableBody
        case .running:
            runningDetailBody
        }
    }

    private var runningDetailBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let runningDetailText {
                Text(runningDetailText)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.82))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: IslandRadius.inner, style: .continuous)
                            .fill(Color.white.opacity(0.045))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: IslandRadius.inner, style: .continuous)
                            .strokeBorder(.white.opacity(0.06))
                    )
            }
        }
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Approval action area

    /// About ten lines: most commands fit whole, the rest scroll.
    private static let approvalCommandMaxHeight: CGFloat = 150

    private var approvalActionBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(lang.t("approval.toolPermissionRequested"))
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(V6Palette.paper.opacity(0.86))

            VStack(alignment: .leading, spacing: 8) {
                AutoHeightScrollView(maxHeight: Self.approvalCommandMaxHeight) {
                    Text(commandPreviewText)
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(V6Palette.paper.opacity(0.78))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                if session.permissionRequest?.commandPreview?.isTruncated == true {
                    Text(lang.t("approval.commandTruncated"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(V6Palette.paper.opacity(0.72))
                }

                if let path = approvalPathLine {
                    Text(path)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(V6Palette.paper.opacity(0.42))
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .background(
                RoundedRectangle(cornerRadius: IslandRadius.inner, style: .continuous)
                    .fill(Color.white.opacity(0.045))
            )

            HStack(spacing: 8) {
                approvalAnswerButtons
            }

            // A row of its own: the label is what it grants, so it can't be
            // squeezed down to "Always Al…".
            if let offer = session.alwaysAllowOffer {
                alwaysAllowButton(offer)
            }
        }
    }

    /// Key hints only where the shortcuts work: the notification card
    /// (see NotificationCardKeyCommand).
    private var showsApprovalKeyHints: Bool {
        presentation == .notification
    }

    @ViewBuilder
    private var approvalAnswerButtons: some View {
        Button { onApprove?(.deny) } label: {
            NotificationKeyHintedTitle(
                session.permissionRequest?.secondaryActionTitle ?? lang.t("approval.deny"),
                keys: showsApprovalKeyHints ? "⌘N" : nil
            )
        }
        .buttonStyle(IslandActionButtonStyle(kind: .secondary, expands: true, haptic: .decline))
        Button { onApprove?(.allowOnce) } label: {
            NotificationKeyHintedTitle(
                session.permissionRequest?.primaryActionTitle ?? lang.t("approval.allowOnce"),
                keys: showsApprovalKeyHints ? "⌘Y" : nil
            )
        }
        .buttonStyle(IslandActionButtonStyle(kind: .warning, expands: true))
    }

    private func alwaysAllowButton(_ offer: AlwaysAllowOffer) -> some View {
        let title = switch offer.grant {
        case let .scope(scope):
            lang.t("approval.alwaysAllow", scope)
        case .allEdits:
            lang.t("approval.alwaysAllowEdits")
        }
        return Button { onApprove?(offer.action) } label: {
            NotificationKeyHintedTitle(keys: showsApprovalKeyHints ? "⇧⌘Y" : nil) {
                Text(title).truncationMode(.middle)
            }
        }
        .buttonStyle(IslandActionButtonStyle(kind: .primary, expands: true))
        .help(title)
    }

    // MARK: - Question action area

    private var questionActionBody: some View {
        StructuredQuestionPromptView(
            prompt: session.questionPrompt,
            lang: lang,
            keyboardSessionID: presentation == .notification ? session.id : nil,
            onAnswer: { onAnswer?($0) }
        )
    }

    // MARK: - Completion action area

    private var completionActionBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !completionMessageText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                AutoHeightScrollView(maxHeight: 2000) {
                    Markdown(completionMessageText)
                        .markdownTheme(.completionCard)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                }
            } else {
                completionEmptyState
            }

            if onReply != nil {
                Rectangle()
                    .fill(.white.opacity(completionDividerOpacity))
                    .frame(height: 1)

                completionReplyInput
            }
        }
        .background(
            RoundedRectangle(cornerRadius: IslandRadius.card, style: .continuous)
                .fill(Color.white.opacity(completionCardFillOpacity))
        )
        .overlay(
            RoundedRectangle(cornerRadius: IslandRadius.card, style: .continuous)
                .strokeBorder(.white.opacity(completionCardStrokeOpacity))
        )
    }

    private var completionDoneOpacity: Double {
        presentation == .notification ? 0.82 : 0.96
    }

    private var completionDividerOpacity: Double {
        presentation == .notification ? 0.035 : 0.04
    }

    private var completionCardFillOpacity: Double {
        presentation == .notification ? 0.035 : 0.045
    }

    private var completionCardStrokeOpacity: Double {
        presentation == .notification ? 0.06 : 0.08
    }

    private var completionEmptyState: some View {
        HStack {
            Text(lang.t("completion.done"))
                .font(.system(size: 11.5, weight: .bold))
                .foregroundStyle(IslandDesignPalette.Status.completed.opacity(completionDoneOpacity))

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var completionReplyInput: some View {
        HStack(spacing: 8) {
            ReplyTextField(
                placeholder: lang.t("completion.replyPlaceholder", session.completionReplyRecipientName),
                text: $replyText,
                onSubmit: { submitReply() }
            )
            .frame(height: 32)

            Button {
                submitReply()
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 24))
                    .foregroundColor(replyText.trimmingCharacters(in: .whitespaces).isEmpty
                        ? .white.opacity(0.2) : .white.opacity(0.9))
            }
            .buttonStyle(NotchPlainButtonStyle(haptic: .confirm))
            .disabled(replyText.trimmingCharacters(in: .whitespaces).isEmpty)
            .accessibilityLabel(lang.t("question.sendReply"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .onChange(of: unsentReply, initial: true) { _, unsent in
            if let unsent { replyText = unsent }
        }
    }

    private func submitReply() {
        let text = replyText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        replyText = ""
        onReply?(text)
    }

    // MARK: - Actionable helpers

    private var completionMessageText: String {
        if let text = session.completionAssistantMessageText?.trimmedForNotificationCard, !text.isEmpty {
            return text
        }
        let summary = session.summary.trimmedForNotificationCard
        return summary == SessionPhase.completed.displayName ? "" : summary
    }

    private var commandLabel: String {
        switch session.currentToolName {
        case "exec_command", "Bash": return "Bash"
        case "AskUserQuestion": return "Question"
        case "ExitPlanMode": return "Plan"
        case "apply_patch": return "Patch"
        case "write_stdin": return "Input"
        case let value?: return AgentSession.currentToolDisplayName(for: value)
        case nil: return "Command"
        }
    }

    private var commandPreviewText: String {
        if let command = session.permissionRequest?.commandPreview {
            return "$ \(command.text)"
        }
        let preview = session.currentCommandPreviewText?.trimmedForNotificationCard
        if let preview, !preview.isEmpty {
            return "$ \(preview)"
        }
        return session.permissionRequest?.summary.trimmedForNotificationCard ?? session.summary.trimmedForNotificationCard
    }

    /// The affected path, unless it only repeats the command above it.
    private var approvalPathLine: String? {
        guard let path = session.permissionRequest?.affectedPath.trimmedForNotificationCard,
              !path.isEmpty else {
            return nil
        }
        return session.permissionRequest?.commandPreview?.repeats(path) == true ? nil : path
    }

    private var runningDetailText: String? {
        if let preview = session.currentCommandPreviewText?.trimmedForNotificationCard,
           !preview.isEmpty {
            return "$ \(preview)"
        }

        if let activity = session.spotlightActivityLineText?.trimmedForNotificationCard,
           !activity.isEmpty {
            return activity
        }

        let summary = session.summary.trimmedForNotificationCard
        return summary.isEmpty ? nil : summary
    }

    private func subagentElapsed(since start: Date, at now: Date) -> String {
        let seconds = Int(now.timeIntervalSince(start))
        if seconds < 60 { return "\(seconds)s" }
        let minutes = seconds / 60
        let secs = seconds % 60
        return "\(minutes)m \(secs)s"
    }

    private func taskSummary(_ tasks: [ClaudeTaskInfo]) -> String {
        let done = tasks.filter { $0.status == .completed }.count
        let prog = tasks.filter { $0.status == .inProgress }.count
        let pend = tasks.filter { $0.status == .pending }.count
        return lang.t("tasks.summary", done, prog, pend)
    }

    @ViewBuilder
    private func taskStatusIcon(_ status: ClaudeTaskInfo.Status) -> some View {
        switch status {
        case .completed:
            Image(systemName: "checkmark.square.fill")
                .font(.system(size: 9))
                .foregroundStyle(.white.opacity(0.35))
        case .inProgress:
            Circle()
                .fill(IslandDesignPalette.Status.running)
                .frame(width: 6, height: 6)
        case .pending:
            Circle()
                .strokeBorder(.white.opacity(0.3), lineWidth: 1)
                .frame(width: 6, height: 6)
        }
    }

    @ViewBuilder
    private func statusIndicator(for presence: IslandSessionPresence) -> some View {
        let tint = statusTint(for: presence)
        switch stateIndicator {
        case .animatedDot:
            // Only running / actionable dots pulse; every other row's dot is
            // static, so its timeline stays paused instead of ticking 30×/s
            // for every idle row while the list is open.
            let pulses = presence == .running || isActionable
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !pulses)) { context in
                let pulse = pulses
                    ? (sin(context.date.timeIntervalSinceReferenceDate * 3.2) + 1) / 2
                    : 0
                Circle()
                    .fill(tint)
                    .frame(width: 9, height: 9)
                    .scaleEffect(1 + (pulse * 0.18))
                    .shadow(color: tint.opacity(presence == .inactive ? 0 : 0.36 + (pulse * 0.26)), radius: 4 + (pulse * 3))
                    .padding(.top, 6)
            }
            .frame(width: 10, height: 24, alignment: .top)
        case .bar:
            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                .fill(tint)
                .frame(width: 4, height: isActionable ? 34 : 28)
                .padding(.top, 2)
        case .glyph:
            Image(systemName: statusGlyphName)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 14, height: 20)
                .padding(.top, 1)
        case .tint:
            Circle()
                .fill(tint.opacity(presence == .inactive ? 0.54 : 0.92))
                .frame(width: 8, height: 8)
                .padding(.top, 6)
        }
    }

    private func rowFillColor(for presence: IslandSessionPresence) -> Color {
        if presentation == .notification {
            return Color.clear
        }

        let base = isHighlighted ? Color.white.opacity(isActionable ? 0.06 : 0.04) : Color.clear
        guard stateIndicator == .tint else { return base }

        let tintOpacity: Double
        if isHighlighted {
            tintOpacity = isActionable ? 0.16 : 0.11
        } else {
            tintOpacity = presence == .inactive ? 0.035 : 0.075
        }
        return statusTint(for: presence).opacity(tintOpacity)
    }

    private var statusGlyphName: String {
        switch session.phase {
        case .waitingForApproval:
            "exclamationmark.triangle.fill"
        case .waitingForAnswer:
            "questionmark.circle.fill"
        case .running:
            "circle.dashed"
        case .completed:
            "checkmark.circle.fill"
        }
    }

    private var allowsRowHoverHighlight: Bool {
        presentation != .notification
    }

    /// Prompt line for manually expanded inactive rows (bypasses time-based filter).
    private var expandedPromptLineText: String? {
        guard detailOverride == true, let prompt = session.spotlightPromptText else { return nil }
        return "You: \(prompt)"
    }

    /// Activity line for manually expanded inactive rows (bypasses time-based filter).
    private var expandedActivityLineText: String? {
        guard detailOverride == true else { return nil }
        let trimmed = session.lastAssistantMessageText?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let assistantMessage = trimmed, !assistantMessage.isEmpty {
            return assistantMessage
        }
        return session.jumpTarget != nil ? "Ready" : "Completed"
    }

    private func handlePrimaryTap() {
        guard isInteractive else { return }
        NotchHaptics.play(.jump)
        onJump()
    }

    private func detailToggleButton(isOpen: Bool) -> some View {
        Button {
            guard isInteractive else { return }
            withAnimation(.easeInOut(duration: 0.2)) {
                detailOverride = !isOpen
            }
        } label: {
            Image(systemName: "chevron.down")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(isOpen || isHighlighted ? .white.opacity(0.68) : .white.opacity(0.42))
                .frame(width: 28, height: 28)
                .background(
                    Circle()
                        .fill(.white.opacity(detailToggleFillOpacity(isOpen: isOpen)))
                )
                .rotationEffect(.degrees(isOpen ? 180 : 0))
                .contentShape(Rectangle())
        }
        .buttonStyle(NotchPlainButtonStyle(haptic: .switches))
        .accessibilityLabel(isOpen ? "Collapse session detail" : "Expand session detail")
    }

    private func detailToggleFillOpacity(isOpen: Bool) -> Double {
        if isHighlighted {
            return isOpen ? 0.075 : 0.055
        }

        return isOpen ? 0.045 : 0.02
    }

    private func headlineColor(for presence: IslandSessionPresence) -> Color {
        presence == .inactive ? .white.opacity(0.78) : .white
    }

    private func statusTint(for presence: IslandSessionPresence) -> Color {
        IslandDesignPalette.Status.tint(for: session.phase, presence: presence)
    }

    private func activityColor(for presence: IslandSessionPresence) -> Color {
        switch session.spotlightActivityTone {
        case .attention:
            IslandDesignPalette.Status.tint(for: session.phase)
        case .live:
            statusTint(for: presence)
        case .idle:
            .white.opacity(0.46)
        case .ready:
            presence == .inactive ? .white.opacity(0.46) : statusTint(for: presence)
        }
    }
}

struct StructuredQuestionPromptView: View {
    let prompt: QuestionPrompt?
    var lang: LanguageManager = .shared
    /// Set when this prompt is the notification card: it then takes ⌘1…⌘9
    /// and Return from `NotificationCardKeyCommand` and shows the ⏎ hint.
    var keyboardSessionID: String?
    let onAnswer: (QuestionPromptResponse) -> Void

    /// By `questionKey`: an agent can ask the same thing twice in one prompt.
    @State private var selections: [String: Set<String>] = [:]
    @State private var freeformTexts: [String: String] = [:]
    @State private var typedReply: String = ""
    @State private var hoveredOptionKey: String?
    @Environment(\.islandControlGlass) private var usesGlassControls
    /// Question the last ⌘-number pick landed on.
    @State private var keyboardQuestionIndex: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if showsPromptTitle {
                Text(promptTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(IslandDesignPalette.Status.waitingForAnswer)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if structuredQuestions.isEmpty {
                freeformAnswerBody
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(structuredQuestions.enumerated()), id: \.offset) { index, question in
                        questionRow(question, at: index)
                    }
                }

                quickReplyField

                Button {
                    submitAnswer()
                } label: {
                    NotificationKeyHintedTitle(submitButtonTitle, keys: submitKeyHint)
                }
                .buttonStyle(IslandActionButtonStyle(kind: canSubmit ? .primary : .secondary, expands: true))
                .disabled(!canSubmit)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: IslandRadius.card, style: .continuous)
                .fill(Color.white.opacity(0.03))
        )
        .overlay(
            RoundedRectangle(cornerRadius: IslandRadius.card, style: .continuous)
                .strokeBorder(.white.opacity(0.05))
        )
        .onReceive(NotificationCenter.default.publisher(for: .notificationCardKeyCommand)) { notification in
            guard let keyboardSessionID,
                  let command = NotificationCardKeyCommandBus.command(from: notification, sessionID: keyboardSessionID) else {
                return
            }
            handleKeyboardCommand(command)
        }
    }

    // MARK: - Keyboard (notification card only)

    private var submitKeyHint: String? {
        keyboardSessionID != nil && canSubmit ? "⏎" : nil
    }

    private func handleKeyboardCommand(_ command: NotificationCardKeyCommand) {
        switch command {
        case let .pickOption(optionIndex):
            let questions = structuredQuestions
            guard !questions.isEmpty else { return }
            let questionIndex = keyboardTargetQuestionIndex(in: questions)
            let question = questions[questionIndex]
            guard question.options.indices.contains(optionIndex) else { return }
            withAnimation(.easeInOut(duration: 0.12)) {
                toggle(option: question.options[optionIndex].label, for: question, at: questionIndex)
            }
            keyboardQuestionIndex = questionIndex
        case .submit:
            if canSubmit {
                submitAnswer()
            }
        default:
            break
        }
    }

    /// ⌘-number picks land on a multi-select question the user is still
    /// working through, else on the first unanswered question, else on the
    /// question picked last (so ⌘2 after ⌘1 changes a single-select answer).
    private func keyboardTargetQuestionIndex(in questions: [QuestionPromptItem]) -> Int {
        let last = keyboardQuestionIndex.flatMap { questions.indices.contains($0) ? $0 : nil }
        if let last, questions[last].multiSelect {
            return last
        }
        if let firstUnanswered = questions.indices.first(where: { selectedLabels(for: questions[$0], at: $0).isEmpty }) {
            return firstUnanswered
        }
        return last ?? 0
    }

    // MARK: - Per-question row

    /// Renders a single question with its header, text, and vertical option list.
    @ViewBuilder
    private func questionRow(_ question: QuestionPromptItem, at questionIndex: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if structuredQuestions.count > 1 {
                Text(question.header)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white.opacity(0.5))
            }

            Text(question.question)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.88))
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(question.options.enumerated()), id: \.element.id) { index, option in
                    optionRow(option, optionIndex: index, question: question, questionIndex: questionIndex)
                }
            }
        }
    }

    // MARK: - Option row (vertical, CLI-style)

    @ViewBuilder
    private func optionRow(
        _ option: QuestionOption,
        optionIndex: Int,
        question: QuestionPromptItem,
        questionIndex: Int
    ) -> some View {
        let isSelected = selectedLabels(for: question, at: questionIndex).contains(option.label)
        let key = optionKey(for: question, at: questionIndex, option: option)
        let isHovered = hoveredOptionKey == key
        let showsFreeform = option.allowsFreeform && isSelected
        VStack(alignment: .leading, spacing: 0) {
            Button {
                toggle(option: option.label, for: question, at: questionIndex)
            } label: {
                HStack(spacing: 10) {
                    Text("\(optionIndex + 1)")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(isSelected ? .black.opacity(0.82) : V6Palette.paper.opacity(0.42))
                        .frame(width: 22, height: 20)
                        .background(
                            RoundedRectangle(cornerRadius: IslandRadius.chip, style: .continuous)
                                .fill(isSelected ? V6Palette.paper.opacity(0.88) : Color.white.opacity(0.045))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: IslandRadius.chip, style: .continuous)
                                .strokeBorder(.white.opacity(isSelected ? 0 : 0.08))
                        )

                    VStack(alignment: .leading, spacing: 1) {
                        Text(option.label)
                            .font(.system(size: 12.2, weight: .medium))
                            .foregroundStyle(.white.opacity(isSelected ? 1 : 0.78))

                        if !option.description.isEmpty {
                            Text(option.description)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.white.opacity(isHovered || isSelected ? 0.48 : 0.38))
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 0)

                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(IslandDesignPalette.Status.completed)
                    }
                }
                .contentShape(Rectangle())
                .padding(.vertical, 6)
                .padding(.horizontal, 12)
            }
            .buttonStyle(NotchPlainButtonStyle(haptic: .switches))

            if showsFreeform {
                Divider()
                    .overlay(Color.white.opacity(0.08))
                freeformField(for: option, question: question, questionIndex: questionIndex)
            }
        }
        .background {
            let tile = RoundedRectangle(cornerRadius: IslandRadius.inner, style: .continuous)
            if usesGlassControls, isSelected || isHovered {
                // Selected / hovered tiles lift onto a glass bezel so the choice
                // reads like a native selected control on the glass panel.
                IslandGlassBezel(shape: tile, tint: nil, isEmphasized: isSelected)
            } else {
                tile
                    .fill(optionFillColor(isSelected: isSelected, isHovered: isHovered))
                    .overlay(
                        tile.strokeBorder(optionStrokeColor(isSelected: isSelected, isHovered: isHovered))
                    )
            }
        }
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.12)) {
                hoveredOptionKey = hovering ? key : (hoveredOptionKey == key ? nil : hoveredOptionKey)
            }
        }
    }

    @ViewBuilder
    private func freeformField(for option: QuestionOption, question: QuestionPromptItem, questionIndex: Int) -> some View {
        let key = optionKey(for: question, at: questionIndex, option: option)
        ReplyTextField(
            placeholder: lang.t("question.otherPlaceholder"),
            text: Binding(
                get: { freeformTexts[key] ?? "" },
                set: { freeformTexts[key] = $0 }
            ),
            onSubmit: {
                if hasCompleteSelection {
                    onAnswer(QuestionPromptResponse(answers: answerMap))
                }
            }
        )
        .frame(height: 22)
        .padding(.vertical, 6)
        .padding(.horizontal, 12)
    }

    private var freeformAnswerBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            quickReplyField

            Button {
                submitAnswer()
            } label: {
                NotificationKeyHintedTitle(lang.t("question.submit"), keys: submitKeyHint)
            }
            .buttonStyle(IslandActionButtonStyle(kind: canSubmit ? .primary : .secondary, expands: true))
            .disabled(!canSubmit)
        }
    }

    @ViewBuilder
    private var quickReplyField: some View {
        if showsGlobalReplyField {
            HStack(spacing: 6) {
                ReplyTextField(
                    placeholder: lang.t("question.otherPlaceholder"),
                    text: $typedReply,
                    onSubmit: {
                        if canSubmit {
                            submitAnswer()
                        }
                    }
                )
                .frame(height: 30)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: IslandRadius.inner, style: .continuous)
                    .fill(Color.white.opacity(0.035))
            )
            .overlay(
                RoundedRectangle(cornerRadius: IslandRadius.inner, style: .continuous)
                    .strokeBorder(.white.opacity(0.055))
            )
        }
    }

    // MARK: - Helpers

    private var structuredQuestions: [QuestionPromptItem] {
        if let questions = prompt?.questions, !questions.isEmpty {
            return questions
        }

        guard let prompt, !prompt.options.isEmpty else {
            return []
        }

        return [
            QuestionPromptItem(
                question: prompt.title,
                header: lang.t("question.answerNeeded"),
                options: prompt.options.map { QuestionOption(label: $0) }
            ),
        ]
    }

    private var promptTitle: String {
        prompt?.title.trimmedForNotificationCard ?? lang.t("question.answerNeeded")
    }

    private var showsPromptTitle: Bool {
        guard !promptTitle.isEmpty else {
            return false
        }

        guard structuredQuestions.count == 1,
              let questionTitle = structuredQuestions.first?.question.trimmedForNotificationCard else {
            return true
        }

        return questionTitle.caseInsensitiveCompare(promptTitle) != .orderedSame
    }

    private var answerMap: [String: String] {
        let questions = structuredQuestions
        return Self.answerMap(for: questions) { resolvedAnswers(for: questions[$0], at: $0) }
    }

    /// Answers go back keyed by question text, and nothing stops an agent
    /// asking the same thing twice in one prompt. Two different answers to
    /// the same text go back together, each after its question's header.
    static func answerMap(
        for questions: [QuestionPromptItem],
        answers: (Int) -> [String]
    ) -> [String: String] {
        var given: [String: [(header: String, answer: String)]] = [:]
        for (index, question) in questions.enumerated() {
            let values = answers(index)
            guard !values.isEmpty else { continue }
            given[question.question, default: []].append((question.header, values.joined(separator: ", ")))
        }
        return given.mapValues { given in
            guard Set(given.map(\.answer)).count > 1 else { return given[0].answer }
            return given
                .map { $0.header.isEmpty ? $0.answer : "\($0.header): \($0.answer)" }
                .joined(separator: "; ")
        }
    }

    private var trimmedReply: String {
        typedReply.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var showsGlobalReplyField: Bool {
        structuredQuestions.isEmpty || !structuredQuestions.contains { question in
            question.options.contains { $0.allowsFreeform }
        }
    }

    private var primarySelectedAnswer: String? {
        guard structuredQuestions.count == 1,
              let question = structuredQuestions.first else {
            return nil
        }

        let values = resolvedAnswers(for: question, at: 0)
        guard !values.isEmpty else {
            return nil
        }

        return values.joined(separator: ", ")
    }

    private var canSubmit: Bool {
        !trimmedReply.isEmpty || (!structuredQuestions.isEmpty && hasCompleteSelection)
    }

    private var submitButtonTitle: String {
        if !trimmedReply.isEmpty {
            return lang.t("question.sendReply")
        }

        if let primarySelectedAnswer, !primarySelectedAnswer.isEmpty {
            return lang.t("question.sendAnswer")
        }

        return lang.t("question.submit")
    }

    private func submitAnswer() {
        if !trimmedReply.isEmpty {
            onAnswer(QuestionPromptResponse(answer: trimmedReply))
            return
        }

        onAnswer(
            QuestionPromptResponse(
                rawAnswer: primarySelectedAnswer,
                answers: answerMap
            )
        )
    }

    private var hasCompleteSelection: Bool {
        structuredQuestions.enumerated().allSatisfy { index, question in
            let selected = selectedLabels(for: question, at: index)
            guard !selected.isEmpty else {
                return false
            }
            // When a freeform option is selected, require non-empty text.
            for option in question.options where option.allowsFreeform && selected.contains(option.label) {
                if trimmedFreeform(for: question, at: index, option: option).isEmpty {
                    return false
                }
            }
            return true
        }
    }

    private func selectedLabels(for question: QuestionPromptItem, at index: Int) -> Set<String> {
        selections[questionKey(for: question, at: index)] ?? []
    }

    private func resolvedAnswers(for question: QuestionPromptItem, at index: Int) -> [String] {
        let selected = selectedLabels(for: question, at: index)
        guard !selected.isEmpty else { return [] }

        let optionOrder = question.options
        var answers: [String] = []
        for option in optionOrder where selected.contains(option.label) {
            if option.allowsFreeform {
                let text = trimmedFreeform(for: question, at: index, option: option)
                answers.append(text.isEmpty ? option.label : text)
            } else {
                answers.append(option.label)
            }
        }
        return answers
    }

    /// With the text, not just the place: the next prompt can reuse this view
    /// and mustn't start with this one's picks.
    private func questionKey(for question: QuestionPromptItem, at index: Int) -> String {
        "\(index)|\(question.question)"
    }

    private func optionKey(for question: QuestionPromptItem, at index: Int, option: QuestionOption) -> String {
        "\(questionKey(for: question, at: index))|\(option.label)"
    }

    private func optionFillColor(isSelected: Bool, isHovered: Bool) -> Color {
        if isSelected {
            return V6Palette.paper.opacity(0.10)
        }
        if isHovered {
            return Color.white.opacity(0.065)
        }
        return Color.white.opacity(0.028)
    }

    private func optionStrokeColor(isSelected: Bool, isHovered: Bool) -> Color {
        if isSelected {
            return V6Palette.paper.opacity(0.36)
        }
        if isHovered {
            return .white.opacity(0.13)
        }
        return .white.opacity(0.045)
    }

    private func trimmedFreeform(for question: QuestionPromptItem, at index: Int, option: QuestionOption) -> String {
        (freeformTexts[optionKey(for: question, at: index, option: option)] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func toggle(option: String, for question: QuestionPromptItem, at index: Int) {
        var selected = selectedLabels(for: question, at: index)

        if question.multiSelect {
            if selected.contains(option) {
                selected.remove(option)
            } else {
                selected.insert(option)
            }
        } else {
            if selected.contains(option) {
                selected.removeAll()
            } else {
                selected = [option]
            }
        }

        typedReply = ""
        selections[questionKey(for: question, at: index)] = selected
    }
}

// MARK: - Reply TextField (NSTextField wrapper for IME-safe Enter handling)

/// NSTextField wrapper that fires `onSubmit` only when the IME composition
/// is finished — pressing Enter during Chinese/Japanese IME composition
/// confirms the candidate instead of submitting.
struct ReplyTextField: NSViewRepresentable {
    var placeholder: String
    @Binding var text: String
    var onSubmit: () -> Void

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13)
        field.textColor = .white
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [
                .foregroundColor: NSColor.white.withAlphaComponent(0.35),
                .font: NSFont.systemFont(ofSize: 13),
            ]
        )
        field.delegate = context.coordinator
        field.cell?.lineBreakMode = .byTruncatingTail
        field.cell?.usesSingleLineMode = true
        return field
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
        context.coordinator.onSubmit = onSubmit
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, onSubmit: onSubmit)
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var text: Binding<String>
        var onSubmit: () -> Void

        init(text: Binding<String>, onSubmit: @escaping () -> Void) {
            self.text = text
            self.onSubmit = onSubmit
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            text.wrappedValue = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                // Let AppKit handle Enter during IME composition (e.g. confirming
                // a Chinese/Japanese candidate). Only submit when no marked text.
                guard !textView.hasMarkedText() else { return false }
                onSubmit()
                return true
            }
            return false
        }
    }
}

private extension String {
    var trimmedForNotificationCard: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Compact button style

private struct IslandCompactButtonStyle: ButtonStyle {
    var tint: Color
    var haptic: HapticEvent = .buttons

    @Environment(\.islandControlGlass) private var usesGlass

    func makeBody(configuration: Configuration) -> some View {
        compactBody(configuration).notchHapticOnPress(configuration.isPressed, haptic)
    }

    @ViewBuilder
    private func compactBody(_ configuration: Configuration) -> some View {
        let label = configuration.label
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(tint == .secondary ? .white.opacity(usesGlass ? 0.8 : 0.7) : tint)
            .padding(.horizontal, usesGlass ? 12 : 10)
            .padding(.vertical, usesGlass ? 4 : 5)

        if usesGlass, LiquidGlass.isSupported {
            label
                .islandGlass(in: Capsule(), tint: tint == .secondary ? nil : tint.opacity(0.18))
                .opacity(configuration.isPressed ? 0.8 : 1)
        } else {
            label
                .background(
                    (tint == .secondary ? Color.white.opacity(0.08) : tint.opacity(0.15)),
                    in: Capsule()
                )
                .opacity(configuration.isPressed ? 0.7 : 1)
        }
    }
}

/// Approval / question actions. On a glass panel every kind is a Liquid Glass
/// capsule: `.secondary` (Deny) is plain glass, `.warning` (Allow) keeps its warm
/// orange as a prominent tint, `.primary` (Always / Submit) is paper-tinted.
/// Without glass it renders the original solid rounded-rect buttons unchanged.
private struct IslandActionButtonStyle: ButtonStyle {
    enum Kind {
        case primary
        case secondary
        case warning
    }

    let kind: Kind
    var expands = false
    var haptic: HapticEvent = .confirm

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.islandControlGlass) private var usesGlass

    private static let warm = Color(red: 0.85, green: 0.55, blue: 0.15)

    func makeBody(configuration: Configuration) -> some View {
        Group {
            if usesGlass, LiquidGlass.isSupported {
                glassBody(configuration)
            } else {
                legacyBody(configuration)
            }
        }
        .notchHapticOnPress(configuration.isPressed, haptic)
    }

    // MARK: Glass

    private func glassBody(_ configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(glassForeground)
            .lineLimit(1)
            .frame(maxWidth: expands ? .infinity : nil)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .contentShape(Capsule())
            .islandGlass(
                in: Capsule(),
                tint: glassTint(configuration.isPressed),
                interactive: isEnabled
            )
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }

    private var glassForeground: Color {
        guard isEnabled else {
            return V6Palette.paper.opacity(0.4)
        }

        switch kind {
        case .primary:
            return .black.opacity(0.86)
        case .warning:
            return .white
        case .secondary:
            return V6Palette.paper.opacity(0.9)
        }
    }

    private func glassTint(_ isPressed: Bool) -> Color? {
        guard isEnabled else { return nil }

        let pressedFactor: Double = isPressed ? 0.8 : 1
        switch kind {
        case .primary:
            return V6Palette.paper.opacity(0.86 * pressedFactor)
        case .warning:
            return Self.warm.opacity(0.9 * pressedFactor)
        case .secondary:
            return isPressed ? .white.opacity(0.08) : nil
        }
    }

    // MARK: Legacy (macOS < 26, or glass turned off)

    private func legacyBody(_ configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11.8, weight: .semibold))
            .foregroundStyle(foregroundColor)
            .lineLimit(1)
            .frame(maxWidth: expands ? .infinity : nil)
            .padding(.horizontal, 13)
            .padding(.vertical, 8)
            .background(backgroundColor(configuration.isPressed), in: RoundedRectangle(cornerRadius: IslandRadius.inner, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: IslandRadius.inner, style: .continuous)
                    .strokeBorder(strokeColor, lineWidth: 1)
            )
            .opacity(configuration.isPressed ? 0.82 : 1)
    }

    private var foregroundColor: Color {
        guard isEnabled else {
            return V6Palette.paper.opacity(0.42)
        }

        switch kind {
        case .primary:
            return .black.opacity(0.88)
        case .warning:
            return .white
        case .secondary:
            return V6Palette.paper.opacity(0.78)
        }
    }

    private var strokeColor: Color {
        guard isEnabled else {
            return .white.opacity(0.07)
        }

        switch kind {
        case .primary:
            return V6Palette.paper.opacity(0.86)
        case .warning:
            return Self.warm.opacity(0.42)
        case .secondary:
            return .white.opacity(0.07)
        }
    }

    private func backgroundColor(_ isPressed: Bool) -> Color {
        guard isEnabled else {
            return Color.white.opacity(0.055)
        }

        let pressedFactor: Double = isPressed ? 0.78 : 1
        switch kind {
        case .primary:
            return V6Palette.paper.opacity(pressedFactor)
        case .warning:
            return Self.warm.opacity(pressedFactor)
        case .secondary:
            return Color.white.opacity(isPressed ? 0.11 : 0.065)
        }
    }
}

// MARK: - Menu bar content (unchanged)

// MARK: - MarkdownUI Theme

extension MarkdownUI.Theme {
    @MainActor static let completionCard = Theme()
        .text {
            ForegroundColor(.white.opacity(0.88))
            FontSize(13.5)
            FontWeight(.medium)
        }
        .link {
            ForegroundColor(.blue)
        }
        .strong {
            FontWeight(.bold)
        }
        .code {
            FontFamilyVariant(.monospaced)
            FontSize(12.5)
            ForegroundColor(.white.opacity(0.88))
            BackgroundColor(.white.opacity(0.08))
        }
        .codeBlock { configuration in
            configuration.label
                .markdownTextStyle {
                    FontFamilyVariant(.monospaced)
                    FontSize(12.5)
                    ForegroundColor(.white.opacity(0.88))
                }
                .padding(10)
                .background(Color.white.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .heading1 { configuration in
            configuration.label
                .markdownTextStyle {
                    FontSize(16)
                    FontWeight(.bold)
                    ForegroundColor(.white.opacity(0.88))
                }
                .markdownMargin(top: 8, bottom: 4)
        }
        .heading2 { configuration in
            configuration.label
                .markdownTextStyle {
                    FontSize(15)
                    FontWeight(.bold)
                    ForegroundColor(.white.opacity(0.88))
                }
                .markdownMargin(top: 8, bottom: 4)
        }
        .heading3 { configuration in
            configuration.label
                .markdownTextStyle {
                    FontSize(14)
                    FontWeight(.semibold)
                    ForegroundColor(.white.opacity(0.88))
                }
                .markdownMargin(top: 6, bottom: 2)
        }
        .blockquote { configuration in
            configuration.label
                .markdownTextStyle {
                    ForegroundColor(.white.opacity(0.6))
                    FontSize(13.5)
                }
                .padding(.leading, 12)
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(Color.white.opacity(0.2))
                        .frame(width: 3)
                }
        }
        .listItem { configuration in
            configuration.label
                .markdownMargin(top: 2, bottom: 2)
        }
        .table { configuration in
            configuration.label
                .fixedSize(horizontal: false, vertical: true)
                .markdownTableBorderStyle(.init(.allBorders, color: .white.opacity(0.15), strokeStyle: .init(lineWidth: 1)))
                .markdownTableBackgroundStyle(
                    .alternatingRows(Color.white.opacity(0.04), Color.white.opacity(0.08))
                )
                .markdownMargin(top: 4, bottom: 8)
        }
        .tableCell { configuration in
            configuration.label
                .markdownTextStyle {
                    if configuration.row == 0 {
                        FontWeight(.semibold)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 6)
                .padding(.horizontal, 12)
                .relativeLineSpacing(.em(0.25))
        }
}

private struct DismissButton: View {
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(isHovered ? 0.8 : 0.4))
        }
        .buttonStyle(NotchPlainButtonStyle())
        .onHover { isHovered = $0 }
    }
}
