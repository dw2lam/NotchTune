import SwiftUI

/// One feature's implementation. Created at launch whether or not the
/// feature is on, so `init` must do nothing: no I/O, observers, timers or
/// permission checks. Work begins in `start()` and is fully undone by
/// `stop()`. Both are idempotent.
@MainActor
protocol ToolModule: AnyObject {
    var id: ToolFeatureID { get }

    /// The feature was turned on, or the app launched with it on.
    func start()
    /// The feature was turned off. Puts back anything it changed.
    func stop()
    /// The app is quitting: undo system-wide changes, quickly.
    func prepareForQuit()

    /// The feature's block in its home tab. `isLive` is true only while the
    /// notch is open on that tab; poll or animate only then.
    func notchSection(isLive: Bool) -> AnyView?
    /// Tiles for the Tools tab's launcher grid.
    var tiles: [ToolTile] { get }
    /// What the search in the notch can run: the tiles, and what else the
    /// feature's card does.
    var searchActions: [ToolTile] { get }
    /// What the closed notch shows while the feature is busy.
    var closedActivity: ToolClosedActivity? { get }
    /// Why the feature can't work on this Mac ("Needs macOS 14.4 or later"),
    /// or nil. Its switch is disabled with this under it, and it never starts.
    var unavailableReason: String? { get }
    /// Sets itself up as `app` is, which it's taking over from. Called with
    /// the feature on, from a click. Nil when there was nothing to copy.
    func adopt(_ app: SimilarApp) -> Adoption?
    /// The feature's options: `SettingsToggleRow`s and friends, separated by
    /// `SettingsRowDivider`s. Shown inside a card, under the feature's row.
    var settingsView: AnyView? { get }
}

extension ToolModule {
    func prepareForQuit() { stop() }
    func notchSection(isLive: Bool) -> AnyView? { nil }
    var tiles: [ToolTile] { [] }
    var searchActions: [ToolTile] { tiles }
    var closedActivity: ToolClosedActivity? { nil }
    func adopt(_ app: SimilarApp) -> Adoption? { nil }
    var settingsView: AnyView? { nil }
    var unavailableReason: String? { nil }
}

/// A button in the Tools tab's launcher grid.
@MainActor
struct ToolTile: Identifiable {
    /// Unique across every feature, e.g. `screenshot.area`.
    let id: String
    let feature: ToolFeatureID
    let title: String
    let symbol: String
    /// Lit, for a tile that's a switch and is on.
    var isActive = false
    /// Close the notch before running (a capture, a panel of its own).
    var closesNotch = true
    let action: @MainActor () -> Void
}

/// A small readout for the closed notch: a glyph, a few characters and an
/// optional ring.
struct ToolClosedActivity: Equatable, Sendable {
    /// Higher wins when several features are busy.
    enum Priority: Int, Comparable, Sendable {
        case ambient, progress, countdown, alert
        static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    }

    let feature: ToolFeatureID
    let symbol: String
    var text: String?
    /// 0…1
    var progress: Double?
    var priority: Priority
    /// Counts down to this date; the notch draws the time itself, so the
    /// feature needn't tick once a second.
    var endsAt: Date?
    /// Counts up from this date (a stopwatch), drawn the same way. A
    /// countdown wins when both are set.
    var startedAt: Date?
}

/// What a feature may ask of the app.
@MainActor
final class ToolContext {
    weak var model: AppModel?
    let store: ToolFeatureStore
    let permissions: PermissionCenter
    /// Shows a level a key is changing, for a moment.
    let gauge = NotchGauge()
    /// Shows what the Mac has to say, for a moment.
    let alerts = NotchAlerts()

    init(store: ToolFeatureStore, permissions: PermissionCenter) {
        self.store = store
        self.permissions = permissions
    }

    /// Where features keep their options, under `ToolFeatureID.defaultsPrefix`.
    var defaults: UserDefaults { store.defaults }

    /// Opens the notch on `tab`, turning the tab on if it was hidden.
    func openNotch(_ tab: IslandTab) {
        model?.performWhatsNewAction(.openIslandTab(tab))
    }

    func closeNotch() {
        guard let model, model.notchStatus == .opened else { return }
        model.notchClose()
    }

    /// Opens Settings at a feature, on the page it lives on.
    func openSettings(_ feature: ToolFeatureID) {
        model?.performWhatsNewAction(.openSettings(feature.settingsPage, anchor: feature.rawValue))
    }

    /// Opens Settings › Permissions, at the steps for `kind`.
    func openPermissions(_ kind: PermissionKind? = nil) {
        model?.performWhatsNewAction(.openSettings(.permissions, anchor: kind?.rawValue))
    }

    /// A one-line notice in the notch.
    func notice(_ message: String) {
        model?.post(AppNotice(message: message))
    }

    /// The first missing permission is asked for; true when none is missing.
    /// Call from something the user just did, never on launch.
    func ensurePermissions(for feature: ToolFeatureID) -> Bool {
        permissions.refresh()
        guard let missing = feature.permissions.first(where: { !permissions.isUsable($0) && permissions.status($0) != .whenUsed })
        else { return true }
        ask(for: missing)
        return false
    }

    /// Asks for one permission, such as an optional one the user just chose
    /// to allow. Same rule: only from a click.
    func ask(for permission: PermissionKind) {
        permissions.request(permission)
        // Granted in System Settings: show the steps for this macOS.
        if permissions.guideShown == permission { openPermissions(permission) }
    }
}
