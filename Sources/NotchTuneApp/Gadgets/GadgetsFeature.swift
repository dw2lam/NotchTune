import AppKit
import Foundation
import NotchTuneHighStereo
import Observation

/// Everything the Gadgets tab owns: the device monitor (runs only while the
/// tab shows), head tracking for the 3D model (only while it shows and the
/// user asked for it), and Better mic audio (High Stereo), the one piece
/// that keeps running with the notch closed, when it's on, because it reacts
/// to the mic. Off, it costs nothing.
@MainActor
@Observable
final class GadgetsFeature {
    let monitor: GadgetsMonitor
    let highStereo: HighStereoController
    /// Made the first time the AirPods card shows.
    @ObservationIgnored private var headTrackerStorage: HeadTracker?

    /// The 3D model follows the wearer's head (asks for Motion access once).
    var followHead: Bool {
        didSet { defaults.set(followHead, forKey: Self.followHeadKey) }
    }

    @ObservationIgnored private let defaults: UserDefaults
    static let followHeadKey = "gadgets.followHead"

    init(
        monitor: GadgetsMonitor = GadgetsMonitor(),
        highStereo: HighStereoController? = nil,
        defaults: UserDefaults = .standard
    ) {
        self.monitor = monitor
        self.defaults = defaults
        self.highStereo = highStereo ?? HighStereoController(defaults: defaults)
        followHead = defaults.bool(forKey: Self.followHeadKey)
    }

    var headTracker: HeadTracker {
        if let headTrackerStorage { return headTrackerStorage }
        let tracker = HeadTracker()
        headTrackerStorage = tracker
        return tracker
    }

    /// Better mic audio applies: macOS 26+ on Apple silicon, and AirPods
    /// that support Stereo HFP (Pro 2 and later, AirPods 4), or the
    /// controller already found a Stereo HFP headset.
    func showsMicAudio(for airPods: AirPodsStatus?) -> Bool {
        guard HighStereoController.isPlatformSupported else { return false }
        if highStereo.headset?.supportsHighStereo == true { return true }
        guard let productID = airPods?.productID else { return false }
        return Self.stereoHFPProducts.contains(productID)
    }

    /// AirPods Pro 2 (Lightning, USB-C), AirPods Pro 3, AirPods 4 (both).
    static let stereoHFPProducts: Set<UInt32> = [0x2014, 0x2024, 0x2027, 0x2019, 0x201B]

    /// System Settings → Bluetooth, where each device's (i) opens its own
    /// settings. (The AirPods pane's own URL isn't documented.)
    static func openBluetoothSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings") {
            NSWorkspace.shared.open(url)
        }
    }
}
