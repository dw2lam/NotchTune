import SwiftUI

@MainActor
final class QuickTogglesModule: ToolModule {
    let id = ToolFeatureID.quickToggles
    private let context: ToolContext
    private let makeSystem: @MainActor () -> QuickTogglesSystem
    private(set) lazy var store: QuickTogglesStore = {
        let store = QuickTogglesStore(defaults: context.defaults, system: makeSystem())
        store.onUnseenProblem = { [weak context] problem in
            switch problem.outcome {
            case .done: break
            case let .needsPermission(app):
                context?.notice("\(problem.toggle.title) needs to control \(app). Turn it on under \(PermissionKind.automation.title).")
            case let .failed(message): context?.notice("\(problem.toggle.title) didn't work. \(message)")
            }
        }
        return store
    }()

    init(_ context: ToolContext, system: @escaping @MainActor () -> QuickTogglesSystem = { .live }) {
        self.context = context
        makeSystem = system
    }

    /// Nothing runs until the card is on screen.
    func start() {}

    func stop() { store.stop() }

    func notchSection(isLive: Bool) -> AnyView? {
        AnyView(QuickTogglesCard(
            store: store, isLive: isLive,
            closeNotch: { [weak self] in self?.context.closeNotch() },
            openAutomationSettings: { [weak self] in self?.context.permissions.openSettings(.automation) }
        ))
    }

    var settingsView: AnyView? { AnyView(QuickTogglesSettings(store: store)) }

    /// The ones that take the screen over close the notch. The rest show on
    /// the card, which is also where the Trash asks first, so without the tab
    /// there's no emptying it.
    var searchActions: [ToolTile] {
        QuickToggle.allCases.filter { toggle in
            (toggle == .ejectDisks || store.isAvailable(toggle)) && (toggle != .emptyTrash || context.model?.isTabVisible(.tools) == true)
        }.map { toggle in
            ToolTile(
                id: "quickToggles.\(toggle.rawValue)", feature: id, title: toggle.title, symbol: toggle.symbol,
                closesNotch: toggle.takesScreen
            ) { [weak self] in
                guard toggle == .ejectDisks else { self?.store.press(toggle); return }
                Task { [weak self] in
                    if await self?.store.ejectWhatIsThere() == false { self?.context.notice("There are no disks to eject") }
                }
            }
        }
    }
}

struct QuickTogglesSettings: View {
    var store: QuickTogglesStore

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(store.order) { toggle in
                if toggle != store.order.first { SettingsRowDivider() }
                SettingsRow(toggle.title, subtitle: toggle.detail) {
                    HStack(spacing: 6) {
                        SettingsIconButton(systemName: "chevron.up", help: "Move \(toggle.title) left") {
                            store.move(toggle, by: -1)
                        }
                        .disabled(toggle == store.order.first)
                        SettingsIconButton(systemName: "chevron.down", help: "Move \(toggle.title) right") {
                            store.move(toggle, by: 1)
                        }
                        .disabled(toggle == store.order.last)
                        Toggle("Show \(toggle.title)", isOn: Binding(
                            get: { !store.hidden.contains(toggle) },
                            set: { if $0 { store.hidden.remove(toggle) } else { store.hidden.insert(toggle) } }
                        ))
                        .labelsHidden()
                        .toggleStyle(SettingsSwitchToggleStyle())
                    }
                }
            }
            if !store.hidden.contains(.ejectDisks) {
                ForEach(store.keepable) { disk in
                    SettingsRowDivider()
                    SettingsToggleRow(
                        "Eject “\(disk.name)”", subtitle: "With the other disks.",
                        isOn: Binding(
                            get: { !store.kept.contains { $0.id == disk.id } },
                            set: { store.setKept(!$0, id: disk.id, name: disk.name) }
                        )
                    )
                }
            }
        }
        .onAppear { store.appear() }
        .onDisappear { store.disappear() }
    }
}
