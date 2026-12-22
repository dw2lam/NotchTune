import AppKit
import Testing
@testable import NotchTuneApp

/// A module that counts what the host does to it.
@MainActor
final class FakeToolModule: ToolModule {
    let id: ToolFeatureID
    var starts = 0, stops = 0, quits = 0
    var closedActivity: ToolClosedActivity?
    var unavailableReason: String?
    var tiles: [ToolTile] { [ToolTile(id: "\(id.rawValue).tile", feature: id, title: "T", symbol: "star") {}] }
    init(_ id: ToolFeatureID) { self.id = id }
    func start() { starts += 1 }
    func stop() { stops += 1 }
    func prepareForQuit() { quits += 1 }
}

/// A scratch defaults domain, removed afterwards.
@MainActor
func withScratchDefaults(_ body: @MainActor (UserDefaults) throws -> Void) rethrows {
    let name = "notchtune.tests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: scratchSuite(name))!
    defer { defaults.removePersistentDomain(forName: scratchSuite(name)) }
    try body(defaults)
}

@MainActor
struct ToolKitTests {
    private let probe = PermissionProbe(status: { _ in .denied }, notifications: { .allowed })

    private func host(_ defaults: UserDefaults, _ modules: [FakeToolModule]) -> ToolHost {
        ToolHost(defaults: defaults, permissions: PermissionCenter(probe: probe)) { _ in modules }
    }

    @Test
    func onlyDefaultFeaturesStartOnAndChoicesPersist() {
        withScratchDefaults { defaults in
            let store = ToolFeatureStore(defaults: defaults)
            #expect(store.enabled == Set(ToolFeatureID.allCases.filter(\.info.defaultOn)))
            store.setEnabled(.timers, false)
            store.setEnabled(.snippets, true)
            let again = ToolFeatureStore(defaults: defaults)
            #expect(!again.isEnabled(.timers))
            #expect(again.isEnabled(.snippets))
            again.setEnabled(.timers, true)
            #expect(ToolFeatureStore(defaults: defaults).isEnabled(.timers))
        }
    }

    @Test
    func namesFromANewerVersionSurviveAChange() {
        withScratchDefaults { defaults in
            defaults.set(["fromTheFuture"], forKey: ToolFeatureStore.onKey)
            let store = ToolFeatureStore(defaults: defaults)
            store.setEnabled(.snippets, true)
            #expect(defaults.stringArray(forKey: ToolFeatureStore.onKey) == ["fromTheFuture", "snippets"])
        }
    }

    /// Nothing that needs a system permission may be on before the user asks,
    /// apart from the ones macOS only asks about when they're used.
    @Test
    func defaultsNeedNoIntrusivePermission() {
        for id in ToolFeatureID.allCases where id.info.defaultOn {
            #expect(Set(id.permissions).isSubset(of: [.notifications, .automation]), "\(id)")
        }
    }

    @Test
    func modulesRunOnlyWhileActiveAndOn() {
        withScratchDefaults { defaults in
            let timers = FakeToolModule(.timers), snippets = FakeToolModule(.snippets)
            let host = host(defaults, [timers, snippets])
            host.store.setEnabled(.snippets, true)
            #expect(timers.starts == 0 && snippets.starts == 0)
            host.activate(model: AppModel())
            #expect(timers.starts == 1 && snippets.starts == 1)
            host.store.setEnabled(.snippets, false)
            host.store.setEnabled(.snippets, false)
            #expect(snippets.stops == 1)
            host.shutdown()
            #expect(timers.quits == 1 && snippets.quits == 0)
            host.store.setEnabled(.snippets, true)
            #expect(snippets.starts == 1)
        }
    }

    /// A click on a feature's notification opens where the feature lives.
    @Test
    func notificationsLeadBackToTheirFeature() {
        #expect(ToolFeatureID.feature(forNotification: "notchtune.timers.3F2A") == .timers)
        #expect(ToolFeatureID.feature(forNotification: TimerNotification.prefix + UUID().uuidString) == .timers)
        #expect(ToolFeatureID.feature(forNotification: "notchtune.myspace.3F2A") == .notes)
        #expect(ToolFeatureID.feature(forNotification: "notchtune.timersX") == nil)
        // No feature's name starts another's, so a prefix names one feature.
        for a in ToolFeatureID.allCases {
            for b in ToolFeatureID.allCases where a != b {
                #expect(!a.notificationPrefix.hasPrefix(b.notificationPrefix), "\(a) / \(b)")
            }
        }
        #expect(ToolHome.background.islandTab == nil && ToolHome.tools.islandTab == .tools)
    }

    /// A reminder is not a request to turn its tab back on.
    @Test
    func aNotificationLeavesAHiddenTabHidden() {
        withScratchDefaults { defaults in
            let model = AppModel()
            let hidden = model.islandHiddenTabs
            defer { model.islandHiddenTabs = hidden }
            let host = host(defaults, [FakeToolModule(.notes)])
            model.tools = host
            host.activate(model: model)
            defer { host.shutdown() }

            model.islandHiddenTabs = [.shelf]
            host.openHome(of: .notes)
            #expect(model.islandHiddenTabs == [.shelf])
            #expect(model.notchStatus == .opened && model.islandActiveTab == model.fallbackTab)

            model.islandHiddenTabs = []
            host.openHome(of: .notes)
            #expect(model.islandActiveTab == .shelf)
        }
    }

    /// One this Mac can't run shows no section and no tiles, though it's on.
    @Test
    func aFeatureThisMacCantRunShowsNothing() {
        withScratchDefaults { defaults in
            let timers = FakeToolModule(.timers)
            timers.unavailableReason = "Needs a newer macOS"
            let host = host(defaults, [timers])
            #expect(host.store.isEnabled(.timers))
            #expect(host.enabledModules(in: .tools).isEmpty && host.tiles.isEmpty)
            timers.unavailableReason = nil
            #expect(host.enabledModules(in: .tools).map(\.id) == [.timers])
            #expect(host.tiles.map(\.id) == ["timers.tile"])
        }
    }

    @Test
    func theNotchShowsOnlyEnabledFeatures() {
        withScratchDefaults { defaults in
            let timers = FakeToolModule(.timers), snippets = FakeToolModule(.snippets)
            timers.closedActivity = ToolClosedActivity(feature: .timers, symbol: "timer", priority: .countdown)
            snippets.closedActivity = ToolClosedActivity(feature: .snippets, symbol: "x", priority: .alert)
            let host = host(defaults, [timers, snippets])
            #expect(host.closedActivity == nil)
            host.activate(model: AppModel())
            #expect(host.tiles.map(\.id) == ["timers.tile"])
            #expect(host.closedActivity?.feature == .timers)
            #expect(host.enabledModules(in: .shelf).isEmpty)
            host.store.setEnabled(.snippets, true)
            #expect(host.closedActivity?.feature == .snippets)
            #expect(host.enabledModules(in: .shelf).map(\.id) == [.snippets])
        }
    }

    @Test
    func permissionsKnowWhatUsesThem() {
        withScratchDefaults { defaults in
            let store = ToolFeatureStore(defaults: defaults)
            #expect(!store.neededPermissions.contains(.accessibility))
            store.setEnabled(.windowLayout, true)
            #expect(store.users(of: .accessibility) == [.windowLayout])
            #expect(store.neededPermissions.contains(.accessibility))
        }
        #expect(PermissionRow.usage(builtIn: [], features: []) == nil)
        #expect(PermissionRow.usage(builtIn: ["Mirror"], features: ["Screenshot"]) == "Used by Mirror and Screenshot")
        for kind in PermissionKind.allCases {
            #expect(kind.settingsURL != nil)
        }
    }

    @Test
    func theCatalogIsComplete() {
        #expect(Set(ToolFeatureID.allCases.map(\.title)).count == ToolFeatureID.allCases.count)
        for id in ToolFeatureID.allCases {
            #expect(!id.info.summary.isEmpty && !id.info.symbol.isEmpty)
        }
        let modules = ToolRegistry.modules(ToolContext(
            store: ToolFeatureStore(defaults: .standard), permissions: PermissionCenter(probe: probe)
        ))
        #expect(Set(modules.map(\.id)).count == modules.count, "a feature has two modules")
        let tiles = modules.flatMap(\.tiles).map(\.id)
        #expect(Set(tiles).count == tiles.count, "two tiles share an id")
    }

    @Test
    func featureSearchMatchesEveryWord() {
        #expect(SettingsSearch.matches(.windowLayout, "snap window"))
        #expect(!SettingsSearch.matches(.windowLayout, "snap lyrics"))
        #expect(SettingsSearch.matches(.timers, ""))
    }

    @Test
    func symbolsExist() {
        for id in ToolFeatureID.allCases {
            #expect(NSImage(systemSymbolName: id.info.symbol, accessibilityDescription: nil) != nil, "\(id.info.symbol)")
        }
        for symbol in SettingsTab.allCases.map(\.icon) + PermissionKind.allCases.map(\.symbol) {
            #expect(NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil, "\(symbol)")
        }
    }

    @Test
    func theToolsTabRendersTilesAndTheEmptyShelf() throws {
        try withScratchDefaults { defaults in
            let host = host(defaults, ToolFeatureID.allCases.map(FakeToolModule.init))
            let tools = try renderToolView(ToolHomePanelView(host: host, home: .tools, isLive: false), name: "tools-tab")
            #expect(tools.height > 60)
            // Only what starts on: a row offers the rest until one is on or
            // it's dismissed.
            @MainActor func shelf(_ name: String) throws -> CGFloat {
                try renderToolView(ToolHomePanelView(host: host, home: .shelf, isLive: false), name: name).height
            }
            let suggesting = try shelf("shelf-suggestions")
            #expect(ShelfSuggestions.features(host) == [.clipboardHistory, .downloads, .snippets])
            host.store.setEnabled(.downloads, true)
            #expect(try ShelfSuggestions.features(host).isEmpty && shelf("shelf-one-more") < suggesting)
            host.store.setEnabled(.downloads, false)
            defaults.set(true, forKey: ShelfSuggestions.dismissedKey)
            #expect(try shelf("shelf-dismissed") < suggesting)
            // Nothing on at all: the whole list.
            for id in ToolFeatureID.allCases where id.home == .shelf { host.store.setEnabled(id, false) }
            #expect(try shelf("shelf-nothing-on") > 100)
            // Nothing on in a tab: its slot takes no room.
            host.store.setEnabled(.agentUsage, false)
            #expect(host.enabledModules(in: .agents).isEmpty)
        }
    }
}
