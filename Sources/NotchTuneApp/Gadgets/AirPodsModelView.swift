import AppKit
import SceneKit
import SwiftUI

/// The AirPods card's live 3D model. Draws only while `isLive`; pauses
/// (no frames, no GPU) otherwise. Renders pass `snapshot`, since
/// ImageRenderer can't draw an SCNView.
struct AirPodsModelView: View {
    let holder: AirPodsSceneHolder
    var leftInEar: Bool?
    var rightInEar: Bool?
    var caseCharging = false
    var isLive: Bool
    var followsHead: Bool
    var snapshot: NSImage?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let snapshot {
            Image(nsImage: snapshot)
                .resizable()
                .interpolation(.high)
        } else {
            SceneHost(
                scene: holder.scene,
                leftInEar: leftInEar,
                rightInEar: rightInEar,
                caseCharging: caseCharging,
                isLive: isLive,
                sways: isLive && !reduceMotion && !followsHead,
                followsHead: followsHead
            )
        }
    }
}

/// Builds the scene once per card, however often SwiftUI re-creates the view.
@MainActor
final class AirPodsSceneHolder {
    private var storage: AirPodsScene?

    var scene: AirPodsScene {
        if let storage { return storage }
        let scene = AirPodsScene()
        storage = scene
        return scene
    }
}

private struct SceneHost: NSViewRepresentable {
    let scene: AirPodsScene
    var leftInEar: Bool?
    var rightInEar: Bool?
    var caseCharging: Bool
    var isLive: Bool
    var sways: Bool
    var followsHead: Bool

    final class Coordinator {
        var lastEar: (Bool?, Bool?)?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> SCNView {
        let view = SCNView(frame: .zero, options: [
            SCNView.Option.preferredRenderingAPI.rawValue: SCNRenderingAPI.metal.rawValue,
        ])
        view.scene = scene.scene
        view.pointOfView = scene.cameraNode
        view.backgroundColor = .clear
        view.allowsCameraControl = false
        view.autoenablesDefaultLighting = false
        view.antialiasingMode = .multisampling4X
        view.rendersContinuously = false
        view.wantsLayer = true
        view.layer?.isOpaque = false
        scene.apply(leftInEar: leftInEar, rightInEar: rightInEar, animated: false)
        context.coordinator.lastEar = (leftInEar, rightInEar)
        configure(view)
        return view
    }

    func updateNSView(_ view: SCNView, context: Context) {
        if let last = context.coordinator.lastEar, last.0 != leftInEar || last.1 != rightInEar {
            scene.apply(leftInEar: leftInEar, rightInEar: rightInEar, animated: true)
        }
        context.coordinator.lastEar = (leftInEar, rightInEar)
        configure(view)
    }

    private func configure(_ view: SCNView) {
        // Head tracking wants 60 fps; the slow sway looks the same at 30.
        view.preferredFramesPerSecond = followsHead ? 60 : 30
        view.isPlaying = isLive
        scene.setSwaying(sways)
        scene.setCaseCharging(caseCharging)
    }

    static func dismantleNSView(_ view: SCNView, coordinator: Coordinator) {
        view.isPlaying = false
    }
}
