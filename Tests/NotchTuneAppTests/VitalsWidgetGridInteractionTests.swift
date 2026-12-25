import AppKit
import SwiftUI
import Testing
@testable import NotchTuneApp

/// Drives the Vitals tab's press gesture with mouse events sent straight to
/// an offscreen window in this process (`NSWindow.sendEvent`): nothing is
/// posted to the system's event stream and nothing appears on screen.
/// Checks a click still focuses a tile, a hold enters arrange mode, the fan
/// chips keep their clicks, a drag reorders, and the minus / plus / Done
/// controls work.
@MainActor
@Suite(.serialized)
struct VitalsWidgetGridInteractionTests {
    nonisolated private static let size = CGSize(width: 620, height: 620)
    /// `SystemPanelView`'s padding around the grid.
    nonisolated private static let inset = CGPoint(x: 16, y: 2)

    @Test
    func aClickStillFocusesTheTile() async throws {
        try await withHostedTab { rig in
            await click(rig, at: try rig.center(.cpu))
            #expect(rig.sampler.vitalsDetail.focus == .cpu)
            #expect(!rig.state.isArranging)
            await click(rig, at: try rig.center(.cpu))
            #expect(rig.sampler.vitalsDetail.focus == nil)
        }
    }

    @Test
    func aHoldEntersArrangeModeWithoutFocusing() async throws {
        try await withHostedTab { rig in
            let point = try rig.center(.memory)
            send(.leftMouseDown, at: point, in: rig.window)
            await settle(seconds: HoldToEdit.duration + 0.25)
            #expect(rig.state.isArranging)
            send(.leftMouseUp, at: point, in: rig.window)
            await settle(seconds: 0.15)
            #expect(rig.sampler.vitalsDetail.focus == nil)
            #expect(rig.state.isArranging)

            // In arrange mode a click on a widget doesn't focus it.
            await click(rig, at: try rig.center(.cpu))
            #expect(rig.sampler.vitalsDetail.focus == nil)
        }
    }

    @Test
    func aPressThatSlidesOffIsNeitherClickNorHold() async throws {
        try await withHostedTab { rig in
            let point = try rig.center(.cpu)
            send(.leftMouseDown, at: point, in: rig.window)
            await settle(seconds: 0.05)
            send(.leftMouseDragged, at: CGPoint(x: point.x, y: point.y - 60), in: rig.window)
            await settle(seconds: HoldToEdit.duration + 0.2)
            #expect(!rig.state.isArranging)
            send(.leftMouseUp, at: CGPoint(x: point.x, y: point.y - 60), in: rig.window)
            await settle(seconds: 0.1)
            #expect(rig.sampler.vitalsDetail.focus == nil)
        }
    }

    @Test
    func theFanChipsKeepTheirClicks() async throws {
        try await withHostedTab { rig in
            #expect(rig.fans.selection == .fullSpeed)
            // "Auto", the first chip after the tile's "FANS" label.
            let tile = try rig.frame(.fans)
            await click(rig, at: rig.point(x: tile.minX + 60, y: tile.minY + 19))
            #expect(rig.fans.selection == .automatic)
            #expect(!rig.state.isArranging)
        }
    }

    /// Straight after launch only the notch has looked at the helper: nobody
    /// has opened Settings, which used to be what brought the chips to life.
    @Test
    func theFanChipsWorkBeforeSettingsWasEverOpened() async throws {
        let fans = Self.freshFans()
        try await withHostedTab(fans: fans) { rig in
            #expect(fans.helperState == .ready)
            #expect(fans.reading == nil)
            let tile = try rig.frame(.fans)
            let y = tile.minY + 19
            // The chips' widths follow the font: walk along the line to Max.
            var x = tile.minX + 44
            while x < tile.maxX - 10, fans.selection != .fullSpeed {
                await click(rig, at: rig.point(x: x, y: y))
                x += 14
            }
            #expect(fans.selection == .fullSpeed)
            #expect(!rig.state.isArranging)
        }
    }

    @Test
    func draggingInArrangeModeReorders() async throws {
        try await withHostedTab { rig in
            rig.state.isArranging = true
            await settle(seconds: 0.2)
            let gpu = try rig.frame(.gpu)
            var point = try rig.center(.cpu)
            let target = rig.point(x: gpu.maxX - 30, y: gpu.midY)
            send(.leftMouseDown, at: point, in: rig.window)
            while point.x < target.x {
                point.x += 14
                send(.leftMouseDragged, at: point, in: rig.window)
                await settle(seconds: 0.01)
            }
            send(.leftMouseUp, at: point, in: rig.window)
            await settle(seconds: 0.15)
            #expect(rig.store.layout.shown.prefix(2) == [.gpu, .cpu])
            #expect(rig.state.isArranging)
            #expect(rig.sampler.vitalsDetail.focus == nil)
        }
    }

    @Test
    func holdingThenDraggingMovesTheWidgetInOnePress() async throws {
        try await withHostedTab { rig in
            // Memory (row 2, right) dragged onto Battery's right half.
            let battery = try rig.frame(.battery)
            var point = try rig.center(.memory)
            send(.leftMouseDown, at: point, in: rig.window)
            await settle(seconds: HoldToEdit.duration + 0.2)
            #expect(rig.state.isArranging)
            let target = rig.point(x: battery.maxX - 30, y: battery.midY)
            // Right within Memory's own slot (nothing moves), then down.
            while point.x < target.x {
                point.x += 10
                send(.leftMouseDragged, at: point, in: rig.window)
                await settle(seconds: 0.01)
            }
            while point.y > target.y {
                point.y -= 10
                send(.leftMouseDragged, at: point, in: rig.window)
                await settle(seconds: 0.01)
            }
            send(.leftMouseUp, at: point, in: rig.window)
            await settle(seconds: 0.15)
            let shown = rig.store.layout.shown
            #expect(shown.firstIndex(of: .memory)! > shown.firstIndex(of: .battery)!)
            #expect(rig.sampler.vitalsDetail.focus == nil)
        }
    }

    @Test
    func minusHidesPlusShowsAndTheSlotOpensTheLibrary() async throws {
        try await withHostedTab { rig in
            rig.state.isArranging = true
            await settle(seconds: 0.3)
            // The minus disc sits over the widget's top-left corner.
            let gpu = try rig.frame(.gpu)
            await click(rig, at: rig.point(x: gpu.minX + 1, y: gpu.minY + 1))
            #expect(rig.store.layout.hidden == [.gpu])
            #expect(rig.state.isArranging)
            await settle(seconds: 0.3)

            // GPU now waits as a chip under the grid; a click brings it back
            // at the end.
            let gridBottom = rig.state.frames.values.map(\.maxY).max() ?? 0
            await click(rig, at: rig.point(x: 50, y: gridBottom + 10 + 12 + 10 + 4 + 13))
            #expect(rig.store.layout.hidden.isEmpty)
            #expect(rig.store.layout.shown.last == .gpu)
            await settle(seconds: 0.3)

            // Under the grid and its hint: the way into the library.
            let bottom = rig.state.frames.values.map(\.maxY).max() ?? 0
            await click(rig, at: rig.point(x: 100, y: bottom + 10 + 12 + 10 + RollDial<Int>.size.height + 10 + 20))
            #expect(rig.state.openedLibrary)
            #expect(rig.state.isArranging)
        }
    }

    /// A click on a widget being edited opens its options, with it alone
    /// above them; rolling a dial changes it there and then.
    @Test
    func aClickTunesAWidgetAndItsDialChangesIt() async throws {
        try await withHostedTab { rig in
            rig.state.isArranging = true
            await settle(seconds: 0.3)
            await click(rig, at: try rig.center(.memory))
            #expect(rig.state.tuned == .memory)
            #expect(rig.sampler.vitalsDetail.focus == nil, "it isn't opened as well")
            await settle(seconds: 0.5)
            #expect(Set(rig.state.frames.keys) == [.memory])
            let tile = try rig.frame(.memory)
            #expect(tile.width > 500, "alone, it takes the full width")

            // The first dial (what to show) sits at the right, under the
            // back button's line; its next option is on its right.
            #expect(rig.store.layout.figureStyle(for: .memory) == .value)
            let dial = CGPoint(x: Self.size.width - 2 * Self.inset.x - RollDial<Int>.size.width / 2, y: tile.maxY + 10 + 2 + 26 + 10 + 16)
            await click(rig, at: rig.point(x: dial.x + 75, y: dial.y))
            #expect(await settles { rig.store.layout.figureStyle(for: .memory) == .percent })
            await settle(seconds: 0.6)

            // Dragged back.
            var point = rig.point(x: dial.x, y: dial.y)
            send(.leftMouseDown, at: point, in: rig.window)
            for _ in 0..<8 {
                point.x += 9
                send(.leftMouseDragged, at: point, in: rig.window)
                await settle(seconds: 0.015)
            }
            await settle(seconds: 0.15)
            send(.leftMouseUp, at: point, in: rig.window)
            #expect(await settles { rig.store.layout.figureStyle(for: .memory) == .value })

            // Back to all of them.
            await click(rig, at: rig.point(x: 30, y: tile.maxY + 10 + 2 + 13))
            #expect(rig.state.tuned == nil && rig.state.isArranging)
        }
    }

    // MARK: - The other looks

    @Test(arguments: [VitalsLook.overview, .list, .summary])
    func aFigureOpensItsDetailsAndCanBeMovedAndHidden(_ look: VitalsLook) async throws {
        try await withHostedTab(layout: VitalsLayout(look: look)) { rig in
            // What's over the figures isn't in the grid's own coordinates.
            let above = look == .list ? 0 : VitalsFigurePacking.cardHeight + VitalsFigurePacking.spacing
            @MainActor func center(_ widget: VitalsWidget) throws -> CGPoint {
                let point = try rig.center(widget)
                return CGPoint(x: point.x, y: point.y - above)
            }
            // Nothing jumps on a click.
            let before = rig.state.frames
            #expect(before.count == 7)
            await click(rig, at: try center(.memory))
            await settle(seconds: 0.3)
            #expect(rig.state.frames == before && !rig.state.isArranging)
            #expect(rig.sampler.vitalsDetail.focus == nil)

            // A hold edits.
            let point = try center(.cpu)
            send(.leftMouseDown, at: point, in: rig.window)
            await settle(seconds: HoldToEdit.duration + 0.25)
            #expect(rig.state.isArranging)
            send(.leftMouseUp, at: point, in: rig.window)
            await settle(seconds: 0.4)

            // CPU onto Memory: it takes its place.
            var at = try center(.cpu)
            let target = try center(.memory)
            let step = CGVector(dx: (target.x - at.x) / 24, dy: (target.y - at.y) / 24)
            send(.leftMouseDown, at: at, in: rig.window)
            for _ in 0..<24 {
                at.x += step.dx; at.y += step.dy
                send(.leftMouseDragged, at: at, in: rig.window)
                await settle(seconds: 0.012)
            }
            send(.leftMouseUp, at: at, in: rig.window)
            await settle(seconds: 0.4)
            #expect(rig.store.layout.shown.firstIndex(of: .cpu) == 3)

            // The minus, then its options with it alone.
            let gpu = try rig.frame(.gpu)
            await click(rig, at: rig.point(x: gpu.minX + 1, y: look == .list ? gpu.midY : above + gpu.minY + 1))
            #expect(rig.store.layout.hidden == [.gpu])
            await settle(seconds: 0.4)
            await click(rig, at: try center(.battery))
            #expect(rig.state.tuned == .battery)
        }
    }

    @Test
    func theLookIsPickedFromTheNotchToo() async throws {
        try await withHostedTab { rig in
            rig.state.isArranging = true
            await settle(seconds: 0.4)
            let bottom = rig.state.frames.values.map(\.maxY).max() ?? 0
            // The dial's next option, on its right.
            let dial = CGPoint(x: Self.size.width - 2 * Self.inset.x - RollDial<Int>.size.width / 2, y: bottom + 32 + RollDial<Int>.size.height / 2)
            await click(rig, at: rig.point(x: dial.x + 75, y: dial.y))
            await settle(seconds: 0.8)
            #expect(rig.store.layout.look == .overview)
            // A little over a figure's 68, tilted as it wiggles.
            let height = try rig.frame(.cpu).height
            #expect(rig.state.isArranging && abs(height - 68) < 3)
        }
    }

    @Test
    func theLastWidgetHasNoMinus() async throws {
        try await withHostedTab(layout: VitalsLayout(hidden: Set(VitalsWidget.allCases).subtracting([.cpu]))) { rig in
            rig.state.isArranging = true
            await settle(seconds: 0.3)
            let cpu = try rig.frame(.cpu)
            await click(rig, at: rig.point(x: cpu.minX + 1, y: cpu.minY + 1))
            #expect(rig.store.layout.shown == [.cpu])
        }
    }

    @Test
    func theScrollViewTheNotchWrapsTheTabInStillReportsItsHeight() async throws {
        // IslandPanelView puts the tab in a ScrollView (for layouts taller
        // than the panel's cap); the panel is sized from this measurement.
        let state = HostState()
        let sampler = Self.sampler()
        let store = VitalsLayoutStore(layout: .default)
        let view = ScrollView(.vertical) {
            SystemPanelView(sampler: sampler, layoutStore: store, isLive: false)
                .environment(Self.fans())
        }
        .onPreferenceChange(SystemContentHeightKey.self) { height in
            MainActor.assumeIsolated { state.frames[.cpu] = CGRect(x: 0, y: 0, width: 1, height: height) }
        }
        .frame(width: Self.size.width, height: 300)
        let host = NSHostingView(rootView: view)
        host.frame = CGRect(x: 0, y: 0, width: Self.size.width, height: 300)
        let window = NSWindow(
            contentRect: CGRect(origin: CGPoint(x: HarnessHeadless.offscreenOffsetX, y: 0), size: host.frame.size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        await settle(seconds: 0.2)
        // The whole tab, not the 300pt the scroll view was given.
        let measured = try #require(state.frames[.cpu]?.height)
        #expect(measured > 400)
    }

    // MARK: - Hosting

    @MainActor
    @Observable
    final class HostState {
        var isArranging = false
        var tuned: VitalsWidget?
        var openedLibrary = false
        var frames: [VitalsWidget: CGRect] = [:]
    }

    struct Rig {
        let sampler: SystemMetricsSampler
        let store: VitalsLayoutStore
        let state: HostState
        let fans: FanController
        let window: NSWindow

        /// A point in the grid's coordinates, in the window's (bottom-left
        /// origin).
        func point(x: CGFloat, y: CGFloat) -> CGPoint {
            CGPoint(x: VitalsWidgetGridInteractionTests.inset.x + x,
                    y: VitalsWidgetGridInteractionTests.size.height - (VitalsWidgetGridInteractionTests.inset.y + y))
        }

        @MainActor
        func frame(_ widget: VitalsWidget) throws -> CGRect {
            try #require(state.frames[widget])
        }

        @MainActor
        func center(_ widget: VitalsWidget) throws -> CGPoint {
            let frame = try frame(widget)
            return point(x: frame.midX, y: frame.midY)
        }
    }

    private struct Host: View {
        let sampler: SystemMetricsSampler
        let store: VitalsLayoutStore
        let state: HostState
        let fans: FanController

        var body: some View {
            SystemPanelView(
                sampler: sampler,
                layoutStore: store,
                isLive: false,
                arrange: VitalsArrangeControl(
                    isArranging: state.isArranging, setArranging: { state.isArranging = $0 },
                    tuned: state.tuned, tune: { state.tuned = $0 }, openLibrary: { state.openedLibrary = true }
                )
            )
            .environment(fans)
            .onPreferenceChange(FramesKey<VitalsWidget>.self) { frames in
                MainActor.assumeIsolated { state.frames = frames }
            }
            .frame(width: VitalsWidgetGridInteractionTests.size.width, height: VitalsWidgetGridInteractionTests.size.height, alignment: .top)
        }
    }

    private func withHostedTab(
        layout: VitalsLayout = .default,
        fans: FanController? = nil,
        _ body: (Rig) async throws -> Void
    ) async throws {
        try await OffscreenGestureLock.shared.run {
            try await hostTab(layout: layout, fans: fans ?? Self.fans(), body)
        }
    }

    private func hostTab(
        layout: VitalsLayout,
        fans: FanController,
        _ body: (Rig) async throws -> Void
    ) async throws {
        let sampler = Self.sampler()
        let store = VitalsLayoutStore(layout: layout)
        let state = HostState()
        let host = NSHostingView(rootView: Host(sampler: sampler, store: store, state: state, fans: fans))
        host.frame = CGRect(origin: .zero, size: Self.size)
        // Parked far beyond every display, like the harness's headless panel.
        let window = NSWindow(
            contentRect: CGRect(origin: CGPoint(x: HarnessHeadless.offscreenOffsetX, y: 0), size: Self.size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        await settle(seconds: 0.2)
        try await body(Rig(sampler: sampler, store: store, state: state, fans: fans, window: window))
    }

    /// As the app has it at launch: the helper installed, nothing asked yet.
    private static func freshFans() -> FanController {
        let defaults = UserDefaults(suiteName: scratchSuite("vitals-interaction-\(UUID().uuidString)"))!
        let fans = FanController(
            store: FanSettingsStore(defaults: defaults),
            helper: HandlerBackedHelper(smc: FakeSMC.appleSilicon()),
            installer: FakeInstaller(),
            thermal: FakeThermal(),
            startsLoop: false
        )
        fans.start()
        return fans
    }

    private static func fans() -> FanController {
        let fans = freshFans()
        fans.loadSelectionForPreview(.fullSpeed)
        fans.loadForPreview(helperState: .ready, reading: thermal)
        return fans
    }

    private static let thermal = ThermalReading(
        cpuCelsius: 56,
        sensorNames: ["PMU tdie1"],
        fans: (0..<2).map { FanReading(index: $0, rpm: 3000, minRPM: 2317, maxRPM: 7826) },
        thermalState: .nominal,
        gpuCelsius: 50
    )

    private static func sampler() -> SystemMetricsSampler {
        let sampler = SystemMetricsSampler(reader: FakeSystemMetricsReader(), publicIP: PublicIPLookup(fetch: { throw URLError(.cancelled) }))
        let gb: Int64 = 1_000_000_000
        sampler.load(
            cpuLoad: 0.3,
            cpuHistory: (0..<60).map { 0.2 + 0.1 * sin(Double($0) / 5) },
            memory: MemoryReading(totalBytes: 24 * 1_073_741_824, usedBytes: 12 * 1_073_741_824, pressure: .normal),
            networkRates: NetworkRates(bytesInPerSecond: 420_000, bytesOutPerSecond: 61_000),
            downloadHistory: (0..<60).map { 400_000 + 300_000 * sin(Double($0) / 4) },
            uploadHistory: (0..<60).map { 60_000 + 40_000 * cos(Double($0) / 3) },
            thermal: thermal,
            volumes: [VolumeReading(name: "Macintosh HD", path: "/", totalBytes: 995 * gb, availableBytes: 415 * gb, isStartupDisk: true)],
            battery: BatteryReading(percent: 61, isCharging: false, isPluggedIn: false, minutesRemaining: 200),
            network: NetworkDetails(
                interfaceName: "en0", kind: .wifi, ipv4: "192.168.2.21", ipv6: nil,
                router: "192.168.2.1", dnsServers: ["192.168.2.1"], rssi: -61, transmitRateMbps: 866
            ),
            bootTime: Date().addingTimeInterval(-86_400),
            gpu: GPUReading(utilization: 0.4, name: "Apple M5 Pro", coreCount: 16),
            gpuHistory: (0..<60).map { 0.3 + 0.1 * sin(Double($0) / 4) }
        )
        return sampler
    }

    // MARK: - Events

    private func click(_ rig: Rig, at point: CGPoint) async {
        send(.leftMouseDown, at: point, in: rig.window)
        await settle(seconds: 0.05)
        send(.leftMouseUp, at: point, in: rig.window)
        await settle(seconds: 0.2)
    }

    private func send(_ type: NSEvent.EventType, at point: CGPoint, in window: NSWindow) {
        guard let event = NSEvent.mouseEvent(
            with: type,
            location: point,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: type == .leftMouseUp ? 0 : 1
        ) else { return }
        window.sendEvent(event)
    }
}
