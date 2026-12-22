import AppKit
import Testing
@testable import NotchTuneApp

struct DockPreviewGeometryTests {
    private let screen = WindowScreen(
        id: 1, frame: CGRect(x: 0, y: 0, width: 1600, height: 1000), visibleFrame: CGRect(x: 0, y: 30, width: 1600, height: 890)
    )
    private let size = CGSize(width: 460, height: 170)

    @Test
    func sitsBesideTheIconAndInsideTheScreen() {
        let layout = DockLayout(edge: .bottom)
        let icon = CGRect(x: 800, y: 925, width: 60, height: 60)
        let frame = DockPreviewGeometry.panelFrame(icon: icon, size: size, screen: screen, layout: layout)
        #expect(frame.midX == 830 && frame.maxY == 912)
        // A wrong depth from the Dock changes nothing.
        #expect(DockPreviewGeometry.panelFrame(icon: icon.offsetBy(dx: 0, dy: 60), size: size, screen: screen, layout: layout) == frame)
        let corner = DockPreviewGeometry.panelFrame(icon: CGRect(x: 4, y: 925, width: 60, height: 60), size: size, screen: screen, layout: layout)
        #expect(corner.minX == 8)
        let huge = DockPreviewGeometry.panelFrame(icon: icon, size: CGSize(width: 9000, height: 170), screen: screen, layout: layout)
        #expect(screen.frame.contains(huge))
        // A Dock that hides takes no space, so its icons' size decides.
        let hiding = DockPreviewGeometry.panelFrame(icon: icon, size: size, screen: screen, layout: DockLayout(edge: .bottom, hidesItself: true, tileSize: 64))
        #expect(hiding.maxY == 906)
        for edge in [DockEdge.left, .right] {
            let side = DockPreviewGeometry.panelFrame(
                icon: CGRect(x: edge == .left ? 10 : 1530, y: 400, width: 60, height: 60), size: size, screen: screen,
                layout: DockLayout(edge: edge, hidesItself: true)
            )
            #expect(side.midY == 430)
            #expect(edge == .left ? side.minX == 94 : side.maxX == 1506)
        }
    }

    @Test
    func theCorridorLeadsToThePanelWithoutTheNeighbors() {
        for edge in [DockEdge.bottom, .left, .right] {
            let icon = switch edge {
            case .bottom: CGRect(x: 800, y: 925, width: 60, height: 60)
            case .left: CGRect(x: 10, y: 400, width: 60, height: 60)
            case .right: CGRect(x: 1530, y: 400, width: 60, height: 60)
            }
            let panel = DockPreviewGeometry.panelFrame(icon: icon, size: size, screen: screen, layout: DockLayout(edge: edge, hidesItself: true))
            let corridor = DockPreviewGeometry.corridor(icon: icon, panel: panel, edge: edge)
            #expect(corridor.contains(icon) && corridor.intersects(panel), "\(edge)")
            let step: CGFloat = 80
            let neighbor = edge == .bottom ? icon.offsetBy(dx: step, dy: 0) : icon.offsetBy(dx: 0, dy: step)
            #expect(!corridor.contains(neighbor.center), "\(edge)")
        }
    }
}

@MainActor
final class FakeDockPanel: DockPreviewPresenting {
    var model: DockPreviewModel?
    var actions = DockPreviewActions()
    var frame: CGRect?
    var opened: [pid_t] = []

    func prepare(_ model: DockPreviewModel, maximum: CGSize, actions: DockPreviewActions) -> CGSize {
        if self.model !== model { opened.append(model.app.pid) }
        self.model = model
        self.actions = actions
        return CGSize(width: 240 * model.windows.count, height: 170)
    }
    func show(_ frame: CGRect) { self.frame = frame }
    func hide() { model = nil; frame = nil }
}

@MainActor
struct DockPreviewModuleTests {
    private let notes = CGRect(x: 700, y: 925, width: 60, height: 60), mail = CGRect(x: 770, y: 925, width: 60, height: 60)
    private let away = CGPoint(x: 300, y: 300)

    private func run(_ body: (FakeDesktop, DockPreviewModule, FakeDockPanel, WindowHub) async throws -> Void) async rethrows {
        try await withFakeDesktop { desktop, context in
            desktop.icons = [
                DockIcon(app: desktop.addApp(20, "Notes"), frame: notes), DockIcon(app: desktop.addApp(21, "Mail"), frame: mail),
                DockIcon(app: desktop.addApp(FakeDesktop.ownPID, "NotchTune"), frame: notes.offsetBy(dx: 140, dy: 0)),
            ]
            desktop.addWindow(1, of: 20, "Shopping")
            desktop.addWindow(2, of: 20, "Recipes", isMinimized: true)
            desktop.addWindow(3, of: 21, "Inbox")
            desktop.addWindow(4, of: FakeDesktop.ownPID, "Settings")
            let hub = desktop.hub(), panel = FakeDockPanel()
            let module = DockPreviewModule(context: context, hub: hub, presenter: panel)
            #expect(desktop.taps.isEmpty)
            module.start()
            module.start()
            module.options.value.delay = 100
            try await body(desktop, module, panel, hub)
            module.stop()
            #expect(desktop.runningTaps.isEmpty && panel.model == nil && !module.isShowing)
        }
    }

    @Test
    func restingOnAnIconShowsItsWindowsAndLeavingHidesThem() async throws {
        try await run { desktop, _, panel, _ in
            desktop.send(.mouseMoved, at: away)
            desktop.send(.mouseMoved, at: notes.center)
            #expect(panel.model == nil)
            await eventually { panel.model?.app.pid == 20 }
            #expect(panel.model?.windows.map(\.id) == ["w1", "w2"])
            // Up along the way to the panel, and into it: still there.
            desktop.send(.mouseMoved, at: CGPoint(x: notes.midX, y: 918))
            try? await Task.sleep(for: .milliseconds(320))
            desktop.send(.mouseMoved, at: try #require(panel.frame).center)
            try? await Task.sleep(for: .milliseconds(320))
            #expect(panel.model != nil)
            desktop.send(.mouseMoved, at: away)
            await eventually { panel.model == nil }
        }
    }

    @Test
    func passingOverAnIconShowsNothing() async {
        await run { desktop, module, panel, _ in
            module.options.value.delay = 400
            desktop.send(.mouseMoved, at: notes.center)
            try? await Task.sleep(for: .milliseconds(80))
            desktop.send(.mouseMoved, at: away)
            try? await Task.sleep(for: .milliseconds(500))
            #expect(panel.opened.isEmpty)
        }
    }

    @Test
    func movingAlongTheDockHandsThePanelOver() async {
        await run { desktop, _, panel, _ in
            desktop.send(.mouseMoved, at: notes.center)
            await eventually { panel.model?.app.pid == 20 }
            desktop.send(.mouseMoved, at: mail.center)
            await eventually { panel.model?.app.pid == 21 }
            #expect(panel.opened == [20, 21])
            // NotchTune's own icon and empty apps have nothing to show.
            desktop.send(.mouseMoved, at: CGPoint(x: notes.midX + 140, y: notes.midY))
            await eventually { panel.model == nil }
            #expect(panel.opened == [20, 21])
        }
    }

    @Test
    func losingTheMouseClosesThePanel() async {
        await run { desktop, _, panel, _ in
            desktop.send(.mouseMoved, at: notes.center)
            await eventually { panel.model?.app.pid == 20 }
            desktop.isTrusted = false
            desktop.runningTaps.first { $0.channel == .moves }?.lose()
            await eventually { panel.model == nil }
        }
    }

    @Test
    func clickingTheIconDismissesUntilThePointerLeaves() async {
        await run { desktop, module, panel, _ in
            desktop.send(.mouseMoved, at: notes.center)
            await eventually { panel.model != nil }
            #expect(!desktop.send(.leftMouseDown, at: notes.center))
            await eventually { panel.model == nil }
            desktop.send(.mouseMoved, at: CGPoint(x: notes.midX + 3, y: notes.midY))
            try? await Task.sleep(for: .milliseconds(300))
            #expect(panel.model == nil)
            desktop.send(.mouseMoved, at: away)
            try? await Task.sleep(for: .milliseconds(80))
            desktop.send(.mouseMoved, at: mail.center)
            await eventually { panel.model?.app.pid == 21 }

            module.options.value.excluded = ["test.notes"]
            #expect(panel.model == nil)
            desktop.send(.mouseMoved, at: notes.center)
            try? await Task.sleep(for: .milliseconds(300))
            #expect(panel.model == nil)
        }
    }

    @Test
    func cardsOpenCloseAndMinimize() async throws {
        try await run { desktop, _, panel, _ in
            desktop.send(.mouseMoved, at: notes.center)
            await eventually { panel.model != nil }
            panel.actions.toggleMinimized(try #require(panel.model).windows[1])
            await eventually { panel.model?.windows[1].isMinimized == false }
            #expect(desktop.log.contains("restore 2"))
            panel.actions.close(try #require(panel.model).windows[0])
            await eventually { panel.model?.windows.map(\.id) == ["w2"] }
            panel.actions.open(try #require(panel.model).windows[0])
            #expect(panel.model == nil)
            await eventually { desktop.log.contains("forward 2") }

            desktop.send(.mouseMoved, at: away)
            try? await Task.sleep(for: .milliseconds(80))
            desktop.send(.mouseMoved, at: mail.center)
            await eventually { panel.model?.app.pid == 21 }
            panel.actions.close(try #require(panel.model).windows[0])
            await eventually { panel.model == nil }
        }
    }

    @Test
    func picturesNeedScreenRecordingAndAreForgotten() async {
        await run { desktop, module, panel, hub in
            desktop.send(.mouseMoved, at: notes.center)
            await eventually { panel.model != nil }
            #expect(panel.model?.showsPictures == false && hub.thumbnails.images.isEmpty)
            module.close()
            desktop.canCapture = true
            desktop.send(.mouseMoved, at: mail.center)
            await eventually { panel.model?.app.pid == 21 }
            #expect(panel.model?.showsPictures == true)
            await eventually { hub.thumbnails.images[3] != nil }
            module.stop()
            #expect(hub.thumbnails.images.isEmpty)
        }
    }

    @Test
    func optionsSurviveARoundTripAndBadValuesFallBack() async {
        await withFakeDesktop { _, context in
            let store = OptionStore(.dockPreview, in: context.defaults)
            var options = DockPreviewOptions()
            options.delay = 700
            options.showsPictures = false
            options.size = .small
            options.showsMinimized = false
            options.onlyThisSpace = true
            options.excluded = ["a"]
            options.save(to: store)
            #expect(DockPreviewOptions(from: store) == options)
            store.set("delay", 99_999)
            store.set("size", "vast")
            #expect(DockPreviewOptions(from: store).delay == 1500 && DockPreviewOptions(from: store).size == .medium)
        }
    }
}
