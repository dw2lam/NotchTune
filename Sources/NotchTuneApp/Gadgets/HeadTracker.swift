import CoreMotion
import Foundation
import Observation
import simd

/// Follows the wearer's head through the AirPods' motion sensors
/// (`CMHeadphoneMotionManager`, macOS 14+), for the 3D model on the
/// AirPods card. Runs only while the card is on screen and the user has
/// turned "Follow my head" on; the first start asks for Motion access
/// (`NSMotionUsageDescription`).
@MainActor
@Observable
final class HeadTracker {
    enum Access: Equatable {
        case notDetermined
        case allowed
        case denied
        /// No usage description in the bundle (a bare `swift run`): starting
        /// updates would crash, so it never starts.
        case unavailable
    }

    private(set) var access: Access
    /// Headphones that report motion are connected.
    private(set) var isConnected = false
    private(set) var isRunning = false

    /// Rotation relative to where the head pointed when tracking started.
    /// Delivered straight to the scene, outside Observation, ~25 times a second.
    @ObservationIgnored var onAttitude: ((simd_quatf?) -> Void)?

    @ObservationIgnored private let manager = CMHeadphoneMotionManager()
    @ObservationIgnored private let delegate = Delegate()
    @ObservationIgnored private var reference: simd_quatf?

    static var hasUsageDescription: Bool {
        Bundle.main.object(forInfoDictionaryKey: "NSMotionUsageDescription") != nil
    }

    init() {
        access = Self.currentAccess()
        manager.delegate = delegate
        delegate.onChange = { [weak self] connected in
            Task { @MainActor in
                guard let self else { return }
                self.isConnected = connected
                // A new pair (or the same one back) starts from straight ahead.
                self.reference = nil
                if !connected { self.onAttitude?(nil) }
            }
        }
    }

    private static func currentAccess() -> Access {
        guard hasUsageDescription else { return .unavailable }
        switch CMHeadphoneMotionManager.authorizationStatus() {
        case .authorized: return .allowed
        case .denied, .restricted: return .denied
        case .notDetermined: return .notDetermined
        @unknown default: return .notDetermined
        }
    }

    /// Starts motion updates (and, the first time, the Motion prompt).
    func start() {
        access = Self.currentAccess()
        guard !isRunning, access == .allowed || access == .notDetermined,
              manager.isDeviceMotionAvailable else { return }
        isRunning = true
        reference = nil
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            MainActor.assumeIsolated {
                guard let self, self.isRunning else { return }
                if self.access != .allowed { self.access = Self.currentAccess() }
                guard let motion else { return }
                let q = motion.attitude.quaternion
                // CoreMotion's headphone frame to SceneKit's: x right, y up,
                // z toward the viewer (the model faces the user, so yaw and
                // roll mirror).
                let current = simd_quatf(ix: Float(q.x), iy: Float(-q.z), iz: Float(-q.y), r: Float(q.w)).normalized
                let reference = self.reference ?? current
                self.reference = reference
                self.isConnected = true
                self.onAttitude?(reference.inverse * current)
            }
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        manager.stopDeviceMotionUpdates()
        reference = nil
        onAttitude?(nil)
    }

    private final class Delegate: NSObject, CMHeadphoneMotionManagerDelegate, @unchecked Sendable {
        var onChange: (@Sendable (Bool) -> Void)?

        func headphoneMotionManagerDidConnect(_ manager: CMHeadphoneMotionManager) {
            onChange?(true)
        }

        func headphoneMotionManagerDidDisconnect(_ manager: CMHeadphoneMotionManager) {
            onChange?(false)
        }
    }
}
