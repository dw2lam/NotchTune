import Foundation

/// The keyboard shortcut that pauses the wallpaper, or carries on with it,
/// from anywhere. None until one is recorded in Settings, and only there while
/// DotStudio's tab is on.
@MainActor
struct DotStudioPauseKey {
    static let name = "dotStudio.pause"
    static let key = "dotStudio.shortcut.pause"

    let defaults: UserDefaults
    var center: ToolShortcutCenter = .shared

    var shortcut: ToolShortcut? {
        defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(ToolShortcut.self, from: $0) }
    }

    func save(_ shortcut: ToolShortcut?) {
        defaults.set(shortcut.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.key)
    }

    func set(isOn: Bool, _ press: @escaping @MainActor () -> Void) {
        center.set(Self.name, isOn ? shortcut : nil, action: press)
    }
}

extension AppModel {
    /// Again whenever the tab is turned on or off, or another key is chosen.
    func setDotStudioPauseKey() {
        dotStudioPauseKey.set(isOn: !islandHiddenTabs.contains(.dotStudio)) { [weak self] in
            self?.dotStudio.pauseOrResumeWallpaper()
        }
    }
}
