import AppKit
import SceneKit
import simd

/// The AirPods card's 3D model: an original, stylised charging case and pair
/// of buds built from SceneKit geometry (no Apple assets or renders), lit
/// like a product shot: warm glossy white, a soft key from the top left, a
/// rim light for the edges against the dark panel, ambient occlusion and a
/// soft contact shadow, seen in three-quarter view from a little above.
///
/// Two compositions, sprung between:
/// - both buds in the ears: the case closed, the buds floating as a mirrored
///   pair in front of and above it;
/// - a bud out of an ear: the lid swings open and that bud drops into its
///   seat; its partner keeps floating if it's still in.
///
/// Units are centimetres at real proportions (case 6.1 × 4.5 × 2.2; a bud
/// about 3.1 tall and 2.2 across).
@MainActor
final class AirPodsScene {
    let scene = SCNScene()
    let cameraNode = SCNNode()

    /// Turns gently (idle sway) or follows the head; everything hangs off it.
    private let turntable = SCNNode()
    private let caseNode = SCNNode()
    private let lidHinge = SCNNode()
    private let seamNode: SCNNode
    private let statusLight: SCNNode
    private let leftBud: SCNNode
    private let rightBud: SCNNode
    private let leftShadow: SCNNode
    private let rightShadow: SCNNode

    private static let shape = CaseGeometry()
    /// Meshed once per launch, shared by every scene (they're never mutated).
    private static let baseGeometry = shape.shell(yRange: -shape.height / 2...shape.seamY, cap: .top)
    private static let lidGeometry = shape.shell(yRange: shape.seamY...shape.height / 2, cap: .bottom)
    private static let groundY = Float(-shape.height / 2)
    /// The camera's angle round to the right of straight-on.
    private static let cameraAzimuth: Float = 0.42
    /// How far the lid swings back when the case is open.
    private static let lidOpenAngle: Float = -1.78

    private var headTrackingActive = false
    private(set) var isCaseOpen = false

    init() {
        scene.background.contents = NSColor.clear
        scene.lightingEnvironment.contents = Self.studioEnvironment()
        scene.lightingEnvironment.intensity = 1.45
        scene.rootNode.addChildNode(turntable)

        // The case.
        let shape = Self.shape
        let base = SCNNode(geometry: Self.baseGeometry)
        caseNode.addChildNode(base)
        // Where the stems drop in: two dark wells in the deck, under the seats.
        for side in [Side.left, .right] {
            let well = SCNNode(geometry: {
                let g = SCNCylinder(radius: 0.36, height: 0.01)
                g.radialSegmentCount = 48
                g.materials = [Materials.well]
                return g
            }())
            well.scale = SCNVector3(1, 1, 0.78)
            let seat = Self.seatedPose(side).position
            well.position = SCNVector3(seat.x, Float(shape.seamY) + 0.006, seat.z + 0.05)
            caseNode.addChildNode(well)
        }

        // The lid, hinged along the back of the seam.
        let hingeZ = -shape.radius(atY: shape.seamY, direction: CGPoint(x: 0, y: -1))
        lidHinge.position = SCNVector3(0, Float(shape.seamY), Float(hingeZ) + 0.12)
        let lid = SCNNode(geometry: Self.lidGeometry)
        lid.position = SCNVector3(0, -Float(shape.seamY), -Float(hingeZ) - 0.12)
        lidHinge.addChildNode(lid)
        // A fine line just inside the lid's and the base's cut faces, so
        // they read as a rim around a recess rather than flat cards.
        let lidLip = Self.makeLip(shape)
        lid.addChildNode(lidLip)
        lidLip.position = SCNVector3(0, Float(shape.seamY) - 0.004, 0)
        let deckLip = Self.makeLip(shape)
        deckLip.position = SCNVector3(0, Float(shape.seamY) + 0.004, 0)
        caseNode.addChildNode(deckLip)
        caseNode.addChildNode(lidHinge)

        // The hinge: a short dark barrel, seen only with the lid open.
        let hinge = SCNNode(geometry: {
            let g = SCNCapsule(capRadius: 0.07, height: 1.1)
            g.radialSegmentCount = 24
            g.materials = [Materials.seam]
            return g
        }())
        hinge.eulerAngles = SCNVector3(0, 0, Float.pi / 2)
        hinge.position = SCNVector3(0, Float(shape.seamY) - 0.02, Float(hingeZ) + 0.1)
        caseNode.addChildNode(hinge)

        // The lid seam: a fine dark line round the case.
        seamNode = Self.makeSeam(shape)
        caseNode.addChildNode(seamNode)

        statusLight = Self.makeStatusLight(shape)
        caseNode.addChildNode(statusLight)
        turntable.addChildNode(caseNode)

        // Soft contact shadows: the case's, and one under each floating bud.
        let caseShadow = Self.makeShadow(width: 8.2, depth: 4.2, opacity: 0.85)
        caseShadow.position = SCNVector3(0, Self.groundY + 0.004, 0)
        turntable.addChildNode(caseShadow)
        leftShadow = Self.makeShadow(width: 2.6, depth: 1.8, opacity: 0.35)
        rightShadow = Self.makeShadow(width: 2.6, depth: 1.8, opacity: 0.35)
        turntable.addChildNode(leftShadow)
        turntable.addChildNode(rightShadow)

        leftBud = BudGeometry.make(side: .left)
        rightBud = BudGeometry.make(side: .right)
        turntable.addChildNode(leftBud)
        turntable.addChildNode(rightBud)

        Self.addLights(to: scene.rootNode)

        let camera = SCNCamera()
        camera.fieldOfView = 26
        camera.zNear = 1
        camera.zFar = 100
        // Soft contact darkening where pieces meet (the buds in their seats,
        // the lid against the base). Screen-space and only while drawing.
        camera.screenSpaceAmbientOcclusionIntensity = 0.9
        camera.screenSpaceAmbientOcclusionRadius = 0.45
        camera.screenSpaceAmbientOcclusionBias = 0.03
        camera.screenSpaceAmbientOcclusionDepthThreshold = 0.2
        camera.screenSpaceAmbientOcclusionNormalThreshold = 0.3
        cameraNode.camera = camera
        // Three-quarter view from the front right, a little above.
        let azimuth = Self.cameraAzimuth
        let elevation: Float = 0.3
        let distance: Float = 21
        let target = SIMD3<Float>(0.15, 0.55, 0.6)
        cameraNode.simdPosition = target + distance * SIMD3(sin(azimuth) * cos(elevation), sin(elevation), cos(azimuth) * cos(elevation))
        cameraNode.simdLook(at: target)
        scene.rootNode.addChildNode(cameraNode)

        layout(leftInEar: true, rightInEar: true)
    }

    // MARK: State

    /// Lays the pieces out for the buds' in-ear state. Animated, the lid
    /// springs open first and a bud lifts clear of the case before it flies
    /// to its seat or out to the front, so nothing passes through the lid.
    func apply(leftInEar: Bool?, rightInEar: Bool?, animated: Bool) {
        let left = leftInEar ?? true
        let right = rightInEar ?? true
        guard animated else {
            for node in [leftBud, rightBud, lidHinge, seamNode, leftShadow, rightShadow] {
                node.removeAllActions()
            }
            layout(leftInEar: left, rightInEar: right)
            return
        }
        let open = !left || !right
        if open != isCaseOpen {
            isCaseOpen = open
            lidHinge.removeAllActions()
            let lid = SCNAction.rotateTo(x: open ? CGFloat(Self.lidOpenAngle) : 0, y: 0, z: 0, duration: open ? 0.62 : 0.45)
            lid.timingFunction = open ? Motion.spring : Motion.easeInOut
            // Closing waits for the buds to be up and out of the way.
            lidHinge.runAction(open ? lid : .sequence([.wait(duration: 0.6), lid]))
            seamNode.removeAllActions()
            seamNode.runAction(open ? .fadeOut(duration: 0.08) : .sequence([.wait(duration: 1.02), .fadeIn(duration: 0.12)]))
        }
        move(leftBud, shadow: leftShadow, side: .left, inEar: left)
        move(rightBud, shadow: rightShadow, side: .right, inEar: right)
    }

    private func layout(leftInEar: Bool, rightInEar: Bool) {
        let open = !leftInEar || !rightInEar
        isCaseOpen = open
        lidHinge.eulerAngles = SCNVector3(open ? Self.lidOpenAngle : 0, 0, 0)
        seamNode.opacity = open ? 0 : 1
        for (bud, shadow, side, inEar) in [(leftBud, leftShadow, Side.left, leftInEar), (rightBud, rightShadow, Side.right, rightInEar)] {
            let pose = inEar ? Self.floatingPose(side) : Self.seatedPose(side)
            bud.simdPosition = pose.position
            bud.simdOrientation = pose.orientation
            shadow.simdPosition = Self.shadowPosition(side)
            shadow.opacity = inEar ? Self.budShadowOpacity : 0
            seated[side] = !inEar
        }
    }

    private var seated: [Side: Bool] = [:]

    private func move(_ bud: SCNNode, shadow: SCNNode, side: Side, inEar: Bool) {
        guard seated[side] != !inEar else { return }
        seated[side] = !inEar
        bud.removeAllActions()
        shadow.removeAllActions()
        let seat = Self.seatedPose(side)
        let float = Self.floatingPose(side)
        // Moves go up, across, then down, so a bud never cuts through the
        // case or the lid: high enough over the seat to clear the open lid.
        let high = seat.position.y + 2.4
        let overSeat = Pose(position: SIMD3(seat.position.x, high, seat.position.z + 0.5), orientation: seat.orientation)
        if inEar {
            let lift = Motion.go(to: overSeat, duration: 0.28, timing: Motion.easeInOut)
            let across = Motion.go(to: Pose(position: SIMD3(float.position.x, high, float.position.z), orientation: float.orientation),
                                   duration: 0.32, timing: Motion.easeInOut)
            let settle = Motion.go(to: float, duration: 0.4, timing: Motion.spring)
            bud.runAction(.sequence([lift, across, settle]))
            shadow.runAction(.sequence([.wait(duration: 0.55), .fadeOpacity(to: Self.budShadowOpacity, duration: 0.4)]))
        } else {
            // Give the lid a head start, then up, over the seat and down in.
            let here = bud.simdPosition
            let rise = Motion.go(to: Pose(position: SIMD3(here.x, high, here.z), orientation: bud.simdOrientation),
                                 duration: 0.24, timing: Motion.easeInOut)
            let over = Motion.go(to: overSeat, duration: 0.3, timing: Motion.easeInOut)
            let down = Motion.go(to: seat, duration: 0.32, timing: Motion.easeOut)
            bud.runAction(.sequence([.wait(duration: 0.1), rise, over, down]))
            shadow.runAction(.fadeOpacity(to: 0, duration: 0.25))
        }
    }

    struct Pose {
        var position: SIMD3<Float>
        var orientation: simd_quatf
    }

    /// Seated in the open case: stem down in its well, the head above the
    /// deck, the tip turned in toward the middle and back toward the hinge.
    private static func seatedPose(_ side: Side) -> Pose {
        let s = Float(side.sign)
        return Pose(
            position: SIMD3(-1.38 * s, Float(shape.seamY) + 0.3, 0.05),
            orientation: simd_quatf(angle: 1.25 * s, axis: SIMD3(0, 1, 0))
                * simd_quatf(angle: 0.1 * s, axis: SIMD3(0, 0, 1))
        )
    }

    /// In the ears: a mirrored pair floating in front of the closed case,
    /// tips facing each other, turned a little toward the camera.
    private static func floatingPose(_ side: Side) -> Pose {
        let s = Float(side.sign)
        let right = SIMD3<Float>(cos(cameraAzimuth), 0, -sin(cameraAzimuth))
        let centre = SIMD3<Float>(0.05, 0.75, 3.1)
        return Pose(
            position: centre - right * 1.62 * s,
            orientation: simd_quatf(angle: cameraAzimuth - 0.3 * s, axis: SIMD3(0, 1, 0))
                * simd_quatf(angle: 0.08, axis: SIMD3(1, 0, 0))
        )
    }

    private static func shadowPosition(_ side: Side) -> SIMD3<Float> {
        let p = floatingPose(side).position
        return SIMD3(p.x - 0.15 * Float(side.sign), groundY + 0.006, p.z - 0.2)
    }

    private static let budShadowOpacity: CGFloat = 0.34

    /// The case's status light glows green while it charges, as on the real
    /// one; otherwise it's dark.
    func setCaseCharging(_ charging: Bool) {
        guard statusLight.isHidden == charging else { return }
        statusLight.isHidden = !charging
    }

    /// Turns the model in to its resting three-quarter view as the card
    /// appears, then holds still (and stops drawing).
    func playIntro() {
        guard !headTrackingActive else { return }
        turntable.removeAction(forKey: "intro")
        turntable.simdOrientation = simd_quatf(angle: -0.42, axis: SIMD3(0, 1, 0))
        let turn = SCNAction.rotateTo(x: 0, y: 0, z: 0, duration: 1.25, usesShortestUnitArc: true)
        turn.timingFunction = Motion.easeOut
        turntable.runAction(turn, forKey: "intro")
    }

    /// Follows the wearer's head: `attitude` is the headphones' rotation
    /// relative to where they pointed when tracking started. Smoothed, and
    /// scaled down so the model nods along instead of whipping round.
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
        let identity = simd_quatf(angle: 0, axis: SIMD3(0, 1, 0))
        let damped = simd_slerp(identity, attitude, 0.65)
        turntable.simdOrientation = simd_slerp(turntable.simdOrientation, damped, 0.35)
    }

    /// Easing curves for SCNAction (time in, progress out).
    private enum Motion {
        nonisolated static func easeIn(_ t: Float) -> Float { t * t * t }
        nonisolated static func easeOut(_ t: Float) -> Float { 1 - pow(1 - t, 3) }
        nonisolated static func easeInOut(_ t: Float) -> Float {
            t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
        }
        /// A damped spring: about 3% past the mark, then settled.
        nonisolated static func spring(_ t: Float) -> Float {
            t >= 1 ? 1 : 1 - exp(-5.6 * t) * cos(2 * .pi * 0.78 * t)
        }

        static func go(to pose: Pose, duration: TimeInterval, timing: @escaping SCNActionTimingFunction) -> SCNAction {
            let move = SCNAction.move(to: SCNVector3(pose.position), duration: duration)
            move.timingFunction = timing
            let q = pose.orientation
            let angle = q.angle
            let axis = angle.magnitude < 1e-5 ? SIMD3<Float>(0, 1, 0) : q.axis
            let turn = SCNAction.rotate(toAxisAngle: SCNVector4(axis.x, axis.y, axis.z, angle), duration: duration)
            turn.timingFunction = timing
            return .group([move, turn])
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

    // MARK: Case pieces

    private static func makeSeam(_ shape: CaseGeometry) -> SCNNode {
        let outer = shape.crossSection(atY: shape.seamY, scale: 1.003)
        let inner = shape.crossSection(atY: shape.seamY, scale: 0.988)
        outer.append(inner)
        outer.windingRule = .evenOdd
        let geometry = SCNShape(path: outer, extrusionDepth: 0.016)
        geometry.materials = [Materials.seam]
        let node = SCNNode(geometry: geometry)
        node.eulerAngles = SCNVector3(Float.pi / 2, 0, 0)
        node.position = SCNVector3(0, Float(shape.seamY), 0)
        return node
    }

    private static func makeLip(_ shape: CaseGeometry) -> SCNNode {
        let outer = shape.crossSection(atY: shape.seamY, scale: 0.955)
        let inner = shape.crossSection(atY: shape.seamY, scale: 0.94)
        outer.append(inner)
        outer.windingRule = .evenOdd
        let geometry = SCNShape(path: outer, extrusionDepth: 0.004)
        geometry.materials = [Materials.lip]
        let node = SCNNode(geometry: geometry)
        node.eulerAngles = SCNVector3(Float.pi / 2, 0, 0)
        return node
    }

    private static func makeStatusLight(_ shape: CaseGeometry) -> SCNNode {
        let y = shape.seamY - 0.78
        let light = SCNNode(geometry: {
            let g = SCNCylinder(radius: 0.075, height: 0.02)
            g.radialSegmentCount = 32
            g.materials = [Materials.statusLight]
            return g
        }())
        light.eulerAngles = SCNVector3(Float.pi / 2, 0, 0)
        light.position = SCNVector3(0, Float(y), Float(shape.radius(atY: y, direction: CGPoint(x: 0, y: 1))) + 0.004)
        light.isHidden = true
        return light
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

    // MARK: Geometry

    /// Builds the buds' meshes ahead of time on a background thread, so the
    /// first Gadgets card doesn't wait on them.
    nonisolated static func prepare() {
        Task.detached(priority: .utility) {
            _ = BudGeometry.leftBody
            _ = BudGeometry.leftTip
        }
    }

    fileprivate enum Side: Hashable {
        case left, right
        /// +1 for the left bud (its tip points to +x, toward the middle).
        var sign: CGFloat { self == .left ? 1 : -1 }
    }

    /// One bud, modelled as a single smooth solid: a rounded head with a
    /// flatter outer face, the stem flowing out of it through a wide fillet
    /// (oval in section, a little canted), the nozzle under a soft silicone
    /// tip, and dark mesh where the vents and microphone are. Built for the
    /// left ear (tip toward +x) and mirrored for the right.
    @MainActor
    private enum BudGeometry {
        nonisolated static let tipAxis = simd_normalize(SIMD3<Float>(1, 0.16, 0.4))
        nonisolated static let stemTop = SIMD3<Float>(-0.17, -0.48, 0.1)
        nonisolated static let stemFoot = SIMD3<Float>(-0.33, -1.72, 0.27)
        nonisolated static let ventDirection = simd_normalize(SIMD3<Float>(-0.6, 0.62, -0.5))
        nonisolated static let frontVentDirection = simd_normalize(SIMD3<Float>(-0.5, -0.05, 0.86))

        nonisolated static func body(_ p: SIMD3<Float>) -> Float {
            var head = SDF.ellipsoid(p, radii: SIMD3(0.86, 0.95, 0.87))
            // The outer face is flatter than the inner.
            head = SDF.smoothIntersection(head, -(p.x + 0.68), 0.32)
            let nozzle = SDF.taperedCapsule(p, from: tipAxis * 0.45, to: tipAxis * 0.98, radius: 0.33, 0.3, side: SIMD3(0, 1, 0), squash: 1)
            let stem = SDF.taperedCapsule(p, from: stemTop, to: stemFoot, radius: 0.31, 0.27, side: SIMD3(1, 0, 0), squash: 0.78)
            return SDF.smoothUnion(SDF.smoothUnion(head, nozzle, 0.22), stem, 0.55)
        }

        /// How dark the body is: the vents up top and at the front of the
        /// head, and the microphone at the foot of the stem.
        nonisolated static func bodyShade(_ p: SIMD3<Float>) -> Float {
            let axis = simd_normalize(stemFoot - stemTop)
            let length = simd_length(stemFoot - stemTop)
            let mic = SDF.smoothstep(length + 0.1, length + 0.17, simd_dot(p - stemTop, axis))
            guard p.y > -0.4 else { return mic }
            let v = simd_normalize(p)
            return max(mic, oval(v, around: ventDirection, size: SIMD2(0.26, 0.12)),
                       oval(v, around: frontVentDirection, size: SIMD2(0.12, 0.06)))
        }

        nonisolated static func earTip(_ p: SIMD3<Float>) -> Float {
            let cone = SDF.roundCone(p, tipAxis * 0.95, tipAxis * 1.3, 0.5, 0.33)
            // Cut flat where it meets the head, with a soft rim.
            return SDF.smoothIntersection(cone, 0.74 - simd_dot(p, tipAxis), 0.06)
        }

        /// The silicone tip's opening, a soft darker ring at its end.
        nonisolated static func earTipShade(_ p: SIMD3<Float>) -> Float {
            let along = simd_dot(p, tipAxis)
            let radial = simd_length(p - tipAxis * along)
            return SDF.smoothstep(1.47, 1.53, along) * (1 - SDF.smoothstep(0.1, 0.15, radial))
        }

        /// 1 inside an oval patch round `direction` (sizes in radians,
        /// about), falling off softly to 0 at its edge.
        nonisolated static func oval(_ v: SIMD3<Float>, around direction: SIMD3<Float>, size: SIMD2<Float>) -> Float {
            guard simd_dot(v, direction) > 0.8 else { return 0 }
            let u = simd_normalize(simd_cross(direction, SIMD3(0, 0, 1)))
            let w = simd_cross(direction, u)
            let a = simd_dot(v, u) / size.x
            let b = simd_dot(v, w) / size.y
            return 1 - SDF.smoothstep(0.7, 1, (a * a + b * b).squareRoot())
        }

        /// Meshed once per launch, off the main thread when `prepare()` runs
        /// first (Swift initialises a static once, whichever thread asks).
        nonisolated static let leftBody = SurfaceNets.mesh(
            lower: SIMD3(-1.0, -2.1, -1.05), upper: SIMD3(1.15, 1.1, 1.2), cell: 0.036,
            sdf: body, shade: bodyShade
        )
        nonisolated static let leftTip = SurfaceNets.mesh(
            lower: tipAxis * 1.12 - SIMD3(repeating: 0.6), upper: tipAxis * 1.12 + SIMD3(repeating: 0.6), cell: 0.026,
            sdf: earTip, shade: earTipShade
        )

        /// The left mesh reflected across x = 0, its triangles rewound.
        nonisolated static func mirrored(_ mesh: SurfaceNets.Mesh) -> SurfaceNets.Mesh {
            var m = mesh
            let flip = SIMD3<Float>(-1, 1, 1)
            m.vertices = mesh.vertices.map { $0 * flip }
            m.normals = mesh.normals.map { $0 * flip }
            for t in stride(from: 0, to: m.indices.count, by: 3) { m.indices.swapAt(t + 1, t + 2) }
            return m
        }

        static let geometries: [Side: (body: SCNGeometry, tip: SCNGeometry)] = [
            .left: (leftBody.geometry(material: Materials.gloss),
                    leftTip.geometry(material: Materials.silicone, dark: SIMD3(repeating: 0.55))),
            .right: (mirrored(leftBody).geometry(material: Materials.gloss),
                     mirrored(leftTip).geometry(material: Materials.silicone, dark: SIMD3(repeating: 0.55))),
        ]

        static func make(side: Side) -> SCNNode {
            let bud = SCNNode()
            guard let pieces = geometries[side] else { return bud }
            bud.addChildNode(SCNNode(geometry: pieces.body))
            bud.addChildNode(SCNNode(geometry: pieces.tip))
            return bud
        }
    }
}

// MARK: - Shapes

/// A superellipsoid: |x/a|^(2/e2) and |y/b|^(2/e2) make the front outline,
/// which rolls round to the back in depth with e1. Meshed in horizontal
/// rings so it can be cut cleanly at any height (the case's lid seam), with
/// exact normals from the implicit surface.
struct Superellipsoid {
    var a: CGFloat
    var b: CGFloat
    var c: CGFloat
    var e1: CGFloat
    var e2: CGFloat

    enum Cap { case none, top, bottom }

    /// Below 1 inside, above outside.
    func value(_ x: CGFloat, _ y: CGFloat, _ z: CGFloat) -> CGFloat {
        let front = pow(abs(x / a), 2 / e2) + pow(abs(y / b), 2 / e2)
        return pow(front, e2 / e1) + pow(abs(z / c), 2 / e1)
    }

    /// Distance from the centre to the surface at height `y`, heading
    /// `direction` (x, z) in the horizontal plane.
    func radius(atY y: CGFloat, direction: CGPoint) -> CGFloat {
        var low: CGFloat = 0
        var high = max(a, c) * 1.2
        for _ in 0..<32 {
            let mid = (low + high) / 2
            if value(mid * direction.x, y, mid * direction.y) < 1 { low = mid } else { high = mid }
        }
        return low
    }

    /// Distance from the centre to the surface along a 3D direction.
    func rayRadius(_ direction: SIMD3<Float>) -> Float {
        let dx = CGFloat(direction.x), dy = CGFloat(direction.y), dz = CGFloat(direction.z)
        var low: CGFloat = 0
        var high = max(a, b, c) * 1.2
        for _ in 0..<32 {
            let mid = (low + high) / 2
            if value(mid * dx, mid * dy, mid * dz) < 1 { low = mid } else { high = mid }
        }
        return Float(low)
    }

    /// The outward normal at a surface point (central differences).
    func normal(at p: SIMD3<Float>) -> SIMD3<Float> {
        let h: CGFloat = 1e-4
        let x = CGFloat(p.x), y = CGFloat(p.y), z = CGFloat(p.z)
        let g = SIMD3<Float>(
            Float(value(x + h, y, z) - value(x - h, y, z)),
            Float(value(x, y + h, z) - value(x, y - h, z)),
            Float(value(x, y, z + h) - value(x, y, z - h))
        )
        let length = simd_length(g)
        if length < 1e-12 { return SIMD3(0, p.y >= 0 ? 1 : -1, 0) }
        return g / length
    }

    func mesh(material: SCNMaterial, rings: Int, segments: Int) -> SCNGeometry {
        shell(yRange: -b...b, cap: .none, rings: rings, segments: segments, material: material, capMaterial: nil)
    }

    /// The surface between two heights, optionally closed flat at its top
    /// or bottom (the open case's deck, the lid's underside).
    func shell(
        yRange: ClosedRange<CGFloat>,
        cap: Cap,
        rings: Int,
        segments: Int,
        material: SCNMaterial,
        capMaterial: SCNMaterial?
    ) -> SCNGeometry {
        // Rings bunch up toward the poles, where the surface turns fastest.
        let phi0 = asin(max(-1, min(1, yRange.lowerBound / b)))
        let phi1 = asin(max(-1, min(1, yRange.upperBound / b)))
        var vertices: [SIMD3<Float>] = []
        var normals: [SIMD3<Float>] = []
        let row = segments + 1
        for i in 0...rings {
            let phi = phi0 + (phi1 - phi0) * CGFloat(i) / CGFloat(rings)
            let y = b * sin(phi)
            for j in 0...segments {
                let theta = 2 * CGFloat.pi * CGFloat(j) / CGFloat(segments)
                let direction = CGPoint(x: cos(theta), y: sin(theta))
                let r = radius(atY: y, direction: direction)
                let p = SIMD3<Float>(Float(r * direction.x), Float(y), Float(r * direction.y))
                vertices.append(p)
                normals.append(r < 1e-5 ? SIMD3(0, y >= 0 ? 1 : -1, 0) : normal(at: p))
            }
        }
        var indices: [UInt32] = []
        for i in 0..<rings {
            for j in 0..<segments {
                let p0 = UInt32(i * row + j)
                let p1 = p0 + 1
                let p2 = p0 + UInt32(row)
                let p3 = p2 + 1
                // Counter-clockwise seen from outside.
                indices.append(contentsOf: [p0, p2, p1, p1, p2, p3])
            }
        }
        if orientationIsInward(vertices: vertices, normals: normals, indices: indices) {
            for t in stride(from: 0, to: indices.count, by: 3) { indices.swapAt(t + 1, t + 2) }
        }
        var elements = [SCNGeometryElement(indices: indices, primitiveType: .triangles)]
        var materials = [material]

        if cap != .none {
            let ringStart = cap == .top ? rings * row : 0
            let y = vertices[ringStart].y
            let centreIndex = UInt32(vertices.count)
            let up: Float = cap == .top ? 1 : -1
            vertices.append(SIMD3(0, y, 0))
            normals.append(SIMD3(0, up, 0))
            var capIndices: [UInt32] = []
            let capStart = UInt32(vertices.count)
            for j in 0...segments {
                vertices.append(vertices[ringStart + j])
                normals.append(SIMD3(0, up, 0))
            }
            for j in 0..<UInt32(segments) {
                // Seen from above, theta runs clockwise (x → z), so flip for the top.
                capIndices.append(contentsOf: cap == .top
                    ? [centreIndex, capStart + j + 1, capStart + j]
                    : [centreIndex, capStart + j, capStart + j + 1])
            }
            elements.append(SCNGeometryElement(indices: capIndices, primitiveType: .triangles))
            materials.append(capMaterial ?? material)
        }

        let geometry = SCNGeometry(
            sources: [
                SCNGeometrySource(vertices: vertices.map { SCNVector3($0) }),
                SCNGeometrySource(normals: normals.map { SCNVector3($0) }),
            ],
            elements: elements
        )
        geometry.materials = materials
        return geometry
    }

    /// Whether the first sizeable triangle faces inward (its winding against
    /// its outward normal), so the caller can flip them all.
    private func orientationIsInward(vertices: [SIMD3<Float>], normals: [SIMD3<Float>], indices: [UInt32]) -> Bool {
        for t in stride(from: 0, to: indices.count, by: 3) {
            let v0 = vertices[Int(indices[t])]
            let v1 = vertices[Int(indices[t + 1])]
            let v2 = vertices[Int(indices[t + 2])]
            let n = simd_cross(v1 - v0, v2 - v0)
            if simd_length(n) > 1e-6 {
                return simd_dot(n, normals[Int(indices[t])]) < 0
            }
        }
        return false
    }

    /// The outline where the plane at height `y` cuts the surface, as an
    /// x–(−z) path for an SCNShape turned flat. `scale` grows it.
    func crossSection(atY y: CGFloat, scale: CGFloat) -> NSBezierPath {
        let path = NSBezierPath()
        let steps = 240
        for step in 0...steps {
            let theta = 2 * CGFloat.pi * CGFloat(step) / CGFloat(steps)
            let r = radius(atY: y, direction: CGPoint(x: cos(theta), y: sin(theta))) * scale
            // The SCNShape is turned +90° about x, so its y becomes -z.
            let point = NSPoint(x: r * cos(theta), y: -r * sin(theta))
            if step == 0 { path.move(to: point) } else { path.line(to: point) }
        }
        path.close()
        return path
    }
}

/// The charging case: 6.06 × 4.52 × 2.17, a squircle from the front whose
/// sides roll smoothly to the back, with the lid seam about 1.3 below the top.
struct CaseGeometry {
    let width: CGFloat = 6.06
    let height: CGFloat = 4.52
    let depth: CGFloat = 2.17
    private let surface: Superellipsoid

    init() {
        surface = Superellipsoid(a: 6.06 / 2, b: 4.52 / 2, c: 2.17 / 2, e1: 0.62, e2: 0.5)
    }

    var seamY: CGFloat { height / 2 - 1.3 }

    func radius(atY y: CGFloat, direction: CGPoint) -> CGFloat {
        surface.radius(atY: y, direction: direction)
    }

    func crossSection(atY y: CGFloat, scale: CGFloat) -> NSBezierPath {
        surface.crossSection(atY: y, scale: scale)
    }

    @MainActor
    func shell(yRange: ClosedRange<CGFloat>, cap: Superellipsoid.Cap) -> SCNGeometry {
        surface.shell(yRange: yRange, cap: cap, rings: 72, segments: 192, material: Materials.gloss, capMaterial: Materials.inner)
    }
}

/// Physically based materials: a warm glossy white with a clear coat, the
/// slightly duller white inside the case, soft grey silicone, dark mesh.
@MainActor
enum Materials {
    static let gloss: SCNMaterial = {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = NSColor(red: 0.955, green: 0.945, blue: 0.925, alpha: 1)
        m.roughness.contents = 0.34
        m.metalness.contents = 0.0
        m.clearCoat.contents = 0.55
        m.clearCoatRoughness.contents = 0.1
        return m
    }()

    static let inner: SCNMaterial = {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = NSColor(red: 0.95, green: 0.94, blue: 0.925, alpha: 1)
        m.roughness.contents = 0.45
        m.metalness.contents = 0.0
        m.isDoubleSided = true
        return m
    }()

    static let silicone: SCNMaterial = {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = NSColor(red: 0.84, green: 0.845, blue: 0.85, alpha: 1)
        m.roughness.contents = 0.62
        m.metalness.contents = 0.0
        m.transparency = 0.93
        return m
    }()

    static let mesh: SCNMaterial = {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = NSColor(white: 0.17, alpha: 1)
        m.roughness.contents = 0.7
        m.metalness.contents = 0.15
        return m
    }()

    static let lip: SCNMaterial = {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = NSColor(white: 0.66, alpha: 1)
        m.roughness.contents = 0.6
        m.isDoubleSided = true
        return m
    }()

    static let well: SCNMaterial = {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = NSColor(white: 0.3, alpha: 1)
        m.roughness.contents = 0.8
        return m
    }()

    static let seam: SCNMaterial = {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = NSColor(white: 0.28, alpha: 1)
        m.roughness.contents = 0.5
        return m
    }()

    static let statusLight: SCNMaterial = {
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = NSColor(red: 0.35, green: 0.92, blue: 0.45, alpha: 1)
        m.emission.contents = NSColor(red: 0.35, green: 0.92, blue: 0.45, alpha: 1)
        return m
    }()
}
