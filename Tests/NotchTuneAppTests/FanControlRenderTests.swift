import AppKit
import SwiftUI
import Testing
@testable import NotchTuneApp

/// Renders the System tab with fan control in each of its states, and the
/// Fans settings content, offscreen. The System tab must still fit under
/// the panel's height cap. Set `NOTCHTUNE_SYSTEM_RENDER_DIR` to also write
/// the PNGs for a look.
@MainActor
struct FanControlRenderTests {
    private static let contentBudget: CGFloat = 600 - 36 - 8

    @Test
    func aPresetInUseWithTargetsFitsThePanel() throws {
        let fans = controller(.ready)
        fans.loadSelectionForPreview(.preset(FanSettings.defaultPresets[1].id))
        fans.loadForPreview(helperState: .ready, reading: Self.reading(), targets: [0: 4400, 1: 4400])
        let height = try renderPanel(fans, name: "fans-panel-preset")
        #expect(height <= Self.contentBudget)
    }

    @Test
    func aBoostShowsItsCountdown() throws {
        let fans = controller(.ready)
        fans.loadForPreview(
            helperState: .ready,
            reading: Self.reading(),
            targets: [0: 7826, 1: 7826],
            boost: FanBoost(minutes: 15, from: Date().addingTimeInterval(-28))
        )
        let height = try renderPanel(fans, name: "fans-panel-boost")
        #expect(height <= Self.contentBudget)
    }

    @Test
    func theSafetyOverrideSaysSo() throws {
        let fans = controller(.ready)
        fans.loadSelectionForPreview(.preset(FanSettings.defaultPresets[0].id))
        fans.loadForPreview(
            helperState: .ready,
            reading: Self.reading(celsius: 97),
            targets: [0: 7826, 1: 7826],
            isSafetyEngaged: true
        )
        let height = try renderPanel(fans, name: "fans-panel-safety", celsius: 97)
        #expect(height <= Self.contentBudget)
    }

    @Test
    func withoutTheHelperTheCardOffersSetup() throws {
        let fans = controller(.notInstalled)
        fans.loadForPreview(helperState: .notInstalled, reading: Self.reading())
        let height = try renderPanel(fans, name: "fans-panel-setup")
        #expect(height <= Self.contentBudget)
    }

    @Test
    func aFanlessMacShowsTheTemperatureOnly() throws {
        let fans = controller(.ready)
        fans.loadForPreview(helperState: .ready, reading: Self.reading(fans: 0))
        let height = try renderPanel(fans, name: "fans-panel-fanless", fanCount: 0)
        #expect(height <= Self.contentBudget)
    }

    @Test
    func theSettingsContentRendersWithTheCurveEditor() throws {
        let fans = controller(.ready)
        fans.loadSelectionForPreview(.preset(FanSettings.defaultPresets[1].id))
        fans.loadForPreview(helperState: .ready, reading: Self.reading(), targets: [0: 4400, 1: 4400])
        let view = FanSettingsContent(fans: fans, editing: FanSettings.defaultPresets[1].id)
            // The theme's window chrome is AppKit, which ImageRenderer can't
            // draw; its type, tint and button styles are what matter here.
            // (The menu pickers and the name field are AppKit too and draw
            // as placeholders.)
            .foregroundStyle(SettingsTheme.paper)
            .tint(SettingsTheme.accent)
            .buttonStyle(SettingsCapsuleButtonStyle())
            .frame(width: 640)
            .padding(24)
            .background(SettingsTheme.window)
            .environment(\.colorScheme, .dark)
        _ = try render(view, name: "fans-settings-curve")
    }

    @Test
    func theSettingsContentWithoutTheHelper() throws {
        let fans = controller(.notInstalled)
        fans.loadForPreview(helperState: .notInstalled, reading: Self.reading())
        let view = FanSettingsContent(fans: fans, editing: FanSettings.defaultPresets[2].id)
            // The theme's window chrome is AppKit, which ImageRenderer can't
            // draw; its type, tint and button styles are what matter here.
            // (The menu pickers and the name field are AppKit too and draw
            // as placeholders.)
            .foregroundStyle(SettingsTheme.paper)
            .tint(SettingsTheme.accent)
            .buttonStyle(SettingsCapsuleButtonStyle())
            .frame(width: 640)
            .padding(24)
            .background(SettingsTheme.window)
            .environment(\.colorScheme, .dark)
        _ = try render(view, name: "fans-settings-setup")
    }

    @Test
    func thePresetPickerFoldsWhatDoesntFitIntoMore() throws {
        let fans = controller(.ready)
        for name in ["Gaming", "Rendering long jobs", "Night"] {
            fans.addPreset(name: name, kind: .fixed(level: 0.6))
        }
        fans.loadSelectionForPreview(.preset(FanSettings.defaultPresets[0].id))
        fans.loadForPreview(helperState: .ready, reading: Self.reading(), targets: [0: 3000, 1: 3000])
        for (picker, name) in [(SystemThermalCard.Picker.preset, "fans-card-presets"), (.boost, "fans-card-boost-picker")] {
            let view = SystemThermalCard(thermal: Self.reading(), picker: picker)
                .environment(fans)
                .frame(width: 286)
                .padding(10)
                .background(Color(red: 0.035, green: 0.035, blue: 0.04))
                .environment(\.colorScheme, .dark)
            _ = try render(view, name: name)
        }
    }

    @MainActor
    @Observable
    final class Seen {
        var isOnScreen = true
    }

    private struct FanSection: View {
        let fans: FanController
        let seen: Seen

        var body: some View {
            Color.clear
                .readsFansWhileSeen(fans)
                .environment(\.settingsWindowIsOnScreen, seen.isOnScreen)
        }
    }

    /// Settings minimized or covered: its fan section is still there, but the
    /// sensors rest until it can be seen again.
    @Test
    func sensorsAreReadOnlyWhileTheSectionCanBeSeen() async {
        let fans = controller(.ready)
        let seen = Seen()
        let window = NSWindow(
            contentRect: NSRect(x: HarnessHeadless.offscreenOffsetX, y: 0, width: 100, height: 100),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: FanSection(fans: fans, seen: seen))
        window.orderFrontRegardless()
        defer { window.close() }
        await settle(seconds: 0.2)
        #expect(fans.wantsLoop)
        seen.isOnScreen = false
        await settle(seconds: 0.1)
        #expect(!fans.wantsLoop)
        seen.isOnScreen = true
        await settle(seconds: 0.1)
        #expect(fans.wantsLoop)
        window.contentView = nil
        await settle(seconds: 0.1)
        #expect(!fans.wantsLoop)
    }

    // MARK: Rig

    private func controller(_ state: FanController.HelperState) -> FanController {
        let defaults = UserDefaults(suiteName: scratchSuite("fan-render-\(UUID().uuidString)"))!
        let installer = FakeInstaller()
        installer.isInstalled = state != .notInstalled
        return FanController(
            store: FanSettingsStore(defaults: defaults),
            helper: HandlerBackedHelper(smc: FakeSMC.appleSilicon()),
            installer: installer,
            thermal: FakeThermal(),
            startsLoop: false
        )
    }

    private static func reading(celsius: Double = 58.2, fans: Int = 2) -> ThermalReading {
        ThermalReading(
            cpuCelsius: celsius,
            sensorNames: ["PMU tdie1"],
            fans: (0..<fans).map { FanReading(index: $0, rpm: [4380, 4412][$0], minRPM: 2317, maxRPM: 7826) },
            thermalState: celsius >= 95 ? .serious : .nominal,
            gpuCelsius: celsius - 4
        )
    }

    private func renderPanel(_ fans: FanController, name: String, celsius: Double = 58.2, fanCount: Int = 2) throws -> CGFloat {
        let sampler = SystemMetricsSampler(reader: FakeSystemMetricsReader(), publicIP: PublicIPLookup(fetch: { throw URLError(.cancelled) }))
        let gb: Int64 = 1_000_000_000
        sampler.load(
            cpuLoad: 0.31,
            cpuHistory: (0..<60).map { 0.2 + 0.1 * sin(Double($0) / 5) },
            memory: MemoryReading(totalBytes: 24 * 1_073_741_824, usedBytes: 12 * 1_073_741_824, pressure: .normal),
            networkRates: NetworkRates(bytesInPerSecond: 420_000, bytesOutPerSecond: 61_000),
            downloadHistory: (0..<60).map { 400_000 + 300_000 * sin(Double($0) / 4) },
            uploadHistory: (0..<60).map { 60_000 + 40_000 * cos(Double($0) / 3) },
            thermal: Self.reading(celsius: celsius, fans: fanCount),
            volumes: [
                VolumeReading(name: "Macintosh HD", path: "/", totalBytes: 995 * gb, availableBytes: 415 * gb, isStartupDisk: true),
                VolumeReading(name: "512", path: "/Volumes/512", totalBytes: 500 * gb, availableBytes: 100 * gb, isStartupDisk: false),
            ],
            battery: BatteryReading(percent: 61, isCharging: true, isPluggedIn: true, minutesRemaining: 76),
            network: NetworkDetails(
                interfaceName: "en0",
                kind: .wifi,
                ipv4: "192.168.2.21",
                ipv6: "2607:fea8:4e1:9a00:1c2d:3e4f:5a6b:7c8d",
                router: "192.168.2.1",
                dnsServers: ["192.168.2.1"],
                rssi: -61,
                transmitRateMbps: 866
            ),
            bootTime: Date().addingTimeInterval(-86_400),
            gpu: GPUReading(utilization: 0.42, name: "Apple M5 Pro", coreCount: 16, memoryInUseBytes: 2_100_000_000),
            gpuHistory: (0..<60).map { 0.35 + 0.1 * sin(Double($0) / 4) },
            batteryPower: BatteryPower(inputWatts: 83.7, systemWatts: 78.7, batteryWatts: 4.1, celsius: 30.9)
        )
        let view = SystemPanelView(sampler: sampler, layoutStore: VitalsLayoutStore(layout: .default), isLive: false)
            .environment(fans)
            .frame(width: OverlayPanelController.preferredNotchOpenedPanelWidth)
            .padding(.top, 10)
            .background(Color(red: 0.035, green: 0.035, blue: 0.04))
            .environment(\.colorScheme, .dark)
        return try render(view, name: name) - 10
    }

    private func render<V: View>(_ view: V, name: String) throws -> CGFloat {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.nsImage)
        if let directory = ProcessInfo.processInfo.environment["NOTCHTUNE_SYSTEM_RENDER_DIR"],
           let tiff = image.tiffRepresentation,
           let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
        }
        return image.size.height
    }
}
