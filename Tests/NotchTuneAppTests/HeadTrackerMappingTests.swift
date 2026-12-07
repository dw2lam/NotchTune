import CoreMotion
import simd
import Testing
@testable import NotchTuneApp

/// The model faces the wearer like a mirror: each head movement turns it
/// the matching way on screen.
struct HeadTrackerMappingTests {
    /// A rotation of `angle` about a headphone axis, as CoreMotion gives it.
    private func cm(_ axis: SIMD3<Double>, _ angle: Double) -> CMQuaternion {
        let s = sin(angle / 2)
        return CMQuaternion(x: axis.x * s, y: axis.y * s, z: axis.z * s, w: cos(angle / 2))
    }

    private func rotated(_ q: simd_quatf, _ v: SIMD3<Float>) -> SIMD3<Float> { q.act(v) }

    @Test
    func noddingUpTiltsTheModelsFaceUp() {
        // Headphone x is the wearer's right; a positive turn about it lifts the nose.
        let q = HeadTracker.sceneRotation(cm(SIMD3(1, 0, 0), 0.3))
        // The model's front faces the viewer (+z); it should now point up a little.
        #expect(rotated(q, SIMD3(0, 0, 1)).y > 0.2)
    }

    @Test
    func turningLeftTurnsTheModelToTheScreensLeft() {
        // Headphone z is up; a positive turn about it is to the wearer's left.
        let q = HeadTracker.sceneRotation(cm(SIMD3(0, 0, 1), 0.4))
        #expect(rotated(q, SIMD3(0, 0, 1)).x < -0.2)
    }

    @Test
    func tiltingRightTiltsTheModelToTheScreensRight() {
        // Headphone y is forward; a positive turn about it drops the right ear.
        let q = HeadTracker.sceneRotation(cm(SIMD3(0, 1, 0), 0.3))
        // In the mirror the top of the head goes toward the screen's right.
        #expect(rotated(q, SIMD3(0, 1, 0)).x > 0.2)
    }

    @Test
    func bigTurnsStopAtFiftyDegrees() {
        let limited = AirPodsScene.limited(simd_quatf(angle: 2, axis: SIMD3(0, 1, 0)))
        #expect(abs(limited.angle - 50 * .pi / 180) < 0.001)
        let small = AirPodsScene.limited(simd_quatf(angle: 0.3, axis: SIMD3(0, 1, 0)))
        #expect(abs(small.angle - 0.3) < 0.001)
    }
}
