import AppKit
import Foundation
import Observation
import Testing
@testable import NotchTuneApp
import NotchTuneCore

@MainActor
@Suite(.serialized)
struct OverlayUICoordinatorTests {
    init() {
        UserDefaults.standard.set(true, forKey: "overlay.sound.muted")
        UserDefaults.standard.removeObject(forKey: "app.suppressFrontmostNotifications")
    }

    private func makeModel() -> AppModel {
        let model = AppModel(
            terminalJumpAction: { _ in throw CancellationError() },
            isNotificationSessionAlreadyFrontmost: { _ in false },
            frontmostBundleIdentifierProvider: { nil }
        )
        model.disablesOverlayEventMonitoringDuringHarness = true
        model.isSoundMuted = true
        model.notchStatus = .closed
        model.notchOpenReason = nil
        return model
    }

    private func settle(until condition: @MainActor () -> Bool) async throws {
        _ = await becomesTrue(condition)
    }

    // MARK: - Full-screen backstop

    @Test
    func theFullscreenBackstopRestsWhileNobodyCanSeeTheNotch() {
        let overlay = OverlayUICoordinator()
        #expect(overlay.fullscreenPollPace != nil)

        overlay.handleScreenLocked()
        #expect(overlay.fullscreenPollPace == nil)
        overlay.handleScreensSlept()
        overlay.handleScreenUnlocked()
        #expect(overlay.fullscreenPollPace == nil)
        overlay.handleScreensWoke()
        #expect(overlay.fullscreenPollPace != nil)
    }

    /// The lock's notification went out before the app was there to hear it.
    @Test
    func startingBehindTheLockScreenCountsAsLocked() {
        let overlay = OverlayUICoordinator()
        overlay.loginSession = { ["CGSSessionScreenIsLocked": 1, "kCGSSessionOnConsoleKey": 1] }
        overlay.askSessionForLock()
        #expect(overlay.fullscreenPollPace == nil)

        // Even if the unlock isn't heard, the next look finds it.
        overlay.loginSession = { ["kCGSSessionOnConsoleKey": 1] }
        overlay.refreshFullscreenState()
        #expect(overlay.fullscreenPollPace != nil)

        // Once a lock is heard, that's what counts.
        overlay.handleScreenLocked()
        overlay.refreshFullscreenState()
        #expect(overlay.fullscreenPollPace == nil)
        overlay.handleScreenUnlocked()
        #expect(overlay.fullscreenPollPace != nil)
    }

    @Test
    func onlyALockOrAnotherUserInFrontHidesTheNotchAtLaunch() {
        #expect(OverlayUICoordinator.isBehindLockScreen(["CGSSessionScreenIsLocked": true]))
        #expect(OverlayUICoordinator.isBehindLockScreen(["kCGSSessionOnConsoleKey": false]))
        #expect(!OverlayUICoordinator.isBehindLockScreen(["kCGSSessionOnConsoleKey": true]))
        #expect(!OverlayUICoordinator.isBehindLockScreen([:]))
        #expect(!OverlayUICoordinator.isBehindLockScreen(nil))
    }

    @Test
    func theBackstopIsQuickerOnlyWhereTheKeyboardCanChangeDisplaysUnseen() {
        let one = OverlayUICoordinator.fullscreenPollPace(displayCount: 1, followsKeyboardFocus: true, isHidden: false)
        let chosen = OverlayUICoordinator.fullscreenPollPace(displayCount: 3, followsKeyboardFocus: false, isHidden: false)
        let automatic = OverlayUICoordinator.fullscreenPollPace(displayCount: 2, followsKeyboardFocus: true, isHidden: false)
        let hidden = OverlayUICoordinator.fullscreenPollPace(displayCount: 1, followsKeyboardFocus: true, isHidden: true)
        #expect(one == chosen)
        #expect(hidden == automatic)
        #expect(one.interval >= .seconds(10))
        #expect(automatic.interval < one.interval)
        #expect(one.tolerance > .zero && automatic.tolerance > .zero)
    }

    // MARK: - Hidden for full screen

    @Test
    func aCardTheNotchHidForAFullScreenAppComesBackAfterIt() async throws {
        let model = makeModel()
        model.applyTrackedEvent(
            .sessionStarted(SessionStarted(
                sessionID: "a", title: "a", tool: .codex, origin: .live, summary: "Started", timestamp: Date(),
                jumpTarget: JumpTarget(terminalApp: "Ghostty", workspaceName: "a", paneTitle: "a", workingDirectory: "/tmp/a")
            )),
            updateLastActionMessage: false, ingress: .bridge
        )
        model.applyTrackedEvent(
            .permissionRequested(PermissionRequested(
                sessionID: "a",
                request: PermissionRequest(title: "Bash", summary: "ls", affectedPath: "/tmp", toolName: "Bash"),
                timestamp: Date()
            )),
            updateLastActionMessage: false, ingress: .bridge
        )
        try await settle { model.islandSurface.sessionID == "a" }
        #expect(model.notchStatus == .opened)

        model.overlay.fullscreenForTests = true
        model.overlay.refreshFullscreenState()
        #expect(model.notchStatus == .closed)

        model.overlay.fullscreenForTests = false
        model.overlay.refreshFullscreenState()
        try await settle { model.notchStatus == .opened }
        #expect(model.notchStatus == .opened)
        #expect(model.islandSurface.sessionID == "a")

        // The same when the shortcut is what finds the full-screen app gone.
        model.suppressFrontmostNotifications = false
        defer { UserDefaults.standard.removeObject(forKey: "app.suppressFrontmostNotifications") }
        model.overlay.fullscreenForTests = true
        model.overlay.refreshFullscreenState()
        #expect(model.notchStatus == .closed)
        model.overlay.fullscreenForTests = false
        model.toggleOverlay()
        #expect(model.notchStatus == .opened)
        #expect(model.islandSurface.sessionID == "a")
        model.notchClose()
    }

    /// A search left open came back with the notch, and kept it open.
    @Test
    func aFullScreenAppTakesTheSearchWithTheNotch() {
        let model = makeModel()
        model.notchOpen(reason: .click, surface: .sessionList())
        model.toggleNotchSearch()
        #expect(model.overlay.search != nil)
        model.overlay.fullscreenForTests = true
        model.overlay.refreshFullscreenState()
        #expect(model.notchStatus == .closed)
        model.overlay.fullscreenForTests = false
        model.overlay.refreshFullscreenState()
        model.notchOpen(reason: .hover, surface: .sessionList())
        #expect(model.overlay.search == nil && model.shouldAutoCollapseOnMouseLeave)
        model.notchClose()
    }

    /// Its time was up while the notch was open, or it was hidden for a
    /// full-screen app: the old track then stayed on the pill.
    @Test
    func aNewTracksNoticeEndsWhateverTheNotchIsDoing() async throws {
        let model = makeModel()
        let track = PlayerTrack(title: "Song", artist: "Artist", album: "Album")
        model.musicNotificationTrack = track
        model.overlay.scheduleMusicTrackNotificationDismiss(for: track)
        model.notchOpen(reason: .click, surface: .sessionList())
        #expect(model.musicNotificationTrack == track)
        #expect(await becomesTrue { model.musicNotificationTrack == nil })
        #expect(model.notchStatus == .opened)
        model.notchClose()

        model.musicNotificationTrack = track
        model.overlay.scheduleMusicTrackNotificationDismiss(for: track)
        model.overlay.fullscreenForTests = true
        model.overlay.refreshFullscreenState()
        #expect(model.musicNotificationTrack == nil)
    }

    /// Auto-hide closed the notch on a reply still being typed once nothing
    /// else was going on.
    @Test
    func autoHideLeavesTheNotchOpenWhileTheUserTypes() async throws {
        let model = makeModel()
        let profile = model.activeAppearanceProfile
        let saved = model.appearancePreferences(for: profile).autoHideWhenInactive
        model.updateAppearancePreferences(for: profile) { $0.autoHideWhenInactive = true }
        defer { model.updateAppearancePreferences(for: profile) { $0.autoHideWhenInactive = saved } }

        let before = Set(NSApplication.shared.windows.map(ObjectIdentifier.init))
        model.notchOpen(reason: .click, surface: .sessionList())
        let panel = try #require(NSApplication.shared.windows.first {
            !before.contains(ObjectIdentifier($0)) && $0.contentView is NotchHostingView<IslandPanelView>
        })
        #expect(model.shouldAutoHideIsland)
        #expect(model.shouldAutoCollapseOnMouseLeave)

        let field = NSTextView(frame: NSRect(x: 0, y: 0, width: 50, height: 20))
        panel.contentView?.addSubview(field)
        panel.makeFirstResponder(field)
        #expect(!model.shouldAutoCollapseOnMouseLeave)

        panel.makeFirstResponder(nil)
        #expect(model.shouldAutoCollapseOnMouseLeave)
        field.removeFromSuperview()
        model.notchClose()
    }

    @Test
    func theShortcutLeavesAHiddenNotchClosed() {
        let model = makeModel()
        model.overlay.fullscreenForTests = true
        model.overlay.refreshFullscreenState()
        model.toggleOverlay()
        #expect(model.notchStatus == .closed)

        model.overlay.fullscreenForTests = false
        model.overlay.refreshFullscreenState()
        model.toggleOverlay()
        #expect(model.notchStatus == .opened)
        model.notchClose()
    }

    /// Agent events no longer look for full screen themselves, so what opens
    /// the notch can't go by what was last seen.
    @Test
    func theShortcutAndANoticeLookAgainBeforeTreatingTheNotchAsHidden() {
        let model = makeModel()
        model.overlay.fullscreenForTests = false
        model.isOverlayDisplayFullscreen = true
        model.toggleOverlay()
        #expect(model.notchStatus == .opened)
        model.notchClose()

        let other = makeModel()
        other.overlay.fullscreenForTests = false
        other.isOverlayDisplayFullscreen = true
        other.post(AppNotice(message: "Couldn't jump."))
        #expect(other.notchStatus == .opened)
        #expect(other.islandSurface == .notice)
        other.notchClose()
    }

    @Test
    func aClickOnACardLeavesItACard() async throws {
        let model = makeModel()
        let before = Set(NSApplication.shared.windows.map(ObjectIdentifier.init))
        model.applyTrackedEvent(
            .sessionStarted(SessionStarted(
                sessionID: "a", title: "a", tool: .codex, origin: .live, summary: "Started", timestamp: Date()
            )),
            updateLastActionMessage: false, ingress: .bridge
        )
        model.applyTrackedEvent(
            .permissionRequested(PermissionRequested(
                sessionID: "a",
                request: PermissionRequest(title: "Bash", summary: "ls", affectedPath: "/tmp", toolName: "Bash"),
                timestamp: Date()
            )),
            updateLastActionMessage: false, ingress: .bridge
        )
        try await settle { model.islandSurface.sessionID == "a" }
        let panel = try #require(NSApplication.shared.windows.first {
            !before.contains(ObjectIdentifier($0)) && $0.contentView is NotchHostingView<IslandPanelView>
        })
        let point = NSPoint(x: panel.frame.midX, y: panel.frame.midY)
        let controller = model.overlay.overlayPanelController
        #expect(controller.isPointInExpandedArea(point))
        controller.handleMouseDown(point, inOwnWindow: nil)
        #expect(model.notchOpenReason == .notification)
        #expect(model.islandSurface.sessionID == "a")
        model.notchClose()
    }

    @Test
    func twoQuestionsWithTheSameTextCanBeAnswered() {
        let twice = [
            QuestionPromptItem(question: "Which one?", header: "A", options: [QuestionOption(label: "x")]),
            QuestionPromptItem(question: "Which one?", header: "B", options: [QuestionOption(label: "x")]),
        ]
        #expect(StructuredQuestionPromptView.answerMap(for: twice) { _ in ["x"] } == ["Which one?": "x"])
        #expect(StructuredQuestionPromptView.answerMap(for: twice) { _ in [] }.isEmpty)
    }

    // MARK: - Closed-pill motion

    @Test
    func thePillsBarsMoveOnlyWhileMusicPlays() {
        let bars = MusicWaveformBarsView(frame: NSRect(x: 0, y: 0, width: 20, height: 14))
        bars.configure(isPlaying: false, color: .white)
        #expect(bars.wavingBarCount == 0)
        bars.configure(isPlaying: true, color: .white)
        #expect(bars.wavingBarCount == 4)
        bars.configure(isPlaying: true, color: .red)
        #expect(bars.wavingBarCount == 4)
        bars.configure(isPlaying: false, color: .red)
        #expect(bars.wavingBarCount == 0)

        #expect(PulsingTileView(frame: .zero).isPulsing)
    }

    // MARK: - Displays

    @Test
    func anUnpluggedDisplayStaysTheUsersChoice() {
        let key = "overlay.display.preference"
        let saved = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(saved, forKey: key) }

        let overlay = OverlayUICoordinator()
        overlay.overlayDisplaySelectionID = "display-4000000001"
        overlay.refreshOverlayDisplayConfiguration()
        #expect(overlay.overlayDisplaySelectionID == "display-4000000001")
        #expect(UserDefaults.standard.string(forKey: key) == "display-4000000001")
        // Settings has no tile for it, so Automatic is what shows.
        #expect(overlay.shownDisplaySelectionID == OverlayDisplayOption.automaticID)

        overlay.overlayDisplayOptions.append(OverlayDisplayOption(id: "display-4000000001", title: "Studio Display", subtitle: ""))
        #expect(overlay.shownDisplaySelectionID == "display-4000000001")
    }

    @Test
    func placingTheNotchWhereItIsDoesNotRedrawIt() throws {
        try #require(!NSScreen.screens.isEmpty)
        let model = makeModel()
        model.ensureOverlayPanel()
        #expect(model.overlay.overlayPlacementDiagnostics != nil)

        nonisolated(unsafe) var redraws = 0
        withObservationTracking {
            _ = model.overlay.overlayPlacementDiagnostics
        } onChange: {
            redraws += 1
        }
        model.overlay.refreshOverlayPlacementIfVisible()
        model.ensureOverlayPanel()
        #expect(redraws == 0)
    }
}
