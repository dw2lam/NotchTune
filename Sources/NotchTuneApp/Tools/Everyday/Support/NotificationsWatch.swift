import AppKit
import Observation

/// Hears when macOS starts letting NotchTune notify. Until then it turns
/// down whatever it's handed, so what was set earlier has to be handed over
/// again. Nothing runs meanwhile.
@MainActor
final class NotificationsWatch {
    private let permissions: PermissionCenter
    private let workspace: NotificationCenter
    private let allowed: @MainActor () -> Void
    private var wasAllowed: Bool
    private var isStopped = false
    private var observer: NSObjectProtocol?
    private var isInSettings = false

    init(
        _ permissions: PermissionCenter, workspace: NotificationCenter = NSWorkspace.shared.notificationCenter,
        allowed: @escaping @MainActor () -> Void
    ) {
        self.permissions = permissions
        self.workspace = workspace
        self.allowed = allowed
        wasAllowed = permissions.status(.notifications) == .allowed
        watch()
    }

    private func watch() {
        guard !isStopped else { return }
        let isAllowed = withObservationTracking { permissions.status(.notifications) == .allowed } onChange: { [weak self] in
            Task { @MainActor in self?.watch() }
        }
        let isNew = isAllowed && !wasAllowed
        wasAllowed = isAllowed
        if isNew { allowed() }
    }

    /// The user was sent to System Settings, which doesn't say what they
    /// did there: looks again, once, when they leave it.
    func lookAfterSettings() {
        guard !isStopped, observer == nil else { return }
        observer = workspace.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let name = app?.bundleIdentifier
            MainActor.assumeIsolated { self?.activated(name) }
        }
    }

    func activated(_ app: String?) {
        if app == "com.apple.systempreferences" {
            isInSettings = true
        } else if isInSettings {
            forgetSettings()
            permissions.refresh()
        }
    }

    private func forgetSettings() {
        isInSettings = false
        if let observer { workspace.removeObserver(observer) }
        observer = nil
    }

    func stop() {
        isStopped = true
        forgetSettings()
    }
}
