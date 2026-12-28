import SwiftUI
import NotchTuneCore

private struct NotificationContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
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
private let openedSurfaceUnmountDelay = CloseMorph.surfaceUnmount

// MARK: - Main island view

struct IslandPanelView: View {
    nonisolated static let tabHitTargetHeight: CGFloat = 30
    private static let headerControlButtonSize: CGFloat = 22
    private static let headerControlSpacing: CGFloat = 8
    private static let headerControlCount = 2
    private static let headerHorizontalPadding: CGFloat = 18
    private static let headerTopPadding: CGFloat = 2
    private static let notchHeaderHorizontalPadding = NotchCardMetrics.edge
    private static let openedTabBarTopPadding = NotchCardMetrics.barTop
    private static let openedTabBarBottomPadding = NotchCardMetrics.barBottom
    private static let notchLaneSafetyInset: CGFloat = 12
    private static let minimumRightUsageLaneWidth: CGFloat = 58

    var model: AppModel
    @Environment(\.openWindow) private var openWindow
    private var lang: LanguageManager { model.lang }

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

    /// The panel's own size where it glides from one to the next; nil until
    /// the first one.
    @State private var surfaceSize: CGSize?

    /// Whether what's open fills whatever height it's given, and so has to
    /// follow the outline's glide. The rest is laid out once, from the top.
    private var contentFillsHeight: Bool {
        if model.overlay.presentedOpenReason == .drag { return true }
        guard model.shownUsagePage == nil, model.overlay.library == nil, model.overlay.search == nil, !isNotificationMode else { return false }
        return switch model.islandActiveTab {
        case .mirror: true
        case .agents: !showsSessionRows
        default: false
        }
    }

    /// The closed-pill glyph isn't visible while the island is opened or while
    /// the pill is collapsed/hidden (fullscreen, auto-hidden) and not peeking.
    /// Freeze its per-frame animation in those states.
    private var closedGlyphPaused: Bool {
        usesOpenedVisualState || (model.shouldCollapseClosedNotch && !model.isPeeking)
    }

    /// Closed-island metrics for the active density. Also injected into the
    /// environment at the root so the pill views read the same set.
    private var chromeMetrics: IslandChromeMetrics {
        .metrics(for: model.islandDensity)
    }

    private var targetOverlayScreen: NSScreen? {
        let screens = NSScreen.screens
        if let targetScreenID = model.overlay.overlayPlacementDiagnostics?.targetScreenID,
           let screen = screens.first(where: { $0.placementID == targetScreenID }) {
            return screen
        }

        // Diagnostics are not populated until the first placement pass. Mirror
        // the controller's resolution (explicit display choice, then the main
        // screen) so the closed height never briefly comes from a different
        // screen than the one the panel lands on.
        let selectionID = model.overlayDisplaySelectionID
        if selectionID != OverlayDisplayOption.automaticID,
           let screen = screens.first(where: { $0.placementID == selectionID }) {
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
            controlCount: Self.headerControlCount + (showsEditButton ? 1 : 0),
            buttonSize: Self.headerControlButtonSize,
            spacing: Self.headerControlSpacing
        ) + modelWeeklyUsageWidth
    }

    private var isShowingNewYear: Bool {
        if case .newYear = model.overlay.presentedSurface { return true }
        return false
    }

    /// The pencil, wherever there are tabs and cards to edit. While they're
    /// edited the tab bar's check mark is the way out.
    var showsEditButton: Bool {
        model.overlay.presentedOpenReason != .drag
            && model.overlay.presentedSurface != .notice
            && model.overlay.presentedSurface != .whatsNew
            && !isNotificationMode
            && !model.isEditingNotch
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
                // under the notch.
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
                    .animation(NotchMotion.steady, value: model.isFileDragHintReady)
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
                        // Under the panel, not under the window while that is the larger.
                        .padding(.bottom, usesOpenedVisualState ? 10 + max(0, geometry.size.height - surfaceBottom(in: geometry.size)) : 0)
                        .padding(.top, usesOpenedVisualState ? 0 : closedNotchHeight + 16)
                        .transition(.opacity)
                        .animation(NotchMotion.steady, value: model.tour.phase)
                        .animation(NotchMotion.steady, value: model.notchStatus)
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
        .environment(\.levelLook, model.levelLook)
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
            case .closed:
                // Close lands straight on what the notch is showing: the
                // music or agent pill at its own size, in one motion. Only
                // with nothing to show does it tuck into the hardware notch.
                if oldStatus == .opened {
                    let tucks = closedNotchState.closesIntoHardwareNotch
                    setMorphCompactTarget(tucks ? .hardwareNotch : .pill)
                    if tucks {
                        scheduleWingsEmerge()
                    }
                }
                withAnimation(closeAnimation) { morphProgress = 0 }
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
        let surface = model.openSurface.map { surfaceSize ?? $0.size } ?? CGSize(width: layoutWidth, height: layoutHeight)
        let openedWidth = model.overlay.presentedContentWidth ?? max(0, surface.width - outerHorizontalPadding)
        let openedHeight = max(closedNotchHeight, surface.height - outerBottomPadding)
        // The window's height: the larger of two while the outline glides.
        let roomHeight = max(closedNotchHeight, layoutHeight - outerBottomPadding)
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
                    openGlassBackground(width: openedWidth, height: openedHeight, room: roomHeight)
                        .allowsHitTesting(false)
                        // Identity change = fresh material render; resolves the
                        // blur fallback left behind by an animated window resize.
                        .id(glassResolveTick)
                }

                ZStack(alignment: .top) {
                    if shouldRenderOpenedSurface || model.isNotchAboutToOpen {
                        openedSurfaceContent(width: openedWidth, height: contentFillsHeight ? openedHeight : roomHeight)
                            .allowsHitTesting(usesOpenedVisualState)
                    }

                    v6ClosedSurface(panelContentWidth: resolvedPanelContentWidth)
                        // Always on the notch: resetting x while open made the
                        // pill slide sideways as it faded back in.
                        .offset(x: alignmentOffsetX, y: closedSurfaceVerticalOffset)
                        .animation(NotchMotion.steady, value: alignmentOffsetX)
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
                        .animation(NotchMotion.steady, value: model.isPeeking)
                        .animation(NotchMotion.steady, value: model.shouldCollapseClosedNotch)
                        .animation(NotchMotion.steady, value: isShowingMusicNotification)
                        .animation(NotchMotion.steady, value: closedLyric != nil)
                        .animation(.easeInOut(duration: 0.58), value: closedMusicSurfacePhase)
                        .allowsHitTesting(!usesOpenedVisualState)
                        .opacity(model.notchHasGrown ? 0 : 1)
                        // Back before the popup under it has shrunk to it.
                        .animation(
                            model.notchHasGrown ? .easeOut(duration: 0.12).delay(0.03) : .easeOut(duration: 0.16), value: model.notchHasGrown
                        )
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
        .padding(.horizontal, panelShadowHorizontalInset)
        .padding(.bottom, panelShadowBottomInset)
        .contentShape(Rectangle())
        .onTapGesture {
            if model.notchStatus != .opened {
                model.notchOpen(reason: .click)
            }
        }
        // `initial: true`: the panel is created at its final width, so without
        // it this never fired and every wing cap that reads `panelContentWidth`
        // stayed on the 484pt seed (live-activity and music titles truncated
        // far short of their budget).
        .onChange(of: outline(of: compact, openedWidth: openedWidth, openedHeight: openedHeight), initial: true) { _, outline in
            model.notchOutline = outline
        }
        .onChange(of: model.openSurface, initial: true) { _, new in
            guard let new else { return }
            var glide = Transaction(animation: new.glides ? OpenSurface.glide : nil)
            glide.disablesAnimations = !new.glides
            withTransaction(glide) { surfaceSize = new.size }
        }
        .onChange(of: layoutWidth, initial: true) { _, newWidth in
            if newWidth > 0 {
                panelContentWidth = closedLayoutWidth(fallback: newWidth)
            }
        }
    }

    /// Where the panel and its shadow end in the window.
    private func surfaceBottom(in window: CGSize) -> CGFloat {
        (surfaceSize?.height).map { $0 + IslandChromeMetrics.openedShadowBottomInset } ?? window.height
    }

    /// Debounced: bump `glassResolveTick` ~0.3s after the last opened-state
    /// height change so the glass backdrop re-renders exactly once per settle
    /// (a glide changes the window's height once, or twice when it shrinks).
    private func scheduleGlassResolve(for newHeight: CGFloat) {
        glassResolveDebounce?.cancel()
        guard model.notchStatus == .opened, morphProgress == 1 else { return }

        // Not in the middle of the glide.
        let work = DispatchWorkItem {
            guard model.notchStatus == .opened else { return }
            glassResolveTick &+= 1
        }
        glassResolveDebounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.38, execute: work)
    }

    private func syncOpenedSurfaceMount(with status: NotchStatus, immediate: Bool = false) {
        openedSurfaceMountGeneration &+= 1
        let generation = openedSurfaceMountGeneration

        switch status {
        case .opened:
            keepsOpenedSurfaceMounted = true
        case .closed:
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
        withAnimation(NotchMotion.steady) {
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
        withAnimation(NotchMotion.steady) {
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
    /// The outline glides inside `room`, which holds still.
    private func openGlassBackground(width openedWidth: CGFloat, height openedHeight: CGFloat, room: CGFloat) -> some View {
        let surfaceShape = morphShape(openedWidth: openedWidth, openedHeight: openedHeight)
        IslandSurfaceBackground(shape: surfaceShape, glass: model.glassSettings.openGlass)
            .overlay {
                surfaceShape
                    .stroke(Color.white.opacity(0.07), lineWidth: 1)
            }
            .frame(width: openedWidth, height: room)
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
    private static let wingsEmergeAnimation = NotchMotion.steady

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

    /// The surface as it is, or is on its way to being, for what hangs from it.
    private func outline(
        of compact: (width: CGFloat, height: CGFloat, leftWing: CGFloat, notchGap: CGFloat, radius: CGFloat, ear: CGFloat),
        openedWidth: CGFloat, openedHeight: CGFloat
    ) -> NotchOutline? {
        if usesOpenedVisualState {
            return NotchOutline(
                left: openedWidth / 2, right: openedWidth / 2, height: openedHeight, radius: OpenedIslandSurfaceShape.openedBottomRadius,
                isOpen: true
            )
        }
        guard closedNotchState != .hidden, morphCompactTarget == .pill else { return nil }
        let left = compact.notchGap > 0 ? compact.leftWing + compact.notchGap / 2 : compact.width / 2
        return NotchOutline(left: left, right: compact.width - left, height: compact.height, radius: compact.radius)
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
                // The show has the whole notch.
                .opacity(isShowingNewYear ? 0 : 1)
                .allowsHitTesting(!isShowingNewYear)
                .frame(height: closedNotchHeight)
                // Laid out unseen before the notch opens, its parts would keep
                // the notch's outline where it was for them then, and be cut
                // off by it: no pencil, gear or power button.
                .geometryGroup()
                // A click up here is outside what's edited: it leaves the
                // editor (and still reaches the header's own buttons).
                .simultaneousGesture(
                    TapGesture().onEnded {
                        // The second click of two on the pencil.
                        guard (NSApp.currentEvent?.clickCount ?? 1) < 2 else { return }
                        withAnimation(.smooth(duration: 0.25)) {
                            model.endEditingNotch()
                        }
                    },
                    including: model.isEditingNotch ? .all : .subviews
                )

            openedContent
                .frame(width: openedWidth)
                .frame(maxHeight: max(0, openedHeight - closedNotchHeight), alignment: .top)
                .clipShape(PanelContentClip(above: isShowingNewYear ? closedNotchHeight : 0))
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

            if showsEditButton {
                headerIconButton(
                    systemName: "pencil",
                    tint: .white.opacity(0.62),
                    accessibilityLabel: "Edit Notch"
                ) {
                    NotchHaptics.play(.switches)
                    withAnimation(.smooth(duration: 0.25)) { model.beginEditingNotch() }
                }
                .help("Edit tabs and cards")
                .transition(.opacity.combined(with: .scale(scale: 0.8)))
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
            } else if case let .newYear(year) = model.overlay.presentedSurface {
                NewYearCelebrationView(year: year, headerHeight: closedNotchHeight, onClose: { model.overlay.closeNewYear() })
                    .transition(.opacity)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    // Notifications are toasts, not a browsing surface: no
                    // tab bar, the card starts right under the notch.
                    if !isNotificationMode {
                        ZStack {
                            if let search = model.overlay.search {
                                NotchSearchField(search: search) { model.closeNotchSearch() }
                                    .transition(.opacity)
                            } else if let usage = model.shownUsagePage {
                                AgentUsagePageBar(usage: usage) { model.closeUsagePage() }
                                    .transition(.opacity)
                            } else {
                                islandTabBar
                                    .transition(.opacity)
                            }
                        }
                            .padding(.horizontal, sessionListSideInset)
                            .padding(.top, Self.openedTabBarTopPadding)
                            .padding(.bottom, Self.openedTabBarBottomPadding)

                        noticeBanner
                            .padding(.bottom, OverlayPanelController.noticeBannerBottomInset)
                    }

                    if let search = model.overlay.search, !isNotificationMode {
                        NotchSearchView(search: search, horizontalPadding: toolHorizontalPadding)
                            .transition(.opacity.combined(with: .offset(y: 14)))
                    } else if let library = model.overlay.library, !isNotificationMode {
                        NotchLibraryView(model: model, library: library, horizontalPadding: toolHorizontalPadding)
                            .transition(.opacity.combined(with: .offset(y: 14)))
                    } else if let usage = model.shownUsagePage, !isNotificationMode {
                        usagePage(usage)
                            .transition(.opacity.combined(with: .offset(y: 14)))
                    } else {
                        tabContent
                    }
                }
                .environment(\.toolCardEditing, model.toolCardEditing)
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: model.overlay.presentedOpenReason)
        .animation(NotchMotion.steady, value: model.islandActiveTab)
        .animation(.smooth(duration: 0.25), value: model.isEditingNotch)
    }

    /// What's under the tab bar.
    @ViewBuilder
    private var tabContent: some View {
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
                .stepsBackWhileEditing()
                ToolSlot(host: model.tools, home: .music, isLive: model.notchStatus == .opened)
                    .padding(.horizontal, toolHorizontalPadding)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                        model.measuredMusicSlotHeight = $0
                    }
            }
            .clickEndsEditing()
            .transition(Self.tabContentTransition)
            .frame(maxWidth: .infinity)
        case .mirror:
            MirrorPanelView(
                camera: model.mirror,
                isLive: model.notchStatus == .opened,
                horizontalPadding: toolHorizontalPadding,
                relayout: { model.overlay.refreshOverlayPlacementIfVisible() }
            )
            .stepsBackWhileEditing()
            .clickEndsEditing()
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
                    horizontalPadding: toolHorizontalPadding,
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
                    horizontalPadding: toolHorizontalPadding,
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
        case .dotStudio:
            ScrollView(.vertical) {
                DotStudioPanelView(
                    link: model.dotStudio, isLive: model.notchStatus == .opened, horizontalPadding: toolHorizontalPadding
                )
                .stepsBackWhileEditing()
                .clickEndsEditing()
            }
            .scrollBounceBehavior(.basedOnSize)
            .transition(Self.tabContentTransition)
            .frame(maxWidth: .infinity)
            .onPreferenceChange(ToolHomeContentHeightKey.self) { height in
                if height > 0 {
                    model.measuredToolContentHeights[.dotStudio] = height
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

    private var toolHorizontalPadding: CGFloat {
        usesNotchAwareOpenedHeader ? Self.notchHeaderHorizontalPadding : NotchCardMetrics.edge
    }

    /// Usage & Limits, over the tabs. Scrolls past the panel's height cap.
    private func usagePage(_ usage: AgentUsageModel) -> some View {
        ScrollView(.vertical) {
            AgentUsagePage(usage: usage, isLive: model.notchStatus == .opened)
                .padding(.horizontal, toolHorizontalPadding)
                .padding(.top, 4)
                .padding(.bottom, NotchCardMetrics.edge)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                    model.measuredUsagePageHeight = $0
                }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxWidth: .infinity)
    }

    /// What features add under the sessions.
    private func agentsToolSlot(above: CGFloat = 0) -> some View {
        ToolSlot(host: model.tools, home: .agents, isLive: model.notchStatus == .opened)
            .padding(.horizontal, sessionListSideInset)
            .padding(.top, 6)
            // `above`: what's under it already.
            .padding(.bottom, NotchCardMetrics.edge - above)
    }

    /// The notice, while there is one (nothing, padding included, otherwise).
    @ViewBuilder
    private var noticeBanner: some View {
        if let notice = model.overlay.presentedNotice {
            NoticeBanner(
                notice: notice,
                onAction: { model.performNoticeAction() },
                onDismiss: { model.waveOffNotice() },
                isAlone: model.overlay.presentedSurface == .notice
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

    /// The tab bar; press and hold it to edit the notch (`IslandTabBar`).
    private var islandTabBar: some View {
        IslandTabBar(model: model, usesGlass: model.glassSettings.usesGlassControls)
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

            if !showsSessionRows {
                agentsHint
                    .padding(.horizontal, sessionListSideInset)
                    .padding(.top, 8)
                    .stepsBackWhileEditing()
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
                                .stepsBackWhileEditing()
                            if !isNotificationMode {
                                agentsToolSlot()
                                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                                        model.measuredAgentsSlotHeight = $0
                                    }
                            }
                        }
                        .frame(minHeight: room.size.height)
                        .clickEndsEditing()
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

    /// One tab fades into the next, in place.
    private static let tabContentTransition: AnyTransition = .opacity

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

    /// One at a time, what matters most first.
    @ViewBuilder
    private var agentsHint: some View {
        if showsBridgeDownHint {
            bridgeDownHint
        } else if showsInstallHooksHint {
            installHooksHint
        } else if model.islandUsageDisplay == .compact, !isNotificationMode, let setup = model.hooks.offeredClaudeUsageSetup {
            ClaudeUsageOffer(
                setup: setup, problem: model.hooks.setupFailures[.claudeUsageBridge], isBusy: model.hooks.isClaudeUsageSetupBusy,
                onSetUp: model.hooks.takeClaudeUsageOffer, onClose: model.hooks.closeClaudeUsageOffer
            )
        }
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
            let isCleared = model.hasOnlyClearedSessions
            Text(isCleared ? "Idle sessions cleared" : model.lang.t("island.noTerminals"))
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.white.opacity(0.4))
            if isCleared {
                Button("Show them") { model.showClearedSessions() }
                    .buttonStyle(NotchPlainButtonStyle())
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(V6Palette.paper.opacity(0.8))
            } else {
                Text(model.recentSessions.isEmpty
                    ? model.lang.t("island.startAgent")
                    : model.lang.t("island.recentSessions"))
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.25))
            }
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
        usesNotchAwareOpenedHeader ? Self.notchHeaderHorizontalPadding : NotchCardMetrics.edge
    }

    private var sessionList: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let referenceDate = max(context.date, Date.now)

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

                   agentsHint
                       .padding(.horizontal, sessionListSideInset)
                       .padding(.vertical, 8)
                       .stepsBackWhileEditing()

                   sessionPanelHeader(referenceDate: referenceDate)
                       .stepsBackWhileEditing()

                   VStack(spacing: 0) {
                       if let id = model.chat.selectedID, let session = model.surfacedSessions.first(where: { $0.id == id }) {
                           SessionChatView(model: model, session: session)
                               .id(id)
                               .padding(.horizontal, sessionListSideInset)
                       } else {
                           sessionRowsContent(referenceDate: referenceDate)
                       }
                   }
                   .stepsBackWhileEditing()

                   sessionPanelFooter
                       .stepsBackWhileEditing()

                   if !isNotificationMode {
                       agentsToolSlot(above: 2)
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
                sessionRowsContent(referenceDate: referenceDate)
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
        ForEach(model.sessionSections(at: referenceDate)) { section in
            if section.id == "state-idle", section.sessions.count > 1 {
                IdleSessionStack(model: model, sessions: section.sessions, inset: sessionListSideInset) {
                    rows(in: section, referenceDate: referenceDate)
                }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    if model.islandSessionGroup != .none {
                        sessionSectionHeader(section)
                    }
                    rows(in: section, referenceDate: referenceDate)
                }
            }
        }
    }

    private func rows(in section: IslandSessionSection, referenceDate: Date) -> some View {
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
                lang: model.lang,
                onApprove: { model.approvePermission(for: session.id, requestID: session.permissionRequest?.id, action: $0) },
                onAnswer: { model.answerQuestion(for: session.id, requestID: session.questionPrompt?.id, answer: $0) },
                onReply: TerminalTextSender.canReply(to: session, enabled: model.completionReplyEnabled)
                    ? { model.replyToSession(session, text: $0) } : nil,
                unsentReply: model.unsentReplies[session.id],
                onChat: { model.chat.selectedID = session.id },
                onJump: { model.jumpToSession(session) },
                onDismiss: session.isRemote ? { model.dismissSession(session.id) } : nil,
                onDismissStuck: { model.dismissSession(session.id) }
            )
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
        } else if showsUsageDoor {
            usageDoor
        } else {
            Color.clear
        }
    }

    /// With the numbers turned off, or none read yet, Usage & Limits still
    /// needs a way in.
    private var showsUsageDoor: Bool {
        model.islandActiveTab == .agents && showsEditButton && model.agentUsage != nil
    }

    private var usageDoor: some View {
        headerIconButton(
            systemName: ToolFeatureID.agentUsage.info.symbol, tint: .white.opacity(0.62), accessibilityLabel: ToolFeatureID.agentUsage.title
        ) { model.toggleUsagePage() }
            .help(ToolFeatureID.agentUsage.title)
    }

    private var openedUsageProviders: [UsageProviderPresentation] {
        guard model.islandUsageDisplay == .compact else {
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

    @ViewBuilder
    private func usageLaneView(
        _ providers: [UsageProviderPresentation],
        alignment: Alignment
    ) -> some View {
        if providers.isEmpty {
            ZStack {
                Color.clear
                if showsUsageDoor { usageDoor.frame(maxWidth: .infinity, alignment: alignment) }
            }
        } else {
            usageCycler(providers)
                .frame(maxWidth: .infinity, alignment: alignment)
        }
    }

    /// One provider's windows at a time ("5h 0% | 7d 83%"); a click steps to
    /// the next provider, so the header never has to widen for more agents.
    /// Everything else about usage is behind a force click.
    @ViewBuilder
    private func usageCycler(_ providers: [UsageProviderPresentation]) -> some View {
        let index = providers.firstIndex { $0.id == selectedUsageProviderID } ?? 0
        let provider = providers[index]
        let details: (() -> Void)? = model.agentUsage == nil ? nil : { model.toggleUsagePage() }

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
            Capsule().fill(.white.opacity(model.shownUsagePage != nil ? 0.1 : isHoveringUsage ? 0.07 : 0))
        )
        .contentShape(Capsule())
        .clipped()
        .onDeepPress(details) {
            // With one agent there's nothing to step to.
            guard providers.count > 1 else { return details?() ?? () }
            withAnimation(.easeInOut(duration: 0.32)) {
                selectedUsageProviderID = providers[(index + 1) % providers.count].id
            }
        }
        .onHover { isHoveringUsage = $0 }
        .help([
            usageHelpText(for: provider),
            providers.count > 1 ? "Click for \(providers[(index + 1) % providers.count].title)." : nil,
            details == nil ? nil : "\(providers.count > 1 ? "Force click" : "Click") for usage and limits.",
        ].compactMap { $0 }.joined(separator: "\n"))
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
    /// An update that's ready takes their place: there isn't room for both
    /// beside the notch.
    private var modelWeeklyUsage: [UsageWindowPresentation] {
        guard model.islandUsageDisplay == .compact, model.updateChecker.readyVersion == nil,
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

    private enum UsageChipLeading {
        case fullName
        /// The agent's real app icon (NSWorkspace, from the installed bundle);
        /// providers without an installed app keep their full name.
        case appIcon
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


/// What's under the notch's row, and that row too for what fills it all.
private struct PanelContentClip: Shape {
    var above: CGFloat

    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX, y: rect.minY - above, width: rect.width, height: rect.height + above))
    }
}

/// Keep expansion local to this stack. No row views are built while folded.
/// It's a row like the others, in their columns and with their spacing.
struct IdleSessionStack<Rows: View>: View {
    let model: AppModel
    let sessions: [AgentSession]
    let inset: CGFloat
    @ViewBuilder let rows: () -> Rows
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false

    private var projectSummary: String {
        let names = sessions.prefix(3).map { model.projectGroupName(for: $0) }.joined(separator: ", ")
        return sessions.count > 3 ? "\(names) +\(sessions.count - 3)" : names
    }

    private func latestResult(_ session: AgentSession) -> String {
        let project = model.projectGroupName(for: session)
        let result = CompletionPreviewText.plain(session.completionAssistantMessageText ?? session.spotlightPrimaryText)
        return result.isEmpty ? project : "\(project) · \(result)"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button {
                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.24)) {
                        expanded.toggle()
                    }
                } label: {
                    HStack(spacing: IslandSessionRow.listIndicatorGap) {
                        Image(systemName: "square.stack.3d.up")
                            .foregroundStyle(V6Palette.paper.opacity(0.6))
                            .frame(width: IslandSessionRow.listIndicatorWidth)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text("\(sessions.count) \(model.lang.t("island.sessionOverview.idle"))")
                                    .fontWeight(.semibold)
                                    .fixedSize()
                                if !expanded {
                                    Text(projectSummary)
                                        .foregroundStyle(V6Palette.paper.opacity(0.55))
                                }
                            }
                            if !expanded, let latest = sessions.max(by: { $0.islandActivityDate < $1.islandActivityDate }) {
                                Text(latestResult(latest))
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(V6Palette.paper.opacity(0.68))
                            }
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .rotationEffect(.degrees(expanded ? 180 : 0))
                            // Under the rows' chat buttons.
                            .frame(width: 22)
                    }
                    .lineLimit(1)
                    .contentShape(Rectangle())
                }
                .buttonStyle(NotchPlainButtonStyle())
                .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                if expanded {
                    Button("Clear") { model.clearIdleSessions(sessions) }
                        .buttonStyle(NotchPlainButtonStyle())
                        .help("Hide idle sessions until they become active again")
                        .accessibilityLabel("Hide idle sessions")
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(V6Palette.paper.opacity(0.9))
            .padding(.horizontal, inset)
            .padding(.top, 9)
            // Folded it's the last line: what's under the list is its space.
            .padding(.bottom, expanded ? 9 : 0)
            if expanded {
                VStack(spacing: 0) { rows() }
                    .transition(reduceMotion ? .identity : .opacity.combined(with: .offset(y: -6)))
            }
        }
    }
}
