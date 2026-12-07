import AppKit
import NotchTuneHighStereo
import SwiftUI
import Testing
@testable import NotchTuneApp

/// Renders the Gadgets tab offscreen with fake devices at the opened notch's
/// width, and checks it fits under the panel's height cap. The 3D model is
/// drawn by SceneKit's offscreen renderer and laid in as a still. Set
/// `NOTCHTUNE_GADGETS_RENDER_DIR` to also write the PNGs for a look.
@MainActor
struct GadgetsRenderTests {
    /// The Gadgets panel's cap on any screen (520; 600 on taller ones), less
    /// the tab bar and margin the controller adds around the measured content.
    private static let contentBudget: CGFloat = 520 - 36 - 8
    private static let tallScreenBudget: CGFloat = 600 - 36 - 8

    @Test
    func airPodsWithNoiseCancellationBothInAndTheCaseCharging() throws {
        let airPods = Self.airPods(left: 82, right: 79, case: 46, caseCharging: true, leftIn: true, rightIn: true, mode: .noiseCancellation)
        let feature = Self.feature(airPods: airPods, devices: Self.desk, notConnected: Self.paired,
                                   mic: .preview(state: .activeHighStereo, enabled: true, instantMic: true, headset: Self.headset(48_000)))
        let height = try render(feature, airPods: airPods, name: "gadgets-airpods-anc")
        #expect(height <= Self.contentBudget)
    }

    @Test
    func oneBudOutOfTheEar() throws {
        let airPods = Self.airPods(left: 64, right: 18, case: 90, caseCharging: false, leftIn: true, rightIn: false, mode: .transparency,
                                   spatial: .headTracked)
        let feature = Self.feature(airPods: airPods, devices: [Self.desk[0]], notConnected: Self.paired,
                                   mic: .preview(state: .off, enabled: false, instantMic: false, headset: Self.headset(48_000)))
        let height = try render(feature, airPods: airPods, name: "gadgets-airpods-one-out")
        #expect(height <= Self.contentBudget)
    }

    @Test
    func noAirPodsButAMouseAndKeyboard() throws {
        let feature = Self.feature(airPods: nil, devices: Self.desk, notConnected: Self.paired, mic: nil)
        let height = try render(feature, airPods: nil, name: "gadgets-mouse-keyboard")
        #expect(height <= Self.contentBudget)
    }

    @Test
    func nothingConnected() throws {
        let feature = Self.feature(airPods: nil, devices: [], notConnected: Self.paired, mic: nil)
        let height = try render(feature, airPods: nil, name: "gadgets-nothing")
        #expect(height <= Self.contentBudget)
    }

    @Test
    func aFullDeskStillFits() throws {
        let airPods = Self.airPods(left: 100, right: 100, case: 12, caseCharging: false, leftIn: true, rightIn: true, mode: .adaptive,
                                   spatial: .fixed)
        let devices = Self.desk + [
            GadgetDevice(id: "c", name: "Pro Controller", kind: .gamepad, battery: GadgetBattery(percent: 55)),
            GadgetDevice(id: "d", name: "SRS-XB100", kind: .speaker, battery: nil),
            GadgetDevice(id: "e", name: "AULA SC580", kind: .mouse, battery: GadgetBattery(percent: 90, isCharging: true)),
        ]
        let feature = Self.feature(airPods: airPods, devices: devices, notConnected: Self.paired,
                                   mic: .preview(state: .pendingAudioPause, enabled: true, instantMic: false, headset: Self.headset(48_000)))
        let height = try render(feature, airPods: airPods, name: "gadgets-full-desk")
        // Five other devices besides AirPods: the taller screens' cap.
        #expect(height <= Self.tallScreenBudget)
    }

    @Test
    func theAirPodsModelRendersOffscreen() throws {
        for (name, left, right) in [("gadgets-model", true, true), ("gadgets-model-one-out", true, false), ("gadgets-model-in-case", false, false)] {
            let scene = AirPodsScene()
            scene.apply(leftInEar: left, rightInEar: right, animated: false)
            let image = try #require(scene.snapshot(size: Self.modelSize, scale: 3))
            #expect(image.size == Self.modelSize)
            // On the notch's near-black, the way the card shows it, at 3x.
            let rep = try #require(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(Self.modelSize.width * 3), pixelsHigh: Int(Self.modelSize.height * 3),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0
            ))
            rep.size = Self.modelSize
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            NSColor(red: 0.06, green: 0.06, blue: 0.065, alpha: 1).setFill()
            NSRect(origin: .zero, size: Self.modelSize).fill()
            image.draw(in: NSRect(origin: .zero, size: Self.modelSize))
            NSGraphicsContext.restoreGraphicsState()
            let onDark = NSImage(size: Self.modelSize)
            onDark.addRepresentation(rep)
            try write(onDark, name: name)
        }
    }

    // MARK: Rendering

    private static let modelSize = CGSize(width: 212, height: 178)

    private func render(_ feature: GadgetsFeature, airPods: AirPodsStatus?, name: String) throws -> CGFloat {
        let scene = AirPodsScene()
        scene.apply(leftInEar: airPods?.leftInEar, rightInEar: airPods?.rightInEar, animated: false)
        scene.setCaseCharging(airPods?.caseBattery?.isCharging == true)
        let still = airPods == nil ? nil : scene.snapshot(size: Self.modelSize)
        let width = OverlayPanelController.preferredNotchOpenedPanelWidth
        let view = GadgetsPanelView(feature: feature, isLive: false, modelSnapshot: still)
            .frame(width: width)
            .padding(.top, 10)
            .background(Color(red: 0.035, green: 0.035, blue: 0.04))
            .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.nsImage)
        try write(image, name: name)
        return image.size.height - 10
    }

    private func write(_ image: NSImage, name: String) throws {
        guard let directory = ProcessInfo.processInfo.environment["NOTCHTUNE_GADGETS_RENDER_DIR"],
              let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
        try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
    }

    // MARK: Fixtures

    static let desk = [
        GadgetDevice(id: "a", name: "MX Master 3S", kind: .mouse, battery: GadgetBattery(percent: 72)),
        GadgetDevice(id: "b", name: "Keychron K17 Pro", kind: .keyboard, battery: GadgetBattery(percent: 17)),
    ]

    static let paired = ["Flow84", "Pro Controller", "SRS-XB100", "AULA SC580", "MX Master 4"]

    static func airPods(
        left: Int, right: Int, case casePercent: Int, caseCharging: Bool,
        leftIn: Bool, rightIn: Bool, mode: ListeningMode, spatial: SpatialAudioMode? = .headTracked
    ) -> AirPodsStatus {
        AirPodsStatus(
            id: "00-c5-85-74-85-52",
            name: "David’s AirPods Pro",
            productID: 0x2014,
            left: GadgetBattery(percent: left),
            right: GadgetBattery(percent: right),
            caseBattery: GadgetBattery(percent: casePercent, isCharging: caseCharging),
            leftInEar: leftIn,
            rightInEar: rightIn,
            listeningMode: mode,
            supportedModes: ListeningMode.supported(anc: true, transparency: true, configs: 6, productID: 0x2014),
            canSetListeningMode: true,
            spatialMode: spatial
        )
    }

    static func headset(_ rate: Double) -> HighStereoHeadset {
        HighStereoHeadset(name: "David’s AirPods Pro", sampleRate: rate, profile: "tsco", isInSCO: true, supportsHighStereo: true)
    }

    static func feature(
        airPods: AirPodsStatus?,
        devices: [GadgetDevice],
        notConnected: [String],
        mic: HighStereoController?
    ) -> GadgetsFeature {
        let suite = "GadgetsRenderTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let monitor = GadgetsMonitor(reader: FakeGadgetsReader())
        monitor.load(airPods: airPods, devices: devices, notConnected: notConnected)
        return GadgetsFeature(
            monitor: monitor,
            highStereo: mic ?? .preview(state: .off, enabled: false, instantMic: false, headset: nil),
            defaults: defaults
        )
    }
}

@MainActor
struct AirPodsSceneTests {
    @Test
    func theCaseOpensWhenABudIsOutAndClosesWhenBothAreIn() {
        let scene = AirPodsScene()
        #expect(!scene.isCaseOpen)
        scene.apply(leftInEar: true, rightInEar: false, animated: false)
        #expect(scene.isCaseOpen)
        scene.apply(leftInEar: false, rightInEar: false, animated: false)
        #expect(scene.isCaseOpen)
        // Unknown means in the ears: no lid flapping on missing data.
        scene.apply(leftInEar: nil, rightInEar: nil, animated: false)
        #expect(!scene.isCaseOpen)
    }

    @Test
    func aSecondSceneIsCheap() {
        _ = AirPodsScene()
        let start = Date()
        _ = AirPodsScene()
        // The meshes are built once per launch; later cards only assemble nodes.
        #expect(Date().timeIntervalSince(start) < 0.1)
    }
}
