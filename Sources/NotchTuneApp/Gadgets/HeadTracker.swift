import CoreMotion
import Foundation
import Observation
import OSLog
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
    @ObservationIgnored private var samples = 0
    nonisolated static let log = Logger(subsystem: "app.notchtune.dev", category: "headtracking")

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
                Self.log.notice("headphones \(connected ? "connected" : "disconnected", privacy: .public)")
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
        Self.log.notice("start: access=\(String(describing: self.access), privacy: .public) available=\(self.manager.isDeviceMotionAvailable) active=\(self.manager.isDeviceMotionActive) running=\(self.isRunning)")
        guard !isRunning, access == .allowed || access == .notDetermined,
              manager.isDeviceMotionAvailable else { return }
        isRunning = true
        reference = nil
        samples = 0
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, error in
            MainActor.assumeIsolated {
                guard let self, self.isRunning else { return }
                if self.access != .allowed { self.access = Self.currentAccess() }
                if let error {
                    Self.log.error("motion error: \(String(describing: error), privacy: .public)")
                }
                guard let motion else { return }
                self.samples += 1
                if self.samples == 1 || self.samples % 250 == 0 {
                    let q = motion.attitude.quaternion
                    Self.log.notice("sample \(self.samples): q=(\(q.x, format: .fixed(precision: 3)), \(q.y, format: .fixed(precision: 3)), \(q.z, format: .fixed(precision: 3)), \(q.w, format: .fixed(precision: 3))) location=\(motion.sensorLocation.rawValue)")
                }
                let current = Self.sceneRotation(motion.attitude.quaternion)
                let reference = self.reference ?? current
                self.reference = reference
                self.isConnected = true
                self.onAttitude?(reference.inverse * current)
            }
        }
    }

    /// CoreMotion's headphone attitude as a rotation of the model, which
    /// faces the wearer like a mirror. The headphone frame is x to the
    /// wearer's right, y forward, z up; seen in the mirror those become
    /// SceneKit's x, z (toward the viewer) and y. A reflection turns every
    /// rotation the other way, so all three axes flip: nod up and the model
    /// looks up, turn left and it turns to the screen's left, tilt right and
    /// it tilts to the screen's right.
    nonisolated static func sceneRotation(_ q: CMQuaternion) -> simd_quatf {
        simd_quatf(ix: Float(-q.x), iy: Float(-q.z), iz: Float(-q.y), r: Float(q.w)).normalized
    }

    /// Makes where the head points now the new straight ahead.
    func recenter() {
        reference = nil
    }

    func stop() {
        guard isRunning else { return }
        Self.log.notice("stop after \(self.samples) samples")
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
