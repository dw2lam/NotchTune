import Foundation

/// What's New: the walkthrough the notch shows once after an update, and
/// its replay from Settings → General.
extension AppModel {
    /// How long after launch the walkthrough first asks for the notch, so
    /// restored sessions are known and the boot flourish has settled.
    static let whatsNewLaunchDelay: TimeInterval = 2.5

    /// This build's version (`CFBundleShortVersionString`), nil for a bare
    /// debug binary.
    static var currentAppVersion: String? {
        #if DEBUG
        // Harness: the debug binary has no Info.plist to read a version from.
        if let version = ProcessInfo.processInfo.environment["NOTCHTUNE_HARNESS_APP_VERSION"] {
            return version
        }
        #endif
        return Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
    }

    /// The release whose notes Settings opens on: this build's, or the
    /// newest when the build has no version (dev).
    var currentWhatsNewEntry: WhatsNewEntry? {
        WhatsNew.latest(atOrBelow: Self.currentAppVersion)
    }

    /// Once per launch: queue the walkthrough after an update, or just
    /// record the version (fresh install, where onboarding's tour runs).
    func evaluateWhatsNewOnLaunch(currentVersion: String? = AppModel.currentAppVersion) {
        let decision = WhatsNew.launchDecision(
            currentVersion: currentVersion,
            lastSeenVersion: whatsNewStore.lastSeenVersion,
            isFreshInstall: !firstLaunchCompleted
        )
        if let version = decision.recordNow {
            whatsNewStore.markSeen(version)
        }
        guard let version = decision.show, let entry = WhatsNew.entry(for: version) else { return }
        whatsNew.queue(entry, fromLaunch: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.whatsNewLaunchDelay) { [weak self] in
            self?.overlay.deliverWhatsNew()
        }
    }

    /// Settings → General: walk through a release's notes in the notch again.
    func replayWhatsNew(_ entry: WhatsNewEntry? = nil, page: Int = 0) {
        guard let entry = entry ?? currentWhatsNewEntry else { return }
        whatsNew.queue(entry, page: page)
        overlay.deliverWhatsNew()
    }

    /// Harness (`NOTCHTUNE_HARNESS_WHATS_NEW`): straight into the notch,
    /// whatever else is going on.
    func presentWhatsNewForHarness(version: String?, page: Int) {
        let entry = version.flatMap { WhatsNew.entry(for: $0) } ?? currentWhatsNewEntry
        guard let entry else { return }
        whatsNew.queue(entry, page: page)
        whatsNew.didPresent()
        overlay.notchOpen(reason: .notification, surface: .whatsNew)
    }

    func closeWhatsNew() {
        guard overlay.islandSurface == .whatsNew, notchStatus == .opened else { return }
        notchClose()
    }

    /// Next card, or close after the last (Return / the Next and Done buttons).
    func advanceWhatsNew() {
        if whatsNew.isLastPage {
            closeWhatsNew()
        } else {
            whatsNew.next()
        }
    }

    func performWhatsNewAction(_ action: WhatsNewPage.Action) {
        switch action {
        case let .openIslandTab(tab):
            // Asked for by name: a tab the user had turned off comes back.
            if !isTabVisible(tab) {
                islandHiddenTabs.remove(tab)
            }
            islandActiveTab = tab
            overlay.notchOpen(reason: .click, surface: .sessionList())
        case let .openSettings(tab, anchor):
            closeWhatsNew()
            showSettings()
            let target = anchor.map { "\(tab.rawValue)#\($0)" } ?? tab.rawValue
            // `showSettings` may be what first mounts SettingsView, and the
            // tab selection is only heard once it has.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                NotificationCenter.default.post(name: .notchTuneSelectSettingsTab, object: target)
            }
        }
    }
}
