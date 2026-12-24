@preconcurrency import AVFoundation
import Foundation
import Testing
@testable import NotchTuneApp

@MainActor
struct MirrorCameraTests {
    private func freshDefaults() -> UserDefaults {
        let name = "mirror-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: scratchSuite(name))!
        defaults.removePersistentDomain(forName: scratchSuite(name))
        return defaults
    }

    @Test
    func testsAndHarnessRunsNeverTouchTheCamera() {
        // The app model's camera in a test process is simulated: starting
        // it must not wake the Mac's camera.
        let model = AppModel()
        #expect(model.mirror.isSimulated)
        let owner = UUID()
        model.mirror.start(owner: owner)
        #expect(!model.mirror.isRunning)
        model.mirror.stop(owner: owner)
    }

    @Test
    func mirroredByDefaultAndChoicesPersist() {
        let defaults = freshDefaults()
        let camera = MirrorCamera(defaults: defaults, isSimulated: true, stillImage: nil)
        #expect(camera.isMirrored)
        #expect(camera.zoom == .one)

        camera.isMirrored = false
        camera.zoom = .two
        camera.selectedDeviceID = "harness"

        let reopened = MirrorCamera(defaults: defaults, isSimulated: true, stillImage: nil)
        #expect(!reopened.isMirrored)
        #expect(reopened.zoom == .two)
        #expect(reopened.selectedDeviceID == "harness")
    }

    @Test
    func accessFollowsWhatMacOSHasRecorded() {
        #expect(MirrorCamera.access(for: .authorized) == .granted)
        #expect(MirrorCamera.access(for: .notDetermined) == .notDetermined)
        #expect(MirrorCamera.access(for: .denied) == .denied)
        #expect(MirrorCamera.access(for: .restricted) == .denied)
    }

    @Test
    func zoomCyclesBackToOne() {
        #expect(MirrorZoom.one.next == .oneAndHalf)
        #expect(MirrorZoom.oneAndHalf.next == .two)
        #expect(MirrorZoom.two.next == .one)
    }

    @Test
    func aMissingCameraFallsBackToTheFirstOne() {
        let camera = MirrorCamera(defaults: freshDefaults(), isSimulated: true, stillImage: nil)
        camera.selectedDeviceID = "unplugged"
        #expect(camera.activeDeviceID == "harness")
        #expect(camera.activeDeviceName == "FaceTime HD Camera")
    }

    /// Answers for the capture session: no camera is ever opened.
    private final class FakeCapture: MirrorCaptureSession, @unchecked Sendable {
        var isOn = false
        var answers: [@MainActor @Sendable (Bool) -> Void] = []

        override func run(deviceID: String, completion: @escaping @MainActor @Sendable (Bool) -> Void) {
            isOn = true
            answers.append(completion)
        }

        override func stop() { isOn = false }
    }

    /// A camera for a Mac with one webcam and access granted, all made up.
    private func fakeCamera(_ capture: FakeCapture, lists: @escaping @MainActor () -> Void = {}) -> MirrorCamera {
        MirrorCamera(
            defaults: freshDefaults(), isSimulated: false, stillImage: nil, capture: capture,
            system: .init(authorization: { .authorized }, cameras: {
                lists()
                return [.init(id: "webcam", name: "Webcam")]
            })
        )
    }

    @Test
    func aCameraThatWontOpenIsSaidSoAndCanBeTriedAgain() {
        let capture = FakeCapture()
        let camera = fakeCamera(capture)
        let owner = UUID()
        camera.start(owner: owner)
        #expect(!camera.isRunning, "no picture yet")
        capture.answers[0](false)
        #expect(!camera.isRunning)
        #expect(camera.didFailToStart)

        camera.tryAgain()
        #expect(!camera.didFailToStart)
        capture.answers[1](true)
        #expect(camera.isRunning)
        #expect(!camera.didFailToStart)
        camera.stop(owner: owner)
        #expect(!camera.isRunning)
    }

    /// Mirror closed while the camera was still waking up: it goes off, and
    /// its late answer changes nothing.
    @Test
    func aCameraStillWakingUpGoesOffWithTheTab() {
        let capture = FakeCapture()
        let camera = fakeCamera(capture)
        let owner = UUID()
        camera.start(owner: owner)
        #expect(capture.isOn)
        camera.stop(owner: owner)
        #expect(!capture.isOn)
        capture.answers[0](true)
        #expect(!camera.isRunning)
    }

    @Test
    func camerasComingAndGoingAreFollowedOnlyWhileMirrorIsOpen() {
        var lists = 0
        let camera = fakeCamera(FakeCapture()) { lists += 1 }
        func plugIn() {
            NotificationCenter.default.post(name: AVCaptureDevice.wasConnectedNotification, object: nil)
        }
        let owner = UUID()
        camera.start(owner: owner)
        plugIn()
        #expect(lists == 2)
        camera.stop(owner: owner)
        plugIn()
        #expect(lists == 2)
        // Opened again: a fresh look, and followed again.
        camera.start(owner: owner)
        plugIn()
        #expect(lists == 4)
        camera.stop(owner: owner)
    }

    @Test
    func theMirrorSpansTheWidthAndExpandOnlyMakesItTaller() {
        let normal = MirrorPanelView.pictureHeight(width: 600, isExpanded: false, cap: 2000)
        let expanded = MirrorPanelView.pictureHeight(width: 600, isExpanded: true, cap: 2000)
        #expect(normal == 264) // a wide strip across the full width
        #expect(expanded == 600)
    }

    @Test
    func anExpandedMirrorStopsAtTheScreenWithItsControlsOnScreen() {
        let cap: CGFloat = 500
        let height = MirrorPanelView.pictureHeight(width: 600, isExpanded: true, cap: cap)
        let content = height + MirrorPanelView.controlsHeight + MirrorPanelView.spacing
            + MirrorPanelView.topPadding + MirrorPanelView.bottomPadding
        #expect(content <= cap)
        #expect(height < 600)
    }

    @Test
    func expandedPersists() {
        let defaults = freshDefaults()
        let camera = MirrorCamera(defaults: defaults, isSimulated: true, stillImage: nil)
        #expect(!camera.isExpanded)
        camera.isExpanded = true
        #expect(MirrorCamera(defaults: defaults, isSimulated: true, stillImage: nil).isExpanded)
    }
}
