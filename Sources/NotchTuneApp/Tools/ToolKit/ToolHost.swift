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
    /// Draws `context.gauge`; there once the app has launched.
    @ObservationIgnored private var dropPresenter: NotchDropPresenter?
    /// Switching from other apps that do the same.
    @ObservationIgnored let takeover: Takeover
    /// The features started and not yet stopped. Observed: the closed notch
    /// reads it on every redraw, so it must change when a feature stops.
    private(set) var running: Set<ToolFeatureID> = []
    /// The features that are built, in catalog order. Fixed at launch.
    @ObservationIgnored let available: [ToolFeatureID]
    @ObservationIgnored private var accessChanges: SystemSignalToken?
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
        let modules = Dictionary(makeModules(context).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.modules = modules
        takeover = Takeover(context: context) { modules[$0] }
        available = ToolFeatureID.allCases.filter { modules[$0] != nil }
        store.onChange = { [weak self] id, on in self?.apply(id, on) }
        // Features work in every app; a jump only goes to terminals.
        permissions.needsAllApps = { [weak store] in store?.neededPermissions.contains(.accessibility) ?? false }
    }

    /// Whether the feature is built. One that isn't never shows in Settings.
    func isAvailable(_ id: ToolFeatureID) -> Bool { modules[id] != nil }

    func module(_ id: ToolFeatureID) -> (any ToolModule)? { modules[id] }

    func activate(model: AppModel) {
        guard !isActive else { return }
        context.model = model
        isActive = true
        dropPresenter = NotchDropPresenter(model: model)
        ControlAccess.log.info("control access: \(String(describing: ControlAccess.current()), privacy: .public), era: \(String(describing: ControlPermissionEra.current), privacy: .public)")
        permissions.noteAccessAtLaunch()
        permissions.onStuck = { [weak model, permissions] feature in
            model?.post(permissions.remedy == .restart ? .needsRestart(feature) : .needsAllowingAgain(feature, era: permissions.era))
        }
        // Before the features' own watchers, which start with them.
        accessChanges = SystemSignals.accessChanged { [permissions] in permissions.controlChanged() }
        // Modules ask what's allowed as they start; until someone looks,
        // everything counts as not asked.
        if available.contains(where: { store.isEnabled($0) && $0.looksUpPermissions }) { permissions.refresh() }
        for id in available where store.isEnabled(id) { apply(id, true) }
    }

    func shutdown() {
        for id in running { modules[id]?.prepareForQuit() }
        running = []
        accessChanges?.cancel()
        accessChanges = nil
        isActive = false
    }

    private func apply(_ id: ToolFeatureID, _ on: Bool) {
        guard isActive, let module = modules[id] else { return }
        if on, module.unavailableReason == nil, running.insert(id).inserted {
            module.start()
        } else if !on, running.remove(id) != nil {
            module.stop()
        }
    }

    /// Looks for apps the features could take over from, as the library or
    /// Settings opens. Only in the app itself: what's installed on this Mac
    /// is nobody else's business.
    func lookForSimilarApps() {
        if isActive { takeover.refresh() }
    }

    // MARK: What shows where

    /// The features that are on and that this Mac can run, in catalog order.
    private var usableModules: [any ToolModule] {
        available.filter(store.isEnabled).compactMap { modules[$0] }.filter { $0.unavailableReason == nil }
    }

    /// A tab's features, in the order their cards were arranged.
    func enabledModules(in home: ToolHome) -> [any ToolModule] {
        store.arranged(usableModules.map(\.id).filter { $0.home == home }).compactMap { modules[$0] }
    }

    var tiles: [ToolTile] { usableModules.flatMap(\.tiles) }
    var searchActions: [ToolTile] { usableModules.flatMap(\.searchActions) }

    /// Opens the notch where the feature lives: its tab, or the Tools tab
    /// for one that works in the background. A tab that's turned off stays
    /// off: the notch opens where it usually does.
    func openHome(of id: ToolFeatureID) {
        guard let model = context.model else { return }
        let tab = id.home.islandTab ?? .tools
        context.openNotch(model.isTabVisible(tab) ? tab : model.fallbackTab)
    }

    /// The busiest feature, for the closed notch.
    var closedActivity: ToolClosedActivity? {
        guard isActive else { return nil }
        // Only what's running is asked: the pill reads this on every redraw.
        return running.compactMap { modules[$0]?.closedActivity }
            .max { $0.priority < $1.priority }
    }
}
