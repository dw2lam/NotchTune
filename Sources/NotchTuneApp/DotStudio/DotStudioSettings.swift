import SwiftUI

/// The DotStudio page's switch: the tab and the connection are one thing.
struct DotStudioSettingsCard: View {
    var model: AppModel

    @State private var keyChanges = 0

    private var link: DotStudioLink { model.dotStudio }

    var body: some View {
        SettingsCard(footer: "Turn this off or quit NotchTune, and DotStudio's own menu bar icon comes back.") {
            SettingsToggleRow(
                "Control DotStudio from the notch", subtitle: subtitle,
                isOn: NotchTabSettings.showInNotch(.dotStudio, model: model)
            )
            .disabled(!link.canConnect && !model.isTabVisible(.dotStudio))
            if let button {
                SettingsRowDivider()
                SettingsRow(button.note) {
                    Button(button.title) { link.phase == .silent ? link.connect() : link.openApp() }
                        .buttonStyle(SettingsCapsuleButtonStyle())
                }
            }
            if model.isTabVisible(.dotStudio) {
                SettingsRowDivider()
                ToolShortcutRow(
                    title: "Pause or resume the wallpaper", subtitle: "Works from anywhere.",
                    name: DotStudioPauseKey.name, shortcut: model.dotStudioPauseKey.shortcut
                ) { shortcut in
                    model.dotStudioPauseKey.save(shortcut)
                    model.setDotStudioPauseKey()
                    keyChanges += 1
                }
                .id(keyChanges)
            }
        }
        // It may have been updated or removed since.
        .onAppear { link.look() }
    }

    private var subtitle: String {
        switch link.phase {
        case .connected: "Connected. Its menu bar icon is put away."
        case .connecting: "Connecting…"
        default: "Adds a DotStudio tab and puts its menu bar icon away."
        }
    }

    private var button: (note: String, title: String)? {
        if !link.canConnect { return ("This DotStudio is too old for that. Open it to update.", "Open DotStudio") }
        return switch link.phase {
        case .closed: ("DotStudio isn't open.", "Open DotStudio")
        case .silent: ("DotStudio isn't answering.", "Try Again")
        default: nil
        }
    }
}
