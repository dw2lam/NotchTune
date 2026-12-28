import AppKit
import Foundation
import Observation
import NotchTuneCore
import SwiftUI

extension Notification.Name {
    /// `object` = the page to show (`SettingsTab.route`). Only a Settings
    /// window that exists hears it: use `AppModel.showSettings(at:)`.
    static let notchTuneSelectSettingsTab = Notification.Name("notchTuneSelectSettingsTab")
    /// Harness: `object` = an onboarding step index to jump to.
    static let notchTuneSelectOnboardingStep = Notification.Name("notchTuneSelectOnboardingStep")
    /// Harness-only: flips the Music tab between its controls and library.
    static let notchTuneHarnessToggleMusicLibrary = Notification.Name("notchTuneHarnessToggleMusicLibrary")
}

@MainActor
@Observable
final class AppModel {
    private static let soundMutedDefaultsKey = "overlay.sound.muted"
    private static let showDockIconDefaultsKey = "app.showDockIcon"
    private static let hapticFeedbackEnabledDefaultsKey = "app.hapticFeedbackEnabled"
    private static let hapticFeelsDefaultsKey = "app.hapticFeels"
    private static let islandTabOrderDefaultsKey = "island.tabOrder"
    /// Since Reminders joined Myspace; the list before that is read once
    /// through `IslandTab.hidden(legacyStored:)` until this one is saved.
    private static let islandHiddenTabsDefaultsKey = "island.hiddenTabs.v2"
    private static let legacyIslandHiddenTabsDefaultsKey = "island.hiddenTabs"
    /// The opt-in tabs that were turned on (`IslandTab.optIn`).
    private static let islandAddedTabsDefaultsKey = "island.addedTabs"
    private static let islandTabBarLayoutDefaultsKey = "island.tabBarLayout"
    private static let islandRightSlotDefaultsKey = "appearance.island.v6.rightSlot"
    private static let islandCenterLabelDefaultsKey = "appearance.island.v6.centerLabel"
    private static let showCodexUsageDefaultsKey = "app.showCodexUsage"
    private static let completionReplyEnabledDefaultsKey = "feature.completionReply.enabled"
    private static let suppressFrontmostNotificationsDefaultsKey = "app.suppressFrontmostNotifications"
    private static let hideOnSmallDisplaysDefaultsKey = "display.hideOnSmallDisplays"
    private static let legacyIslandSessionStateIndicatorDefaultsKey = "appearance.island.v8.stateIndicator"
    private static let legacyIslandSessionGroupDefaultsKey = "appearance.island.v8.sessionGroup"
    private static let legacyIslandSessionSortDefaultsKey = "appearance.island.v8.sessionSort"
    private static let legacyCompletedStaleThresholdDefaultsKey = "appearance.island.v8.completedStaleThreshold"
    private static let appearanceProfileSettingsDefaultsKey = "appearance.island.v8.settingsProfile"
    private static let appearanceSyncDefaultsKey = "appearance.island.v8.sync"
    private static let nudgeEnabledKey = "feature.nudge.enabled"
    private static let nudgeThresholdKey = "feature.nudge.threshold"

    private static let syntheticClaudeSessionPrefix = "claude-process:"
    private static let jumpOverlayDismissLeadTime: Duration = .milliseconds(20)
    private static let agentsGridObservedSequenceLimit = 512
    private static let hoverOpenModeDefaultsKey = "app.hoverOpenMode"

    let lang = LanguageManager.shared

    var state = SessionState() {
        didSet {
            _cachedSessionBuckets = nil
            if !hiddenIdleIDs.isEmpty {
                hiddenIdleIDs.formIntersection(state.sessions.lazy.filter { $0.phase == .completed }.map(\.id))
            }
            pruneAgentsGridObservationTicketsIfNeeded()
            bridgeServer.updateStateSnapshot(state)
        }
    }
    @ObservationIgnored private var _cachedSessionBuckets: (primary: [AgentSession], overflow: [AgentSession])?

    /// Monotonic ticket assigned the first time a session ID shows up in the
    /// closed-island's right-slot surfaced set. Drives the grid's display
    /// order: newly-surfaced sessions always land at the end, and a session
    /// that briefly leaves (e.g. attachment flip) keeps its old slot when it
    /// returns. Persists for the process lifetime; session IDs are UUIDs so
    /// accumulation over time is bounded in practice.
    @ObservationIgnored private var _agentsGridObservedSequence: [String: Int] = [:]
    @ObservationIgnored private var _agentsGridNextTicket: Int = 0
    var selectedSessionID: String?
    var islandActiveTab: IslandTab = .agents {
        didSet {
            // A tab the user turned off is never shown, whoever asks for it.
            if !isTabVisible(islandActiveTab) {
                islandActiveTab = fallbackTab
            }
            if islandActiveTab != oldValue {
                overlay.isShowingUsage = false
                overlay.search = nil
                DispatchQueue.main.async { [weak self] in
                    self?.refreshOverlayPlacementIfVisible()
                }
            }
        }
    }
    let hooks = HookInstallationCoordinator()
    let overlay = OverlayUICoordinator()
    let tour = OnboardingTourController()
    /// The notch's What's New walkthrough after an update (`AppModel+WhatsNew`).
    let whatsNew = WhatsNewController()
    @ObservationIgnored var whatsNewStore = WhatsNewStore(defaults: .standard)
    @ObservationIgnored var newYearTask: Task<Void, Never>?
    let discovery = SessionDiscoveryCoordinator()
    let monitoring = ProcessMonitoringCoordinator()
    let codexAppServer = CodexAppServerCoordinator()
    let playerManager = MusicPlayerManager()
    let mirror = MirrorCamera()
    /// The System tab's live metrics; samples only while that tab is open.
    var systemMetrics = SystemMetricsSampler()
    /// Which Vitals widgets show, in what order (`AppModel+VitalsArrangement`).
    var vitalsLayout = VitalsLayoutStore(defaults: .standard)
    /// Fan control through the privileged helper. Idle in Automatic.
    let fans = FanController.live(
        bundleID: Bundle.main.bundleIdentifier ?? "app.notchtune.dev",
        prompt: "NotchTune wants to install its fan helper so it can set your Mac's fan speeds."
    )
    /// The Gadgets tab: AirPods and other Bluetooth devices (reads only while
    /// the tab shows), plus Better mic audio (off unless turned on).
    /// Replaceable in tests only, before anything reads it.
    var gadgets = GadgetsFeature()
    /// The optional features (`ToolFeatureID`). Inert until launch.
    /// Replaceable in tests only, before anything reads it.
    var tools = ToolHost(defaults: .standard)
    /// DotStudio, controlled from its tab while that's on. Inert until
    /// launch. Replaceable in tests only, before anything reads it.
    var dotStudio = DotStudioLink()
    var dotStudioInvitation = DotStudioInvitation(defaults: .standard)
    @ObservationIgnored var dotStudioPauseKey = DotStudioPauseKey(defaults: .standard)
    /// The popup about DotStudio was up since launch.
    @ObservationIgnored var hasOfferedDotStudio = false
    /// Meeting heads-ups and quiet-during-meetings (opt-in, read-only).
    let calendar = CalendarHeadsUpService.makeDefault()
    let updateChecker = UpdateChecker()

    var notchStatus: NotchStatus {
        get { overlay.notchStatus }
        set { overlay.notchStatus = newValue }
    }
    var notchOpenReason: NotchOpenReason? {
        get { overlay.notchOpenReason }
        set { overlay.notchOpenReason = newValue }
    }
    var islandSurface: IslandSurface {
        get { overlay.islandSurface }
        set { overlay.islandSurface = newValue }
    }
    var isOverlayVisible: Bool { overlay.isOverlayVisible }
    var isOverlayCloseTransitionPending: Bool { overlay.isCloseTransitionPending }
    var isCodexSetupBusy: Bool { hooks.isCodexSetupBusy }
    var isClaudeHookSetupBusy: Bool { hooks.isClaudeHookSetupBusy }
    var isClaudeUsageSetupBusy: Bool { hooks.isClaudeUsageSetupBusy }
    var codexHookStatus: CodexHookInstallationStatus? { hooks.codexHookStatus }
    var claudeHookStatus: ClaudeHookInstallationStatus? { hooks.claudeHookStatus }
    var claudeStatusLineStatus: ClaudeStatusLineInstallationStatus? { hooks.claudeStatusLineStatus }
    var claudeUsageSnapshot: ClaudeUsageSnapshot? { hooks.claudeUsageSnapshot }
    var codexUsageSnapshot: CodexUsageSnapshot? { hooks.codexUsageSnapshot }
    var geminiUsageSnapshot: GeminiUsageSnapshot? { hooks.geminiUsageSnapshot }
    var hooksBinaryURL: URL? { hooks.hooksBinaryURL }
    var codexHooksInstalled: Bool { hooks.codexHooksInstalled }
    var claudeHooksInstalled: Bool { hooks.claudeHooksInstalled }
    var qoderHooksInstalled: Bool { hooks.qoderHooksInstalled }
    var qwenCodeHooksInstalled: Bool { hooks.qwenCodeHooksInstalled }
    var factoryHooksInstalled: Bool { hooks.factoryHooksInstalled }
    var codebuddyHooksInstalled: Bool { hooks.codebuddyHooksInstalled }
    var qoderHookStatus: ClaudeHookInstallationStatus? { hooks.qoderHookStatus }
    var qwenCodeHookStatus: ClaudeHookInstallationStatus? { hooks.qwenCodeHookStatus }
    var factoryHookStatus: ClaudeHookInstallationStatus? { hooks.factoryHookStatus }
    var codebuddyHookStatus: ClaudeHookInstallationStatus? { hooks.codebuddyHookStatus }
    var isQoderHookSetupBusy: Bool { hooks.isQoderHookSetupBusy }
    var isQwenCodeHookSetupBusy: Bool { hooks.isQwenCodeHookSetupBusy }
    var isFactoryHookSetupBusy: Bool { hooks.isFactoryHookSetupBusy }
    var isCodebuddyHookSetupBusy: Bool { hooks.isCodebuddyHookSetupBusy }
    var openCodePluginInstalled: Bool { hooks.openCodePluginInstalled }
    var claudeUsageInstalled: Bool { hooks.claudeUsageInstalled }
    var claudeHookStatusTitle: String { hooks.claudeHookStatusTitle }
    var claudeHookStatusSummary: String { hooks.claudeHookStatusSummary }
    var claudeUsageStatusTitle: String { hooks.claudeUsageStatusTitle }
    var claudeUsageStatusSummary: String { hooks.claudeUsageStatusSummary }
    var claudeUsageSummaryText: String? { hooks.claudeUsageSummaryText }
    var codexUsageStatusTitle: String { hooks.codexUsageStatusTitle }
    var codexUsageStatusSummary: String { hooks.codexUsageStatusSummary }
    var codexUsageSummaryText: String? { hooks.codexUsageSummaryText }
    var openCodePluginStatus: OpenCodePluginInstallationStatus? { hooks.openCodePluginStatus }
    var isOpenCodeSetupBusy: Bool { hooks.isOpenCodeSetupBusy }
    var openCodePluginStatusTitle: String { hooks.openCodePluginStatusTitle }
    var openCodePluginStatusSummary: String { hooks.openCodePluginStatusSummary }
    var cursorHooksInstalled: Bool { hooks.cursorHooksInstalled }
    var isCursorHookSetupBusy: Bool { hooks.isCursorHookSetupBusy }
    var cursorHookStatus: CursorHookInstallationStatus? { hooks.cursorHookStatus }
    var cursorHookStatusTitle: String { hooks.cursorHookStatusTitle }
    var cursorHookStatusSummary: String { hooks.cursorHookStatusSummary }
    var geminiHooksInstalled: Bool { hooks.geminiHooksInstalled }
    var isGeminiHookSetupBusy: Bool { hooks.isGeminiHookSetupBusy }
    var geminiHookStatus: GeminiHookInstallationStatus? { hooks.geminiHookStatus }
    var antigravityHooksInstalled: Bool { hooks.antigravityHooksInstalled }
    var isAntigravityHookSetupBusy: Bool { hooks.isAntigravityHookSetupBusy }
    var antigravityHookStatus: AntigravityHookInstallationStatus? { hooks.antigravityHookStatus }
    var geminiHookStatusTitle: String { hooks.geminiHookStatusTitle }
    var geminiHookStatusSummary: String { hooks.geminiHookStatusSummary }
    var kimiHooksInstalled: Bool { hooks.kimiHooksInstalled }
    var isKimiHookSetupBusy: Bool { hooks.isKimiHookSetupBusy }
    var kimiHookStatus: KimiHookInstallationStatus? { hooks.kimiHookStatus }
    var kimiHookStatusTitle: String { hooks.kimiHookStatusTitle }
    var kimiHookStatusSummary: String { hooks.kimiHookStatusSummary }
    var codexHookStatusTitle: String { hooks.codexHookStatusTitle }
    var codexHookStatusSummary: String { hooks.codexHookStatusSummary }

    /// Mirrors `AgentIntentStore.firstLaunchCompleted`. Onboarding sets this
    /// to true after the user completes (or explicitly skips) the flow;
    /// legacy migration also flips it for users upgrading with existing
    /// hooks.
    var firstLaunchCompleted: Bool {
        get { hooks.intentStore.firstLaunchCompleted }
        set { hooks.intentStore.firstLaunchCompleted = newValue }
    }

    /// Mirrors `AgentIntentStore.onboardingWizardStage` (monotonic resume point).
    var onboardingWizardStage: Int {
        get { hooks.intentStore.onboardingWizardStage }
        set { hooks.intentStore.onboardingWizardStage = newValue }
    }

    /// Mirrors `AgentIntentStore.onboardingTourOutcome`.
    var onboardingTourOutcome: AgentIntentStore.OnboardingTourOutcome? {
        get { hooks.intentStore.onboardingTourOutcome }
        set { hooks.intentStore.onboardingTourOutcome = newValue }
    }

    /// True if at least one managed hook is currently present on disk.
    /// Drives the "configure agents" empty-state prompts in the island and
    /// the settings window.
    var hasAnyInstalledAgent: Bool {
        hooks.claudeHooksInstalled
            || hooks.codexHooksInstalled
            || hooks.cursorHooksInstalled
            || hooks.qoderHooksInstalled
            || hooks.qwenCodeHooksInstalled
            || hooks.factoryHooksInstalled
            || hooks.codebuddyHooksInstalled
            || hooks.openCodePluginInstalled
            || hooks.geminiHooksInstalled
            || hooks.kimiHooksInstalled
            || hooks.antigravityHooksInstalled
    }
    func refreshCodexHookStatus() { hooks.refreshCodexHookStatus() }
    func refreshClaudeHookStatus() { hooks.refreshClaudeHookStatus() }
    func refreshOpenCodePluginStatus() { hooks.refreshOpenCodePluginStatus() }
    func refreshCursorHookStatus() { hooks.refreshCursorHookStatus() }
    func refreshClaudeUsageState() { hooks.refreshClaudeUsageState() }
    func refreshCodexUsageState() { hooks.refreshCodexUsageState() }
    func installCodexHooks() { hooks.installCodexHooks() }
    func uninstallCodexHooks() { hooks.uninstallCodexHooks() }
    func installClaudeHooks() { hooks.installClaudeHooks() }
    func uninstallClaudeHooks() { hooks.uninstallClaudeHooks() }
    func installQoderHooks() { hooks.installQoderHooks() }
    func uninstallQoderHooks() { hooks.uninstallQoderHooks() }
    func installQwenCodeHooks() { hooks.installQwenCodeHooks() }
    func uninstallQwenCodeHooks() { hooks.uninstallQwenCodeHooks() }
    func installFactoryHooks() { hooks.installFactoryHooks() }
    func uninstallFactoryHooks() { hooks.uninstallFactoryHooks() }
    func installCodebuddyHooks() { hooks.installCodebuddyHooks() }
    func uninstallCodebuddyHooks() { hooks.uninstallCodebuddyHooks() }
    func refreshCCForkHookStatuses() { hooks.refreshCCForkHookStatuses() }
    func installOpenCodePlugin() { hooks.installOpenCodePlugin() }
    func uninstallOpenCodePlugin() { hooks.uninstallOpenCodePlugin() }
    func installCursorHooks() { hooks.installCursorHooks() }
    func uninstallCursorHooks() { hooks.uninstallCursorHooks() }
    func installGeminiHooks() { hooks.installGeminiHooks() }
    func uninstallGeminiHooks() { hooks.uninstallGeminiHooks() }
    func installAntigravityHooks() { hooks.installAntigravityHooks() }
    func uninstallAntigravityHooks() { hooks.uninstallAntigravityHooks() }
    func refreshKimiHookStatus() { hooks.refreshKimiHookStatus() }
    func installKimiHooks() { hooks.installKimiHooks() }
    func uninstallKimiHooks() { hooks.uninstallKimiHooks() }
    func installClaudeUsageBridge() { hooks.installClaudeUsageBridge() }
    func uninstallClaudeUsageBridge() { hooks.uninstallClaudeUsageBridge() }
    func updateClaudeConfigDirectory(to newDirectory: URL?) { hooks.updateClaudeConfigDirectory(to: newDirectory) }
    func runHealthChecks() { hooks.runHealthChecks() }
    var isBridgeReady = false
    /// The bridge never came up (a dropped connection reconnects by itself).
    private(set) var bridgeStartFailed = false
    /// The failure on screen, if any (see `AppNotice`).
    private(set) var notice: AppNotice?
    /// The last answer that didn't get through, and the notice about it.
    @ObservationIgnored private var undeliveredAnswer: (sessionID: String, noticeID: AppNotice.ID)?

    func post(_ notice: AppNotice) {
        if let current = self.notice, current.isSameProblem(as: notice) { return }
        self.notice = notice
        overlay.noticeDidChange()
    }

    func dismissNotice() {
        overlay.closeNoticeSurface()
        notice = nil
        overlay.noticeDidChange()
    }

    func retryBridgeStart() {
        startBridgeServer()
    }

    /// The banner's other button: not now, or simply seen.
    func waveOffNotice() {
        if notice?.action == .connectDotStudio { dotStudioInvitation.answered() }
        dismissNotice()
    }

    /// The banner's button: the notice has done its job once it's pressed.
    func performNoticeAction() {
        guard let action = notice?.action else { return }
        if action == .connectDotStudio {
            // Its tab takes the popup's place, without closing in between.
            connectDotStudio()
            return dismissNotice()
        }
        dismissNotice()
        switch action {
        case .connectDotStudio:
            break
        case let .openPrivacyPane(pane):
            pane.settingsURL.map { _ = NSWorkspace.shared.open($0) }
        case .openSetup:
            showSettings(at: SettingsTab.setup.rawValue)
        case .retryBridge:
            retryBridgeStart()
        case .showCrashReport:
            CrashRelauncher.revealCrashReport()
        case .restart:
            AppRestart.run()
        case .openControlSettings:
            tools.permissions.openSettings(.accessibility)
        }
    }

    /// Replies that couldn't be delivered, by session, for the reply field
    /// to take back.
    var unsentReplies: [String: String] = [:]
    let chat = SessionChatState()

    @ObservationIgnored
    var replySender: @Sendable (String, AgentSession) -> Bool = { text, session in
        TerminalTextSender.send(text, to: session)
    }

    var lastActionMessage = "Waiting for agent hook events..." {
        didSet {
            guard lastActionMessage != oldValue else {
                return
            }

            harnessRuntimeMonitor?.recordLog(lastActionMessage)
        }
    }
    var isResolvingInitialLiveSessions: Bool {
        get { monitoring.isResolvingInitialLiveSessions }
        set { monitoring.isResolvingInitialLiveSessions = newValue }
    }
    var overlayDisplayOptions: [OverlayDisplayOption] {
        get { overlay.overlayDisplayOptions }
        set { overlay.overlayDisplayOptions = newValue }
    }
    var overlayPlacementDiagnostics: OverlayPlacementDiagnostics? {
        get { overlay.overlayPlacementDiagnostics }
        set { overlay.overlayPlacementDiagnostics = newValue }
    }
    var showDockIcon: Bool = false {
        didSet {
            guard hasFinishedInit, showDockIcon != oldValue else { return }
            UserDefaults.standard.set(showDockIcon, forKey: Self.showDockIconDefaultsKey)
            if showDockIcon {
                NSApp.setActivationPolicy(.regular)
            } else {
                // Settings is open and in front: bring it straight back.
                Self.dropDockIcon(reactivate: true)
            }
        }
    }

    /// Back to an accessory app with no Dock icon. macOS does not refresh the
    /// Dock when switching to .accessory at runtime; briefly hiding the app
    /// (the notch panel can't hide) forces it to drop the icon.
    static func dropDockIcon(reactivate: Bool) {
        NSApp.setActivationPolicy(.accessory)
        NSApp.hide(nil)
        DispatchQueue.main.async {
            if reactivate {
                NSApp.unhide(nil)
            } else {
                NSApp.unhideWithoutActivation()
            }
        }
    }
    var hapticFeedbackEnabled: Bool = false {
        didSet {
            NotchHaptics.isEnabled = hapticFeedbackEnabled
            guard hasFinishedInit, hapticFeedbackEnabled != oldValue else { return }
            UserDefaults.standard.set(hapticFeedbackEnabled, forKey: Self.hapticFeedbackEnabledDefaultsKey)
        }
    }
    /// The notch's tabs, left to right (the Settings sidebar's Notch Tabs).
    var islandTabOrder: [IslandTab] = IslandTab.allCases {
        didSet {
            leaveHiddenTab()
            guard hasFinishedInit, islandTabOrder != oldValue else { return }
            UserDefaults.standard.set(islandTabOrder.map(\.rawValue), forKey: Self.islandTabOrderDefaultsKey)
        }
    }
    /// The notch's tabs the user turned off (each tab's Settings page).
    /// Never holds Agents: approval cards open there.
    var islandHiddenTabs: Set<IslandTab> = [] {
        didSet {
            if islandHiddenTabs.contains(where: { !$0.canBeTurnedOff }) {
                islandHiddenTabs = islandHiddenTabs.filter(\.canBeTurnedOff)
            }
            leaveHiddenTab()
            guard hasFinishedInit, islandHiddenTabs != oldValue else { return }
            UserDefaults.standard.set(
                IslandTab.allCases.filter { islandHiddenTabs.contains($0) && !IslandTab.optIn.contains($0) }.map(\.rawValue),
                forKey: Self.islandHiddenTabsDefaultsKey
            )
            UserDefaults.standard.set(
                IslandTab.optIn.subtracting(islandHiddenTabs).map(\.rawValue), forKey: Self.islandAddedTabsDefaultsKey
            )
            dotStudioTabDidChange(from: oldValue)
        }
    }
    /// The tabs with nothing behind them on this Mac. They're listed nowhere.
    var islandAbsentTabs: Set<IslandTab> {
        dotStudio.installed == nil ? [.dotStudio] : []
    }
    /// Every tab there is to show or turn on here, in the user's order.
    var islandListedTabs: [IslandTab] {
        islandTabOrder.filter { !islandAbsentTabs.contains($0) }
    }
    /// How the open notch's tab bar lays its tabs out: from the left,
    /// centred, or stretched across the bar.
    var islandTabBarLayout: IslandTabBarLayout = .leading {
        didSet {
            guard hasFinishedInit, islandTabBarLayout != oldValue else { return }
            UserDefaults.standard.set(islandTabBarLayout.rawValue, forKey: Self.islandTabBarLayoutDefaultsKey)
        }
    }
    /// Dial or plush, for the levels that come out of the notch.
    var levelLook = NotchLevelLook.dial {
        didSet {
            guard hasFinishedInit, levelLook != oldValue else { return }
            levelLook.save()
        }
    }
    /// How the charger comes out of the notch.
    var chargingStyle = ChargingStyle() {
        didSet {
            guard hasFinishedInit, chargingStyle != oldValue else { return }
            chargingStyle.save()
        }
    }
    /// The tabs the notch shows, left to right.
    var islandVisibleTabs: [IslandTab] {
        IslandTab.visible(order: islandTabOrder, hidden: islandHiddenTabs.union(islandAbsentTabs))
    }
    func isTabVisible(_ tab: IslandTab) -> Bool {
        !tab.canBeTurnedOff || !(islandHiddenTabs.contains(tab) || islandAbsentTabs.contains(tab))
    }
    /// Where the notch opens when nothing else picks a tab: the first visible
    /// tab in the user's order (skipping Mirror, so the camera never starts
    /// by itself).
    var fallbackTab: IslandTab {
        IslandTab.resting(order: islandTabOrder, hidden: islandHiddenTabs.union(islandAbsentTabs))
    }
    /// Turning off the tab on screen moves the notch to the fallback tab.
    func leaveHiddenTab() {
        if !isTabVisible(islandActiveTab) {
            islandActiveTab = fallbackTab
        }
    }
    /// The feel of each haptic (Settings → Personalization → Haptics).
    var hapticSettings = HapticSettings() {
        didSet {
            NotchHaptics.settings = hapticSettings
            guard hasFinishedInit, hapticSettings != oldValue else { return }
            UserDefaults.standard.set(hapticSettings.stored, forKey: Self.hapticFeelsDefaultsKey)
        }
    }
    /// Dwell before hover opens the notch (Settings → General).
    var hoverOpenMode: HoverOpenMode = .normal {
        didSet {
            guard hasFinishedInit, hoverOpenMode != oldValue else { return }
            UserDefaults.standard.set(hoverOpenMode.rawValue, forKey: Self.hoverOpenModeDefaultsKey)
        }
    }
    var showCodexUsage: Bool = false {
        didSet {
            guard hasFinishedInit, showCodexUsage != oldValue else { return }
            UserDefaults.standard.set(showCodexUsage, forKey: Self.showCodexUsageDefaultsKey)
            if watchesUsage { watchCodexUsage() }
        }
    }
    /// The app has started for real: a harness or a test reads no usage.
    @ObservationIgnored var watchesUsage = false
    private func watchCodexUsage() {
        if showCodexUsage {
            hooks.startCodexUsageMonitoringIfNeeded()
        } else {
            hooks.stopCodexUsageMonitoring()
        }
    }
    var completionReplyEnabled: Bool = false {
        didSet {
            guard hasFinishedInit, completionReplyEnabled != oldValue else { return }
            UserDefaults.standard.set(completionReplyEnabled, forKey: Self.completionReplyEnabledDefaultsKey)
            refreshOverlayPlacementIfVisible()
        }
    }
    /// Reopen the app when it exits without quitting (`CrashRelauncher`).
    var relaunchAfterCrash: Bool = CrashRelauncher.isEnabled {
        didSet {
            guard hasFinishedInit, relaunchAfterCrash != oldValue else { return }
            CrashRelauncher.setEnabled(relaunchAfterCrash)
        }
    }
    /// Keep the closed notch tucked away on a small display, where its
    /// wings would cover the menu bar's menus and icons; pointing at it
    /// still peeks it out, and alerts still open it.
    var hideOnSmallDisplays: Bool = true {
        didSet {
            guard hasFinishedInit, hideOnSmallDisplays != oldValue else { return }
            UserDefaults.standard.set(hideOnSmallDisplays, forKey: Self.hideOnSmallDisplaysDefaultsKey)
        }
    }
    /// The notch's display is narrower than `smallDisplayWidth`.
    var isOverlayDisplaySmall = false
    /// Below this width (points) a menu bar has no room to spare beside
    /// the notch: 1280 × 800, 1366 × 768 or smaller.
    nonisolated static let smallDisplayWidth: CGFloat = 1400
    nonisolated static func isSmallDisplay(_ size: CGSize) -> Bool {
        size.width > 0 && size.width < smallDisplayWidth
    }

    var suppressFrontmostNotifications: Bool = true {
        didSet {
            guard hasFinishedInit, suppressFrontmostNotifications != oldValue else { return }
            UserDefaults.standard.set(suppressFrontmostNotifications, forKey: Self.suppressFrontmostNotificationsDefaultsKey)
        }
    }
    var launchAtLoginEnabled: Bool = false {
        didSet {
            guard !isApplyingLaunchAtLogin, hasFinishedInit, launchAtLoginEnabled != oldValue else { return }
            do {
                try LaunchAtLoginService.shared.setEnabled(launchAtLoginEnabled)
            } catch {
                isApplyingLaunchAtLogin = true
                launchAtLoginEnabled = oldValue
                isApplyingLaunchAtLogin = false
                presentLaunchAtLoginError(error)
            }
        }
    }
    private func presentLaunchAtLoginError(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = lang.t("settings.general.launchAtLogin")
        alert.informativeText = error.localizedDescription
        alert.runModal()
    }
    @ObservationIgnored
    private var isApplyingLaunchAtLogin = false

    /// The Liquid Glass of the display the notch is on.
    var glassSettings: LiquidGlassSettings {
        get { appearancePreferences(for: activeAppearanceProfile).glass }
        set { updateAppearancePreferences(for: activeAppearanceProfile) { $0.glass = newValue } }
    }

    /// Onboarding asks once, for both.
    func updateGlassOnEveryDisplay(_ update: (inout LiquidGlassSettings) -> Void) {
        for profile in IslandAppearanceDisplayProfile.allCases {
            updateAppearancePreferences(for: profile) { update(&$0.glass) }
        }
    }

    /// Idle-session nudge configuration; persisted. See `NudgeSettings`.
    var nudgeSettings = NudgeSettings() {
        didSet {
            guard nudgeSettings != oldValue else { return }
            persistNudgeSettings(nudgeSettings)
            if nudgeSettings.isEnabled && !oldValue.isEnabled {
                armNudgesForWaitingSessions()
            } else if !nudgeSettings.isEnabled {
                cancelAllNudges()
            }
        }
    }

    /// Per-session pending nudge timers, keyed by session id.
    @ObservationIgnored private var nudgeTimers: [String: Task<Void, Never>] = [:]

    /// Per-session debounce that settles an Antigravity session to idle once its
    /// tool-call hooks stop arriving. Antigravity emits only `PreToolUse` /
    /// `PostToolUse` hooks (no turn- or session-end event), so without this the
    /// notch could never tell "actively working" from "done". Keyed by session id.
    @ObservationIgnored private var antigravitySettleTimers: [String: Task<Void, Never>] = [:]

    /// Coalesces bump-worthy agent events (approvals, questions, completions)
    /// so a burst of Codex turns yields one notch open + sound, not five.
    /// Pure logic lives in `NotificationCoalescer`; the settle timers it asks
    /// for live here, keyed by notification group.
    @ObservationIgnored private var notificationCoalescer = NotificationCoalescer()
    @ObservationIgnored private var completionSettleTimers: [NotificationGroupKey: Task<Void, Never>] = [:]

    /// Windows for notification coalescing. Settable so tests can shrink the
    /// settle window; a future settings round can back this with defaults.
    var notificationCoalescingPolicy: NotificationCoalescingPolicy {
        get { notificationCoalescer.policy }
        set {
            notificationCoalescer.policy = newValue
            notificationCoalescer.reset()
            cancelAllCompletionSettleTimers()
        }
    }

    /// Bumped to fire a one-shot character jump when an idle session is nudged.
    var nudgeTrigger: UUID?

    /// A file drag is hovering NEAR the closed notch (approach zone). The pill
    /// grows slightly to hint it can catch the file; it does not open until the
    /// drag reaches the notch itself.
    var isFileDragHintReady = false

    /// When each waiting session entered its attention phase, anchored so the
    /// "Waiting Xm Ys" display doesn't reset if `updatedAt` bumps mid-wait.
    var attentionStartedAt: [String: Date] = [:]

    /// Requests whose card the user left unanswered (see `AppModel+AttentionQueue`).
    @ObservationIgnored var skippedAttentionRequestIDs: Set<UUID> = []

    var isSoundMuted = false {
        didSet {
            guard isSoundMuted != oldValue else {
                return
            }

            UserDefaults.standard.set(isSoundMuted, forKey: Self.soundMutedDefaultsKey)
            lastActionMessage = isSoundMuted
                ? "Island sound notifications muted."
                : "Island sound notifications enabled."
        }
    }
    var selectedSoundName: String = NotificationSoundService.defaultSoundName {
        didSet {
            guard selectedSoundName != oldValue else { return }
            NotificationSoundService.selectedSoundName = selectedSoundName
        }
    }
    var selectedNudgeSoundName: String = NotificationSoundService.defaultSoundName(for: .nudge) {
        didSet {
            guard selectedNudgeSoundName != oldValue else { return }
            NotificationSoundService.setSelectedSoundName(selectedNudgeSoundName, for: .nudge)
        }
    }
    var overlayDisplaySelectionID: String {
        get { overlay.overlayDisplaySelectionID }
        set { overlay.overlayDisplaySelectionID = newValue }
    }

    // MARK: - Appearance

    var appearanceSettingsProfile: IslandAppearanceDisplayProfile = .topBar {
        didSet {
            guard appearanceSettingsProfile != oldValue else { return }
            UserDefaults.standard.set(appearanceSettingsProfile.rawValue, forKey: Self.appearanceProfileSettingsDefaultsKey)
        }
    }

    /// Sync, as on a car's dual-zone climate control: one set of choices
    /// for the MacBook notch and the external display. Off by default, so
    /// two different setups are never merged without asking.
    private(set) var appearanceSyncEnabled = false {
        didSet {
            guard appearanceSyncEnabled != oldValue else { return }
            UserDefaults.standard.set(appearanceSyncEnabled, forKey: Self.appearanceSyncDefaultsKey)
        }
    }

    /// Turning Sync on copies the display being edited onto the other one
    /// (driver → passenger); every later change then lands on both. Turning
    /// it off leaves both displays as they are.
    func setAppearanceSync(_ isOn: Bool) {
        guard isOn != appearanceSyncEnabled else { return }
        appearanceSyncEnabled = isOn
        if isOn { syncAppearancePreferences(from: appearanceSettingsProfile) }
    }

    /// Picks one display to edit on its own. As in a car, choosing a single
    /// zone while synced turns Sync off; both displays keep their choices.
    func editAppearanceProfile(_ profile: IslandAppearanceDisplayProfile) {
        setAppearanceSync(false)
        appearanceSettingsProfile = profile
    }

    private func syncAppearancePreferences(from profile: IslandAppearanceDisplayProfile) {
        let source = appearancePreferences(for: profile)
        setAppearancePreferences(appearancePreferences(for: profile.other).syncing(from: source), for: profile.other)
    }

    private var notchAppearancePreferences = IslandAppearancePreferences() {
        didSet {
            guard notchAppearancePreferences != oldValue else { return }
            persistAppearancePreferences(notchAppearancePreferences, for: .notch)
            if activeAppearanceProfile == .notch { appearancePreferencesDidChange(oldValue: oldValue, newValue: notchAppearancePreferences) }
        }
    }

    private var topBarAppearancePreferences = IslandAppearancePreferences() {
        didSet {
            guard topBarAppearancePreferences != oldValue else { return }
            persistAppearancePreferences(topBarAppearancePreferences, for: .topBar)
            if activeAppearanceProfile == .topBar { appearancePreferencesDidChange(oldValue: oldValue, newValue: topBarAppearancePreferences) }
        }
    }

    /// Runtime profile selected from current overlay placement. External
    /// displays use the top-bar presentation; built-in notch displays keep
    /// notch-aware geometry and their own persisted appearance choices.
    var activeAppearanceProfile: IslandAppearanceDisplayProfile {
        overlayPlacementDiagnostics?.mode == .notch ? .notch : .topBar
    }

    var islandRightSlot: IslandRightSlot {
        get { appearancePreferences(for: activeAppearanceProfile).rightSlot }
        set { updateAppearancePreferences(for: activeAppearanceProfile) { $0.rightSlot = newValue } }
    }

    var islandCenterLabel: IslandCenterLabel {
        get { appearancePreferences(for: activeAppearanceProfile).centerLabel }
        set { updateAppearancePreferences(for: activeAppearanceProfile) { $0.centerLabel = newValue } }
    }

    var islandCharacter: IslandCharacter {
        get { appearancePreferences(for: activeAppearanceProfile).character }
        set { updateAppearancePreferences(for: activeAppearanceProfile) { $0.character = newValue } }
    }

    var islandCharacterMotion: IslandCharacterMotion {
        get { appearancePreferences(for: activeAppearanceProfile).characterMotion }
        set { updateAppearancePreferences(for: activeAppearanceProfile) { $0.characterMotion = newValue } }
    }

    /// Closed-island density for the active display profile. The harness can
    /// pin it per run (`NOTCHTUNE_HARNESS_ISLAND_DENSITY`) without touching the
    /// persisted preference.
    var islandDensity: IslandDensity {
        get { islandDensityHarnessOverride ?? appearancePreferences(for: activeAppearanceProfile).density }
        set { updateAppearancePreferences(for: activeAppearanceProfile) { $0.density = newValue } }
    }

    @ObservationIgnored
    var islandDensityHarnessOverride: IslandDensity?

    // MARK: - Live activity (widened closed pill)

    /// When the closed pill widens to carry text, for the active display profile.
    var islandLiveActivityMode: IslandLiveActivityMode {
        get { appearancePreferences(for: activeAppearanceProfile).liveActivity }
        set { updateAppearancePreferences(for: activeAppearanceProfile) { $0.liveActivity = newValue } }
    }

    /// When each session most recently went from not-running to running, so
    /// the working pill's timer counts the current turn, not the session.
    private(set) var runningSince: [String: Date] = [:]

    /// Session whose "finished" peek hangs from the notch right now, if any.
    private(set) var finishedPeekSessionID: String? {
        didSet { onFinishedPeekChange?() }
    }
    @ObservationIgnored var onFinishedPeekChange: (() -> Void)?
    @ObservationIgnored private var finishedPeekTask: Task<Void, Never>?

    /// The closed or open notch as the view draws it; nil while it's tucked
    /// away.
    var notchOutline: NotchOutline?
    /// The closed notch has grown into something for a moment, such as a
    /// level: what it shows otherwise makes way (`NotchDropPresenter`).
    var notchHasGrown = false
    /// How big the open notch is to be; nil until a window holds it.
    var openSurface: OpenSurface?
    /// The pointer rests on the closed notch: its content is laid out, unseen,
    /// so that opening it only has to move.
    var isNotchAboutToOpen = false

    /// Everything `islandLiveActivity` depends on, compared to reuse the last
    /// resolution. The closed pill reads the activity many times per render.
    private struct IslandLiveActivityInputs: Equatable {
        var mode: IslandLiveActivityMode
        var sessions: [AgentSession]
        var runningSince: [String: Date]
        var attentionSince: [String: Date]
        /// Music state short of "is the player running" (a process scan,
        /// asked only when the rest says a chip may show).
        var musicMayBePlaying: Bool
        var meeting: CalendarEventSnapshot?
        var tool: ToolClosedActivity?
    }

    @ObservationIgnored
    private var islandLiveActivityCache: (inputs: IslandLiveActivityInputs, activity: IslandLiveActivity?)?

    /// Test-only: how many times the live activity was actually resolved.
    @ObservationIgnored private(set) var islandLiveActivityResolveCountForTests = 0

    /// What the closed pill should say, or nil to stay narrow.
    ///
    /// Memoized: every input is still READ on each access (so observation
    /// tracking is unchanged), but the resolution, its string work and the
    /// player-process check only rerun when one of them changed.
    var islandLiveActivity: IslandLiveActivity? {
        let inputs = IslandLiveActivityInputs(
            mode: islandLiveActivityMode,
            sessions: surfacedSessions,
            runningSince: runningSince,
            attentionSince: attentionStartedAt,
            musicMayBePlaying: playerManager.isMusicEnabled
                && playerManager.isPlaying
                && !playerManager.track.isEmpty(),
            meeting: calendar.headsUp,
            tool: tools.closedActivity
        )
        if let cache = islandLiveActivityCache, cache.inputs == inputs {
            return cache.activity
        }

        islandLiveActivityResolveCountForTests += 1
        var activity = IslandLiveActivity.resolve(
            mode: inputs.mode,
            sessions: inputs.sessions,
            runningSince: inputs.runningSince,
            attentionSince: inputs.attentionSince,
            meeting: inputs.meeting
        )
        // Music keeps a foothold while agents work; attention states stay
        // single-minded.
        if activity?.kind == .working, inputs.musicMayBePlaying, playerManager.isRunning {
            activity?.showsMusicChip = true
        }
        if activity?.kind == .working, let tool = inputs.tool, tool.joinsLiveActivity {
            activity?.toolActivity = tool
        }
        islandLiveActivityCache = (inputs, activity)
        return activity
    }

    /// Width the view actually drew for the closed pill; the controller uses it
    /// so the hover / click area follows the widened live-activity pill.
    @ObservationIgnored
    var measuredClosedSurfaceWidth: CGFloat = 0

    func noteRunningTransition(sessionID: String, from priorPhase: SessionPhase?, at date: Date = .now) {
        let phase = state.session(id: sessionID)?.phase
        if phase == .running {
            if priorPhase != .running || runningSince[sessionID] == nil {
                runningSince[sessionID] = date
            }
        } else if phase != nil {
            runningSince[sessionID] = nil
        }
    }

    /// Hangs "<Agent> finished" from the notch for a few seconds. Replaces any
    /// earlier peek.
    func beginFinishedPeek(for sessionID: String) {
        guard islandLiveActivityMode != .off else { return }
        finishedPeekSessionID = sessionID
        endFinishedPeek(after: FinishedPeek.duration)
    }

    /// What the peek says; nil without one, or once its session is at work
    /// again.
    var finishedPeek: FinishedPeek? {
        finishedPeekSessionID.flatMap { FinishedPeek(session: state.session(id: $0)) }
    }

    /// It stays while the pointer is on it.
    func holdFinishedPeek(_ holds: Bool) {
        guard finishedPeekSessionID != nil else { return }
        if holds {
            finishedPeekTask?.cancel()
        } else {
            endFinishedPeek(after: 1.5)
        }
    }

    /// A click on it goes to the session.
    func openFinishedPeek() {
        let session = finishedPeekSessionID.flatMap { state.session(id: $0) }
        finishedPeekTask?.cancel()
        finishedPeekSessionID = nil
        if let session { jumpToSession(session) }
    }

    private func endFinishedPeek(after seconds: TimeInterval) {
        finishedPeekTask?.cancel()
        finishedPeekTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.finishedPeekSessionID = nil
        }
    }

    var islandUsageDisplay: IslandUsageDisplay {
        get { appearancePreferences(for: activeAppearanceProfile).usageDisplay }
        set { updateAppearancePreferences(for: activeAppearanceProfile) { $0.usageDisplay = newValue } }
    }

    var islandSessionStateIndicator: IslandSessionStateIndicator {
        get { appearancePreferences(for: activeAppearanceProfile).sessionStateIndicator }
        set { updateAppearancePreferences(for: activeAppearanceProfile) { $0.sessionStateIndicator = newValue } }
    }

    var islandSessionGroup: IslandSessionGroup {
        get { appearancePreferences(for: activeAppearanceProfile).sessionGroup }
        set { updateAppearancePreferences(for: activeAppearanceProfile) { $0.sessionGroup = newValue } }
    }

    var islandSessionSort: IslandSessionSort {
        get { appearancePreferences(for: activeAppearanceProfile).sessionSort }
        set { updateAppearancePreferences(for: activeAppearanceProfile) { $0.sessionSort = newValue } }
    }

    var completedStaleThreshold: IslandCompletedStaleThreshold {
        get { appearancePreferences(for: activeAppearanceProfile).completedStaleThreshold }
        set { updateAppearancePreferences(for: activeAppearanceProfile) { $0.completedStaleThreshold = newValue } }
    }

    @ObservationIgnored
    var openSettingsWindow: (() -> Void)?

    @ObservationIgnored
    var openOnboardingWindow: (() -> Void)?

    /// The page asked for, until a Settings window shows it. The window
    /// isn't made until it's first opened, so it can't always hear the
    /// notification.
    @ObservationIgnored
    var pendingSettingsTarget: String?

    func takePendingSettingsTarget() -> String? {
        defer { pendingSettingsTarget = nil }
        return pendingSettingsTarget
    }

    @ObservationIgnored
    private var hasFinishedInit = false

    func appearancePreferences(for profile: IslandAppearanceDisplayProfile) -> IslandAppearancePreferences {
        switch profile {
        case .notch: notchAppearancePreferences
        case .topBar: topBarAppearancePreferences
        }
    }

    /// Edits one display's preferences; while Sync is on the shared choices
    /// land on the other display too.
    func updateAppearancePreferences(
        for profile: IslandAppearanceDisplayProfile,
        _ update: (inout IslandAppearancePreferences) -> Void
    ) {
        var preferences = appearancePreferences(for: profile)
        update(&preferences)
        setAppearancePreferences(preferences, for: profile)
        if appearanceSyncEnabled { syncAppearancePreferences(from: profile) }
    }

    private func setAppearancePreferences(
        _ preferences: IslandAppearancePreferences,
        for profile: IslandAppearanceDisplayProfile
    ) {
        switch profile {
        case .notch: notchAppearancePreferences = preferences
        case .topBar: topBarAppearancePreferences = preferences
        }
    }

    private func appearancePreferencesDidChange(
        oldValue: IslandAppearancePreferences,
        newValue: IslandAppearancePreferences
    ) {
        if oldValue.sessionGroup != newValue.sessionGroup ||
            oldValue.sessionSort != newValue.sessionSort ||
            oldValue.completedStaleThreshold != newValue.completedStaleThreshold {
            _cachedSessionBuckets = nil
        }
        // Glass changes no size, and its sliders come by many times a second.
        var old = oldValue
        old.glass = newValue.glass
        if old != newValue { refreshOverlayPlacementIfVisible() }
    }

    private func persistAppearancePreferences(
        _ preferences: IslandAppearancePreferences,
        for profile: IslandAppearanceDisplayProfile
    ) {
        let defaults = UserDefaults.standard
        defaults.set(preferences.rightSlot.rawValue, forKey: Self.appearanceDefaultsKey(profile, "rightSlot"))
        defaults.set(preferences.centerLabel.rawValue, forKey: Self.appearanceDefaultsKey(profile, "centerLabel"))
        defaults.set(preferences.character.rawValue, forKey: Self.appearanceDefaultsKey(profile, "character"))
        defaults.set(preferences.characterMotion.rawValue, forKey: Self.appearanceDefaultsKey(profile, "characterMotion"))
        defaults.set(preferences.colorByAgent, forKey: Self.appearanceDefaultsKey(profile, "colorByAgent"))
        defaults.set(preferences.topCurve, forKey: Self.appearanceDefaultsKey(profile, "topCurve"))
        defaults.set(preferences.density.rawValue, forKey: Self.appearanceDefaultsKey(profile, "density"))
        defaults.set(preferences.liveActivity.rawValue, forKey: Self.appearanceDefaultsKey(profile, "liveActivity"))
        defaults.set(preferences.autoHideWhenInactive, forKey: Self.appearanceDefaultsKey(profile, "autoHideWhenInactive"))
        defaults.set(preferences.keepVisibleWhenIdle, forKey: Self.appearanceDefaultsKey(profile, "keepVisibleWhenIdle"))
        defaults.set(preferences.usageDisplay.rawValue, forKey: Self.appearanceDefaultsKey(profile, "usageDisplay"))
        defaults.set(preferences.sessionStateIndicator.rawValue, forKey: Self.appearanceDefaultsKey(profile, "stateIndicator"))
        defaults.set(preferences.sessionGroup.rawValue, forKey: Self.appearanceDefaultsKey(profile, "sessionGroup"))
        defaults.set(preferences.sessionSort.rawValue, forKey: Self.appearanceDefaultsKey(profile, "sessionSort"))
        defaults.set(preferences.completedStaleThreshold.rawValue, forKey: Self.appearanceDefaultsKey(profile, "completedStaleThreshold"))
        Self.persistGlass(preferences.glass, for: profile)
    }

    var ignoresPointerExitDuringHarness = false
    var disablesOverlayEventMonitoringDuringHarness = false

    @ObservationIgnored
    private var bridgeTask: Task<Void, Never>?

    @ObservationIgnored
    private var bridgeReconnectTask: Task<Void, Never>?

    @ObservationIgnored
    private var hasStarted = false

    @ObservationIgnored
    private let bridgeServer = BridgeServer(activityStore: HookInstallationCoordinator.activityStore)
    /// Test seam: what starting the bridge does.
    @ObservationIgnored
    lazy var bridgeStarter: () throws -> Void = { [bridgeServer] in try bridgeServer.start() }

    @ObservationIgnored
    private var bridgeClient = LocalBridgeClient()

    /// Replaces the bridge for tests.
    @ObservationIgnored
    var bridgeCommandSender: (@Sendable (BridgeCommand) async throws -> Void)?

    @ObservationIgnored
    private let terminalJumpAction: @Sendable (JumpTarget) throws -> TerminalJumpResult

    @ObservationIgnored
    private let isNotificationSessionAlreadyFrontmost: @Sendable (AgentSession) async -> Bool

    @ObservationIgnored
    private let frontmostBundleIdentifierProvider: @Sendable () -> String?


    @ObservationIgnored
    var harnessRuntimeMonitor: HarnessRuntimeMonitor? {
        didSet {
            overlay.harnessRuntimeMonitor = harnessRuntimeMonitor
        }
    }


    @ObservationIgnored
    private var jumpTask: Task<Void, Never>?

    @ObservationIgnored
    private var notificationPresentationTasks: [String: Task<Void, Never>] = [:]
    /// Approvals and questions smart suppression held back because their
    /// agent's window was in front, by session. One opens the notch once the
    /// user switches away while it's still waiting.
    private var focusHeldSurfaces: [String: IslandSurface] = [:]
    private var focusHeldActivationObserver: NSObjectProtocol?
    private var focusHeldRecheckTask: Task<Void, Never>?
    @ObservationIgnored private var focusHeldTabCheckAt: ContinuousClock.Instant?
    /// Each look at a terminal's tab in front costs a script. Tests shorten it.
    @ObservationIgnored var focusHeldTabCheckInterval: Duration = .seconds(4)

    private static func appearanceDefaultsKey(_ profile: IslandAppearanceDisplayProfile, _ name: String) -> String {
        "appearance.island.v8.\(profile.rawValue).\(name)"
    }

    private static func loadAppearancePreferences(for profile: IslandAppearanceDisplayProfile) -> IslandAppearancePreferences {
        let defaults = UserDefaults.standard
        return IslandAppearancePreferences(
            rightSlot: IslandRightSlot(
                rawValue: defaults.string(forKey: appearanceDefaultsKey(profile, "rightSlot"))
                    ?? defaults.string(forKey: islandRightSlotDefaultsKey)
                    ?? ""
            ) ?? .count,
            centerLabel: IslandCenterLabel(
                rawValue: defaults.string(forKey: appearanceDefaultsKey(profile, "centerLabel"))
                    ?? defaults.string(forKey: islandCenterLabelDefaultsKey)
                    ?? ""
            ) ?? .agentAction,
            character: IslandCharacter(
                rawValue: defaults.string(forKey: appearanceDefaultsKey(profile, "character"))
                    ?? ""
            ) ?? .dino,
            characterMotion: IslandCharacterMotion(
                rawValue: defaults.string(forKey: appearanceDefaultsKey(profile, "characterMotion"))
                    ?? ""
            ) ?? .calm,
            colorByAgent: defaults.bool(forKey: appearanceDefaultsKey(profile, "colorByAgent")),
            topCurve: defaults.object(forKey: appearanceDefaultsKey(profile, "topCurve")) as? Bool ?? true,
            density: IslandDensity(
                rawValue: defaults.string(forKey: appearanceDefaultsKey(profile, "density"))
                    ?? ""
            ) ?? .regular,
            liveActivity: IslandLiveActivityMode(
                rawValue: defaults.string(forKey: appearanceDefaultsKey(profile, "liveActivity"))
                    ?? ""
            ) ?? .active,
            autoHideWhenInactive: defaults.bool(forKey: appearanceDefaultsKey(profile, "autoHideWhenInactive")),
            keepVisibleWhenIdle: defaults.bool(forKey: appearanceDefaultsKey(profile, "keepVisibleWhenIdle")),
            usageDisplay: IslandUsageDisplay(
                rawValue: defaults.string(forKey: appearanceDefaultsKey(profile, "usageDisplay"))
                    ?? ""
            ) ?? .compact,
            sessionStateIndicator: IslandSessionStateIndicator(
                rawValue: defaults.string(forKey: appearanceDefaultsKey(profile, "stateIndicator"))
                    ?? defaults.string(forKey: legacyIslandSessionStateIndicatorDefaultsKey)
                    ?? ""
            ) ?? .animatedDot,
            sessionGroup: IslandSessionGroup(
                rawValue: defaults.string(forKey: appearanceDefaultsKey(profile, "sessionGroup"))
                    ?? defaults.string(forKey: legacyIslandSessionGroupDefaultsKey)
                    ?? ""
            ) ?? .none,
            sessionSort: IslandSessionSort(
                rawValue: defaults.string(forKey: appearanceDefaultsKey(profile, "sessionSort"))
                    ?? defaults.string(forKey: legacyIslandSessionSortDefaultsKey)
                    ?? ""
            ) ?? .attention,
            completedStaleThreshold: IslandCompletedStaleThreshold(
                rawValue: defaults.string(forKey: appearanceDefaultsKey(profile, "completedStaleThreshold"))
                    ?? defaults.string(forKey: legacyCompletedStaleThresholdDefaultsKey)
                    ?? ""
            ) ?? .fiveMinutes,
            glass: loadGlass(for: profile)
        )
    }

    /// Until 2.6.7 both displays shared one set, which each starts from.
    private static func persistGlass(_ glass: LiquidGlassSettings, for profile: IslandAppearanceDisplayProfile) {
        let d = UserDefaults.standard
        func key(_ name: String) -> String { appearanceDefaultsKey(profile, "glass.\(name)") }
        d.set(glass.isEnabled, forKey: key("enabled"))
        d.set(glass.style.rawValue, forKey: key("style"))
        d.set(glass.tintRed, forKey: key("tint.r"))
        d.set(glass.tintGreen, forKey: key("tint.g"))
        d.set(glass.tintBlue, forKey: key("tint.b"))
        d.set(glass.tintStrength, forKey: key("tint.strength"))
        d.set(glass.openView, forKey: key("openView"))
        d.set(glass.closedNotch, forKey: key("closedNotch"))
    }

    private static func loadGlass(for profile: IslandAppearanceDisplayProfile) -> LiquidGlassSettings {
        let d = UserDefaults.standard
        func value(_ name: String) -> Any? {
            d.object(forKey: appearanceDefaultsKey(profile, "glass.\(name)")) ?? d.object(forKey: "appearance.glass.\(name)")
        }
        func number(_ name: String) -> Double? { (value(name) as? NSNumber)?.doubleValue }
        func flag(_ name: String) -> Bool? { (value(name) as? NSNumber)?.boolValue }
        var glass = LiquidGlassSettings()
        glass.isEnabled = flag("enabled") ?? glass.isEnabled
        glass.style = (value("style") as? String).flatMap(GlassStyle.init) ?? glass.style
        glass.tintRed = number("tint.r") ?? glass.tintRed
        glass.tintGreen = number("tint.g") ?? glass.tintGreen
        glass.tintBlue = number("tint.b") ?? glass.tintBlue
        glass.tintStrength = number("tint.strength") ?? glass.tintStrength
        glass.openView = flag("openView") ?? glass.openView
        glass.closedNotch = flag("closedNotch") ?? glass.closedNotch
        return glass
    }

    private func persistNudgeSettings(_ s: NudgeSettings) {
        let d = UserDefaults.standard
        d.set(s.isEnabled, forKey: Self.nudgeEnabledKey)
        d.set(s.threshold.rawValue, forKey: Self.nudgeThresholdKey)
    }

    private static func loadNudgeSettings() -> NudgeSettings {
        let d = UserDefaults.standard
        var s = NudgeSettings()
        if d.object(forKey: nudgeEnabledKey) != nil { s.isEnabled = d.bool(forKey: nudgeEnabledKey) }
        if let raw = d.string(forKey: nudgeThresholdKey), let t = IdleNudgeThreshold(rawValue: raw) {
            s.threshold = t
        }
        return s
    }

    // MARK: - Idle-session nudge

    /// How long to wait before re-checking when a nudge is held back because the
    /// user is currently looking at the terminal that owns the waiting session.
    /// Bounds how late the nudge lands after they finally look away.
    private static let nudgeFocusRecheckSeconds: TimeInterval = 15

    /// Antigravity emits only per-tool-call hooks (`PreToolUse` / `PostToolUse`)
    /// and never a turn- or session-end event. We keep its session `.running`
    /// while those hooks keep arriving and settle it to idle after this much
    /// silence. Long enough to bridge a model-thinking gap between tools, short
    /// enough that the notch stops reading "active" promptly once agy finishes.
    private static let antigravityActivitySettleSeconds: TimeInterval = 8

    /// (Re)arm the Antigravity idle-settle debounce. Each running tool event
    /// pushes the deadline out; when it finally fires we emit a synthetic
    /// completion so the session stops reading as actively working.
    private func armAntigravitySettleTimer(for sessionID: String) {
        antigravitySettleTimers[sessionID]?.cancel()
        antigravitySettleTimers[sessionID] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.antigravityActivitySettleSeconds))
            guard let self, !Task.isCancelled else { return }
            self.antigravitySettleTimers[sessionID] = nil
            guard let session = self.state.session(id: sessionID),
                  session.tool == .antigravity,
                  session.phase == .running else { return }
            self.applyTrackedEvent(
                .activityUpdated(
                    SessionActivityUpdated(
                        sessionID: sessionID,
                        summary: session.summary,
                        phase: .completed,
                        timestamp: Date()
                    )
                )
            )
        }
    }

    private func cancelAntigravitySettleTimer(for sessionID: String) {
        antigravitySettleTimers[sessionID]?.cancel()
        antigravitySettleTimers[sessionID] = nil
    }

    /// Arm a one-shot nudge for a session that just entered an attention phase.
    /// Fires after the configured threshold if the session is still waiting.
    func scheduleIdleNudgeIfNeeded(for sessionID: String) {
        nudgeTimers[sessionID]?.cancel()
        anchorAttentionStart(for: sessionID)
        armNudgeTimer(for: sessionID, after: nudgeSettings.threshold.seconds)
    }

    /// Anchors the wait-start once (the displayed "Waiting Xm Ys" must not
    /// reset if updatedAt bumps mid-wait, and the card queue is ordered by
    /// it). Preserved across re-arms.
    func anchorAttentionStart(for sessionID: String) {
        if attentionStartedAt[sessionID] == nil {
            attentionStartedAt[sessionID] = state.session(id: sessionID)?.updatedAt ?? Date()
        }
    }

    private func armNudgeTimer(for sessionID: String, after seconds: TimeInterval) {
        nudgeTimers[sessionID] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, !Task.isCancelled else { return }

            @MainActor func stillWaiting() -> Bool {
                self.nudgeSettings.isEnabled
                    && self.state.session(id: sessionID)?.phase.requiresAttention == true
            }
            guard stillWaiting(), let session = self.state.session(id: sessionID) else {
                self.nudgeTimers[sessionID] = nil
                return
            }

            // Mirror the dock-bounce condition: a terminal only bounces when
            // it's in the background. If the user is actively looking at the
            // terminal that owns this session, hold the nudge and re-check
            // shortly so it still lands once they look away.
            let focused = await self.isOwningTerminalFocused(session)
            // The focus probe can await (AppleScript); bail if we were replaced
            // or the session resolved meanwhile, without clobbering a newer timer.
            guard !Task.isCancelled else { return }
            guard stillWaiting() else {
                self.nudgeTimers[sessionID] = nil
                return
            }
            if focused {
                self.armNudgeTimer(for: sessionID, after: Self.nudgeFocusRecheckSeconds)
                return
            }
            self.nudgeTimers[sessionID] = nil
            self.fireSessionNudge(for: sessionID)
        }
    }

    /// Whether the user is currently looking at the terminal that owns this
    /// session — used to hold back the idle nudge (don't pester about something
    /// already on screen).
    private func isOwningTerminalFocused(_ session: AgentSession) async -> Bool {
        // Pane/tab precision where the probe supports it (Ghostty, Terminal,
        // iTerm): a focused background tab of the same app correctly reads as
        // not-focused for this session.
        if await isNotificationSessionAlreadyFrontmost(session) {
            return true
        }
        // App-level fallback for terminals the probe can't introspect (Warp,
        // VS Code, Cursor, JetBrains, …): if that app is frontmost, treat the
        // session as on-screen. Skip when the frontmost app IS pane-
        // introspectable — there the probe already gave an authoritative answer
        // and a background tab of the same app must still nudge.
        guard let frontmost = frontmostBundleIdentifierProvider(),
              !ForegroundTerminalSessionProbe.paneIntrospectableBundleIDs.contains(frontmost),
              let terminalApp = session.jumpTarget?.terminalApp else {
            return false
        }
        return TerminalJumpService.bundleIdentifiers(forTerminalAppName: terminalApp).contains(frontmost)
    }

    /// Muted by the user, or quieted for a meeting in progress.
    var isSoundSilencedNow: Bool {
        isSoundMuted || calendar.isQuietingNow
    }

    private func fireSessionNudge(for sessionID: String) {
        NotificationSoundService.play(type: .nudge, isMuted: isSoundSilencedNow)
        nudgeTrigger = UUID()
    }

    /// Arm nudges for every session already waiting — used when the feature is
    /// turned on mid-wait (otherwise only fresh events would arm).
    private func armNudgesForWaitingSessions() {
        for session in state.sessions where session.phase.requiresAttention {
            scheduleIdleNudgeIfNeeded(for: session.id)
        }
    }

    /// Cancel and clear all pending nudge state (feature disabled).
    private func cancelAllNudges() {
        for task in nudgeTimers.values { task.cancel() }
        nudgeTimers.removeAll()
        attentionStartedAt.removeAll()
    }

    /// Cancel pending nudges for sessions that are no longer waiting (the user
    /// responded, the session completed, or it was removed). Called from every
    /// resolution path so a resolved session never nudges.
    private func reconcileNudgeTimers() {
        guard !nudgeTimers.isEmpty || !attentionStartedAt.isEmpty else { return }
        for id in Array(nudgeTimers.keys) where state.session(id: id)?.phase.requiresAttention != true {
            nudgeTimers[id]?.cancel()
            nudgeTimers[id] = nil
        }
        for id in Array(attentionStartedAt.keys) where state.session(id: id)?.phase.requiresAttention != true {
            attentionStartedAt[id] = nil
        }
    }

    init(
        terminalJumpAction: @escaping @Sendable (JumpTarget) throws -> TerminalJumpResult = { target in
            try TerminalJumpService().jumpResult(to: target)
        },
        isNotificationSessionAlreadyFrontmost: @escaping @Sendable (AgentSession) async -> Bool = { session in
            await ForegroundTerminalSessionProbe().matches(session: session)
        },
        frontmostBundleIdentifierProvider: @escaping @Sendable () -> String? = {
            NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        }
    ) {
        self.terminalJumpAction = terminalJumpAction
        self.isNotificationSessionAlreadyFrontmost = isNotificationSessionAlreadyFrontmost
        self.frontmostBundleIdentifierProvider = frontmostBundleIdentifierProvider
        UserDefaults.standard.register(defaults: [
            Self.showDockIconDefaultsKey: true,
            Self.hapticFeedbackEnabledDefaultsKey: false,
            Self.completionReplyEnabledDefaultsKey: false,
            Self.suppressFrontmostNotificationsDefaultsKey: true,
            Self.hideOnSmallDisplaysDefaultsKey: true,
        ])
        isSoundMuted = UserDefaults.standard.bool(forKey: Self.soundMutedDefaultsKey)
        selectedSoundName = NotificationSoundService.selectedSoundName
        showDockIcon = UserDefaults.standard.bool(forKey: Self.showDockIconDefaultsKey)
        hapticFeedbackEnabled = UserDefaults.standard.bool(forKey: Self.hapticFeedbackEnabledDefaultsKey)
        hapticSettings = HapticSettings(
            stored: UserDefaults.standard.dictionary(forKey: Self.hapticFeelsDefaultsKey) as? [String: String] ?? [:]
        )
        islandTabOrder = IslandTab.order(
            stored: UserDefaults.standard.stringArray(forKey: Self.islandTabOrderDefaultsKey) ?? []
        )
        if let stored = UserDefaults.standard.stringArray(forKey: Self.islandHiddenTabsDefaultsKey) {
            islandHiddenTabs = IslandTab.hidden(stored: stored)
        } else {
            islandHiddenTabs = IslandTab.hidden(
                legacyStored: UserDefaults.standard.stringArray(forKey: Self.legacyIslandHiddenTabsDefaultsKey) ?? []
            )
        }
        let added = UserDefaults.standard.stringArray(forKey: Self.islandAddedTabsDefaultsKey) ?? []
        islandHiddenTabs.formUnion(IslandTab.optIn.filter { !added.contains($0.rawValue) })
        islandTabBarLayout = IslandTabBarLayout(
            rawValue: UserDefaults.standard.string(forKey: Self.islandTabBarLayoutDefaultsKey) ?? ""
        ) ?? .leading
        levelLook = .saved()
        chargingStyle = .saved()
        // The notch first opens on the first tab in the user's order.
        islandActiveTab = fallbackTab
        hoverOpenMode = HoverOpenMode(
            rawValue: UserDefaults.standard.string(forKey: Self.hoverOpenModeDefaultsKey) ?? ""
        ) ?? .normal
        suppressFrontmostNotifications = UserDefaults.standard.bool(forKey: Self.suppressFrontmostNotificationsDefaultsKey)
        hideOnSmallDisplays = UserDefaults.standard.bool(forKey: Self.hideOnSmallDisplaysDefaultsKey)
        if UserDefaults.standard.object(forKey: Self.showCodexUsageDefaultsKey) != nil {
            showCodexUsage = UserDefaults.standard.bool(forKey: Self.showCodexUsageDefaultsKey)
        } else {
            showCodexUsage = FileManager.default.fileExists(
                atPath: CodexRolloutDiscovery.defaultRootURL.path
            )
        }
        completionReplyEnabled = UserDefaults.standard.bool(forKey: Self.completionReplyEnabledDefaultsKey)
        launchAtLoginEnabled = LaunchAtLoginService.shared.isEnabled
        // First visit: edit the profile of the screen the island is most
        // likely on (a MacBook's notch), not the external-display one.
        appearanceSettingsProfile = IslandAppearanceDisplayProfile(
            rawValue: UserDefaults.standard.string(forKey: Self.appearanceProfileSettingsDefaultsKey) ?? ""
        ) ?? (NSScreen.screens.contains(where: \.isNotchedScreen) ? .notch : .topBar)
        notchAppearancePreferences = Self.loadAppearancePreferences(for: .notch)
        topBarAppearancePreferences = Self.loadAppearancePreferences(for: .topBar)
        appearanceSyncEnabled = UserDefaults.standard.bool(forKey: Self.appearanceSyncDefaultsKey)
        // A build without Sync may have edited one display meanwhile.
        if appearanceSyncEnabled { syncAppearancePreferences(from: appearanceSettingsProfile) }
        nudgeSettings = Self.loadNudgeSettings()
        selectedNudgeSoundName = NotificationSoundService.selectedSoundName(for: .nudge)

        playerManager.onTrackChange = { [weak self] track in
            guard let self else { return }
            self.presentMusicTrackNotification(track: track)
        }

        playerManager.onAlbumArtUpdated = { [weak self] track in
            guard let self else { return }
            self.refreshMusicNotificationAlbumArtIfNeeded(from: track)
        }

        playerManager.onPlaybackStateChange = { [weak self] isPlaying in
            guard let self else { return }
            self.noteMusicPlaybackChanged(isPlaying: isPlaying)
            self.reconcileCompactMusicView()
        }

        overlay.appModel = self
        overlay.startFullscreenPolling()
        overlay.restoreDisplayPreference()
        overlay.onStatusMessage = { [weak self] message in
            self?.lastActionMessage = message
        }
        overlay.activeIslandCardSessionAccessor = { [weak self] in
            self?.activeIslandCardSession
        }
        overlay.nextUnseenCompletionAccessor = { [weak self] in
            self?.nextUnseenCompletedSessionID
        }
        overlay.nextQueuedAttentionAccessor = { [weak self] in
            self?.nextQueuedAttentionSessionID
        }
        overlay.onNotificationCardLeft = { [weak self] sessionID in
            self?.skipAttentionRequest(of: sessionID)
        }
        overlay.onNotchClosed = { [weak self] in
            self?.presentQueuedAttentionCardIfNeeded()
        }
        overlay.onNotificationSurfaceShown = { [weak self] sessionID in
            self?.notificationCardShownAt = Date()
            self?.markCompletionToastShown(for: sessionID)
        }
        overlay.isSoundMutedAccessor = { [weak self] in
            self?.isSoundSilencedNow ?? false
        }
        overlay.ignoresPointerExitAccessor = { [weak self] in
            self?.ignoresPointerExitDuringHarness ?? false
        }

        hooks.onStatusMessage = { [weak self] message in
            self?.lastActionMessage = message
        }
        hooks.onFailure = { [weak self] message in
            self?.post(AppNotice(message: message, actionTitle: "Open Setup", action: .openSetup))
        }

        discovery.syntheticClaudeSessionPrefix = Self.syntheticClaudeSessionPrefix
        discovery.onStatusMessage = { [weak self] message in
            self?.lastActionMessage = message
        }
        discovery.stateAccessor = { [weak self] in self?.state ?? SessionState() }
        discovery.stateUpdater = { [weak self] in self?.state = $0 }
        discovery.onStateChanged = { [weak self] in
            self?.synchronizeSelection()
            self?.refreshOverlayPlacementIfVisible()
            self?.reconcileCompactMusicView()
        }

        discovery.codexRolloutWatcher.eventHandler = { [weak self] event in
            Task { @MainActor [weak self] in
                self?.applyTrackedEvent(
                    event,
                    updateLastActionMessage: false,
                    ingress: .rollout
                )
            }
        }

        codexAppServer.onEvent = { [weak self] event in
            self?.applyTrackedEvent(event, ingress: .bridge)
        }
        codexAppServer.onStatusMessage = { [weak self] message in
            self?.lastActionMessage = message
        }
        codexAppServer.isSessionTracked = { [weak self] id in
            self?.state.session(id: id) != nil
        }
        codexAppServer.pendingRequestID = { [weak self] id in
            self?.state.session(id: id)?.pendingRequestID
        }

        monitoring.syntheticClaudeSessionPrefix = Self.syntheticClaudeSessionPrefix
        monitoring.stateAccessor = { [weak self] in self?.state ?? SessionState() }
        monitoring.stateUpdater = { [weak self] in self?.state = $0 }
        monitoring.onSessionsReconciled = { [weak self] in
            self?.discovery.refreshCodexRolloutTracking(onlyIfChanged: true)
            self?.forgetRemovedSessions()
            self?.synchronizeSelection()
            self?.refreshOverlayPlacementIfVisible()
            self?.reconcileCompactMusicView()
        }
        monitoring.onTick = { [weak self] in
            self?.checkHeldRequestsForTabSwitch()
        }
        monitoring.onPersistenceNeeded = { [weak self] in
            self?.discovery.scheduleCodexSessionPersistence()
            self?.discovery.scheduleClaudeSessionPersistence()
            self?.discovery.scheduleOpenCodeSessionPersistence()
            self?.discovery.scheduleCursorSessionPersistence()
        }
        monitoring.onCodexAppRunningChanged = { [weak self] isRunning in
            guard let self else { return }
            if isRunning {
                self.codexAppServer.ensureConnected()
            } else {
                self.codexAppServer.disconnect()
            }
        }
        refreshOverlayDisplayConfiguration()
        // The opened island's empty list grows and shrinks with the meeting
        // banner; the panel is placed for a height, so place it again.
        calendar.onHeadsUpChange = { [weak self] in self?.refreshOverlayPlacementIfVisible() }
        calendar.start()
        fans.openSettings = { [weak self] in
            self?.showSettings(at: "\(SettingsTab.vitals.rawValue)#\(SettingsAnchor.fanControl)")
        }
        connectUpdateChecker()
        hasFinishedInit = true
        reconcileCompactMusicView()
        overlay.refreshFullscreenState()
    }

    var isMouseInsideClosedArea: Bool = false {
        didSet {
            if isMouseInsideClosedArea != oldValue {
                // Trigger re-render for peek behavior
            }
        }
    }

    /// Sessions are present but none are running or waiting on the user.
    var agentsAreIdle: Bool {
        surfacedSessions.isEmpty || surfacedSessions.allSatisfy {
            $0.phase != .running && !$0.phase.requiresAttention
        }
    }

    var isMusicPlaybackActive: Bool {
        // Cheap stored flags first: `isRunning` asks the player app, and this
        // is read from view bodies (live activity, music chip).
        playerManager.isMusicEnabled
            && playerManager.isPlaying
            && !playerManager.track.isEmpty()
            && playerManager.isRunning
    }

    /// How long a paused track keeps its place on the closed pill (one click
    /// on the art resumes it) before the notch tucks away.
    nonisolated static let pausedMusicLingerDuration: TimeInterval = 5 * 60

    /// Set while a track is paused and still within the linger window.
    private(set) var musicPausedAt: Date?
    @ObservationIgnored private var musicPauseLingerTask: Task<Void, Never>?

    /// Music the closed pill should keep reachable: playing, or paused
    /// within the last few minutes.
    var hasClosedMusicPresence: Bool {
        if isMusicPlaybackActive { return true }
        guard musicPausedAt != nil,
              playerManager.isMusicEnabled,
              playerManager.isRunning,
              !playerManager.track.isEmpty() else { return false }
        return true
    }

    func noteMusicPlaybackChanged(isPlaying: Bool) {
        musicPauseLingerTask?.cancel()
        guard !isPlaying else {
            musicPausedAt = nil
            return
        }
        musicPausedAt = .now
        musicPauseLingerTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.pausedMusicLingerDuration))
            guard let self, !Task.isCancelled else { return }
            self.musicPausedAt = nil
            self.reconcileCompactMusicView()
        }
    }

    /// Closed-notch music pill while agents are idle and music is playing
    /// (or was paused moments ago).
    var shouldShowCompactMusicView: Bool {
        notchStatus != .opened && agentsAreIdle && hasClosedMusicPresence
            && tools.closedActivity?.outranksMusic != true
    }

    /// Album art for the live activity's music chip (agents working while
    /// music plays).
    var islandMusicChipArt: NSImage? {
        isMusicPlaybackActive ? playerManager.track.nsAlbumArt : nil
    }

    var isIslandInactive: Bool {
        agentsAreIdle && !shouldShowCompactMusicView && calendar.headsUp == nil
            && finishedPeekSessionID == nil && tools.closedActivity?.keepsNotchVisible != true
    }

    /// Collapse the closed notch when nothing needs the surface: no running or
    /// attention sessions, no active music playback (paused is fine), no
    /// transient track notification, and no finished peek (the last agent
    /// finishing leaves everything idle, which hid its own "finished").
    /// Peek-on-hover still reveals the pill. Off when the user keeps the
    /// notch visible while idle.
    var shouldHideClosedNotch: Bool {
        !appearancePreferences(for: activeAppearanceProfile).keepVisibleWhenIdle
            && notchStatus != .opened
            && musicNotificationTrack == nil
            && agentsAreIdle
            && !hasClosedMusicPresence
            && calendar.headsUp == nil
            && finishedPeekSessionID == nil
            && tools.closedActivity?.keepsNotchVisible != true
    }

    var shouldAutoHideIsland: Bool {
        appearancePreferences(for: activeAppearanceProfile).autoHideWhenInactive && isIslandInactive
    }

    /// True when the closed pill should slide off-screen (empty state, user
    /// pref, or a display too small to spare the menu bar's room).
    var shouldCollapseClosedNotch: Bool {
        isOverlayDisplayFullscreen || shouldHideClosedNotch || shouldAutoHideIsland
            || (hideOnSmallDisplays && isOverlayDisplaySmall)
    }

    var isPeeking: Bool {
        shouldCollapseClosedNotch && isMouseInsideClosedArea
    }

    /// True when the overlay's target display is in a native fullscreen space.
    var isOverlayDisplayFullscreen: Bool = false

    func notePointerInsideClosedArea() {
        isMouseInsideClosedArea = true
    }

    func notePointerExitedClosedArea() {
        isMouseInsideClosedArea = false
    }

    var sessions: [AgentSession] {
        state.sessions
    }

    var allSessions: [AgentSession] {
        state.sessions
    }

    /// Measured by SwiftUI GeometryReader in notification mode. Used by panel controller for sizing.
    /// Uses a tolerance of 2pt to avoid infinite layout loops caused by floating-point jitter
    /// in GeometryReader measurements across consecutive layout passes.
    var measuredNotificationContentHeight: CGFloat = 0 {
        didSet {
            let delta = abs(measuredNotificationContentHeight - oldValue)
            if delta >= 2, measuredNotificationContentHeight > 0 {
                DispatchQueue.main.async { [weak self] in
                    self?.overlay.refreshOverlayPlacementIfVisible()
                }
            }
        }
    }

    /// Measured by SwiftUI GeometryReader in Agents tab.
    var measuredAgentsContentHeight: CGFloat = 0 {
        didSet {
            let delta = abs(measuredAgentsContentHeight - oldValue)
            if delta >= 2, measuredAgentsContentHeight > 0 {
                DispatchQueue.main.async { [weak self] in
                    self?.overlay.refreshOverlayPlacementIfVisible()
                }
            }
        }
    }

    /// Tallest the Agents tab's list may be measured at before it has to
    /// scroll inside the panel (the window never grows past the screen).
    var agentsContentHeightCap: CGFloat? {
        overlay.overlayPanelController.agentsContentHeightCap()
    }

    /// Measured by SwiftUI from the System tab's natural content height.
    var measuredSystemContentHeight: CGFloat = 0 {
        didSet {
            let delta = abs(measuredSystemContentHeight - oldValue)
            if delta >= 2, measuredSystemContentHeight > 0 {
                DispatchQueue.main.async { [weak self] in
                    self?.overlay.refreshOverlayPlacementIfVisible()
                }
            }
        }
    }

    /// Measured by SwiftUI from the Gadgets tab's natural content height.
    var measuredGadgetsContentHeight: CGFloat = 0 {
        didSet {
            let delta = abs(measuredGadgetsContentHeight - oldValue)
            if delta >= 2, measuredGadgetsContentHeight > 0 {
                DispatchQueue.main.async { [weak self] in
                    self?.overlay.refreshOverlayPlacementIfVisible()
                }
            }
        }
    }

    /// The Tools and Shelf tabs' natural content heights.
    var measuredToolContentHeights: [IslandTab: CGFloat] = [:] {
        didSet {
            let tab = islandActiveTab
            guard abs((measuredToolContentHeights[tab] ?? 0) - (oldValue[tab] ?? 0)) >= 2 else { return }
            DispatchQueue.main.async { [weak self] in
                self?.overlay.refreshOverlayPlacementIfVisible()
            }
        }
    }

    /// The Usage & Limits page, over the tabs.
    var measuredUsagePageHeight: CGFloat = 0 {
        didSet {
            guard abs(measuredUsagePageHeight - oldValue) >= 2 else { return }
            DispatchQueue.main.async { [weak self] in
                self?.overlay.refreshOverlayPlacementIfVisible()
            }
        }
    }

    /// The cards under the Agents tab's empty state (with sessions they're
    /// part of the measured list).
    var measuredAgentsSlotHeight: CGFloat = 0 {
        didSet {
            guard abs(measuredAgentsSlotHeight - oldValue) >= 2 else { return }
            DispatchQueue.main.async { [weak self] in
                self?.overlay.refreshOverlayPlacementIfVisible()
            }
        }
    }

    /// The Music tab's extras (lyrics, equalizer), under its controls.
    var measuredMusicSlotHeight: CGFloat = 0 {
        didSet {
            guard abs(measuredMusicSlotHeight - oldValue) >= 2 else { return }
            DispatchQueue.main.async { [weak self] in
                self?.overlay.refreshOverlayPlacementIfVisible()
            }
        }
    }

    var completionFlashSessionID: String?
    @ObservationIgnored private var completionFlashEnd: Task<Void, Never>?

    /// Lights a just-finished session for two seconds from now, however
    /// recently it was lit before.
    private func flashCompletion(sessionID: String) {
        completionFlashSessionID = sessionID
        completionFlashEnd?.cancel()
        completionFlashEnd = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.completionFlashSessionID = nil
        }
    }

    /// When the current notification card appeared (open or rotate). Keyboard
    /// control uses it to keep a bare Return from approving a card the user
    /// has not had time to read.
    @ObservationIgnored var notificationCardShownAt: Date?

    /// A new approval / question replacing the content of the card already
    /// on screen (parallel prompts in one session) counts as freshly shown,
    /// so a stray Return meant for the terminal can't approve a request that
    /// has been visible for less than the ⏎ guard.
    func restartCardRevealIfContentReplaced(sessionID: String, by event: AgentEvent) {
        switch event {
        case .permissionRequested, .questionAsked:
            break
        default:
            return
        }
        guard notchStatus == .opened,
              notchOpenReason == .notification,
              activeIslandCardSession?.id == sessionID else { return }
        notificationCardShownAt = Date()
    }

    var musicNotificationTrack: PlayerTrack?

    var surfacedSessions: [AgentSession] {
        sessionBuckets.primary
    }

    var recentSessions: [AgentSession] {
        sessionBuckets.overflow
    }

    var islandListSessions: [AgentSession] {
        islandSessionSections.flatMap(\.sessions)
    }

    // List-only dismissal. Never remove an agent from monitoring or from the bridge.
    private var hiddenIdleIDs: Set<String> = []

    func clearIdleSessions(_ displayed: [AgentSession]) {
        let dates = Dictionary(uniqueKeysWithValues: displayed.map { ($0.id, $0.islandActivityDate) })
        let now = Date.now
        for session in surfacedSessions where dates[session.id] == session.islandActivityDate
            && session.isStaleCompletedForIsland(at: now, threshold: completedStaleThreshold.seconds) {
            hiddenIdleIDs.insert(session.id)
        }
    }

    /// Nothing is left in the list because the idle ones were cleared.
    var hasOnlyClearedSessions: Bool { !hiddenIdleIDs.isEmpty && islandListSessions.isEmpty }

    func showClearedSessions() { hiddenIdleIDs = [] }

    var islandSessionSections: [IslandSessionSection] {
        sessionSections(at: .now)
    }

    func sessionSections(at date: Date) -> [IslandSessionSection] {
        let threshold = completedStaleThreshold.seconds
        var active: [AgentSession] = []
        var idle: [AgentSession] = []
        for session in sortIslandSessions(surfacedSessions) {
            if session.isStaleCompletedForIsland(at: date, threshold: threshold) {
                if !hiddenIdleIDs.contains(session.id) { idle.append(session) }
            } else {
                active.append(session)
            }
        }
        // Keep a single idle row directly actionable. Multiple idle sessions
        // share one stack even when the other rows are grouped by project.
        if idle.count == 1 && islandSessionGroup != .state {
            active.append(contentsOf: idle)
            idle.removeAll()
        }
        var sections = groupedActiveSections(active)
        if !idle.isEmpty {
            sections.append(IslandSessionSection(id: "state-idle", title: "island.section.idle", sessions: idle))
        }
        return sections
    }

    private func groupedActiveSections(_ sessions: [AgentSession]) -> [IslandSessionSection] {
        guard !sessions.isEmpty else { return [] }
        switch islandSessionGroup {
        case .none:
            return [
                IslandSessionSection(
                    id: "all",
                    title: "island.section.sessions",
                    sessions: sessions
                )
            ]
        case .state:
            return stateGroupedSections(for: sessions)
        case .agent:
            return AgentTool.allCases.compactMap { tool in
                let list = sessions.filter { $0.tool == tool }
                guard !list.isEmpty else { return nil }
                return IslandSessionSection(id: "agent-\(tool.rawValue)", title: tool.displayName, sessions: list)
            }
        case .project:
            let names = Set(sessions.map(projectGroupName(for:))).sorted {
                $0.localizedStandardCompare($1) == .orderedAscending
            }
            return names.compactMap { name in
                let list = sessions.filter { projectGroupName(for: $0) == name }
                guard !list.isEmpty else { return nil }
                return IslandSessionSection(id: "project-\(name)", title: name, sessions: list)
            }
        }
    }

    var liveSessionCount: Int {
        surfacedSessions.count
    }

    var liveAttentionCount: Int {
        surfacedSessions.filter { $0.phase.requiresAttention }.count
    }

    var liveRunningCount: Int {
        surfacedSessions.filter { $0.phase == .running }.count
    }

    private func sortIslandSessions(_ sessions: [AgentSession]) -> [AgentSession] {
        switch islandSessionSort {
        case .attention:
            return sessions
        case .lastUpdate:
            return sessions.sorted { lhs, rhs in
                if lhs.islandActivityDate == rhs.islandActivityDate {
                    return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
                }
                return lhs.islandActivityDate > rhs.islandActivityDate
            }
        }
    }

    private func stateGroupedSections(for sessions: [AgentSession]) -> [IslandSessionSection] {
        let definitions: [(id: String, title: String, include: (AgentSession) -> Bool)] = [
            ("approval", "island.section.needsApproval", { $0.phase == .waitingForApproval }),
            ("answer", "island.section.needsAnswer", { $0.phase == .waitingForAnswer }),
            ("running", "island.section.inProgress", { $0.phase == .running }),
            ("done", "island.section.justDone", { $0.phase == .completed }),
        ]

        return definitions.compactMap { definition in
            let list = sessions.filter(definition.include)
            guard !list.isEmpty else { return nil }
            return IslandSessionSection(id: "state-\(definition.id)", title: definition.title, sessions: list)
        }
    }

    func projectGroupName(for session: AgentSession) -> String {
        if let workspace = session.jumpTarget?.workspaceName.trimmingCharacters(in: .whitespacesAndNewlines),
           !workspace.isEmpty {
            return workspace
        }

        let title = session.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return session.tool.displayName }

        let pieces = title.split(separator: "·", maxSplits: 1).map {
            String($0).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return pieces.last?.isEmpty == false ? pieces.last! : title
    }

    // MARK: - v6 closed-island derivation

    /// The aggregate UnifiedBars state for the closed island. Waiting beats
    /// running; everything else is idle. Completed sessions are absorbed
    /// directly into idle so the pill never stops on a tick glyph.
    var islandClosedMode: UnifiedBars.Mode {
        let sessions = surfacedSessions
        if sessions.contains(where: { $0.phase.requiresAttention }) { return .waiting }
        if sessions.contains(where: { $0.phase == .running })       { return .running }
        return .idle
    }

    /// Whether the notch draws its outward top curve on the active display.
    var islandNotchTopCurve: Bool {
        get { appearancePreferences(for: activeAppearanceProfile).topCurve }
        set { updateAppearancePreferences(for: activeAppearanceProfile) { $0.topCurve = newValue } }
    }

    /// The character's tint when "Color by agent" is on: the brand color of
    /// the agent the pill is about (live activity first, then the spotlight
    /// session). `nil` keeps the paper ink.
    var islandClosedGlyphTint: Color? {
        guard appearancePreferences(for: activeAppearanceProfile).colorByAgent else { return nil }
        let session = islandLiveActivity.flatMap { state.session(id: $0.sessionID) }
            ?? islandClosedSpotlight
        guard let session else { return nil }
        return Color(hex: session.tool.brandColorHex)
    }

    /// The spotlight session powering the center label (if any). Attention
    /// sessions first, then the most recent running one, then whatever's
    /// first.
    var islandClosedSpotlight: AgentSession? {
        surfacedSessions.first(where: { $0.phase.requiresAttention })
            ?? surfacedSessions.first(where: { $0.phase == .running })
            ?? surfacedSessions.first
    }

    /// Text to show in the closed island's center label. Respects the
    /// `islandCenterLabel` user preference.
    func islandClosedLabel() -> String? {
        guard islandCenterLabel != .off,
              let session = islandClosedSpotlight else { return nil }

        switch islandCenterLabel {
        case .off:
            return nil
        case .sessionName:
            let workspace = session.jumpTarget?.workspaceName ?? ""
            if !workspace.isEmpty { return workspace }
            return session.title.isEmpty ? session.tool.displayName : session.title
        case .agentAction:
            let action = session.displayCurrentToolName
            if let action, !action.isEmpty {
                return "\(session.tool.displayName) · \(action)"
            }
            return session.tool.displayName
        }
    }

    /// Right-slot payload derived from the user's `islandRightSlot`
    /// preference and current live state. Returns nil when the preference
    /// is `.none` or there's nothing meaningful to show.
    func islandClosedRightSlotContent() -> IslandRightSlotContent? {
        let sessions = surfacedSessions
        // A running timer or download says more than how many sessions there
        // are; an ambient mark only fills an empty slot.
        let tool = tools.closedActivity
        if let tool, tool.keepsNotchVisible || agentsAreIdle { return .tool(tool) }
        switch islandRightSlot {
        case .none:
            return nil
        case .count:
            let n = sessions.count
            guard n > 0 else { return nil }
            return .count(n)
        case .agents:
            // Display order = order-of-first-observation-in-the-island. A
            // session that later flips visibility (e.g. attachment churn,
            // completed↔running) keeps its existing slot instead of being
            // reshuffled by session.firstSeenAt, which tracks the historical
            // event time and can be older than visible peers. Bulk-observing
            // N sessions at once (e.g. at app launch) breaks the tie by
            // session.firstSeenAt so historical order is preserved.
            stampAgentsGridObservationTickets(for: sessions)
            let ordered = sessions.sorted { a, b in
                let ta = _agentsGridObservedSequence[a.id] ?? .max
                let tb = _agentsGridObservedSequence[b.id] ?? .max
                if ta != tb { return ta < tb }
                return a.id < b.id
            }
            var cells: [AgentGridCell] = []
            if ordered.count <= 9 {
                cells = ordered.map(Self.agentsGridCell(for:))
            } else {
                cells = ordered.prefix(7).map(Self.agentsGridCell(for:))
                cells.append(.overflow(ordered.count - 7))
            }
            return cells.isEmpty ? nil : .agents(cells)
        }
    }

    private func stampAgentsGridObservationTickets(for sessions: [AgentSession]) {
        let newcomers = sessions.filter { _agentsGridObservedSequence[$0.id] == nil }
        guard !newcomers.isEmpty else { return }
        let orderedNewcomers = newcomers.sorted { a, b in
            if a.firstSeenAt != b.firstSeenAt { return a.firstSeenAt < b.firstSeenAt }
            return a.id < b.id
        }
        for session in orderedNewcomers {
            _agentsGridObservedSequence[session.id] = _agentsGridNextTicket
            _agentsGridNextTicket += 1
        }
    }

    private func pruneAgentsGridObservationTicketsIfNeeded() {
        guard _agentsGridObservedSequence.count > Self.agentsGridObservedSequenceLimit else {
            return
        }

        let liveIDs = Set(state.sessions.map(\.id))
        let retainedHistoricalCapacity = max(Self.agentsGridObservedSequenceLimit - liveIDs.count, 0)
        let retainedHistoricalIDs = _agentsGridObservedSequence
            .filter { !liveIDs.contains($0.key) }
            .sorted { $0.value > $1.value }
            .prefix(retainedHistoricalCapacity)
            .map(\.key)
        let retainedIDs = liveIDs.union(retainedHistoricalIDs)
        _agentsGridObservedSequence = _agentsGridObservedSequence.filter {
            retainedIDs.contains($0.key)
        }
    }

    private static func agentsGridCell(for session: AgentSession) -> AgentGridCell {
        let color = Color(hex: session.tool.brandColorHex) ?? .gray
        let state: AgentGridCellState
        if session.phase.requiresAttention {
            state = .waiting
        } else if session.phase == .running {
            state = .running
        } else {
            state = .idle
        }
        return .session(color: color, state: state)
    }

    var shouldShowSessionBootstrapPlaceholder: Bool {
        isResolvingInitialLiveSessions
            && liveSessionCount == 0
            && state.sessions.contains(where: \.isTrackedLiveSession)
    }

    var focusedSession: AgentSession? {
        state.session(id: selectedSessionID) ?? surfacedSessions.first ?? state.activeActionableSession ?? state.sessions.first
    }

    var activeIslandCardSession: AgentSession? {
        guard let sessionID = islandSurface.sessionID else {
            return nil
        }

        return state.session(id: sessionID)
    }

    func startIfNeeded(
        startBridge: Bool = true,
        shouldPerformBootAnimation: Bool = true,
        loadRuntimeState: Bool = true
    ) {
        guard !hasStarted else {
            return
        }
        hasStarted = true

        if loadRuntimeState {
            isResolvingInitialLiveSessions = true

            Task.detached(priority: .userInitiated) { [weak self] in
                guard let self else { return }
                let payload = self.discovery.loadStartupDiscoveryPayload()
                await MainActor.run {
                    self.applyStartupDiscoveryPayload(payload)
                }
            }

            // These are already async or lightweight — safe to start immediately.
            hooks.refreshCodexHookStatus()
            hooks.refreshClaudeHookStatus()
            hooks.refreshCCForkHookStatuses()
            hooks.refreshOpenCodePluginStatus()
            hooks.refreshCursorHookStatus()
            hooks.refreshClaudeUsageState()
            hooks.refreshGeminiUsageState()
            hooks.startClaudeUsageMonitoringIfNeeded()
            hooks.startGeminiUsageMonitoringIfNeeded()
            // Re-applies a saved fan setting; does nothing in Automatic.
            fans.start()
            tools.activate(model: self)
            startDotStudio()
            watchesUsage = true
            watchCodexUsage()
        } else {
            isResolvingInitialLiveSessions = false
        }
        refreshOverlayDisplayConfiguration()
        ensureOverlayPanel()
        if shouldPerformBootAnimation {
            performBootAnimation()
        }
        if loadRuntimeState {
            evaluateWhatsNewOnLaunch()
            watchForNewYear()
        }

        guard startBridge else {
            isBridgeReady = false
            lastActionMessage = loadRuntimeState
                ? "Harness mode active. Bridge startup skipped."
                : "Deterministic harness mode active. Runtime discovery and bridge startup skipped."
            harnessRuntimeMonitor?.recordMilestone("bridgeSkipped", message: lastActionMessage)
            return
        }

        startBridgeServer()
    }

    /// Without the bridge no hook reaches the app: agents keep running but
    /// the notch sees none of it, so this is one failure that stays on
    /// screen (`bridgeStartFailed`, shown in the Agents tab) until it's fixed.
    private func startBridgeServer() {
        do {
            try bridgeStarter()
            bridgeStartFailed = false
            connectBridgeObserver()
        } catch {
            isBridgeReady = false
            bridgeStartFailed = true
            lastActionMessage = "Failed to start local bridge: \(error.localizedDescription)"
            harnessRuntimeMonitor?.recordMilestone("bridgeStartFailed", message: lastActionMessage)
            post(AppNotice(
                message: "NotchTune can't hear your agents: its local bridge didn't start.",
                actionTitle: "Try Again",
                action: .retryBridge
            ))
        }
    }

    // MARK: - Bridge observer connection

    private static let bridgeReconnectDelay: Duration = .seconds(2)
    private static let bridgeMaxReconnectDelay: Duration = .seconds(30)

    private func connectBridgeObserver() {
        bridgeTask?.cancel()
        bridgeReconnectTask?.cancel()

        // Explicitly disconnect the old client so its DispatchSource is
        // cancelled deterministically rather than relying on dealloc timing.
        bridgeClient.disconnect()

        // Create a fresh client for each connection attempt so we don't
        // have to worry about stale file-descriptor state.
        let client = LocalBridgeClient()
        bridgeClient = client

        let stream: AsyncThrowingStream<AgentEvent, Error>
        do {
            stream = try client.connect()
        } catch {
            isBridgeReady = false
            lastActionMessage = "Failed to connect bridge observer: \(error.localizedDescription)"
            scheduleBridgeReconnect()
            return
        }

        // A single task handles both registration and event consumption so
        // there is no untracked task that could race with a reconnect.
        bridgeTask = Task { [weak self] in
            guard let self else { return }

            do {
                try await client.send(.registerClient(role: .observer))
                self.isBridgeReady = true
                self.lastActionMessage = "Bridge ready. Waiting for Claude and Codex hook events."
                self.harnessRuntimeMonitor?.recordMilestone("bridgeReady", message: self.lastActionMessage)
            } catch {
                guard !Task.isCancelled else { return }
                self.isBridgeReady = false
                self.lastActionMessage = "Failed to register bridge observer: \(error.localizedDescription)"
                self.harnessRuntimeMonitor?.recordMilestone(
                    "bridgeRegistrationFailed",
                    message: self.lastActionMessage
                )
                self.scheduleBridgeReconnect()
                return
            }

            do {
                for try await event in stream {
                    self.applyTrackedEvent(event)
                }
            } catch {}

            // Stream ended (server closed our connection or transient error).
            // Mark as disconnected and schedule reconnection.
            guard !Task.isCancelled else { return }
            self.isBridgeReady = false
            self.lastActionMessage = "Bridge observer disconnected. Reconnecting…"
            self.harnessRuntimeMonitor?.recordMilestone("bridgeDisconnected", message: self.lastActionMessage)
            self.scheduleBridgeReconnect()
        }
    }

    private func scheduleBridgeReconnect() {
        bridgeReconnectTask?.cancel()
        bridgeReconnectTask = Task { [weak self] in
            var delay = Self.bridgeReconnectDelay
            while !Task.isCancelled {
                try? await Task.sleep(for: delay)
                guard let self, !Task.isCancelled else { return }
                self.connectBridgeObserver()
                // If we're now connected, stop retrying.
                if self.isBridgeReady { return }
                delay = min(delay * 2, Self.bridgeMaxReconnectDelay)
            }
        }
    }

    func select(sessionID: String) {
        selectedSessionID = sessionID
    }

    // MARK: - Overlay forwarding

    func toggleOverlay() { overlay.toggleOverlay() }
    func notchOpen(reason: NotchOpenReason, surface: IslandSurface = .sessionList()) { overlay.notchOpen(reason: reason, surface: surface) }
    func notchClose() { overlay.notchClose() }

    // MARK: - Onboarding live appearance preview

    /// Opens the REAL island (pinned) so the personalize step previews glass,
    /// tint, and character changes on the actual notch instead of a mock.
    func beginAppearanceLivePreview() {
        overlay.keepsIslandOpenForPreview = true
        if notchStatus != .opened {
            notchOpen(reason: .click)
        }
    }

    func endAppearanceLivePreview() {
        guard overlay.keepsIslandOpenForPreview else { return }
        overlay.keepsIslandOpenForPreview = false
        if notchStatus == .opened {
            notchClose()
        }
    }

    // MARK: - Onboarding tour

    /// Starts (or restarts) the guided notch tour. The island closes first so
    /// the tour always begins from the hover-to-open step.
    func startOnboardingTour() {
        if notchStatus == .opened {
            notchClose()
        }
        islandActiveTab = .agents
        tour.start(model: self)
    }

    /// Seeds the tour's fake approval session. Additive — real (restored or
    /// live) sessions are untouched, and `.demo` origin is excluded from every
    /// registry persistence path, so nothing survives a quit.
    func insertTourDemoSession() {
        let now = Date()
        let demo = AgentSession(
            id: OnboardingTourController.demoSessionID,
            title: "Claude Code · demo",
            tool: .claudeCode,
            origin: .demo,
            attachmentState: .attached,
            phase: .waitingForApproval,
            summary: "Allow Claude Code to edit Welcome.swift?",
            updatedAt: now,
            permissionRequest: PermissionRequest(
                title: "Approve file edit",
                summary: "Allow Claude Code to edit Welcome.swift?",
                affectedPath: "Sources/Welcome.swift",
                primaryActionTitle: "Allow",
                secondaryActionTitle: "Deny"
            ),
            claudeMetadata: ClaudeSessionMetadata(
                initialUserPrompt: "Show me around NotchTune.",
                lastUserPrompt: "Polish the welcome screen copy.",
                lastAssistantMessage: "Ready to edit Welcome.swift — needs your approval.",
                currentTool: "Edit",
                currentToolInputPreview: "Sources/Welcome.swift"
            )
        )
        state.insertSession(demo)
        selectedSessionID = demo.id
    }

    func removeTourDemoSession() {
        let removed = state.removeSessions(where: \.isDemoSession)
        if removed, selectedSessionID == OnboardingTourController.demoSessionID {
            selectedSessionID = nil
            synchronizeSelection()
        }
    }

    /// Rewrites the demo session into a small completed win after the user
    /// resolves its approval.
    func completeTourDemoSession() {
        guard var demo = state.session(id: OnboardingTourController.demoSessionID) else { return }
        demo.phase = .completed
        demo.permissionRequest = nil
        demo.summary = "Approvals resolved right from the notch — just like that."
        demo.updatedAt = Date()
        state.insertSession(demo)
    }
    func presentMusicTrackNotification(track: PlayerTrack) {
        overlay.presentMusicTrackNotification(track: track)
    }

    func reconcileCompactMusicView() {
        guard hasFinishedInit else { return }
        overlay.reconcileCompactMusicView()
    }

    func refreshMusicNotificationAlbumArtIfNeeded(from track: PlayerTrack) {
        guard let notificationTrack = musicNotificationTrack,
              notificationTrack.matchesMetadata(track) else {
            return
        }
        var updated = notificationTrack
        updated.albumArt = track.albumArt
        updated.nsAlbumArt = track.nsAlbumArt
        updated.avgAlbumColor = track.avgAlbumColor
        withAnimation(V6ClosedMusicSurfaceMetrics.morphAnimation) {
            musicNotificationTrack = updated
        }
    }
    func performBootAnimation() { overlay.performBootAnimation() }
    func ensureOverlayPanel() { overlay.ensureOverlayPanel() }
    func showOverlay() { overlay.showOverlay() }
    func hideOverlay() { overlay.hideOverlay() }
    func expandNotificationToSessionList(clearExpansion: Bool = false) {
        overlay.expandNotificationToSessionList(clearExpansion: clearExpansion)
    }

    // MARK: - Completion toast rotation

    /// Completion timestamps the toast has already shown, keyed by session.
    /// A later completion counts as unseen again.
    private(set) var completionToastShownAt: [String: Date] = [:]

    /// When each session last finished a turn the toast may show: a fresh
    /// completion that is neither an interrupt nor a session end (those
    /// never bump the notch). "Unseen" is judged against this, not
    /// `updatedAt`, which every later event (idle prompt, metadata) bumps.
    @ObservationIgnored private var toastableCompletionAt: [String: Date] = [:]

    private func noteToastableCompletion(_ payload: SessionCompleted) {
        let isToastable = payload.isInterrupt != true && payload.isSessionEnd != true
        toastableCompletionAt[payload.sessionID] = isToastable ? Date() : nil
    }

    func markCompletionToastShown(for sessionID: String) {
        guard let session = state.session(id: sessionID), session.phase == .completed else {
            return
        }
        completionToastShownAt[sessionID] = toastableCompletionAt[sessionID] ?? Date()
    }

    /// Every session leaves its times here; they go when it does.
    private func forgetRemovedSessions() {
        toastableCompletionAt = toastableCompletionAt.filter { state.session(id: $0.key) != nil }
        let shown = completionToastShownAt.filter { state.session(id: $0.key) != nil }
        if shown.count != completionToastShownAt.count { completionToastShownAt = shown }
    }

    /// Recently finished sessions, newest first, that the toast can rotate
    /// through. Stale completions (past the appearance threshold) drop out.
    var completionToastRing: [AgentSession] {
        let now = Date.now
        return allSessions
            .filter { session in
                session.phase == .completed
                    && !session.isStaleCompletedForIsland(at: now, threshold: completedStaleThreshold.seconds)
            }
            .sorted { $0.islandActivityDate > $1.islandActivityDate }
    }

    var completionToastQueuePosition: CompletionToastQueuePosition? {
        guard let currentID = islandSurface.sessionID else { return nil }
        let ring = completionToastRing
        guard ring.count > 1, let index = ring.firstIndex(where: { $0.id == currentID }) else {
            return nil
        }
        return CompletionToastQueuePosition(index: index, count: ring.count)
    }

    /// The next completed session the toast has not shown yet (or has shown
    /// only for an older completion), excluding the one on screen.
    var nextUnseenCompletedSessionID: String? {
        let currentID = islandSurface.sessionID
        return completionToastRing.first { session in
            guard session.id != currentID,
                  let completedAt = toastableCompletionAt[session.id] else { return false }
            guard let shownAt = completionToastShownAt[session.id] else { return true }
            return completedAt > shownAt
        }?.id
    }

    func rotateCompletionToast(forward: Bool) {
        guard let currentID = islandSurface.sessionID else { return }
        let ring = completionToastRing
        guard ring.count > 1, let index = ring.firstIndex(where: { $0.id == currentID }) else {
            return
        }
        let nextIndex = (index + (forward ? 1 : ring.count - 1)) % ring.count
        overlay.rotateNotificationSurface(to: ring[nextIndex].id)
    }
    func refreshOverlayDisplayConfiguration() { overlay.refreshOverlayDisplayConfiguration() }
    func refreshOverlayPlacement() { overlay.refreshOverlayPlacement() }
    /// Runs for every agent event, so it doesn't ask the window server about
    /// full screen again: `overlay` watches for that itself.
    private func refreshOverlayPlacementIfVisible() {
        guard !isOverlayDisplayFullscreen else { return }
        overlay.refreshOverlayPlacement()
    }
    func notePointerInsideIslandSurface() { overlay.notePointerInsideIslandSurface() }
    func handlePointerExitedIslandSurface() { overlay.handlePointerExitedIslandSurface() }
    private func presentNotificationSurface(_ surface: IslandSurface) {
        if let sessionID = surface.sessionID, focusHeldSurfaces[sessionID] != nil {
            focusHeldSurfaces[sessionID] = nil
            stopWatchingFocusIfIdle()
        }
        overlay.presentNotificationSurface(surface)
    }
    private func reconcileIslandSurfaceAfterStateChange() { overlay.reconcileIslandSurfaceAfterStateChange() }
    private func dismissNotificationSurfaceIfPresent(for sessionID: String) { overlay.dismissNotificationSurfaceIfPresent(for: sessionID) }
    private func dismissOverlayForJump() { overlay.dismissOverlayForJump() }

    var shouldAutoCollapseOnMouseLeave: Bool { overlay.shouldAutoCollapseOnMouseLeave }
    var autoCollapseOnMouseLeaveRequiresPriorSurfaceEntry: Bool { overlay.autoCollapseOnMouseLeaveRequiresPriorSurfaceEntry }
    var showsNotificationCard: Bool { overlay.showsNotificationCard }
    var shouldDeferTimedNotificationAutoCollapse: Bool { overlay.shouldDeferTimedNotificationAutoCollapse }
    var hasPendingNotificationAutoCollapse: Bool { overlay.hasPendingNotificationAutoCollapse }

    /// Brief "which way did that skip go" arrows on the closed pill's right
    /// wing after a swipe.
    private(set) var musicSkipFeedback: MusicSkipFeedback?

    /// When the last swipe-to-skip fired. The track change it causes is the
    /// user's own doing: the arrows already answered it, so it neither pops
    /// the notch nor swaps an agent pill over to the music surface.
    private(set) var musicSwipeSkipAt: Date?

    /// A swipe-to-skip within the last few seconds (players report the new
    /// track a beat after the command, sometimes twice).
    var isTrackChangeFromSwipe: Bool {
        guard let musicSwipeSkipAt else { return false }
        return Date().timeIntervalSince(musicSwipeSkipAt) < 4
    }

    func showMusicSkipFeedback(_ direction: MusicSkipFeedback.Direction) {
        musicSwipeSkipAt = Date()
        let feedback = MusicSkipFeedback(direction: direction)
        withAnimation(.easeOut(duration: 0.15)) { musicSkipFeedback = feedback }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(MusicSkipFeedback.duration))
            guard let self, self.musicSkipFeedback?.id == feedback.id else { return }
            withAnimation(.easeIn(duration: 0.25)) { self.musicSkipFeedback = nil }
        }
    }

    /// Harness-only: stands in for the playing track's cover in the Music
    /// tab's album-art tint.
    var harnessMusicTintArt: NSImage?

    /// Album art tinting the opened glass on the Music tab, if any.
    var musicTabTintArt: NSImage? {
        if let harnessMusicTintArt { return harnessMusicTintArt }
        guard playerManager.isRunning, !playerManager.track.isEmpty() else { return nil }
        return playerManager.track.nsAlbumArt
    }

    /// Harness-only: a square, strongly colored cover (so a misplaced tint
    /// is obvious in captures).
    static func harnessSampleAlbumArt() -> NSImage {
        NSImage(size: NSSize(width: 600, height: 600), flipped: false) { rect in
            let gradient = NSGradient(colors: [.systemPink, .systemOrange, .systemTeal])
            gradient?.draw(in: rect, angle: 90)
            return true
        }
    }

    /// Harness-only: fixed usage numbers so captures show the header cycler.
    func seedHarnessSampleUsage() {
        let now = Date.now
        hooks.claudeUsageSnapshot = ClaudeUsageSnapshot(
            fiveHour: ClaudeUsageWindow(usedPercentage: 12, resetsAt: now.addingTimeInterval(3 * 3_600)),
            sevenDay: ClaudeUsageWindow(usedPercentage: 83, resetsAt: now.addingTimeInterval(29 * 3_600)),
            modelWeekly: [
                ClaudeModelUsageWindow(model: "fable", window: ClaudeUsageWindow(usedPercentage: 32, resetsAt: now.addingTimeInterval(29 * 3_600)))
            ]
        )
        hooks.codexUsageSnapshot = CodexUsageSnapshot(
            sourceFilePath: "harness",
            capturedAt: now,
            windows: [
                CodexUsageWindow(key: "primary", label: "5h", usedPercentage: 41, leftPercentage: 59, windowMinutes: 300, resetsAt: now.addingTimeInterval(7_200)),
                CodexUsageWindow(key: "secondary", label: "7d", usedPercentage: 22, leftPercentage: 78, windowMinutes: 10_080, resetsAt: now.addingTimeInterval(86_400 * 4)),
            ]
        )
        showCodexUsage = true
    }

    func loadDebugSnapshot(
        _ snapshot: IslandDebugSnapshot,
        presentOverlay: Bool = false,
        autoCollapseNotificationCards: Bool = false
    ) {
        state = SessionState(sessions: snapshot.sessions)
        selectedSessionID = snapshot.selectedSessionID ?? snapshot.sessions.first?.id
        lastActionMessage = "Loaded debug scenario: \(snapshot.title)."
        harnessRuntimeMonitor?.recordMilestone("scenarioLoaded", message: snapshot.title)

        overlay.applyOverlayState(from: snapshot, presentOverlay: presentOverlay, autoCollapseNotificationCards: autoCollapseNotificationCards)
    }

    /// Opens Settings, on `target` if given (`"<tab>"` or `"<tab>#<anchor>"`),
    /// otherwise where it was left.
    func showSettings(at target: String? = nil) {
        pendingSettingsTarget = target
        if let opener = openSettingsWindow {
            opener()
        } else {
            // First-launch fallback: SwiftUI's `openWindow` closure is registered
            // by `SettingsWindowContent.onAppear`, which doesn't fire until the
            // settings window renders the first time. Send the standard
            // `showSettingsWindow:` responder action (macOS 13+) so it fires
            // the `CommandGroup(.appSettings)` button that opens the window.
            NSApp.sendAction(NSSelectorFromString("showSettingsWindow:"), to: nil, from: nil)
        }
        if let target {
            NotificationCenter.default.post(name: .notchTuneSelectSettingsTab, object: target)
        }
        if HarnessHeadless.isActive {
            HarnessHeadless.parkAppWindows()
            return
        }
        if let window = NSApp.windows.first(where: { $0.title == "NotchTune Settings" }) {
            window.orderFrontRegardless()
            window.makeKey()
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func showOnboarding() {
        if let opener = openOnboardingWindow {
            opener()
            if HarnessHeadless.isActive {
                HarnessHeadless.parkAppWindows()
            } else {
                NSApp.activate(ignoringOtherApps: true)
            }
        } else {
            showSettings(at: SettingsTab.setup.rawValue)
        }
    }

    func toggleSoundMuted() {
        isSoundMuted.toggle()
    }

    func jumpToSession(_ session: AgentSession) {
        guard let jumpTarget = session.jumpTarget,
              jumpTarget.terminalApp.lowercased() != "unknown" else {
            lastActionMessage = "Cannot jump: terminal app is unknown."
            post(AppNotice(message: "Couldn't jump: NotchTune doesn't know which terminal this session is in."))
            return
        }
        jump(to: jumpTarget)
    }

    private func jump(to jumpTarget: JumpTarget?) {
        guard let jumpTarget else {
            lastActionMessage = "No jump target is available yet."
            post(AppNotice(message: "Nothing to jump to yet: this session hasn't reported its terminal."))
            return
        }

        let shouldDelayForDismissAnimation = isOverlayVisible
        let jumpAction = terminalJumpAction

        dismissOverlayForJump()
        // Cancelling doesn't stop detached work already underway, and two
        // jumps at once race for the same terminal. So each waits out the
        // one before it, and a jump replaced while waiting never runs.
        let previousJump = jumpTask
        previousJump?.cancel()
        jumpTask = Task { [weak self] in
            if shouldDelayForDismissAnimation {
                try? await Task.sleep(for: Self.jumpOverlayDismissLeadTime)
            }

            await previousJump?.value
            guard !Task.isCancelled else {
                return
            }

            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try jumpAction(jumpTarget)
                }.value

                guard !Task.isCancelled else {
                    return
                }

                self?.lastActionMessage = result.message
                if let app = result.automationDeniedApp {
                    self?.post(.automationDenied(appName: app))
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else {
                    return
                }

                self?.lastActionMessage = "Jump failed: \(error.localizedDescription)"
                self?.post(AppNotice(message: "Couldn't open \(jumpTarget.terminalApp) for that session."))
            }
        }
    }

    /// `requestID` is the request the user was looking at. When a newer one
    /// has taken its place, the answer is dropped, not applied to that one.
    func approvePermission(for sessionID: String, requestID: UUID? = nil, action: ApprovalAction) {
        guard let session = state.session(id: sessionID),
              requestID == nil || session.permissionRequest?.id == requestID else {
            return
        }
        forgetUndeliveredAnswer(for: sessionID)

        let resolution: PermissionResolution
        let message: String

        switch action {
        case .deny:
            resolution = .deny(message: "Permission denied in NotchTune.", interrupt: false)
            message = "Denying permission for \(session.title)."
        case .allowOnce:
            resolution = .allowOnce()
            message = "Approving permission for \(session.title)."
        case let .allowWithUpdates(updates):
            resolution = .allowOnce(updatedPermissions: updates)
            message = "Always allowing for \(session.title)."
        }

        state.resolvePermission(sessionID: session.id, resolution: resolution)
        let resolvedAt = state.session(id: session.id)?.updatedAt
        dismissNotificationSurfaceIfPresent(for: sessionID)
        reconcileNudgeTimers()
        synchronizeSelection()
        refreshOverlayPlacementIfVisible()

        // The onboarding tour's demo session has no live agent behind it —
        // resolve locally only, never over the bridge.
        guard !session.isDemoSession else { return }

        send(
            .resolvePermission(sessionID: session.id, resolution: resolution, requestID: session.permissionRequest?.id),
            userMessage: message,
            onFailure: { [weak self] in self?.restoreUndeliveredRequest(session, resolvedAt: resolvedAt) }
        )
    }

    func dismissSession(_ sessionID: String) {
        state.dismissSession(id: sessionID)
        dismissNotificationSurfaceIfPresent(for: sessionID)
        reconcileNudgeTimers()
        synchronizeSelection()
    }

    /// `requestID`: see `approvePermission(for:requestID:action:)`.
    func answerQuestion(for sessionID: String, requestID: UUID? = nil, answer: QuestionPromptResponse) {
        guard let session = state.session(id: sessionID),
              requestID == nil || session.questionPrompt?.id == requestID else {
            return
        }
        forgetUndeliveredAnswer(for: sessionID)

        state.answerQuestion(sessionID: session.id, response: answer)
        let resolvedAt = state.session(id: session.id)?.updatedAt
        dismissNotificationSurfaceIfPresent(for: sessionID)
        reconcileNudgeTimers()
        synchronizeSelection()
        refreshOverlayPlacementIfVisible()

        send(
            .answerQuestion(sessionID: session.id, response: answer, requestID: session.questionPrompt?.id),
            userMessage: "Sending answer for \(session.title).",
            onFailure: { [weak self] in self?.restoreUndeliveredRequest(session, resolvedAt: resolvedAt) }
        )
    }

    /// The UI moves on the moment the user answers, but the agent stays
    /// blocked until the command gets through. If it didn't, the session goes
    /// back to waiting and the card returns. Anything newer than our own
    /// answer means the agent has moved on regardless.
    private func restoreUndeliveredRequest(_ original: AgentSession, resolvedAt: Date?) {
        guard let current = state.session(id: original.id), current.updatedAt == resolvedAt else {
            return
        }

        state.restoreRequest(from: original)
        anchorAttentionStart(for: original.id)
        if nudgeSettings.isEnabled {
            scheduleIdleNudgeIfNeeded(for: original.id)
        }
        synchronizeSelection()
        // The card first: over a notice it would take its place, and the
        // notice would count as seen.
        let surface = IslandSurface.sessionList(actionableSessionID: original.id)
        if notificationSurfaceIsEligibleForPresentation(surface, ingress: .bridge) {
            presentNotificationSurface(surface)
        }
        post(AppNotice(message: lang.t("notice.answerNotDelivered", original.tool.displayName)))
        // The one on screen: `post` keeps an earlier one that says the same.
        undeliveredAnswer = notice.map { (original.id, $0.id) }
    }

    /// Answering again makes "wasn't delivered, still waiting" untrue.
    private func forgetUndeliveredAnswer(for sessionID: String) {
        guard let undelivered = undeliveredAnswer, undelivered.sessionID == sessionID else { return }
        undeliveredAnswer = nil
        if notice?.id == undelivered.noticeID { dismissNotice() }
    }

    /// The card stays up until the reply has landed: a failed send puts the
    /// text back in the field (`unsentReplies`) instead of losing it.
    func replyToSession(_ session: AgentSession, text: String) {
        unsentReplies[session.id] = nil
        lastActionMessage = "Sending reply to \(session.title)…"

        Task { [weak self, replySender] in
            let success = await Task.detached(priority: .userInitiated) {
                replySender(text, session)
            }.value

            guard let self else { return }
            guard success else {
                self.unsentReplies[session.id] = text
                self.lastActionMessage = "Failed to send reply to \(session.title)."
                self.post(AppNotice(message: self.lang.t("notice.replyNotSent", session.completionReplyRecipientName)))
                return
            }

            self.lastActionMessage = "Sent reply to \(session.title)."
            self.dismissNotificationSurfaceIfPresent(for: session.id)
            self.synchronizeSelection()
            self.refreshOverlayPlacementIfVisible()
        }
    }


    private func send(
        _ command: BridgeCommand,
        userMessage: String,
        onFailure: (@MainActor () -> Void)? = nil
    ) {
        lastActionMessage = userMessage

        Task { [weak self] in
            guard let self else {
                return
            }

            do {
                if let bridgeCommandSender = self.bridgeCommandSender {
                    try await bridgeCommandSender(command)
                } else {
                    try await self.bridgeClient.send(command)
                }
            } catch {
                self.lastActionMessage = "Failed to send bridge command: \(error.localizedDescription)"
                onFailure?()
            }
        }
    }

    func applyTrackedEvent(
        _ event: AgentEvent,
        updateLastActionMessage: Bool = true,
        ingress: TrackedEventIngress = .bridge
    ) {
        // Snapshot whether this session was already completed before applying
        // the event. Used to suppress duplicate/stale completion notifications
        // (e.g. rollout watcher re-discovering an old completion on startup,
        // or producing a duplicate sessionCompleted that races with the bridge).
        let wasAlreadyCompleted: Bool = {
            guard case let .sessionCompleted(payload) = event else { return false }
            return state.session(id: payload.sessionID)?.phase == .completed
        }()

        // Phase before the event lands, for the running-transition bookkeeping.
        let priorPhase: SessionPhase? = event.sessionID.flatMap { state.session(id: $0)?.phase }
        // Told apart before the event overwrites what the session is waiting
        // on (see `NotificationCoalescer.decideRequest`).
        let isRepeatOfPendingRequest = event.sessionID
            .flatMap { state.session(id: $0) }?
            .isAlreadyWaiting(on: event) ?? false

        // Guard: don't let rollout events downgrade a session from completed
        // back to running. The bridge's sessionCompleted is authoritative; the
        // rollout watcher may have read the JSONL before task_complete was
        // flushed, producing a stale activityUpdated(phase: .running).
        if ingress == .rollout,
           case let .activityUpdated(payload) = event,
           payload.phase == .running,
           state.session(id: payload.sessionID)?.phase == .completed {
            return
        }

        state.apply(event)
        if let sessionID = event.sessionID {
            noteRunningTransition(sessionID: sessionID, from: priorPhase)
            restartCardRevealIfContentReplaced(sessionID: sessionID, by: event)
        }
        reconcileIslandSurfaceAfterStateChange()
        dropAnsweredHeldRequests()

        switch event {
        case let .permissionRequested(p): anchorAttentionStart(for: p.sessionID)
        case let .questionAsked(p): anchorAttentionStart(for: p.sessionID)
        default: break
        }

        // Arm an idle nudge when a session enters an attention phase.
        if nudgeSettings.isEnabled {
            switch event {
            case let .permissionRequested(p): scheduleIdleNudgeIfNeeded(for: p.sessionID)
            case let .questionAsked(p): scheduleIdleNudgeIfNeeded(for: p.sessionID)
            default: break
            }
        }

        // Antigravity only emits per-tool-call hooks with no turn/session end,
        // so keep its session "active" while tool events arrive and settle it to
        // idle after a quiet gap (see armAntigravitySettleTimer).
        if case let .activityUpdated(p) = event,
           p.phase == .running,
           state.session(id: p.sessionID)?.tool == .antigravity {
            armAntigravitySettleTimer(for: p.sessionID)
        } else if case let .sessionCompleted(p) = event {
            cancelAntigravitySettleTimer(for: p.sessionID)
        }

        // The pill flash is the "subtle" completion signal: immediate, silent,
        // and shown for every fresh completion. Whether the notch also opens
        // (with sound) is decided by the coalescer below, after the settle
        // window, through the single presentation path — so completions honour
        // `suppressFrontmostNotifications` like approvals and questions do.
        if case let .sessionCompleted(payload) = event, !wasAlreadyCompleted {
            noteToastableCompletion(payload)
        }
        if case let .sessionCompleted(payload) = event, !wasAlreadyCompleted, payload.isInterrupt != true, payload.isSessionEnd != true {
            flashCompletion(sessionID: payload.sessionID)
        }

        if ingress == .bridge {
            monitoring.markSessionAttached(for: event)
            monitoring.markSessionProcessAlive(for: event)
            // Re-tighten the process monitor's cadence and reconcile soon.
            monitoring.requestPromptTick()
        }
        synchronizeSelection()
        discovery.refreshCodexRolloutTracking()
        refreshOverlayPlacementIfVisible()
        discovery.scheduleCodexSessionPersistence()
        discovery.scheduleClaudeSessionPersistence()
        discovery.scheduleOpenCodeSessionPersistence()
        discovery.scheduleCursorSessionPersistence()

        if updateLastActionMessage {
            lastActionMessage = describe(event)
        }

        coalesceNotification(
            for: event,
            isRepeatOfPendingRequest: isRepeatOfPendingRequest,
            wasAlreadyCompleted: wasAlreadyCompleted,
            ingress: ingress
        )

        // Tear down nudges for sessions that left their attention phase.
        reconcileNudgeTimers()
    }

    // MARK: - Notification coalescing

    /// Routes a freshly applied event through `NotificationCoalescer` and acts
    /// on its decision: `.present` opens the notification surface (via the
    /// single, frontmost-aware presentation path); `.subtle` leaves only the
    /// pill flash; `.suppress` does nothing.
    /// Completions are held for the settle window first; any running or
    /// attention signal in the same group cancels the hold.
    private func coalesceNotification(
        for event: AgentEvent,
        isRepeatOfPendingRequest: Bool,
        wasAlreadyCompleted: Bool,
        ingress: TrackedEventIngress
    ) {
        guard let sessionID = event.sessionID,
              let session = state.session(id: sessionID) else {
            return
        }
        let group = NotificationGroupKey(session: session)
        let now = Date()

        switch event {
        case let .sessionCompleted(payload):
            guard !wasAlreadyCompleted,
                  payload.isInterrupt != true,
                  payload.isSessionEnd != true,
                  ingress == .bridge || !isResolvingInitialLiveSessions else {
                if payload.isInterrupt == true {
                    // The user stopped the agent themselves — they're present.
                    cancelPendingCompletion(in: group)
                }
                return
            }
            notificationCoalescer.holdCompletion(payload, group: group, now: now)
            armCompletionSettleTimer(for: group, ingress: ingress)

        case .permissionRequested, .questionAsked:
            // The session is asking for the user; whatever sibling completion
            // was pending is not the end of the task.
            cancelPendingCompletion(in: group)

            let surface = IslandSurface.sessionList(actionableSessionID: sessionID)
            let decision = notificationCoalescer.decideRequest(
                group: group,
                isRepeatOfPendingRequest: isRepeatOfPendingRequest,
                isAlreadyPresented: isNotificationSurfaceCurrentlyPresented(surface),
                now: now
            )
            guard decision == .present else { return }
            scheduleNotificationSurfacePresentationIfNeeded(surface, ingress: ingress)

        default:
            // Any signal that leaves the session active again (a new prompt,
            // a tool call, a sibling thread starting) means the group's task
            // is still going: drop the pending completion bump.
            if session.phase == .running || session.phase.requiresAttention {
                cancelPendingCompletion(in: group)
            }
        }
    }

    private func armCompletionSettleTimer(for group: NotificationGroupKey, ingress: TrackedEventIngress) {
        completionSettleTimers[group]?.cancel()
        let settleSeconds = notificationCoalescer.policy.completionSettleSeconds
        completionSettleTimers[group] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(settleSeconds))
            guard let self, !Task.isCancelled else { return }
            self.completionSettleTimers[group] = nil
            self.settleCompletion(in: group, ingress: ingress)
        }
    }

    private func settleCompletion(in group: NotificationGroupKey, ingress: TrackedEventIngress) {
        let pendingSessionID = notificationCoalescer.pendingCompletion(in: group)?.payload.sessionID
        let surface = IslandSurface.sessionList(actionableSessionID: pendingSessionID)
        guard let settled = notificationCoalescer.settleCompletion(
            in: group,
            isAlreadyPresented: isNotificationSurfaceCurrentlyPresented(surface),
            now: Date()
        ) else {
            return
        }

        // The session may have moved on during the settle window (e.g. a
        // late running signal that raced the timer); only a session that is
        // still completed gets surfaced.
        guard let session = state.session(id: settled.payload.sessionID),
              session.phase == .completed else {
            return
        }

        if settled.decision != .suppress {
            beginFinishedPeek(for: settled.payload.sessionID)
        }

        switch settled.decision {
        case .present:
            scheduleNotificationSurfacePresentationIfNeeded(surface, ingress: ingress)
        case .subtle:
            // The pill flash already ran when the completion arrived. Re-arm
            // it so the settled completion still gets its silent cue.
            flashCompletion(sessionID: settled.payload.sessionID)
            keepOutOfToastIfQuiet(session)
        case .suppress:
            break
        }
    }

    /// A completion that came too soon after another, or behind an open card,
    /// comes up by itself once a toast is done. Not one that would have been
    /// kept quiet anyway: its terminal is in front, or a meeting is on.
    private func keepOutOfToastIfQuiet(_ session: AgentSession) {
        guard session.phase == .completed, let completedAt = toastableCompletionAt[session.id] else { return }
        if calendar.isQuietingNow {
            toastableCompletionAt[session.id] = nil
            return
        }
        guard suppressFrontmostNotifications else { return }
        Task { @MainActor [weak self] in
            guard let self, await self.isOwningTerminalFocused(session),
                  self.toastableCompletionAt[session.id] == completedAt else { return }
            self.toastableCompletionAt[session.id] = nil
        }
    }

    private func cancelPendingCompletion(in group: NotificationGroupKey) {
        notificationCoalescer.cancelPendingCompletion(in: group)
        completionSettleTimers[group]?.cancel()
        completionSettleTimers[group] = nil
    }

    private func cancelAllCompletionSettleTimers() {
        completionSettleTimers.values.forEach { $0.cancel() }
        completionSettleTimers.removeAll()
    }

    /// True when `surface` is what the notch is showing right now as a
    /// notification card, in which case re-presenting would only replay the
    /// sound and restart the open animation.
    private func isNotificationSurfaceCurrentlyPresented(_ surface: IslandSurface) -> Bool {
        notchStatus == .opened
            && notchOpenReason == .notification
            && surface.isNotificationCard
            && islandSurface == surface
    }

    /// Test-only view of the coalescer's pending completions.
    func pendingCompletionSessionIDsForTests() -> [String] {
        notificationCoalescer.pendingCompletions.values.map(\.payload.sessionID).sorted()
    }

    func scheduleNotificationSurfacePresentationIfNeeded(
        _ surface: IslandSurface,
        ingress: TrackedEventIngress
    ) {
        guard let sessionID = surface.sessionID,
              let session = state.session(id: sessionID) else {
            return
        }
        guard notificationSurfaceIsEligibleForPresentation(surface, ingress: ingress) else {
            keepOutOfToastIfQuiet(session)
            return
        }

        // In a meeting: a finished task waits in the list with a quiet pill
        // flash; approvals and questions still open.
        if calendar.isQuietingNow, session.phase == .completed {
            toastableCompletionAt[sessionID] = nil
            flashCompletion(sessionID: sessionID)
            return
        }

        guard suppressFrontmostNotifications else {
            presentNotificationSurface(surface)
            return
        }

        // One per session: another agent asking meanwhile must not drop the
        // request that's still being checked.
        notificationPresentationTasks[sessionID]?.cancel()
        notificationPresentationTasks[sessionID] = Task { @MainActor [weak self] in
            guard let self else {
                return
            }

            // Tab-precise for Ghostty / Terminal / iTerm, app-level for Warp,
            // IDEs and anything else the probe can't see into.
            let isFrontmost = await self.isOwningTerminalFocused(session)
            guard !Task.isCancelled else { return }
            self.notificationPresentationTasks[sessionID] = nil
            if isFrontmost, self.state.session(id: sessionID)?.phase == .completed {
                self.toastableCompletionAt[sessionID] = nil
            }
            guard self.notificationSurfaceIsEligibleForPresentation(surface, ingress: ingress) else { return }

            guard isFrontmost else {
                self.presentNotificationSurface(surface)
                return
            }

            // Focus-aware: the user is already in this session's terminal.
            let isCompletion = self.state.session(id: sessionID)?.phase == .completed
            switch NotificationCoalescer.decisionForFrontmostSession(isCompletion: isCompletion) {
            case .subtle:
                self.flashCompletion(sessionID: sessionID)
            case .present:
                self.presentNotificationSurface(surface)
            case .suppress:
                self.holdUntilFocusLeaves(surface, sessionID: sessionID)
            }
        }
    }

    private func holdUntilFocusLeaves(_ surface: IslandSurface, sessionID: String) {
        focusHeldSurfaces[sessionID] = surface
        guard focusHeldActivationObserver == nil else { return }
        focusHeldActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.focusedAppDidChange() }
        }
    }

    /// The request was answered, in the agent's own window or here. The
    /// session may go on to finish, or ask something else: that's news of
    /// its own.
    private func dropAnsweredHeldRequests() {
        guard !focusHeldSurfaces.isEmpty else { return }
        focusHeldSurfaces = focusHeldSurfaces.filter { state.session(id: $0.key)?.hasPendingRequest == true }
        stopWatchingFocusIfIdle()
    }

    /// Going to another tab of the same terminal is no switch of apps, and
    /// nothing reports it. Runs with the process monitor, which ticks while an
    /// agent waits anyway.
    func checkHeldRequestsForTabSwitch() {
        dropAnsweredHeldRequests()
        guard !focusHeldSurfaces.isEmpty, focusHeldRecheckTask == nil,
              focusHeldTabCheckAt.map({ ContinuousClock.now - $0 >= focusHeldTabCheckInterval }) ?? true,
              let frontmost = frontmostBundleIdentifierProvider(),
              ForegroundTerminalSessionProbe.paneIntrospectableBundleIDs.contains(frontmost) else { return }
        focusHeldTabCheckAt = .now
        recheckHeldRequests(sureOfIt: true)
    }

    /// The user switched apps: an approval or question held back while its
    /// agent's window was in front opens the notch now, if it's still
    /// waiting and that window is no longer in front.
    func focusedAppDidChange() {
        guard !focusHeldSurfaces.isEmpty else { return }
        recheckHeldRequests(sureOfIt: false)
    }

    /// `sureOfIt` looks twice before letting a request out: a terminal too
    /// busy to answer looks like one with another tab in front.
    private func recheckHeldRequests(sureOfIt: Bool) {
        focusHeldRecheckTask?.cancel()
        focusHeldRecheckTask = Task { @MainActor [weak self] in
            guard let self else { return }
            self.dropAnsweredHeldRequests()
            for (sessionID, surface) in self.focusHeldSurfaces.sorted(by: { $0.key < $1.key }) {
                guard let session = self.state.session(id: sessionID) else { continue }
                var stillInFront = await self.isOwningTerminalFocused(session)
                if !stillInFront, sureOfIt {
                    stillInFront = await self.isOwningTerminalFocused(session)
                }
                guard !Task.isCancelled else { return }
                // Answered while the terminal was being asked: nothing to show.
                guard !stillInFront, self.focusHeldSurfaces[sessionID] != nil else { continue }
                self.focusHeldSurfaces[sessionID] = nil
                if self.notificationSurfaceIsEligibleForPresentation(surface, ingress: .bridge) {
                    self.presentNotificationSurface(surface)
                    break
                }
            }
            self.focusHeldRecheckTask = nil
            self.stopWatchingFocusIfIdle()
        }
    }

    private func stopWatchingFocusIfIdle() {
        guard focusHeldSurfaces.isEmpty, let observer = focusHeldActivationObserver else { return }
        NSWorkspace.shared.notificationCenter.removeObserver(observer)
        focusHeldActivationObserver = nil
    }

    private func notificationSurfaceIsEligibleForPresentation(
        _ surface: IslandSurface,
        ingress: TrackedEventIngress
    ) -> Bool {
        guard let sessionID = surface.sessionID,
              let session = state.session(id: sessionID) else {
            return false
        }

        return (ingress == .bridge || !isResolvingInitialLiveSessions)
            && (notchStatus != .opened || notchOpenReason == .notification)
            && !isNotificationSurfaceCurrentlyPresented(surface)
            && !overlay.shouldPreserveCurrentNotificationSurface(against: surface)
            && surface.matchesCurrentState(of: session)
    }

    private func synchronizeSelection() {
        let surfacedIDs = Set(surfacedSessions.map(\.id))

        if let activeAction = state.activeActionableSession {
            selectedSessionID = activeAction.id
            return
        }

        guard let selectedSessionID,
              surfacedIDs.contains(selectedSessionID),
              state.session(id: selectedSessionID) != nil else {
            self.selectedSessionID = surfacedSessions.first?.id ?? state.sessions.first?.id
            return
        }
    }

    /// Applies startup discovery results on the main thread after background I/O completes.
    private func applyStartupDiscoveryPayload(_ payload: SessionDiscoveryCoordinator.StartupDiscoveryPayload) {
        discovery.applyStartupDiscoveryPayload(payload)

        // Apply hooks binary URL and update the installed copy if the app ships a newer version.
        hooks.hooksBinaryURL = payload.hooksBinaryURL
        hooks.allowsAgentProbes = true
        hooks.updateHooksBinaryIfNeeded()

        // Auto-install missing hooks and usage bridge, then run health checks.
        if payload.hooksBinaryURL != nil {
            Task { @MainActor [weak self] in
                guard let self else { return }

                // Wait for all status reads to complete before checking install state.
                await self.hooks.refreshAllHookStatusAndWait()

                // Reconcile persisted intent with what is actually on disk. For
                // legacy users this records existing hooks as `.installed` and
                // marks first-launch as complete so onboarding does not appear
                // on upgrade. Must run after status reads and before any
                // install decision.
                self.hooks.migrateIntentStoreIfNeeded()

                if !self.firstLaunchCompleted {
                    self.showOnboarding()
                }

                // Install only hooks the user has not explicitly opted out of.
                // `shouldAutoInstall` skips `.uninstalled` agents and agents
                // whose hooks are already present — it is the single checkpoint
                // that fixes #324.
                if self.hooks.shouldAutoInstall(.claudeCode) { self.installClaudeHooks() }
                if self.hooks.shouldAutoInstall(.codex) { self.installCodexHooks() }
                if self.hooks.shouldAutoInstall(.qoder) { self.installQoderHooks() }
                if self.hooks.shouldAutoInstall(.qwenCode) { self.installQwenCodeHooks() }
                if self.hooks.shouldAutoInstall(.factory) { self.installFactoryHooks() }
                if self.hooks.shouldAutoInstall(.codebuddy) { self.installCodebuddyHooks() }
                if self.hooks.shouldAutoInstall(.openCode) { self.installOpenCodePlugin() }
                if self.hooks.shouldAutoInstall(.cursor) { self.installCursorHooks() }
                if self.hooks.shouldAutoInstall(.gemini) { self.installGeminiHooks() }
                if self.hooks.shouldAutoInstall(.antigravity) { self.installAntigravityHooks() }
                if self.hooks.shouldAutoInstall(.kimi) { self.installKimiHooks() }
                if self.hooks.shouldAutoInstall(.claudeUsageBridge) { self.installClaudeUsageBridge() }

                // Run health checks after install to detect stale paths, conflicts, etc.
                try? await Task.sleep(for: .milliseconds(500))
                await self.hooks.repairHooksIfNeeded()
            }
        }

        // Requires sessions to be loaded. The first tick reconciles them, asking
        // the terminals off the main thread: one may not be answering.
        monitoring.startMonitoringIfNeeded()
    }


    private var sessionBuckets: (primary: [AgentSession], overflow: [AgentSession]) {
        // The cache is ObservationIgnored: touch `state` anyway so a view that
        // only reads the derived lists (surfaced sessions, live activity)
        // still re-renders when sessions change, not just the first time.
        _ = state
        if let cached = _cachedSessionBuckets {
            return cached
        }
        let result = computeSessionBuckets()
        _cachedSessionBuckets = result
        return result
    }

    private func computeSessionBuckets() -> (primary: [AgentSession], overflow: [AgentSession]) {
        let now = Date.now
        let rankedSessions = state.sessions.sorted { lhs, rhs in
            let lhsScore = displayPriority(for: lhs, now: now)
            let rhsScore = displayPriority(for: rhs, now: now)

            if lhsScore == rhsScore {
                if lhs.islandActivityDate == rhs.islandActivityDate {
                    return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
                }

                return lhs.islandActivityDate > rhs.islandActivityDate
            }

            return lhsScore > rhsScore
        }

        var primary: [AgentSession] = []
        var claimedLiveAttachmentKeys: Set<String> = []

        for session in rankedSessions where session.isVisibleInIsland {
            guard !session.isSubagentSession else { continue }

            if let liveAttachmentKey = monitoring.liveAttachmentKey(for: session) {
                guard claimedLiveAttachmentKeys.insert(liveAttachmentKey).inserted else {
                    continue
                }
            }

            primary.append(session)
        }

        let primaryIDs = Set(primary.map(\.id))
        let overflow = rankedSessions.filter { !primaryIDs.contains($0.id) && !$0.isSubagentSession }
        return (primary, overflow)
    }

    private func displayPriority(for session: AgentSession, now: Date) -> Int {
        var score = 0

        let presence = session.islandPresence(at: now)

        if session.isProcessAlive {
            score += presence == .inactive ? 3_000 : 12_000
        } else if session.isDemoSession || session.phase.requiresAttention {
            score += 6_000
        }

        if session.phase.requiresAttention {
            score += 10_000
        }

        if session.currentToolName?.isEmpty == false {
            score += 6_000
        }

        if session.jumpTarget != nil {
            score += 4_000
        }

        switch session.phase {
        case .running:
            score += 2_000
        case .waitingForApproval:
            score += 1_500
        case .waitingForAnswer:
            score += 1_200
        case .completed:
            score += 600
        }

        if session.isStaleCompletedForIsland(at: now, threshold: completedStaleThreshold.seconds) {
            score -= 900
        }

        let age = now.timeIntervalSince(session.islandActivityDate)
        switch age {
        case ..<120:
            score += 500
        case ..<900:
            score += 250
        case ..<3_600:
            score += 120
        case ..<21_600:
            score += 40
        default:
            break
        }

        return score
    }

    private func describe(_ event: AgentEvent) -> String {
        switch event {
        case let .sessionStarted(payload):
            return "Session started: \(payload.title)"
        case let .activityUpdated(payload):
            return payload.summary
        case let .permissionRequested(payload):
            return payload.request.summary
        case let .questionAsked(payload):
            return payload.prompt.title
        case let .sessionCompleted(payload):
            return payload.summary
        case let .jumpTargetUpdated(payload):
            return "Jump target updated to \(payload.jumpTarget.terminalApp)."
        case let .sessionMetadataUpdated(payload):
            if let currentTool = payload.codexMetadata.currentTool {
                return "Codex is running \(currentTool)."
            }

            return payload.codexMetadata.lastAssistantMessage ?? "Codex session metadata updated."
        case let .claudeSessionMetadataUpdated(payload):
            if let currentTool = payload.claudeMetadata.currentTool {
                return "Claude is running \(currentTool)."
            }

            return payload.claudeMetadata.lastAssistantMessage ?? "Claude session metadata updated."
        case let .geminiSessionMetadataUpdated(payload):
            return payload.geminiMetadata.lastAssistantMessage ?? "Gemini session metadata updated."
        case let .antigravitySessionMetadataUpdated(payload):
            if let currentTool = payload.antigravityMetadata.currentTool {
                return "Antigravity is running \(currentTool)."
            }

            return payload.antigravityMetadata.lastAssistantMessage ?? "Antigravity session metadata updated."
        case let .openCodeSessionMetadataUpdated(payload):
            if let currentTool = payload.openCodeMetadata.currentTool {
                return "OpenCode is running \(currentTool)."
            }

            return payload.openCodeMetadata.lastAssistantMessage ?? "OpenCode session metadata updated."
        case let .cursorSessionMetadataUpdated(payload):
            if let currentTool = payload.cursorMetadata.currentTool {
                return "Cursor is running \(currentTool)."
            }

            return payload.cursorMetadata.lastAssistantMessage ?? "Cursor session metadata updated."
        case let .jumpTargetSynchronized(payload):
            return "Jump target synchronized to \(payload.jumpTarget.terminalApp)."
        case let .actionableStateResolved(payload):
            return "Actionable state resolved for session \(payload.sessionID)."
        }
    }

    func quitApplication() {
        NSApplication.shared.terminate(nil)
    }

}

// MARK: - Hex color helpers

extension String {
    var normalizedHexColorString: String {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        let raw = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        guard raw.count == 6, raw.allSatisfy(\.isHexDigit) else { return "#6E9FFF" }
        return "#\(raw.uppercased())"
    }
}

extension Color {
    init?(hex: String) {
        let raw = String(hex.normalizedHexColorString.dropFirst())
        guard let value = Int(raw, radix: 16) else { return nil }
        let red = Double((value >> 16) & 0xFF) / 255
        let green = Double((value >> 8) & 0xFF) / 255
        let blue = Double(value & 0xFF) / 255
        self = Color(red: red, green: green, blue: blue)
    }
}

// MARK: - AgentEvent helpers for notification coalescing

private extension AgentEvent {
    var sessionID: String? {
        switch self {
        case let .sessionStarted(p): p.sessionID
        case let .activityUpdated(p): p.sessionID
        case let .permissionRequested(p): p.sessionID
        case let .questionAsked(p): p.sessionID
        case let .sessionCompleted(p): p.sessionID
        case let .jumpTargetUpdated(p): p.sessionID
        case let .sessionMetadataUpdated(p): p.sessionID
        case let .claudeSessionMetadataUpdated(p): p.sessionID
        case let .geminiSessionMetadataUpdated(p): p.sessionID
        case let .antigravitySessionMetadataUpdated(p): p.sessionID
        case let .openCodeSessionMetadataUpdated(p): p.sessionID
        case let .cursorSessionMetadataUpdated(p): p.sessionID
        case let .jumpTargetSynchronized(p): p.sessionID
        case let .actionableStateResolved(p): p.sessionID
        }
    }
}
