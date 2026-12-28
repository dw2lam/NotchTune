import AppKit
import Foundation
import Observation
import NotchTuneCore
import SwiftUI

@MainActor
@Observable
final class OverlayUICoordinator {

    /// How long a completion toast stays before it collapses (or rotates to
    /// the next unseen one). Settable so tests needn't wait the full time.
    @ObservationIgnored
    var notificationSurfaceAutoCollapseDelay: TimeInterval = NotificationSurfaceMetrics.completionToastDuration
    /// How long a notice stays up. Settable for the same reason.
    @ObservationIgnored
    var noticeDisplayDuration: TimeInterval = AppNotice.displayDuration
    private static let musicTrackNotificationDuration: TimeInterval = 2.5
    private static let pointerExitCollapseDelay: Duration = .milliseconds(160)

    var notchStatus: NotchStatus = .closed {
        didSet { endEditingIfBarGone() }
    }
    var notchOpenReason: NotchOpenReason? {
        didSet { endEditingIfBarGone() }
    }
    var islandSurface: IslandSurface = .sessionList() {
        didSet { endEditingIfBarGone() }
    }

    /// The open notch is being edited (`AppModel+NotchEditing`): tabs and
    /// cards jiggle, drag to move them, badges take them away. While it
    /// lasts the notch never collapses on mouse-leave and the window doesn't
    /// shrink under a drag (`OverlayPanelController.panelSize`).
    var isEditing = false {
        didSet {
            guard isEditing != oldValue else { return }
            if isEditing {
                isShowingUsage = false
                search = nil
                cancelPendingPointerExitCollapse()
            } else {
                editorPage = .cards
                replaceAfterEditing()
            }
        }
    }

    /// What the editor shows under the tab bar; back at `.cards` whenever
    /// editing ends.
    var editorPage: NotchEditorPage = .cards {
        didSet {
            guard editorPage != oldValue else { return }
            if editorPage != .library { library = nil }
            replaceAfterEditing()
        }
    }

    /// The library, while it's open.
    var library: NotchLibrary?

    /// Usage & Limits is over the tabs (`AppModel+UsagePage`). It stays on the
    /// panel through a close and is gone at the next opening.
    var isShowingUsage = false {
        didSet { if isShowingUsage != oldValue { replaceAfterEditing() } }
    }

    /// The search is over the tabs (`NotchSearch`). It stays on the panel
    /// through a close and is gone at the next opening.
    var search: NotchSearch? {
        didSet {
            guard (search == nil) != (oldValue == nil) else { return }
            if search != nil { cancelPendingPointerExitCollapse() }
            replaceAfterEditing()
        }
    }

    /// The panel takes the size of what the editor shows now.
    private func replaceAfterEditing() {
        DispatchQueue.main.async { [weak self] in
            self?.refreshOverlayPlacementIfVisible()
        }
    }

    /// The editor lives in the open notch, so it ends whenever the tab bar
    /// goes: the notch closing, or turning into a notification card, notice
    /// or file-drop target.
    private func endEditingIfBarGone() {
        guard isEditing || search != nil else { return }
        let barGone = notchStatus != .opened
            || notchOpenReason == .notification
            || notchOpenReason == .drag
            || islandSurface == .notice
        guard barGone else { return }
        isEditing = false
        // A close keeps it on the panel until it has shut.
        if notchStatus == .opened { search = nil }
    }
    var isOverlayVisible: Bool { notchStatus != .closed }

    var overlayDisplayOptions: [OverlayDisplayOption] = []
    var overlayPlacementDiagnostics: OverlayPlacementDiagnostics?

    /// Where the choice of display is kept.
    @ObservationIgnored var defaults = UserDefaults.standard

    var overlayDisplaySelectionID = OverlayDisplayOption.automaticID {
        didSet {
            guard overlayDisplaySelectionID != oldValue else {
                return
            }
            persistOverlayDisplayPreference()
            refreshOverlayPlacementIfVisible()
        }
    }

    @ObservationIgnored
    weak var appModel: AppModel?

    @ObservationIgnored
    var onStatusMessage: ((String) -> Void)?

    @ObservationIgnored
    var activeIslandCardSessionAccessor: (() -> AgentSession?)?

    @ObservationIgnored
    var isSoundMutedAccessor: (() -> Bool)?

    /// Next completed session the toast should rotate to when its timer runs
    /// out, or nil to collapse. Supplied by `AppModel`.
    @ObservationIgnored
    var nextUnseenCompletionAccessor: (() -> String?)?

    /// The session waiting longest for a card of its own, if any.
    @ObservationIgnored
    var nextQueuedAttentionAccessor: (() -> String?)?

    /// The user left this session's card without acting on it.
    @ObservationIgnored
    var onNotificationCardLeft: ((String) -> Void)?

    /// The notch has closed: a session still waiting can have it back.
    @ObservationIgnored
    var onNotchClosed: (() -> Void)?

    /// Called whenever a notification surface for a session is put on screen
    /// (first present or rotation), so the model can mark it as seen.
    @ObservationIgnored
    var onNotificationSurfaceShown: ((String) -> Void)?

    @ObservationIgnored
    var ignoresPointerExitAccessor: (() -> Bool)?

    @ObservationIgnored
    var harnessRuntimeMonitor: HarnessRuntimeMonitor?

    @ObservationIgnored
    let overlayPanelController = OverlayPanelController()

    @ObservationIgnored
    private var overlayTransitionGeneration: UInt64 = 0

    @ObservationIgnored
    private var notificationAutoCollapseTask: Task<Void, Never>?

    @ObservationIgnored
    private var pointerExitCollapseTask: Task<Void, Never>?

    /// The notice that hasn't reached the screen yet (`deliverNotice`).
    @ObservationIgnored
    private var undeliveredNoticeID: UUID?

    @ObservationIgnored
    private var noticeExpiryTask: Task<Void, Never>?

    @ObservationIgnored
    private var musicTrackNotificationTask: Task<Void, Never>?

    @ObservationIgnored
    private var screenParametersChangeTask: Task<Void, Never>?

    @ObservationIgnored
    private var fullscreenRefreshTask: Task<Void, Never>?

    @ObservationIgnored
    private var fullscreenPollTask: Task<Void, Never>?

    var hasPendingNotificationAutoCollapse: Bool {
        notificationAutoCollapseTask != nil
    }

    @ObservationIgnored
    private var autoCollapseSurfaceHasBeenEntered = false

    @ObservationIgnored
    private var isPointerInsideIslandSurface = false

    /// Kept for API compatibility; always false now that the window never
    /// resizes and close transitions are pure SwiftUI.
    var isCloseTransitionPending: Bool { false }

    private var activeIslandCardSession: AgentSession? {
        activeIslandCardSessionAccessor?()
    }

    private var isSoundMuted: Bool {
        isSoundMutedAccessor?() ?? false
    }

    private var ignoresPointerExitDuringHarness: Bool {
        ignoresPointerExitAccessor?() ?? false
    }

    private var preferredOverlayScreenID: String? {
        overlayDisplaySelectionID == OverlayDisplayOption.automaticID
            ? nil
            : overlayDisplaySelectionID
    }

    // MARK: - Initialization

    init() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleScreenParametersChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleWorkspaceDisplayChanged),
            name: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleWorkspaceDisplayChanged),
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )
        for (name, selector) in [
            ("com.apple.screenIsLocked", #selector(handleScreenLocked)),
            ("com.apple.screenIsUnlocked", #selector(handleScreenUnlocked)),
        ] {
            DistributedNotificationCenter.default().addObserver(
                self, selector: selector, name: Notification.Name(name), object: nil
            )
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleScreenLocked),
            name: NSWorkspace.sessionDidResignActiveNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleScreenUnlocked),
            name: NSWorkspace.sessionDidBecomeActiveNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleScreensSlept),
            name: NSWorkspace.screensDidSleepNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleScreensWoke),
            name: NSWorkspace.screensDidWakeNotification,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
    }

    private var isScreenLocked = false
    private var areScreensAsleep = false
    @ObservationIgnored private var newYearTask: Task<Void, Never>?
    /// Set until a lock or unlock is heard. The app can start behind the lock
    /// screen (an update or a crash restart overnight), long after the
    /// notification, so until then the session is asked.
    private var asksSessionForLock = !HarnessHeadless.isRunningTests
    /// Test seam: the login session's state.
    @ObservationIgnored var loginSession: () -> [String: Any]? = { CGSessionCopyCurrentDictionary() as? [String: Any] }

    /// Locked, or another user's session is in front.
    nonisolated static func isBehindLockScreen(_ session: [String: Any]?) -> Bool {
        guard let session else { return false }
        return (session["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue == true
            || (session["kCGSSessionOnConsoleKey"] as? NSNumber)?.boolValue == false
    }

    func askSessionForLock() {
        asksSessionForLock = true
        refreshFullscreenState()
    }

    @objc func handleScreenLocked() {
        asksSessionForLock = false
        isScreenLocked = true
        refreshFullscreenState()
    }

    @objc func handleScreenUnlocked() {
        asksSessionForLock = false
        isScreenLocked = false
        checkFullscreenAfterBreak()
    }

    @objc func handleScreensSlept() {
        areScreensAsleep = true
    }

    @objc func handleScreensWoke() {
        areScreensAsleep = false
        checkFullscreenAfterBreak()
    }

    /// The desktops can still be settling right after an unlock or a wake.
    private func checkFullscreenAfterBreak() {
        refreshFullscreenState()
        scheduleDeferredFullscreenRefresh()
        if fullscreenPollTask != nil {
            startFullscreenPolling()
        }
    }

    @objc private func handleScreenParametersChanged() {
        screenParametersChangeTask?.cancel()
        screenParametersChangeTask = Task { @MainActor in
            // Refresh at multiple intervals to handle slow display reconfigurations (e.g. clamshell mode transitions)
            // where safeAreaInsets might be temporarily reported as 0 by macOS.
            for delayMs in [200, 800, 2000] {
                try? await Task.sleep(for: .milliseconds(delayMs))
                guard !Task.isCancelled else { return }
                self.refreshOverlayDisplayConfiguration()
                self.refreshFullscreenState()
            }
        }
    }

    @objc private func handleWorkspaceDisplayChanged() {
        refreshFullscreenState()
        scheduleDeferredFullscreenRefresh()
    }

    private func scheduleDeferredFullscreenRefresh() {
        fullscreenRefreshTask?.cancel()
        fullscreenRefreshTask = Task { @MainActor in
            // The last one is for a slow full-screen animation.
            for delayMs in [150, 500, 1_200, 3_000] {
                try? await Task.sleep(for: .milliseconds(delayMs))
                guard !Task.isCancelled else { return }
                refreshFullscreenState()
            }
        }
    }

    func restoreDisplayPreference() {
        overlayDisplaySelectionID = defaults.string(
            forKey: "overlay.display.preference"
        ) ?? OverlayDisplayOption.automaticID
    }

    /// Backstop for what no notification reports: the keyboard moving between
    /// one app's windows on two displays, and a Mission Control edit dropping
    /// the panel from a desktop. Everything else is an event, so this is slow,
    /// and stops while the screen is locked or off. Quicker while the notch is
    /// hidden: a missed event would leave it gone.
    func startFullscreenPolling() {
        fullscreenPollTask?.cancel()
        fullscreenPollTask = Task { @MainActor [weak self] in
            while let pace = self?.fullscreenPollPace {
                try? await Task.sleep(for: pace.interval, tolerance: pace.tolerance)
                guard !Task.isCancelled else { return }
                self?.refreshFullscreenState()
            }
        }
    }

    struct FullscreenPollPace: Equatable {
        let interval: Duration
        let tolerance: Duration
    }

    /// Nil while nobody can see the notch.
    var fullscreenPollPace: FullscreenPollPace? {
        guard !isScreenLocked, !areScreensAsleep else { return nil }
        return Self.fullscreenPollPace(
            displayCount: NSScreen.screens.count,
            followsKeyboardFocus: preferredOverlayScreenID == nil,
            isHidden: appModel?.isOverlayDisplayFullscreen == true
        )
    }

    nonisolated static func fullscreenPollPace(
        displayCount: Int, followsKeyboardFocus: Bool, isHidden: Bool
    ) -> FullscreenPollPace {
        isHidden || (displayCount > 1 && followsKeyboardFocus)
            ? FullscreenPollPace(interval: .seconds(4), tolerance: .seconds(1))
            : FullscreenPollPace(interval: .seconds(10), tolerance: .seconds(5))
    }

    // MARK: - Overlay transitions

    func toggleOverlay() {
        let wasClosed = notchStatus == .closed
        // Hidden: it would open (or drop a waiting card) where nobody sees it.
        refreshFullscreenState()
        guard appModel?.isOverlayDisplayFullscreen != true else { return }
        if !wasClosed {
            notchClose()
        } else if notchStatus == .closed {
            // Not when looking again already brought a waiting card back.
            notchOpen(reason: .click)
        }
    }

    func notchOpen(reason: NotchOpenReason, surface: IslandSurface = .sessionList()) {
        transitionOverlay(
            to: .opened,
            reason: reason,
            surface: surface,
            interactive: true,
            beforeTransition: { [weak self] in
                self?.cancelPendingPointerExitCollapse()
            },
            afterStateChange: { [weak self] in
                guard let self else { return }
                self.autoCollapseSurfaceHasBeenEntered = false
                self.isPointerInsideIslandSurface = false
                self.updateNotificationAutoCollapse()
            },
            onPlacementResolved: { [weak self] in
                guard let self, let overlayPlacementDiagnostics else { return }
                self.onStatusMessage?("Overlay showing on \(overlayPlacementDiagnostics.targetScreenName) as \(overlayPlacementDiagnostics.modeDescription.lowercased()).")
            }
        )
    }

    /// What the open panel keeps showing while a close morphs. Closing resets
    /// `islandSurface` and `notchOpenReason` at once, which swapped a card for
    /// the tab bar and session list halfway through the shrink.
    private struct ClosingPresentation: Equatable {
        var surface: IslandSurface
        var openReason: NotchOpenReason?
        var contentWidth: CGFloat?
        var notice: AppNotice?
    }

    private var closingPresentation: ClosingPresentation?
    var isClosing: Bool { closingPresentation != nil }
    @ObservationIgnored private var closeMorphGeneration: UInt64 = 0

    /// The surface the open panel draws (the live one, except during a close).
    var presentedSurface: IslandSurface {
        closingPresentation?.surface ?? islandSurface
    }

    var presentedOpenReason: NotchOpenReason? {
        closingPresentation.map(\.openReason) ?? notchOpenReason
    }

    /// The card the open notch is showing by itself, if it isn't the tabs.
    var openCard: NotchClass? {
        guard notchStatus == .opened else { return nil }
        switch islandSurface {
        case let .sessionList(sessionID): return sessionID.map { NotchClass(card: appModel?.state.session(id: $0)?.phase) }
        case .notice, .whatsNew, .newYear: return .result
        }
    }

    /// The notice the open panel draws. A close keeps it on the panel, since
    /// closing is often what clears it.
    var presentedNotice: AppNotice? {
        closingPresentation.map(\.notice) ?? appModel?.notice
    }

    /// The width a close morphs from, when the window has since widened.
    var presentedContentWidth: CGFloat? {
        closingPresentation?.contentWidth
    }

    /// A close is one phase with one end (`CloseMorph.settled`): the panel's
    /// content, its tab and the window all hold until then, so nothing moves
    /// under the morph. Reopening ends it early; a second close changes nothing.
    private func updateCloseMorph(wasOpened: Bool, status: NotchStatus) {
        if status == .opened {
            // However it closed, it opens on its tabs.
            if !wasOpened {
                isShowingUsage = false
                search = nil
            }
            guard closingPresentation != nil else { return }
            closeMorphGeneration &+= 1
            closingPresentation = nil
            overlayPanelController.isHoldingFrameForClose = false
            // A reopen must not land back on Mirror: only a click on the
            // tab turns the camera on.
            leaveMirrorOnClose()
            return
        }
        guard wasOpened else { return }

        closeMorphGeneration &+= 1
        let generation = closeMorphGeneration
        closingPresentation = ClosingPresentation(
            surface: islandSurface,
            openReason: notchOpenReason,
            contentWidth: overlayPanelController.currentContentWidth,
            notice: appModel?.notice
        )
        overlayPanelController.isHoldingFrameForClose = true
        DispatchQueue.main.asyncAfter(deadline: .now() + CloseMorph.settled) { [weak self] in
            guard let self, self.closeMorphGeneration == generation else { return }
            self.closingPresentation = nil
            self.overlayPanelController.isHoldingFrameForClose = false
            self.isShowingUsage = false
            self.search = nil
            self.leaveMirrorOnClose()
            self.refreshOverlayPlacementIfVisible()
            self.deliverNotice()
            self.appModel?.tools.context.alerts.showNext()
            self.deliverWhatsNew()
            self.appModel?.offerDotStudio()
        }
    }

    func notchClose() {
        // Whatever closed it, the card is off screen unanswered.
        if notchOpenReason == .notification, let sessionID = islandSurface.sessionID {
            onNotificationCardLeft?(sessionID)
        }

        transitionOverlay(
            to: .closed,
            reason: nil,
            surface: .sessionList(),
            interactive: false,
            beforeTransition: { [weak self] in
                self?.notificationAutoCollapseTask?.cancel()
                self?.notificationAutoCollapseTask = nil
                self?.cancelPendingPointerExitCollapse()
            },
            afterStateChange: { [weak self] in
                self?.autoCollapseSurfaceHasBeenEntered = false
                self?.isPointerInsideIslandSurface = false
                self?.appModel?.measuredNotificationContentHeight = 0
                self?.appModel?.reconcileCompactMusicView()
            }
        )
        onNotchClosed?()
    }

    /// Coordinates overlay transitions.
    ///
    /// The window stays at a fixed (opened) size at all times.  All visual
    /// transitions — shape morphing, content fade, corner radius — are
    /// driven purely by SwiftUI `.animation()` modifiers reacting to
    /// `notchStatus` changes.  No AppKit animation, no window resize.
    private func transitionOverlay(
        to status: NotchStatus,
        reason: NotchOpenReason?,
        surface: IslandSurface,
        interactive: Bool,
        beforeTransition: (() -> Void)?,
        afterStateChange: (() -> Void)? = nil,
        onPlacementResolved: (() -> Void)? = nil
    ) {
        beforeTransition?()

        overlayTransitionGeneration &+= 1

        // Reset measured notification height when the surface changes so stale
        // measurements from a previous notification don't mis-size the new one.
        if surface != islandSurface {
            appModel?.measuredNotificationContentHeight = 0
        }

        let wasOpened = notchStatus == .opened
        let previousSurfaceSessionID = islandSurface.sessionID
        let leavesNoticeSurface = islandSurface == .notice && surface != .notice
        // An agent's card took the notch from What's New: it comes back,
        // on the same card, once the notch is free again.
        if wasOpened, islandSurface == .whatsNew, surface.sessionID != nil {
            appModel?.whatsNew.requeue()
        }
        updateCloseMorph(wasOpened: wasOpened, status: status)
        islandSurface = surface
        notchOpenReason = reason
        notchStatus = status
        overlayPanelController.setInteractive(interactive)

        // An agent notification belongs to the Agents tab — switch to it so the
        // card is actually shown (and the panel isn't sized for the agents
        // content while the Music tab is still displayed).
        // Opened by hand while no agent needs anything and a track is on:
        // land on the player.
        // (Only on a real closed → open; a click inside an already-open
        // panel re-enters here to make it key and must keep the tab.)
        if let appModel, Self.opensOnMusic(
            isFreshOpen: status == .opened && !wasOpened,
            reason: reason,
            isSessionSurface: surface.sessionID != nil,
            agentsAreIdle: appModel.agentsAreIdle,
            hasMusicPresence: appModel.hasClosedMusicPresence,
            isMusicTabVisible: appModel.isTabVisible(.music)
        ) {
            appModel.islandActiveTab = .music
        }

        if status == .opened, reason == .notification, let sessionID = surface.sessionID {
            appModel?.islandActiveTab = .agents
            onNotificationSurfaceShown?(sessionID)
        }

        if status == .opened, let appModel {
            refreshFullscreenState()
            if appModel.isOverlayDisplayFullscreen {
                overlayPanelController.orderOutPanel()
            } else {
                // A fresh completion toast the user can see: a soft nudge.
                // Rotating through queued toasts doesn't come through here.
                if reason == .notification,
                   let sessionID = surface.sessionID,
                   !wasOpened || previousSurfaceSessionID != sessionID,
                   appModel.state.session(id: sessionID)?.phase == .completed {
                    NotchHaptics.play(.agentFinished)
                }
                updatePlacementDiagnostics(overlayPanelController.show(
                    model: appModel,
                    preferredScreenID: preferredOverlayScreenID
                ))
            }
        }

        afterStateChange?()
        onPlacementResolved?()

        // The surface and open reason just reset: widen the window for the
        // pill now (the height holds until the close settles).
        if wasOpened, status != .opened {
            refreshOverlayPlacement()
        }

        if leavesNoticeSurface || (wasOpened && status != .opened) {
            clearNoticeIfSeen()
        }
        if status == .opened {
            deliverNotice()
        }
    }

    func presentMusicTrackNotification(track: PlayerTrack) {
        guard notchStatus != .opened,
              let appModel,
              appModel.playerManager.isMusicEnabled,
              !track.isEmpty() else {
            return
        }

        guard MusicTrackNotificationOutcome.resolve(
            fromSwipe: appModel.isTrackChangeFromSwipe, musicOwnsPill: appModel.shouldShowCompactMusicView
        ) == .show else { return }

        musicTrackNotificationTask?.cancel()
        ensureOverlayPanel()

        var presentedTrack = track
        let liveTrack = appModel.playerManager.track
        if liveTrack.matchesMetadata(track), liveTrack.nsAlbumArt.size.width > 0 {
            presentedTrack.albumArt = liveTrack.albumArt
            presentedTrack.nsAlbumArt = liveTrack.nsAlbumArt
            presentedTrack.avgAlbumColor = liveTrack.avgAlbumColor
        }
        withAnimation(NotchMotion.steady) {
            appModel.musicNotificationTrack = presentedTrack
        }

        scheduleMusicTrackNotificationDismiss(for: track)
    }

    func reconcileCompactMusicView() {
        guard let appModel else { return }

        if appModel.shouldShowCompactMusicView || appModel.musicNotificationTrack != nil {
            ensureOverlayPanel()
        }
    }

    private func dismissMusicTrackNotification() {
        musicTrackNotificationTask?.cancel()
        withAnimation(.easeInOut(duration: 0.58)) {
            appModel?.musicNotificationTrack = nil
        }
    }

    func scheduleMusicTrackNotificationDismiss(for track: PlayerTrack) {
        musicTrackNotificationTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(Self.musicTrackNotificationDuration))
            } catch {
                return
            }

            // Also while the notch is open: nothing asks again after it closes.
            guard let self, self.appModel?.musicNotificationTrack == track else {
                return
            }

            self.dismissMusicTrackNotification()
        }
    }

    func performBootAnimation() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            // A launch failure already has the notch: it matters more.
            guard let self, let appModel, appModel.notice == nil, !appModel.isOverlayDisplayFullscreen else { return }
            self.notchOpen(reason: .boot, surface: .sessionList())
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard self?.notchOpenReason == .boot else { return }
                self?.notchClose()
            }
        }
    }

    func ensureOverlayPanel() {
        refreshFullscreenState()
        reconcileOverlayVisibility()
    }

    /// Test seam: what the full-screen check answers.
    @ObservationIgnored var fullscreenForTests: Bool?

    func refreshFullscreenState() {
        if asksSessionForLock {
            isScreenLocked = Self.isBehindLockScreen(loginSession())
        }
        guard let appModel else { return }
        // Harness scenarios and unit tests behave the same whatever the user
        // has full-screen on that display (it blanked captures, and failed
        // tests that open the notch while a full-screen app was up).
        // The notch sits above the lock screen's desktop layer
        // (`NotchWindowLayer`), so it hides while locked, like for a
        // fullscreen app: agent sessions must never show there.
        lazy var displays = CGSSpaceQuery.displaySpaces()
        let fullscreen = fullscreenForTests ?? (!appModel.disablesOverlayEventMonitoringDuringHarness
            && !HarnessHeadless.isRunningTests
            && (isScreenLocked || FullscreenDisplayDetection.isOverlayScreenInFullscreen(
                preferredScreenID: preferredOverlayScreenID, displays: displays
            )))
        // Only write when it actually changed — assigning an @Observable
        // property re-notifies SwiftUI every time, even with the same value.
        if appModel.isOverlayDisplayFullscreen != fullscreen {
            appModel.isOverlayDisplayFullscreen = fullscreen
            reconcileOverlayVisibility()
            deliverNotice()
            appModel.tools.context.alerts.showNext()
            // The card that was up when the notch had to hide.
            if !fullscreen, notchStatus == .closed {
                onNotchClosed?()
            }
            deliverWhatsNew()
            appModel.offerDotStudio()
        }
        // Runs on every desktop switch and its deferred re-checks.
        overlayPanelController.keepPanelOffDesktops(displays: displays)
        // Automatic: the pill moves to the display the user went to work on.
        // A close still settling places the panel itself.
        if !fullscreen, notchStatus == .closed, !isClosing,
           overlayPanelController.isMisplaced(preferredScreenID: preferredOverlayScreenID) {
            refreshOverlayPlacement()
        }
    }

    private func reconcileOverlayVisibility() {
        guard let appModel else { return }

        if appModel.isOverlayDisplayFullscreen {
            suppressNotchForFullscreen()
            return
        }

        updatePlacementDiagnostics(overlayPanelController.ensurePanel(
            model: appModel,
            preferredScreenID: preferredOverlayScreenID
        ))
    }

    private func suppressNotchForFullscreen() {
        overlayPanelController.setPanelHiddenForFullscreen(true)
        musicTrackNotificationTask?.cancel()
        if appModel?.musicNotificationTrack != nil {
            appModel?.musicNotificationTrack = nil
        }
        notificationAutoCollapseTask?.cancel()
        notificationAutoCollapseTask = nil

        guard notchStatus != .closed else { return }

        if notchStatus == .opened, islandSurface == .whatsNew {
            appModel?.whatsNew.requeue()
        }
        notchStatus = .closed
        notchOpenReason = nil
        islandSurface = .sessionList()
        overlayPanelController.setInteractive(false)
        appModel?.measuredNotificationContentHeight = 0
        appModel?.reconcileCompactMusicView()
        leaveMirrorOnClose()
    }

    /// Closing on Mirror (by hand, or hidden for a fullscreen app) lands back
    /// on the fallback tab (never Mirror), so the next hover never turns the
    /// camera on by itself.
    private func leaveMirrorOnClose() {
        guard let appModel, appModel.islandActiveTab == .mirror else { return }
        appModel.islandActiveTab = appModel.fallbackTab
    }

    /// A hand-opened notch (a real closed → open, not a session card) lands
    /// on Music while no agent needs anything and a track is on, unless the
    /// user turned Music off.
    nonisolated static func opensOnMusic(
        isFreshOpen: Bool,
        reason: NotchOpenReason?,
        isSessionSurface: Bool,
        agentsAreIdle: Bool,
        hasMusicPresence: Bool,
        isMusicTabVisible: Bool
    ) -> Bool {
        isFreshOpen
            && (reason == .hover || reason == .click)
            && !isSessionSurface
            && agentsAreIdle
            && hasMusicPresence
            && isMusicTabVisible
    }

    // Legacy compatibility
    func showOverlay() { notchOpen(reason: .click, surface: .sessionList()) }
    func hideOverlay() { notchClose() }

    /// Transition from notification mode (single session) to full session list.
    /// - Parameter clearExpansion: If true, clears the actionable session's expansion
    ///   (used for completion notifications which are informational only).
    func expandNotificationToSessionList(clearExpansion: Bool = false) {
        if clearExpansion {
            islandSurface = .sessionList()
        }
        // When not clearing, keep actionableSessionID so approval/question expansion persists
        notchOpenReason = .click
        notificationAutoCollapseTask?.cancel()
        notificationAutoCollapseTask = nil
        deliverNotice()
        refreshOverlayPlacementIfVisible()
    }

    // MARK: - Display configuration

    func refreshOverlayDisplayConfiguration() {
        // A chosen display that is unplugged stays chosen: the panel goes to
        // the main one meanwhile, and back once it returns.
        overlayDisplayOptions = overlayPanelController.availableDisplayOptions()
        refreshOverlayPlacementIfVisible()
        // Drawn again even if the placement is the same: it doesn't hold the
        // width of the display's notch.
        withMutation(keyPath: \.overlayPlacementDiagnostics) {}
    }

    /// The choice to show in Settings: a display that isn't connected can't
    /// be picked out of the list, so the notch is on Automatic until it is.
    var shownDisplaySelectionID: String {
        overlayDisplayOptions.contains { $0.id == overlayDisplaySelectionID }
            ? overlayDisplaySelectionID
            : OverlayDisplayOption.automaticID
    }

    func refreshOverlayPlacement() {
        updatePlacementDiagnostics(overlayPanelController.reposition(
            preferredScreenID: preferredOverlayScreenID
        ))
    }

    /// Only when it changed: the whole island reads this, and it is placed
    /// again on every agent event and track change.
    private func updatePlacementDiagnostics(_ diagnostics: OverlayPlacementDiagnostics?) {
        guard diagnostics != overlayPlacementDiagnostics else { return }
        overlayPlacementDiagnostics = diagnostics
    }

    func refreshOverlayPlacementIfVisible() {
        refreshFullscreenState()
        guard let appModel, !appModel.isOverlayDisplayFullscreen else { return }
        refreshOverlayPlacement()
    }

    // MARK: - Pointer tracking

    /// While true (onboarding's personalize step), the open island stays put:
    /// outside clicks and pointer exits don't collapse it, so appearance
    /// changes can be previewed live on the real notch.
    var keepsIslandOpenForPreview = false

    var hasChatDraft = false {
        didSet { if hasChatDraft { cancelPendingPointerExitCollapse() } }
    }

    var shouldAutoCollapseOnMouseLeave: Bool {
        if hasChatDraft { return false }
        if keepsIslandOpenForPreview {
            return false
        }

        // Editing the notch: a drag may wander past its edge. Searching it:
        // the hand is on the keyboard.
        if isEditing || search != nil {
            return false
        }

        // A menu from the notch (the Mirror camera picker, a context menu)
        // hangs outside it: moving onto its items isn't leaving.
        if NotchMenuTracking.isActive {
            return false
        }

        if ignoresPointerExitDuringHarness {
            return false
        }

        guard notchStatus == .opened else {
            return false
        }

        // What's New is read at the user's pace: only its close button, Done
        // or a click elsewhere puts it away.
        if islandSurface == .whatsNew || isShowingNewYear {
            return false
        }

        // Actionable notification cards (e.g. waiting for approval or answer) must never collapse on mouse leave.
        if islandSurface.isNotificationCard && !islandSurface.autoDismissesWhenPresentedAsNotification(session: activeIslandCardSession) {
            return false
        }

        if notchOpenReason == .hover && !islandSurface.isNotificationCard {
            return true
        }

        // Closing it would throw away the reply being typed in it.
        if overlayPanelController.isEditingText {
            return false
        }

        if appModel?.shouldAutoHideIsland == true {
            return true
        }

        return notchOpenReason == .notification
            && islandSurface.autoDismissesWhenPresentedAsNotification(session: activeIslandCardSession)
    }

    var autoCollapseOnMouseLeaveRequiresPriorSurfaceEntry: Bool {
        guard notchOpenReason == .notification else { return false }
        // If the session was removed from state (e.g. by process monitoring),
        // default to requiring prior surface entry — prevents the notification
        // from closing immediately on pointer exit before the user sees it.
        guard let session = activeIslandCardSession else { return true }
        return islandSurface.autoDismissesWhenPresentedAsNotification(session: session)
    }

    var showsNotificationCard: Bool {
        islandSurface.isNotificationCard
    }

    func notePointerInsideIslandSurface() {
        guard shouldTrackPointerInsideIslandSurface else {
            return
        }

        cancelPendingPointerExitCollapse()
        isPointerInsideIslandSurface = true
        autoCollapseSurfaceHasBeenEntered = true

        if notchOpenReason == .notification {
            notificationAutoCollapseTask?.cancel()
            notificationAutoCollapseTask = nil
        }
    }

    func handlePointerExitedIslandSurface() {
        guard shouldTrackPointerInsideIslandSurface else {
            return
        }

        isPointerInsideIslandSurface = false

        guard shouldAutoCollapseOnMouseLeave else {
            return
        }

        guard !autoCollapseOnMouseLeaveRequiresPriorSurfaceEntry
                || autoCollapseSurfaceHasBeenEntered else {
            return
        }

        if notchOpenReason == .notification {
            leaveNotificationCard()
        } else {
            schedulePointerExitCollapse()
        }
    }

    private func schedulePointerExitCollapse() {
        // Outside moves arrive every 50 ms. The grace period starts on exit,
        // not when the pointer eventually stops moving.
        guard pointerExitCollapseTask == nil else { return }
        let expectedOpenReason = notchOpenReason
        let expectedSurface = islandSurface
        pointerExitCollapseTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: Self.pointerExitCollapseDelay)
            } catch {
                return
            }

            guard let self, !Task.isCancelled else { return }
            self.pointerExitCollapseTask = nil
            guard self.notchOpenReason == expectedOpenReason,
                  self.islandSurface == expectedSurface,
                  !self.isPointerInsideIslandSurface,
                  self.shouldAutoCollapseOnMouseLeave else { return }
            self.notchClose()
        }
    }

    private func cancelPendingPointerExitCollapse() {
        pointerExitCollapseTask?.cancel()
        pointerExitCollapseTask = nil
    }

    // MARK: - Notices

    /// `AppModel.notice` changed: put the new one in front of the user. A
    /// failure is most often the answer to something the user just did, and
    /// by then the notch has usually closed, so a banner alone would go
    /// unseen.
    func noticeDidChange() {
        noticeExpiryTask?.cancel()
        noticeExpiryTask = nil
        undeliveredNoticeID = appModel?.notice?.id
        if undeliveredNoticeID != nil { refreshFullscreenState() }
        deliverNotice()
    }

    /// Delivers the waiting notice if the notch is free. Runs again whenever
    /// that can have changed: a close settling, a reopen, leaving full screen.
    private func deliverNotice() {
        guard let appModel, let notice = appModel.notice, notice.id == undeliveredNoticeID else { return }

        let delivery = AppNoticeDelivery.resolve(
            status: notchStatus,
            openReason: notchOpenReason,
            surface: islandSurface,
            isClosing: closingPresentation != nil,
            isFullscreen: appModel.isOverlayDisplayFullscreen
        )
        switch delivery {
        case .wait:
            return
        case .banner:
            undeliveredNoticeID = nil
            if islandSurface == .notice {
                // A new notice over a toast: it gets a toast's full time.
                updateNotificationAutoCollapse()
            } else {
                scheduleNoticeExpiry()
            }
        case .toast:
            undeliveredNoticeID = nil
            // No sound: nothing an agent did, and a beep on every failed
            // click would be its own annoyance.
            notchOpen(reason: .notification, surface: .notice)
        }
    }

    // MARK: - What's New

    /// Puts a queued What's New walkthrough in the notch if it is free (see
    /// `WhatsNewDelivery`). Runs again whenever that can have changed: a
    /// close settling, leaving full screen. Opens passively, like an agent
    /// notification: the user's app keeps the keyboard until the pointer
    /// is on the notch.
    // Swift 6.4.2's optimizer crashes on this function (SimplifyCFG:
    // "cannot get borrow introducers for unknown guaranteed value") in
    // release builds; it runs rarely, so it skips optimization.
    @_optimize(none)
    func deliverWhatsNew() {
        guard let appModel, appModel.whatsNew.isPending else { return }
        let fromLaunch = appModel.whatsNew.isFromLaunch
        guard WhatsNewDelivery.canPresent(
            status: notchStatus,
            surface: islandSurface,
            isClosing: closingPresentation != nil,
            isFullscreen: appModel.isOverlayDisplayFullscreen,
            hasNotice: appModel.notice != nil,
            attentionCount: appModel.liveAttentionCount,
            isTourActive: appModel.tour.isActive,
            isReplay: !fromLaunch
        ) else { return }
        if fromLaunch, let version = appModel.whatsNew.entry?.seenVersion {
            appModel.whatsNewStore.markSeen(version)
        }
        appModel.whatsNew.didPresent()
        notchOpen(reason: .notification, surface: .whatsNew)
    }

    var isShowingNewYear: Bool {
        if notchStatus == .opened, case .newYear = islandSurface { return true }
        return false
    }

    /// False when the notch isn't free or nobody could see it. An open one is
    /// taken too, unless something is being asked, moved or written there.
    func presentNewYear(_ year: Int) -> Bool {
        guard let appModel, !isScreenLocked, !areScreensAsleep, !hasChatDraft, !overlayPanelController.isEditingText,
              notchOpenReason != .drag, !appModel.isEditingNotch,
              WhatsNewDelivery.canPresent(
                  status: notchStatus, surface: islandSurface, isClosing: closingPresentation != nil,
                  isFullscreen: appModel.isOverlayDisplayFullscreen, hasNotice: appModel.notice != nil,
                  attentionCount: appModel.liveAttentionCount, isTourActive: appModel.tour.isActive, isReplay: true
              ) else { return false }
        notchOpen(reason: .notification, surface: .newYear(year))
        newYearTask?.cancel()
        newYearTask = Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(NewYearCelebrationView.length))) != nil else { return }
            self?.closeNewYear()
        }
        return true
    }

    func closeNewYear() {
        guard isShowingNewYear else { return }
        notchClose()
    }

    /// Closes the toast before the notice goes, so it stays on the panel
    /// through the morph (`presentedNotice`).
    func closeNoticeSurface() {
        guard notchStatus == .opened, islandSurface == .notice else { return }
        notchClose()
    }

    private func clearNoticeIfSeen() {
        guard let notice = appModel?.notice, notice.clearsOnceSeen, undeliveredNoticeID == nil else { return }
        appModel?.dismissNotice()
    }

    private func scheduleNoticeExpiry() {
        noticeExpiryTask?.cancel()
        noticeExpiryTask = nil
        guard let notice = appModel?.notice, notice.clearsOnceSeen else { return }

        let delay = noticeDisplayDuration
        noticeExpiryTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(delay))
            } catch {
                return
            }

            guard let self, !Task.isCancelled, self.appModel?.notice?.id == notice.id else { return }
            // Still being read: the same rule as a toast's timer.
            if self.shouldDeferTimedNotificationAutoCollapse {
                self.scheduleNoticeExpiry()
            } else {
                self.appModel?.dismissNotice()
            }
        }
    }

    // MARK: - Notification surfaces

    func presentNotificationSurface(_ surface: IslandSurface) {
        guard surface.isNotificationCard else {
            return
        }

        guard !shouldPreserveCurrentNotificationSurface(against: surface) else {
            return
        }

        // Already showing this exact card as a notification: its content may
        // have changed (approval → completed), so discard the stale measured
        // height, but don't replay the sound or restart the open animation.
        guard !isAlreadyPresentingNotificationSurface(surface) else {
            appModel?.measuredNotificationContentHeight = 0
            return
        }

        appModel?.measuredNotificationContentHeight = 0
        NotificationSoundService.playNotification(isMuted: isSoundMuted)
        notchOpen(reason: .notification, surface: surface)
    }

    private func isAlreadyPresentingNotificationSurface(_ surface: IslandSurface) -> Bool {
        notchStatus == .opened
            && notchOpenReason == .notification
            && islandSurface == surface
    }

    func shouldPreserveCurrentNotificationSurface(against candidate: IslandSurface) -> Bool {
        // Mid-message, an agent that's done waits in the list. One that needs
        // the user comes up, and the draft is kept.
        if hasChatDraft, notchStatus == .opened, let id = candidate.sessionID,
           appModel?.state.session(id: id)?.phase == .completed {
            return true
        }
        // A notice never holds an agent's card back, even under the pointer.
        guard candidate.isNotificationCard,
              notchStatus == .opened,
              notchOpenReason == .notification,
              islandSurface.sessionID != nil,
              islandSurface != candidate else {
            return false
        }

        // An agent is blocked on this card: what comes next waits its turn
        // (see `AppModel.nextQueuedAttentionSessionID`).
        if activeIslandCardSession?.hasPendingRequest == true {
            return true
        }

        return isPointerInsideCurrentNotificationCard || overlayPanelController.isEditingText
    }

    func reconcileIslandSurfaceAfterStateChange() {
        guard islandSurface.isNotificationCard else {
            return
        }

        let session = activeIslandCardSession
        guard islandSurface.matchesCurrentState(of: session) else {
            if notchOpenReason == .notification {
                closeNotificationCardOrAdvance(thenCompletions: true)
            } else {
                islandSurface = .sessionList()
            }
            return
        }

        // Keep a countdown that is already running: this fires for EVERY
        // agent event, so restarting it here let any busy session pin the
        // toast open indefinitely.
        guard notificationAutoCollapseTask == nil else { return }
        updateNotificationAutoCollapse()
    }

    func dismissNotificationSurfaceIfPresent(for sessionID: String) {
        guard islandSurface.sessionID == sessionID,
              notchOpenReason == .notification else {
            return
        }

        closeNotificationCardOrAdvance(thenCompletions: true)
    }

    /// Esc on a notification card: collapse it without acting on it (a
    /// pending approval or question stays pending in the session list).
    func dismissNotificationCard() {
        guard notchStatus == .opened,
              notchOpenReason == .notification else {
            return
        }

        leaveNotificationCard()
    }

    /// The user walked away from the card without answering it.
    private func leaveNotificationCard() {
        if let sessionID = islandSurface.sessionID {
            onNotificationCardLeft?(sessionID)
        }
        closeNotificationCardOrAdvance()
    }

    /// A card is done: the next blocked session takes its place in the open
    /// notch, so the notch only closes when nobody is waiting. A card that
    /// was answered also lets through the completions it held back; leaving
    /// one (Esc, the pointer) means the user wants the notch out of the way.
    private func closeNotificationCardOrAdvance(thenCompletions: Bool = false) {
        let current = islandSurface.sessionID
        if let next = nextQueuedAttentionAccessor?(), next != current {
            rotateNotificationSurface(to: next)
        } else if thenCompletions, let next = nextUnseenCompletionAccessor?(), next != current {
            rotateNotificationSurface(to: next)
        } else {
            notchClose()
        }
    }

    func dismissOverlayForJump() {
        guard isOverlayVisible else {
            return
        }

        notchClose()
    }

    private func updateNotificationAutoCollapse() {
        notificationAutoCollapseTask?.cancel()
        notificationAutoCollapseTask = nil

        guard notchStatus == .opened,
              notchOpenReason == .notification,
              islandSurface.autoDismissesWhenPresentedAsNotification(session: activeIslandCardSession) else {
            return
        }

        if overlayPanelController.isPointInExpandedArea(NSEvent.mouseLocation) {
            notePointerInsideIslandSurface()
            return
        }

        let delay = islandSurface == .notice ? noticeDisplayDuration : notificationSurfaceAutoCollapseDelay
        notificationAutoCollapseTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(delay))
            } catch {
                // Task was cancelled (e.g. a new event reset the timer).
                // Do NOT proceed — the replacement task owns the new timer.
                return
            }

            guard let self, !Task.isCancelled else { return }
            // Done counting down: a later state change may arm a fresh one.
            self.notificationAutoCollapseTask = nil

            guard self.notchStatus == .opened,
                  self.notchOpenReason == .notification,
                  self.islandSurface.autoDismissesWhenPresentedAsNotification(session: self.activeIslandCardSession) else {
                return
            }

            guard !self.shouldDeferTimedNotificationAutoCollapse else {
                return
            }

            // Rotate through the completions that piled up while this toast
            // was showing before letting the notch close. A blocked agent
            // goes ahead of them.
            if self.nextQueuedAttentionAccessor?() == nil,
               let nextSessionID = self.nextUnseenCompletionAccessor?(),
               nextSessionID != self.islandSurface.sessionID {
                self.rotateNotificationSurface(to: nextSessionID)
                return
            }

            self.closeNotificationCardOrAdvance()
        }
    }

    /// Swaps the session shown by the current notification surface without
    /// re-opening, re-sounding, or resetting the pointer bookkeeping.
    func rotateNotificationSurface(to sessionID: String) {
        guard notchStatus == .opened,
              notchOpenReason == .notification,
              islandSurface.isNotificationCard,
              islandSurface.sessionID != sessionID else {
            return
        }

        appModel?.measuredNotificationContentHeight = 0
        let leavesNoticeSurface = islandSurface == .notice
        islandSurface = .sessionList(actionableSessionID: sessionID)
        onNotificationSurfaceShown?(sessionID)
        refreshOverlayPlacementIfVisible()
        updateNotificationAutoCollapse()
        if leavesNoticeSurface {
            clearNoticeIfSeen()
        }
    }

    var shouldDeferTimedNotificationAutoCollapse: Bool {
        isPointerInsideIslandSurface
            || overlayPanelController.isPointInExpandedArea(NSEvent.mouseLocation)
    }

    private var shouldTrackPointerInsideIslandSurface: Bool {
        shouldAutoCollapseOnMouseLeave
            || (notchStatus == .opened && notchOpenReason == .notification && islandSurface.isNotificationCard)
    }

    private var isPointerInsideCurrentNotificationCard: Bool {
        isPointerInsideIslandSurface
            || overlayPanelController.isPointInExpandedArea(NSEvent.mouseLocation)
    }

    // MARK: - Debug snapshots (overlay portion)

    func applyOverlayState(from snapshot: IslandDebugSnapshot, presentOverlay: Bool, autoCollapseNotificationCards: Bool) {
        notificationAutoCollapseTask?.cancel()
        notificationAutoCollapseTask = nil
        autoCollapseSurfaceHasBeenEntered = false
        isPointerInsideIslandSurface = false

        islandSurface = snapshot.islandSurface
        notchStatus = snapshot.notchStatus
        notchOpenReason = snapshot.notchOpenReason

        if autoCollapseNotificationCards {
            updateNotificationAutoCollapse()
        }

        guard presentOverlay, let appModel else {
            return
        }

        // Immediate interactivity update.
        let interactive = snapshot.notchStatus == .opened
        overlayPanelController.setInteractive(interactive)

        // Defer AppKit panel animation to the next run-loop iteration.
        overlayTransitionGeneration &+= 1
        let capturedGeneration = overlayTransitionGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self, self.overlayTransitionGeneration == capturedGeneration else { return }
            switch snapshot.notchStatus {
            case .opened:
                self.overlayPlacementDiagnostics = self.overlayPanelController.show(
                    model: appModel,
                    preferredScreenID: self.preferredOverlayScreenID
                )
            case .closed:
                self.refreshOverlayPlacement()
            }
            self.harnessRuntimeMonitor?.recordMilestone("overlayPresented", message: snapshot.title)
        }
    }

    // MARK: - Persistence

    private func persistOverlayDisplayPreference() {
        if overlayDisplaySelectionID == OverlayDisplayOption.automaticID {
            defaults.removeObject(forKey: "overlay.display.preference")
        } else {
            defaults.set(overlayDisplaySelectionID, forKey: "overlay.display.preference")
        }
    }
}

/// Whether one of NotchTune's menus is open. Observed once, app-wide.
@MainActor
enum NotchMenuTracking {
    private(set) static var isActive = false
    private static var observers: [NSObjectProtocol] = []

    static func startObserving() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { isActive = true }
            },
            center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { isActive = false }
            },
        ]
    }
}
