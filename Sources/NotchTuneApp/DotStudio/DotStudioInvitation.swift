import SwiftUI

/// The one time NotchTune brings DotStudio up: a popup asking whether to
/// connect, when both are on this Mac. Answered, it never comes back; folded
/// away unanswered, it's asked on two more launches and then left to
/// Settings.
@MainActor
struct DotStudioInvitation {
    static let answeredKey = "dotStudio.invitation.answered"
    static let timesKey = "dotStudio.invitation.times"
    static let most = 3

    let defaults: UserDefaults

    var isOver: Bool { defaults.bool(forKey: Self.answeredKey) || defaults.integer(forKey: Self.timesKey) >= Self.most }

    func answered() { defaults.set(true, forKey: Self.answeredKey) }
    func shown() { defaults.set(defaults.integer(forKey: Self.timesKey) + 1, forKey: Self.timesKey) }

    static func notice(for app: DotStudioLink.Installed?) -> AppNotice {
        AppNotice(
            message: "Connect DotStudio?",
            detail: "Control it from here, without its menu bar icon.",
            actionTitle: "Connect", action: .connectDotStudio, dismissTitle: "Not Now", appURL: app?.url
        )
    }
}

extension AppModel {
    /// At launch: finds DotStudio, connects if its tab is on, and asks about
    /// it a little after What's New has had its turn.
    func startDotStudio() {
        dotStudio.onChange = { [weak self] in
            self?.leaveHiddenTab()
            self?.offerDotStudio()
        }
        dotStudio.start(isOn: !islandHiddenTabs.contains(.dotStudio))
        setDotStudioPauseKey()
        leaveHiddenTab()
        // Its tab may be the first one, which wasn't known before.
        if notchStatus == .closed { islandActiveTab = fallbackTab }
        guard dotStudio.canConnect, !dotStudioInvitation.isOver else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.whatsNewLaunchDelay + 3) { [weak self] in
            self?.offerDotStudio()
        }
    }

    /// Its tab was turned on or off, wherever that was done: that's the
    /// connection too, and an answer to the popup.
    func dotStudioTabDidChange(from old: Set<IslandTab>) {
        let isOn = !islandHiddenTabs.contains(.dotStudio)
        guard isOn == old.contains(.dotStudio) else { return }
        dotStudioInvitation.answered()
        dotStudio.setOn(isOn)
        setDotStudioPauseKey()
    }

    /// Asks, if there's something to ask and nothing better on in the notch.
    func offerDotStudio() {
        guard dotStudio.canConnect, islandHiddenTabs.contains(.dotStudio), !hasOfferedDotStudio, !dotStudioInvitation.isOver,
              notice == nil, firstLaunchCompleted, !tour.isActive, !whatsNew.isPending, overlay.islandSurface != .whatsNew,
              liveAttentionCount == 0 else { return }
        hasOfferedDotStudio = true
        dotStudioInvitation.shown()
        post(DotStudioInvitation.notice(for: dotStudio.installed))
    }

    /// Yes to the popup, or Settings' button: the tab comes on, which
    /// connects, and the notch opens on it.
    func connectDotStudio() {
        dotStudioInvitation.answered()
        arrangeIslandTabs { $0.show(.dotStudio) }
        performWhatsNewAction(.openIslandTab(.dotStudio))
    }
}
