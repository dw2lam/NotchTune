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
    func everyAirPodsModelHasGlyphs() throws {
        // Pro, AirPods 4, AirPods 3, AirPods 1/2, Max, and an unknown model.
        for id: UInt32? in [0x2027, 0x2014, 0x201B, 0x2013, 0x200F, 0x201F, nil] {
            let family = AirPodsGlyphFamily.forProduct(id)
            #expect(NSImage(systemSymbolName: family.pair, accessibilityDescription: nil) != nil)
            for name in [family.left, family.right, family.chargingCase].compactMap({ $0 }) {
                #expect(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil, "\(name)")
            }
            #expect((family.left == nil) == (family.right == nil))
        }
        #expect(AirPodsGlyphFamily.forProduct(0x201F).chargingCase == nil)
    }

    @Test
    func everyAirPodsProSharesOneModelFile() {
        for id: UInt32 in [0x200E, 0x2014, 0x2024, 0x2027] {
            #expect(AirPodsModelAsset.names(for: id).first == "AirPodsPro")
        }
        #expect(AirPodsModelAsset.names(for: 0x201B).isEmpty)
    }

    @Test
    func withoutAModelFileTheCardDrawsGlyphs() throws {
        let empty = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: empty) }
        // No model in the app, none added: glyphs.
        #expect(AirPodsModelAsset.url(for: 0x2027, userDirectory: empty) == nil)
        // The holder reads a file off the main thread, so it starts on glyphs either way.
        #expect(AirPodsSceneHolder().scene(for: 0x2027) == nil)
    }

    @Test
    func aModelTheUserAddedIsFoundForEveryPro() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("AirPodsPro.usdz")
        try Data().write(to: file)
        for id: UInt32 in [0x200E, 0x2014, 0x2024, 0x2027] {
            #expect(AirPodsModelAsset.url(for: id, userDirectory: directory) == file)
        }
        #expect(AirPodsModelAsset.url(for: 0x201B, userDirectory: directory) == nil)
    }

    // MARK: Rendering

    private static let modelSize = CGSize(width: 212, height: 178)

    private func render(_ feature: GadgetsFeature, airPods: AirPodsStatus?, name: String) throws -> CGFloat {
        // The 3D model when one ships for these AirPods; otherwise the card's glyphs.
        // Only a model in the app, not one added on this Mac, so renders stay the same everywhere.
        let scene = AirPodsModelAsset.url(for: airPods?.productID, userDirectory: nil).flatMap(AirPodsScene.init(modelURL:))
        scene?.apply(leftInEar: airPods?.leftInEar, rightInEar: airPods?.rightInEar, animated: false)
        let still = airPods == nil ? nil : scene?.snapshot(size: Self.modelSize)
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
