import SwiftUI

@MainActor
final class QuitAppsModule: ToolModule {
    let id = ToolFeatureID.quitApps
    private let context: ToolContext
    private let makeSystem: @MainActor () -> QuitAppsSystem
    private let shortcuts: ToolShortcutCenter?
    private(set) lazy var store = QuitAppsStore(defaults: context.defaults, system: makeSystem())

    static let openAction = "open"

    init(
        _ context: ToolContext,
        shortcuts: ToolShortcutCenter? = nil,
        system: @escaping @MainActor () -> QuitAppsSystem = { .live }
    ) {
        self.context = context
        self.shortcuts = shortcuts
        makeSystem = system
    }

    private var center: ToolShortcutCenter { shortcuts ?? .shared }

    func start() { registerShortcut() }

    func stop() {
        center.removeAll(for: id)
        store.disappear()
    }

    func registerShortcut() {
        center.set("quitApps.open", ToolShortcutCenter.saved(id, Self.openAction, in: context.defaults)) { [weak self] in
            self?.context.openNotch(.tools)
        }
    }

    func notchSection(isLive: Bool) -> AnyView? { AnyView(QuitAppsCard(store: store, isLive: isLive)) }

    var settingsView: AnyView? {
        AnyView(QuitAppsSettings(store: store, defaults: context.defaults) { [weak self] in self?.registerShortcut() })
    }
}

struct QuitAppsSettings: View {
    var store: QuitAppsStore
    let defaults: UserDefaults
    var onShortcutChange: () -> Void

    @State private var shortcutChanges = 0

    var body: some View {
        @Bindable var store = store
        VStack(alignment: .leading, spacing: 0) {
            SettingsPickerRow("Sort by", selection: $store.order, segments: [
                SettingsSegment(.name, "Name"), SettingsSegment(.memory, "Memory"),
            ])
            SettingsRowDivider()
            EverydayAppListRow(
                title: "Keep open", subtitle: "Quit All leaves these alone. You can still quit one by itself.",
                apps: QuitAppsRules.alwaysKept.filter(EverydayApps.isInstalled) + store.kept,
                fixed: Set(QuitAppsRules.alwaysKept),
                onAdd: {
                    for app in EverydayApps.choose(message: "Quit All leaves these open.") { store.setKept(true, app) }
                },
                onRemove: { store.setKept(false, $0) }
            )
            SettingsRowDivider()
            ToolShortcutRow(
                title: "Show open apps", subtitle: "Opens the notch on Tools.", name: "quitApps.open",
                shortcut: ToolShortcutCenter.saved(.quitApps, QuitAppsModule.openAction, in: defaults)
            ) { shortcut in
                ToolShortcutCenter.save(shortcut, .quitApps, QuitAppsModule.openAction, in: defaults)
                onShortcutChange()
                shortcutChanges += 1
            }
            .id(shortcutChanges)
        }
    }
}
