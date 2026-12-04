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
                followsHead: followsHead,
                animatesChanges: !reduceMotion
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
    var animatesChanges: Bool

    final class Coordinator {
        var lastEar: (Bool?, Bool?)?
        /// Keeps the view drawing until a lid or bud move has played out.
        var transitionUntil = Date.distantPast
        var settleWork: DispatchWorkItem?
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
        configure(view, coordinator: context.coordinator)
        return view
    }

    func updateNSView(_ view: SCNView, context: Context) {
        let coordinator = context.coordinator
        if let last = coordinator.lastEar, last.0 != leftInEar || last.1 != rightInEar {
            scene.apply(leftInEar: leftInEar, rightInEar: rightInEar, animated: animatesChanges)
            coordinator.transitionUntil = Date().addingTimeInterval(1)
        }
        coordinator.lastEar = (leftInEar, rightInEar)
        configure(view, coordinator: coordinator)
    }

    /// Draws continuously only while something moves (the sway, the head,
    /// a transition); otherwise SceneKit redraws only when the scene changes.
    private func configure(_ view: SCNView, coordinator: Coordinator? = nil) {
        // Head tracking wants 60 fps; the slow sway looks the same at 30.
        view.preferredFramesPerSecond = followsHead ? 60 : 30
        scene.setSwaying(sways)
        scene.setCaseCharging(caseCharging)
        let transitioning = (coordinator?.transitionUntil ?? .distantPast) > Date()
        view.isPlaying = isLive && (sways || followsHead || transitioning)
        coordinator?.settleWork?.cancel()
        if transitioning, !(sways || followsHead), let coordinator {
            let work = DispatchWorkItem { [weak view] in
                view?.isPlaying = false
            }
            coordinator.settleWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + coordinator.transitionUntil.timeIntervalSinceNow, execute: work)
        }
    }

    static func dismantleNSView(_ view: SCNView, coordinator: Coordinator) {
        coordinator.settleWork?.cancel()
        view.isPlaying = false
    }
}
