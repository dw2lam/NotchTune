import SwiftUI
import Testing
@testable import NotchTuneApp

@MainActor
struct TakeoverTests {
    private static let rectangle = "com.knollsoft.Rectangle", amphetamine = "com.if.Amphetamine"

    /// A feature that remembers what it took over.
    @MainActor
    private final class FakeModule: ToolModule {
        let id: ToolFeatureID
        var setup = "mine"
        var starts = 0, stops = 0
        init(_ id: ToolFeatureID) { self.id = id }
        func start() { starts += 1 }
        func stop() { stops += 1 }
        func adopt(_ app: SimilarApp) -> Adoption? {
            guard id == .windowLayout else { return nil }
            let old = setup
            setup = app.name
            return Adoption(note: "Copied.") { [weak self] in self?.setup = old }
        }
    }

    @MainActor
    private final class World {
        var installed: Set<String> = []
        var running: Set<String> = []
        /// Apps that ask something instead of quitting.
        var stubborn: Set<String> = []
        var opened: [String] = [], quits: [String] = [], urls: [URL] = []
        var asked = 0
        let returned = FakeSignal()
        var status = LockedBox(PermissionStatus.allowed)
        let layout = FakeModule(.windowLayout), awake = FakeModule(.keepAwake)
        let store: ToolFeatureStore
        let takeover: Takeover

        init() {
            let defaults = UserDefaults(suiteName: scratchSuite("notchtune.tests.\(UUID().uuidString)"))!
            store = ToolFeatureStore(defaults: defaults)
            let status = status
            let permissions = PermissionCenter(probe: PermissionProbe(status: { _ in status.withLock { $0 } }, notifications: { .denied }))
            let modules: [ToolFeatureID: any ToolModule] = [.windowLayout: layout, .keepAwake: awake]
            takeover = Takeover(context: ToolContext(store: store, permissions: permissions)) { modules[$0] }
            permissions.requester = PermissionCenter.Requester(
                control: { [weak self] _, _ in self?.asked += 1 }, screenRecording: {}, inputMonitoring: {}, open: { _ in }
            )
            takeover.system = Takeover.System(
                isInstalled: { self.installed.contains($0) }, isRunning: { self.running.contains($0) },
                quit: { id in
                    self.quits.append(id)
                    if !self.stubborn.contains(id) { self.running.remove(id) }
                },
                open: { self.opened.append($0); self.running.insert($0) }, openURL: { self.urls.append($0) },
                didReturn: returned.signal, patience: .milliseconds(200)
            )
        }
    }

    @Test
    func offersOnlyWhatIsHereAndMakesSense() {
        let world = World()
        world.takeover.refresh()
        #expect(world.takeover.offer(.windowLayout) == nil)
        world.installed = [Self.rectangle, "com.crowdcafe.windowmagnet", Self.amphetamine, "org.p0deje.Maccy"]
        world.running = ["com.crowdcafe.windowmagnet"]
        world.store.setEnabled(.keepAwake, false)
        world.takeover.refresh()
        #expect(world.takeover.offer(.windowLayout)?.name == "Magnet", "the one in use")
        #expect(world.takeover.offer(.keepAwake)?.name == "Amphetamine")
        #expect(world.takeover.offer(.clipboardHistory) == nil, "not built here")
        // Two that move windows clash; two that keep the Mac awake don't.
        world.store.setEnabled(.windowLayout, true)
        world.store.setEnabled(.keepAwake, true)
        #expect(world.takeover.isClashing(.windowLayout) && world.takeover.offer(.keepAwake) == nil)
        world.running.insert(Self.amphetamine)
        world.takeover.refresh()
        #expect(world.takeover.offer(.keepAwake) != nil && !world.takeover.isClashing(.keepAwake))
        world.running = []
        world.takeover.refresh()
        #expect(world.takeover.offer(.windowLayout) == nil, "installed but closed, and ours is on")
    }

    @Test
    func switchingCopiesTurnsOnAndQuitsAndCanBeUndone() async {
        let world = World()
        world.installed = [Self.rectangle]
        world.running = [Self.rectangle]
        world.takeover.refresh()
        await world.takeover.takeOver(.windowLayout)
        #expect(world.store.isEnabled(.windowLayout) && world.layout.setup == "Rectangle")
        #expect(world.quits == [Self.rectangle] && world.takeover.switches[.windowLayout]?.stage == .done)
        #expect(world.takeover.offer(.windowLayout) == nil && world.asked == 0)
        world.takeover.openLoginItems()
        #expect(world.urls == [Takeover.loginItems])

        world.takeover.goBack(.windowLayout)
        #expect(!world.store.isEnabled(.windowLayout) && world.layout.setup == "mine")
        #expect(world.opened == [Self.rectangle] && world.takeover.switches.isEmpty)
        #expect(world.takeover.offer(.windowLayout)?.name == "Rectangle")
    }

    /// One that wasn't open isn't opened, and a feature that was on stays on.
    @Test
    func goingBackLeavesThingsAsTheyWere() async {
        let world = World()
        world.installed = [Self.rectangle]
        world.takeover.refresh()
        await world.takeover.takeOver(.windowLayout)
        #expect(world.quits.isEmpty && world.takeover.switches[.windowLayout]?.stage == .done)
        world.takeover.goBack(.windowLayout)
        #expect(world.opened.isEmpty)
        world.store.setEnabled(.windowLayout, true)
        world.running = [Self.rectangle]
        world.takeover.refresh()
        await world.takeover.takeOver(.windowLayout)
        world.takeover.goBack(.windowLayout)
        #expect(world.store.isEnabled(.windowLayout) && world.opened == [Self.rectangle])
    }

    /// Nobody is left with windows that don't snap at all.
    @Test
    func theOtherAppStaysOpenUntilNotchTuneIsAllowed() async {
        let world = World()
        world.status.withLock { $0 = .denied }
        world.installed = [Self.rectangle]
        world.running = [Self.rectangle]
        world.takeover.refresh()
        await world.takeover.takeOver(.windowLayout)
        #expect(world.takeover.switches[.windowLayout]?.stage == .needsPermission(.accessibility))
        #expect(world.quits.isEmpty && world.asked == 1 && world.returned.count == 1)
        world.returned.fire()
        world.takeover.refresh()
        #expect(world.asked == 1 && world.quits.isEmpty, "it doesn't ask again by itself")
        // Allowed for a few apps, windows in the others wouldn't snap.
        world.status.withLock { $0 = .limited }
        world.returned.fire()
        #expect(world.takeover.switches[.windowLayout]?.stage == .needsPermission(.accessibility) && world.quits.isEmpty)
        world.status.withLock { $0 = .allowed }
        world.returned.fire()
        world.returned.fire()
        await waitUntilTrue { world.takeover.switches[.windowLayout]?.stage == .done }
        #expect(world.quits == [Self.rectangle] && world.returned.count == 0)
    }

    @Test
    func goingBackWhileItWaitsStopsWaiting() async {
        let world = World()
        world.status.withLock { $0 = .denied }
        world.installed = [Self.rectangle]
        world.running = [Self.rectangle]
        world.takeover.refresh()
        await world.takeover.takeOver(.windowLayout)
        world.takeover.goBack(.windowLayout)
        #expect(world.returned.count == 0 && world.quits.isEmpty && world.opened.isEmpty)
    }

    /// It can't be opened while it's still closing.
    @Test
    func goingBackWhileItClosesOpensItAgain() async {
        let world = World()
        world.installed = [Self.rectangle]
        world.running = [Self.rectangle]
        world.stubborn = [Self.rectangle]
        world.takeover.refresh()
        let switching = Task { await world.takeover.takeOver(.windowLayout) }
        while world.quits.isEmpty { await Task.yield() }
        world.takeover.goBack(.windowLayout)
        #expect(world.opened.isEmpty)
        world.running = []
        await switching.value
        #expect(world.opened == [Self.rectangle] && world.takeover.switches.isEmpty)
    }

    @Test
    func anAppThatWontQuitIsSaidSo() async {
        let world = World()
        world.installed = [Self.rectangle]
        world.running = [Self.rectangle]
        world.stubborn = [Self.rectangle]
        world.takeover.refresh()
        await world.takeover.takeOver(.windowLayout)
        #expect(world.takeover.switches[.windowLayout]?.stage == .stillOpen)
        world.stubborn = []
        await world.takeover.quitAgain(.windowLayout)
        #expect(world.takeover.switches[.windowLayout]?.stage == .done && world.quits.count == 2)
        // Closed by hand instead.
        world.takeover.goBack(.windowLayout)
        world.stubborn = [Self.rectangle]
        await world.takeover.takeOver(.windowLayout)
        world.running = []
        world.takeover.refresh()
        #expect(world.takeover.switches[.windowLayout]?.stage == .done)
    }

    @Test
    func theListIsSound() {
        #expect(Set(SimilarApp.all.map(\.id)).count == SimilarApp.all.count)
        #expect(SimilarApp.all.allSatisfy { !$0.name.isEmpty && $0.id.contains(".") })
        // Tests and pictures never look at what's installed on this Mac.
        let host = ToolHost(defaults: UserDefaults(suiteName: scratchSuite("notchtune.tests.\(UUID().uuidString)"))!)
        host.takeover.system.isInstalled = { _ in Issue.record("looked"); return false }
        host.lookForSimilarApps()
    }

    @Test
    func rendersEveryStage() async throws {
        let defaults = UserDefaults(suiteName: scratchSuite("notchtune.tests.\(UUID().uuidString)"))!
        let status = LockedBox(PermissionStatus.denied)
        let permissions = PermissionCenter(probe: PermissionProbe(status: { _ in status.withLock { $0 } }, notifications: { .denied }))
        permissions.requester = PermissionCenter.Requester(control: { _, _ in }, screenRecording: {}, inputMonitoring: {}, open: { _ in })
        let host = ToolHost(defaults: defaults, permissions: permissions) { _ in [FakeModule(.windowLayout)] }
        let running = LockedBox(true), quits = LockedBox(false)
        host.takeover.system = Takeover.System(
            isInstalled: { $0 == Self.rectangle }, isRunning: { _ in running.withLock { $0 } },
            quit: { _ in if quits.withLock({ $0 }) { running.withLock { $0 = false } } },
            open: { _ in }, openURL: { _ in }, didReturn: FakeSignal().signal, patience: .milliseconds(100)
        )
        func render(_ name: String) throws {
            try renderToolView(TakeoverNote(host: host, id: .windowLayout), name: "takeover-\(name)", width: 600)
        }
        host.takeover.refresh()
        try render("offer")
        host.store.setEnabled(.windowLayout, true)
        try render("clash")
        await host.takeover.takeOver(.windowLayout)
        try render("permission")
        status.withLock { $0 = .allowed }
        await host.takeover.quitAgain(.windowLayout)
        try render("still-open")
        quits.withLock { $0 = true }
        await host.takeover.quitAgain(.windowLayout)
        #expect(host.takeover.switches[.windowLayout]?.stage == .done)
        try render("done")
    }
}
