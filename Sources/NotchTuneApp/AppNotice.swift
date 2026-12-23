import Foundation

/// A failure or a blocked permission the user needs to hear about.
/// `lastActionMessage` is a log line for the harness; a notice is what
/// reaches the screen, so anything that fails after the user asked for it
/// posts one (`AppModel.post`).
struct AppNotice: Equatable, Identifiable, Sendable {
    enum Action: Equatable, Sendable {
        /// Opens that pane of System Settings → Privacy & Security.
        case openPrivacyPane(PrivacyPane)
        /// Opens NotchTune's Settings on the Setup tab.
        case openSetup
        /// Starts the local bridge again.
        case retryBridge
        /// Selects NotchTune's newest crash report in Finder.
        case showCrashReport
        /// Closes NotchTune and opens it again.
        case restart
        /// Opens the list of apps that may control others.
        case openControlSettings
        /// Puts DotStudio's controls in the notch.
        case connectDotStudio
    }

    /// The anchors of `x-apple.systempreferences:com.apple.preference.security`.
    enum PrivacyPane: String, Sendable {
        case accessibility = "Privacy_Accessibility"
        case automation = "Privacy_Automation"
        case calendars = "Privacy_Calendars"
        case camera = "Privacy_Camera"

        var settingsURL: URL? {
            URL(string: "x-apple.systempreferences:com.apple.preference.security?\(rawValue)")
        }
    }

    /// How long a notice stays on screen. One with an action outlives this:
    /// its toast still folds away, but the banner waits in the open panel
    /// until the user acts on it or dismisses it.
    static let displayDuration: TimeInterval = 8

    let id: UUID
    /// One plain sentence: what went wrong, for this user, right now.
    var message: String
    /// What saying yes would do, for a question.
    var detail: String?
    var actionTitle: String?
    var action: Action?
    /// The word for no, in place of the cross.
    var dismissTitle: String?
    /// The app it's about: its icon stands in for the warning sign.
    var appURL: URL?

    init(
        message: String, detail: String? = nil, actionTitle: String? = nil, action: Action? = nil,
        dismissTitle: String? = nil, appURL: URL? = nil
    ) {
        id = UUID()
        self.message = message
        self.detail = detail
        self.actionTitle = actionTitle
        self.action = action
        self.dismissTitle = dismissTitle
        self.appURL = appURL
    }

    /// macOS is refusing NotchTune's Apple Events for `appName`.
    static func automationDenied(appName: String) -> AppNotice {
        AppNotice(
            message: "Allow NotchTune to control \(appName) to jump to the right tab.",
            actionTitle: "Open Settings",
            action: .openPrivacyPane(.automation)
        )
    }

    /// macOS allows a feature, but won't start it in this process.
    static func needsRestart(_ feature: ToolFeatureID) -> AppNotice {
        AppNotice(
            message: "Restart NotchTune to finish turning on \(feature.title).", actionTitle: "Restart", action: .restart
        )
    }

    /// macOS has it down as allowed, but doesn't act on it.
    static func needsAllowingAgain(_ feature: ToolFeatureID, era: ControlPermissionEra) -> AppNotice {
        AppNotice(
            message: "macOS isn't letting \(feature.title) work. \(PermissionGuide.allowAgain(era: era))",
            actionTitle: "Open Settings", action: .openControlSettings
        )
    }

    /// NotchTune crashed and `CrashRelauncher` reopened it.
    static let reopenedAfterCrash = AppNotice(
        message: "NotchTune quit unexpectedly and was reopened.",
        actionTitle: "Show Report",
        action: .showCrashReport
    )

    /// The same message posted again shouldn't restart the banner.
    func isSameProblem(as other: AppNotice) -> Bool {
        message == other.message && action == other.action
    }

    /// A notice with nothing to do about it goes away once it has been seen.
    var clearsOnceSeen: Bool {
        action == nil
    }
}

/// How a notice reaches the user, given what the notch is doing.
enum AppNoticeDelivery: Equatable, Sendable {
    /// Not now: it follows when the notch is free (see `resolve`).
    case wait
    /// The panel is open, so the banner in it is enough.
    case banner
    /// The notch is closed: open it passively, as a toast of just the notice.
    case toast

    static func resolve(
        status: NotchStatus,
        openReason: NotchOpenReason?,
        surface: IslandSurface,
        isClosing: Bool,
        isFullscreen: Bool
    ) -> AppNoticeDelivery {
        // Hidden for a full-screen app there is nothing to show it on, and
        // opening under a close would pull the morph back open halfway.
        if isFullscreen || isClosing { return .wait }
        guard status == .opened else { return .toast }
        // An agent's card, a file drag and the boot flourish keep the notch
        // to themselves.
        if openReason == .drag || openReason == .boot { return .wait }
        if openReason == .notification, surface.sessionID != nil { return .wait }
        return .banner
    }
}
