import SwiftUI

@MainActor
final class CleaningModule: ToolModule {
    let id = ToolFeatureID.cleaningMode
    private let context: ToolContext
    private let makeSystem: @MainActor () -> CleaningSystem
    private let shortcuts: ToolShortcutCenter?
    private(set) lazy var controller = CleaningController(defaults: context.defaults, system: makeSystem())

    static let toggleAction = "toggle"

    init(
        _ context: ToolContext,
        shortcuts: ToolShortcutCenter? = nil,
        system: @escaping @MainActor () -> CleaningSystem = CleaningSystem.live
    ) {
        self.context = context
        self.shortcuts = shortcuts
        makeSystem = system
    }

    private var center: ToolShortcutCenter { shortcuts ?? .shared }

    func start() { registerShortcut() }

    func stop() {
        center.removeAll(for: id)
        controller.end()
    }

    func registerShortcut() {
        center.set("cleaningMode.toggle", ToolShortcutCenter.saved(id, Self.toggleAction, in: context.defaults)) { [weak self] in
            self?.toggle()
        }
    }

    func toggle() {
        guard controller.phase == .off else { return controller.end() }
        guard context.ensurePermissions(for: .cleaningMode) else { return }
        // Allowed for some apps only, the keys would still reach the others
        // behind a screen that says "locked".
        guard context.permissions.status(.accessibility) == .allowed else {
            return context.notice("Cleaning Mode needs \(PermissionKind.accessibility.title) for all apps.")
        }
        guard !controller.isKeyboardHidden else {
            return context.notice("An app is keeping the keyboard private, as for a password. Leave it, then try again.")
        }
        if !controller.start() {
            context.notice("macOS didn't let NotchTune lock the keyboard. Check \(PermissionKind.accessibility.title).")
        }
    }

    var tiles: [ToolTile] {
        let isLocked = controller.phase != .off
        return [ToolTile(
            id: "cleaningMode.toggle", feature: .cleaningMode, title: isLocked ? "Unlock" : "Clean",
            symbol: "bubbles.and.sparkles", isActive: isLocked, closesNotch: true
        ) { [weak self] in self?.toggle() }]
    }

    var settingsView: AnyView? {
        AnyView(CleaningSettings(options: controller.options, defaults: context.defaults) { [weak self] in
            self?.registerShortcut()
        })
    }
}

struct CleaningSettings: View {
    var options: CleaningOptions
    let defaults: UserDefaults
    var onShortcutChange: () -> Void

    @State private var shortcutChanges = 0

    var body: some View {
        @Bindable var options = options
        VStack(alignment: .leading, spacing: 0) {
            SettingsPickerRow("Screen", subtitle: "Black shows smudges best.", selection: $options.screen, segments: [
                SettingsSegment(.black, "Black"), SettingsSegment(.note, "Small note"),
            ])
            SettingsRowDivider()
            SettingsPickerRow(
                "Unlock by itself after", subtitle: "You can always hold the button, or press Escape 5 times.",
                selection: $options.timeout,
                segments: CleaningOptions.timeouts.map { SettingsSegment($0, TimerText.spoken($0)) }
            )
            SettingsRowDivider()
            SettingsToggleRow(
                "Lock scrolling and gestures too", subtitle: "The pointer and clicks keep working.",
                isOn: $options.locksGestures
            )
            SettingsRowDivider()
            ToolShortcutRow(
                title: "Lock the keyboard", name: "cleaningMode.toggle",
                shortcut: ToolShortcutCenter.saved(.cleaningMode, CleaningModule.toggleAction, in: defaults)
            ) { shortcut in
                ToolShortcutCenter.save(shortcut, .cleaningMode, CleaningModule.toggleAction, in: defaults)
                onShortcutChange()
                shortcutChanges += 1
            }
            .id(shortcutChanges)
        }
    }
}
