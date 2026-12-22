import SwiftUI
import Observation

/// Owns every feature's module: starts and stops them with their switches
/// and hands their views to the notch and Settings.
@MainActor
@Observable
final class ToolHost {
    let store: ToolFeatureStore
    let permissions: PermissionCenter
    @ObservationIgnored let context: ToolContext
    @ObservationIgnored private let modules: [ToolFeatureID: any ToolModule]
    @ObservationIgnored private(set) var running: Set<ToolFeatureID> = []
    /// Nothing starts until the app has launched for real (never in tests
    /// or harness runs, which build an `AppModel` without starting it).
    private(set) var isActive = false

    init(
        defaults: UserDefaults,
        permissions: PermissionCenter? = nil,
        modules makeModules: @MainActor (ToolContext) -> [any ToolModule] = ToolRegistry.modules
    ) {
        let store = ToolFeatureStore(defaults: defaults)
        let permissions = permissions ?? PermissionCenter()
        let context = ToolContext(store: store, permissions: permissions)
        self.store = store
        self.permissions = permissions
        self.context = context
        modules = Dictionary(makeModules(context).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        store.onChange = { [weak self] id, on in self?.apply(id, on) }
    }

    /// Whether the feature is built. One that isn't never shows in Settings.
    func isAvailable(_ id: ToolFeatureID) -> Bool { modules[id] != nil }

    var available: [ToolFeatureID] { ToolFeatureID.allCases.filter(isAvailable) }

    func module(_ id: ToolFeatureID) -> (any ToolModule)? { modules[id] }

    func activate(model: AppModel) {
        guard !isActive else { return }
        context.model = model
        isActive = true
        for id in available where store.isEnabled(id) { apply(id, true) }
    }

    func shutdown() {
        for id in running { modules[id]?.prepareForQuit() }
        running = []
        isActive = false
    }

    private func apply(_ id: ToolFeatureID, _ on: Bool) {
        guard isActive, let module = modules[id] else { return }
        if on, running.insert(id).inserted {
            module.start()
        } else if !on, running.remove(id) != nil {
            module.stop()
        }
    }

    // MARK: What shows where

    func enabledModules(in home: ToolHome) -> [any ToolModule] {
        available.filter { $0.home == home && store.isEnabled($0) }.compactMap { modules[$0] }
    }

    var tiles: [ToolTile] {
        available.filter(store.isEnabled).compactMap { modules[$0] }.flatMap(\.tiles)
    }

    /// The busiest feature, for the closed notch.
    var closedActivity: ToolClosedActivity? {
        guard isActive else { return nil }
        return available.filter(store.isEnabled).compactMap { modules[$0]?.closedActivity }
            .max { $0.priority < $1.priority }
    }
}
