import AppKit
import SceneKit
import SwiftUI

/// The AirPods card's live 3D model. Turns in once as the card goes live,
/// then holds still; it draws only while something moves (that turn, a bud
/// coming out or going back, the wearer's head), so it costs no GPU at rest. Renders pass `snapshot`, since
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
        } else if let scene = holder.current {
            SceneHost(
                scene: scene,
                leftInEar: leftInEar,
                rightInEar: rightInEar,
                caseCharging: caseCharging,
                isLive: isLive,
                followsHead: followsHead,
                animatesChanges: !reduceMotion
            )
        }
    }
}

/// Builds the scene once per card, however often SwiftUI re-creates the
/// view, from the model file for that AirPods model if one ships.
@MainActor
final class AirPodsSceneHolder {
    private var productID: UInt32??
    private var storage: AirPodsScene?

    /// The model for `productID`, or nil when none ships (the card draws
    /// glyphs instead).
    func scene(for productID: UInt32?) -> AirPodsScene? {
        if self.productID == .some(productID) { return storage }
        self.productID = .some(productID)
        storage = AirPodsModelAsset.url(for: productID).flatMap(AirPodsScene.init(modelURL:))
        return storage
    }

    /// The scene last built, for head tracking.
    var current: AirPodsScene? { storage }
}

private struct SceneHost: NSViewRepresentable {
    let scene: AirPodsScene
    var leftInEar: Bool?
    var rightInEar: Bool?
    var caseCharging: Bool
    var isLive: Bool
    var followsHead: Bool
    var animatesChanges: Bool

    final class Coordinator {
        var lastEar: (Bool?, Bool?)?
        var wasLive = false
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
            coordinator.transitionUntil = Date().addingTimeInterval(1.35)
        }
        coordinator.lastEar = (leftInEar, rightInEar)
        configure(view, coordinator: coordinator)
    }

    /// Draws continuously only while something moves (the turn-in, the
    /// head, a bud's move); otherwise SceneKit redraws only when the scene
    /// changes.
    private func configure(_ view: SCNView, coordinator: Coordinator? = nil) {
        view.preferredFramesPerSecond = 60
        scene.setCaseCharging(caseCharging)
        if let coordinator {
            if isLive, !coordinator.wasLive, animatesChanges, !followsHead {
                scene.playIntro()
                coordinator.transitionUntil = max(coordinator.transitionUntil, Date().addingTimeInterval(1.35))
            }
            coordinator.wasLive = isLive
        }
        let transitioning = (coordinator?.transitionUntil ?? .distantPast) > Date()
        view.isPlaying = isLive && (followsHead || transitioning)
        coordinator?.settleWork?.cancel()
        if transitioning, !followsHead, let coordinator {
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
