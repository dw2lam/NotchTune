import AppKit
import SceneKit
import simd

/// The AirPods card's 3D model, loaded from a bundled model file
/// (`AirPodsModelAsset`): scaled and centred, lit like a product shot (a
/// soft key from the top left, a rim light for the edges against the dark
/// panel, image-based fill, a soft contact shadow), seen in three-quarter
/// view from a little above. It turns in once as the card appears and can
/// follow the wearer's head.
@MainActor
final class AirPodsScene {
    let scene = SCNScene()
    let cameraNode = SCNNode()

    /// Turns in on appear or follows the head; the model hangs off it.
    private let turntable = SCNNode()
    private var headTrackingActive = false
    /// How big the model's longest side is drawn, in scene units.
    private static let modelSize: Float = 6.5
    /// Straight on and nearly level: the buds face you, side by side.
    private static let cameraAzimuth: Float = 0

    /// The buds, when the model names them (see `Parts`); a model without
    /// them just holds its pose.
    private let parts: Parts?
    private var outOfEar: [Side: Bool] = [:]

    enum Side: Hashable { case left, right }

    /// A model file opts in to moving buds by naming them `LeftBud` and
    /// `RightBud`. Each one's pose in the file is its in-ear pose; out of
    /// the ear it drops a little and dims, as the card's glyphs do.
    struct Parts {
        let buds: [Side: (node: SCNNode, worn: simd_float4x4, out: simd_float4x4)]

        init?(_ root: SCNNode, drop: Float) {
            var buds: [Side: (SCNNode, simd_float4x4, simd_float4x4)] = [:]
            for (side, name) in [(Side.left, "LeftBud"), (.right, "RightBud")] {
                guard let bud = root.childNode(withName: name, recursively: true) else { return nil }
                let worn = bud.simdTransform
                // "Down" in the bud's parent's own units.
                var down = SIMD3<Float>(0, -drop, 0)
                if let parent = bud.parent { down = parent.simdConvertVector(down, from: nil) }
                var out = worn
                out.columns.3 += SIMD4(down, 0)
                buds[side] = (bud, worn, out)
            }
            self.buds = buds
        }
    }

    /// How far an out-of-ear bud drops, as a share of the pair's height,
    /// and how faint it gets.
    private static let dropShare: Float = 0.22
    private static let outOpacity: CGFloat = 0.3

    /// Reads a model file; safe off the main thread (the slow part, ~150 ms
    /// for a detailed model).
    nonisolated static func read(_ url: URL) -> SCNScene? {
        try? SCNScene(url: url, options: [.convertToYUp: true])
    }

    convenience init?(modelURL: URL) {
        guard let loaded = Self.read(modelURL) else { return nil }
        self.init(loaded: loaded)
    }

    init?(loaded: SCNScene) {
        let model = SCNNode()
        for child in loaded.rootNode.childNodes {
            model.addChildNode(child)
        }
        let (restLow, restHigh) = model.boundingBox
        let restHeight = Float(restHigh.y - restLow.y)
        parts = Parts(model, drop: restHeight * Self.dropShare)
        // Frame every pose the model takes, not just the one it was saved in.
        var low = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var high = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        for (left, right) in [(true, true), (false, false)] {
            if let parts { Self.pose(parts, leftInEar: left, rightInEar: right) }
            let (a, b) = model.boundingBox
            low = simd_min(low, SIMD3(Float(a.x), Float(a.y), Float(a.z)))
            high = simd_max(high, SIMD3(Float(b.x), Float(b.y), Float(b.z)))
            if parts == nil { break }
        }
        let extent = high - low
        let longest = max(extent.x, extent.y, extent.z)
        guard longest > 0 else { return nil }
        let scale = Self.modelSize / longest
        let centre = SIMD3<Float>((low.x + high.x) / 2, low.y, (low.z + high.z) / 2)
        let fitted = SCNNode()
        fitted.addChildNode(model)
        model.simdPosition = -centre
        fitted.simdScale = SIMD3(repeating: scale)
        // The model turns about its own middle (a head turns about its
        // centre, not the floor), standing on the ground at rest.
        let middle = extent.y * scale / 2
        turntable.simdPosition = SIMD3(0, middle, 0)
        fitted.simdPosition = SIMD3(0, -middle, 0)
        turntable.addChildNode(fitted)

        scene.background.contents = NSColor.clear
        scene.lightingEnvironment.contents = Self.studioEnvironment()
        scene.lightingEnvironment.intensity = 1.45
        scene.rootNode.addChildNode(turntable)

        let shadow = Self.makeShadow(width: CGFloat(extent.x * scale) * 1.35, depth: CGFloat(extent.z * scale) * 1.9, opacity: 0.85)
        shadow.position = SCNVector3(0, 0.004, 0)
        // On the ground, not on the turntable: it stays put as the model turns.
        scene.rootNode.addChildNode(shadow)

        Self.addLights(to: scene.rootNode)
        if let parts {
            Self.pose(parts, leftInEar: true, rightInEar: true)
            outOfEar = [.left: false, .right: false]
        }

        let camera = SCNCamera()
        camera.fieldOfView = 26
        camera.zNear = 1
        camera.zFar = 100
        camera.screenSpaceAmbientOcclusionIntensity = 0.9
        camera.screenSpaceAmbientOcclusionRadius = 0.45
        cameraNode.camera = camera
        let elevation: Float = 0.1
        // Close enough that the pair fills most of the card.
        let distance: Float = 15
        let target = SIMD3<Float>(0, extent.y * scale / 2, 0)
        cameraNode.simdPosition = target + distance * SIMD3(
            sin(Self.cameraAzimuth) * cos(elevation), sin(elevation), cos(Self.cameraAzimuth) * cos(elevation)
        )
        cameraNode.simdLook(at: target)
        scene.rootNode.addChildNode(cameraNode)
    }

    /// Lays the buds out for their in-ear state: in the ear, as the model
    /// was saved; out, dropped a little and dimmed. Animated, a bud falls
    /// out with a soft ease and springs back up when it goes in.
    func apply(leftInEar: Bool?, rightInEar: Bool?, animated: Bool) {
        guard let parts else { return }
        let left = leftInEar ?? true
        let right = rightInEar ?? true
        guard animated else {
            for (_, bud) in parts.buds { bud.node.removeAllActions() }
            Self.pose(parts, leftInEar: left, rightInEar: right)
            outOfEar = [.left: !left, .right: !right]
            return
        }
        for (side, inEar) in [(Side.left, left), (.right, right)] {
            move(side, inEar: inEar, parts: parts)
        }
    }

    private static func pose(_ parts: Parts, leftInEar: Bool, rightInEar: Bool) {
        for (side, inEar) in [(Side.left, leftInEar), (.right, rightInEar)] {
            guard let bud = parts.buds[side] else { continue }
            bud.node.simdTransform = inEar ? bud.worn : bud.out
            bud.node.opacity = inEar ? 1 : outOpacity
        }
    }

    private func move(_ side: Side, inEar: Bool, parts: Parts) {
        guard let bud = parts.buds[side], outOfEar[side] != !inEar else { return }
        outOfEar[side] = !inEar
        let node = bud.node
        node.removeAllActions()
        let target = Motion.Pose(inEar ? bud.worn : bud.out)
        let timing: SCNActionTimingFunction = inEar ? { Motion.spring($0) } : { Motion.easeInOut($0) }
        let duration: TimeInterval = inEar ? 0.55 : 0.45
        let fade = SCNAction.fadeOpacity(to: inEar ? 1 : Self.outOpacity, duration: inEar ? 0.25 : 0.45)
        node.runAction(.group([Motion.go(to: target, duration: duration, timing: timing), fade]))
    }

    /// Turns the model in to its resting three-quarter view as the card
    /// appears, then holds still (and stops drawing).
    func playIntro() {
        guard !headTrackingActive else { return }
        turntable.removeAction(forKey: "intro")
        turntable.simdOrientation = simd_quatf(angle: -0.42, axis: SIMD3(0, 1, 0))
        let turn = SCNAction.rotateTo(x: 0, y: 0, z: 0, duration: 1.25, usesShortestUnitArc: true)
        turn.timingFunction = { Motion.easeOut($0) }
        turntable.runAction(turn, forKey: "intro")
    }

    /// Follows the wearer's head: `attitude` is the headphones' rotation
    /// relative to where they pointed when tracking started. One to one up
    /// to 50 degrees (past that the model would turn its back), lightly
    /// smoothed against sensor jitter.
    func follow(attitude: simd_quatf?) {
        guard let attitude else {
            if headTrackingActive {
                headTrackingActive = false
                SCNTransaction.begin()
                SCNTransaction.animationDuration = 0.8
                turntable.simdOrientation = simd_quatf(angle: 0, axis: SIMD3(0, 1, 0))
                SCNTransaction.commit()
            }
            return
        }
        if !headTrackingActive {
            headTrackingActive = true
            turntable.removeAction(forKey: "intro")
        }
        turntable.simdOrientation = simd_slerp(turntable.simdOrientation, Self.limited(attitude), 0.6)
    }

    /// `attitude`, its angle capped at 50 degrees.
    nonisolated static func limited(_ attitude: simd_quatf) -> simd_quatf {
        let q = attitude.real < 0 ? simd_quatf(vector: -attitude.vector) : attitude
        let limit: Float = 50 * .pi / 180
        guard q.angle > limit else { return q }
        return simd_quatf(angle: limit, axis: q.axis)
    }

    /// Easing for SCNAction (time in, progress out), and moves to a pose.
    private enum Motion {
        nonisolated static func easeOut(_ t: Float) -> Float { 1 - pow(1 - t, 3) }
        nonisolated static func easeInOut(_ t: Float) -> Float {
            t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
        }
        /// A damped spring: about 3% past the mark, then settled.
        nonisolated static func spring(_ t: Float) -> Float {
            t >= 1 ? 1 : 1 - exp(-5.6 * t) * cos(2 * .pi * 0.78 * t)
        }

        struct Pose {
            var position: SIMD3<Float>
            var orientation: simd_quatf

            init(position: SIMD3<Float>, orientation: simd_quatf) {
                self.position = position
                self.orientation = orientation
            }

            /// From a node transform (rigid, uniform scale).
            init(_ m: simd_float4x4) {
                position = SIMD3(m.columns.3.x, m.columns.3.y, m.columns.3.z)
                let scale = simd_length(SIMD3(m.columns.0.x, m.columns.0.y, m.columns.0.z))
                let r = simd_float3x3(
                    SIMD3(m.columns.0.x, m.columns.0.y, m.columns.0.z) / scale,
                    SIMD3(m.columns.1.x, m.columns.1.y, m.columns.1.z) / scale,
                    SIMD3(m.columns.2.x, m.columns.2.y, m.columns.2.z) / scale
                )
                orientation = simd_quatf(r)
            }
        }

        static func turn(to orientation: simd_quatf, duration: TimeInterval, timing: @escaping SCNActionTimingFunction) -> SCNAction {
            let angle = orientation.angle
            let axis = angle.magnitude < 1e-5 ? SIMD3<Float>(1, 0, 0) : orientation.axis
            let action = SCNAction.rotate(toAxisAngle: SCNVector4(axis.x, axis.y, axis.z, angle), duration: duration)
            action.timingFunction = timing
            return action
        }

        static func go(to pose: Pose, duration: TimeInterval, timing: @escaping SCNActionTimingFunction) -> SCNAction {
            let move = SCNAction.move(to: SCNVector3(pose.position), duration: duration)
            move.timingFunction = timing
            return .group([move, turn(to: pose.orientation, duration: duration, timing: timing)])
        }
    }

    // MARK: Snapshot

    /// Renders one frame offscreen (tests; SwiftUI's ImageRenderer can't
    /// draw an SCNView).
    func snapshot(size: CGSize, scale: CGFloat = 2) -> NSImage? {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        let renderer = SCNRenderer(device: device, options: nil)
        renderer.scene = scene
        renderer.pointOfView = cameraNode
        renderer.autoenablesDefaultLighting = false
        let pixels = CGSize(width: size.width * scale, height: size.height * scale)
        let image = renderer.snapshot(atTime: 0, with: pixels, antialiasingMode: .multisampling4X)
        image.size = size
        return image
    }

    // MARK: Lights

    private static func addLights(to root: SCNNode) {
        // Key: soft, from the top left and a little in front.
        let key = SCNNode()
        key.light = SCNLight()
        key.light?.type = .directional
        key.light?.intensity = 950
        key.light?.color = NSColor(red: 1, green: 0.98, blue: 0.95, alpha: 1)
        key.simdLook(at: SIMD3(0.55, -1, -0.45))
        root.addChildNode(key)

        // Fill: cool and low from the right, so the shadow side keeps form.
        let fill = SCNNode()
        fill.light = SCNLight()
        fill.light?.type = .directional
        fill.light?.intensity = 320
        fill.light?.color = NSColor(red: 0.85, green: 0.9, blue: 1.0, alpha: 1)
        fill.simdLook(at: SIMD3(-1, -0.15, -0.5))
        root.addChildNode(fill)

        // Rim: from behind and above, to edge the white against the panel.
        let rim = SCNNode()
        rim.light = SCNLight()
        rim.light?.type = .directional
        rim.light?.intensity = 900
        rim.simdLook(at: SIMD3(-0.25, -0.45, 1))
        root.addChildNode(rim)
    }

    /// A soft elliptical contact shadow on the ground.
    private static func makeShadow(width: CGFloat, depth: CGFloat, opacity: CGFloat) -> SCNNode {
        let plane = SCNPlane(width: width, height: depth)
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = shadowImage
        material.transparencyMode = .aOne
        material.writesToDepthBuffer = false
        plane.materials = [material]
        let node = SCNNode(geometry: plane)
        node.eulerAngles = SCNVector3(-Float.pi / 2, 0, 0)
        node.opacity = opacity
        node.renderingOrder = -1
        return node
    }

    private static let shadowImage: NSImage = {
        let size = 128
        let image = NSImage(size: NSSize(width: size, height: size))
        image.lockFocus()
        if let context = NSGraphicsContext.current?.cgContext {
            let colors = [
                CGColor(gray: 0, alpha: 0.85),
                CGColor(gray: 0, alpha: 0.4),
                CGColor(gray: 0, alpha: 0),
            ] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceGray(), colors: colors, locations: [0, 0.4, 1]) {
                let centre = CGPoint(x: CGFloat(size) / 2, y: CGFloat(size) / 2)
                context.drawRadialGradient(gradient, startCenter: centre, startRadius: 0, endCenter: centre, endRadius: CGFloat(size) / 2, options: [])
            }
        }
        image.unlockFocus()
        return image
    }()

    /// A procedural studio for image-based lighting: a big soft box overhead
    /// left, a strip behind for the rim, a dim floor. It never shows; the
    /// background stays clear.
    private static func studioEnvironment() -> NSImage {
        let width = 512
        let height = 256
        let image = NSImage(size: NSSize(width: width, height: height))
        image.lockFocus()
        if let context = NSGraphicsContext.current?.cgContext {
            let space = CGColorSpaceCreateDeviceRGB()
            let base = [
                CGColor(red: 0.62, green: 0.62, blue: 0.64, alpha: 1),
                CGColor(red: 0.36, green: 0.36, blue: 0.38, alpha: 1),
                CGColor(red: 0.08, green: 0.08, blue: 0.09, alpha: 1),
            ] as CFArray
            if let gradient = CGGradient(colorsSpace: space, colors: base, locations: [0, 0.52, 1]) {
                context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: CGFloat(height)), end: .zero, options: [])
            }
            func softBox(_ rect: CGRect, intensity: CGFloat) {
                let colors = [
                    CGColor(red: 1, green: 0.99, blue: 0.97, alpha: intensity),
                    CGColor(red: 1, green: 0.99, blue: 0.97, alpha: 0),
                ] as CFArray
                guard let gradient = CGGradient(colorsSpace: space, colors: colors, locations: [0, 1]) else { return }
                context.saveGState()
                context.translateBy(x: rect.midX, y: rect.midY)
                context.scaleBy(x: rect.width / rect.height, y: 1)
                context.drawRadialGradient(gradient, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: rect.height / 2, options: [])
                context.restoreGState()
            }
            // Equirect: x = 0 and 512 are behind (-z), 256 in front (+z).
            softBox(CGRect(x: 150, y: 190, width: 170, height: 70), intensity: 1)   // key, overhead front-left
            softBox(CGRect(x: 300, y: 130, width: 80, height: 70), intensity: 0.5)  // fill, front-right
            softBox(CGRect(x: -40, y: 140, width: 110, height: 60), intensity: 0.8) // rim, behind
            softBox(CGRect(x: 440, y: 140, width: 110, height: 60), intensity: 0.8)
        }
        image.unlockFocus()
        return image
    }

}
