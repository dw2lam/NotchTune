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

    private(set) var isSwaying = false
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
            let seat = Self.seatPosition(side)
            well.position = SCNVector3(seat.x - 0.12 * Float(side.sign), Float(shape.seamY) + 0.006, seat.z + 0.05)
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

    /// Lays the pieces out for the buds' in-ear state, springing between
    /// compositions when `animated`.
    func apply(leftInEar: Bool?, rightInEar: Bool?, animated: Bool) {
        SCNTransaction.begin()
        SCNTransaction.animationDuration = animated ? 0.75 : 0
        // A soft spring: a little overshoot, then settle.
        SCNTransaction.animationTimingFunction = CAMediaTimingFunction(controlPoints: 0.34, 1.32, 0.48, 1)
        layout(leftInEar: leftInEar ?? true, rightInEar: rightInEar ?? true)
        SCNTransaction.commit()
    }

    private func layout(leftInEar: Bool, rightInEar: Bool) {
        let open = !leftInEar || !rightInEar
        isCaseOpen = open
        lidHinge.eulerAngles = SCNVector3(open ? Self.lidOpenAngle : 0, 0, 0)
        seamNode.opacity = open ? 0 : 1
        place(leftBud, shadow: leftShadow, side: .left, inEar: leftInEar)
        place(rightBud, shadow: rightShadow, side: .right, inEar: rightInEar)
    }

    private func place(_ bud: SCNNode, shadow: SCNNode, side: Side, inEar: Bool) {
        let s = Float(side.sign)
        if inEar {
            // Floating: a mirrored pair in front of and above the case, tips
            // facing each other, turned a little toward the camera.
            // Squared up to the camera, so the pair reads as a mirror image.
            let right = SIMD3<Float>(cos(Self.cameraAzimuth), 0, -sin(Self.cameraAzimuth))
            let centre = SIMD3<Float>(0.3, 2.55, 2.9)
            bud.simdPosition = centre - right * 1.72 * s
            bud.simdOrientation = simd_quatf(angle: Self.cameraAzimuth - 0.22 * s, axis: SIMD3(0, 1, 0))
                * simd_quatf(angle: 0.1, axis: SIMD3(1, 0, 0))
            let ground = centre - right * 1.9 * s
            shadow.simdPosition = SIMD3(ground.x, Self.groundY + 0.006, ground.z)
            shadow.opacity = 0.32
        } else {
            // Seated: the head above the deck, the stem down in its well, tip
            // turned in toward the hinge.
            bud.simdPosition = Self.seatPosition(side)
            bud.simdOrientation = simd_quatf(angle: 1.05 * s, axis: SIMD3(0, 1, 0))
                * simd_quatf(angle: -0.08, axis: SIMD3(1, 0, 0))
            shadow.simdPosition = SIMD3(-1.3 * s, Self.groundY + 0.006, 0)
            shadow.opacity = 0
        }
    }

    /// Where a bud's head sits in the open case.
    private static func seatPosition(_ side: Side) -> SIMD3<Float> {
        SIMD3(-1.3 * Float(side.sign), Float(shape.seamY) + 0.18, -0.1)
    }

    /// The case's status light glows green while it charges, as on the real
    /// one; otherwise it's dark.
    func setCaseCharging(_ charging: Bool) {
        guard statusLight.isHidden == charging else { return }
        statusLight.isHidden = !charging
    }

    /// The slow idle sway: ±8° over 16 s. Off with Reduce Motion or while
    /// the head drives the model.
    func setSwaying(_ sway: Bool) {
        guard sway != isSwaying else { return }
        isSwaying = sway
        turntable.removeAction(forKey: "sway")
        if sway {
            let amplitude: CGFloat = 0.14
            let half = SCNAction.rotateTo(x: 0, y: amplitude, z: 0, duration: 8, usesShortestUnitArc: true)
            half.timingMode = .easeInEaseOut
            let back = SCNAction.rotateTo(x: 0, y: -amplitude, z: 0, duration: 8, usesShortestUnitArc: true)
            back.timingMode = .easeInEaseOut
            turntable.runAction(.repeatForever(.sequence([half, back])), forKey: "sway")
        } else if !headTrackingActive {
            SCNTransaction.begin()
            SCNTransaction.animationDuration = 0.8
            turntable.simdOrientation = simd_quatf(angle: 0, axis: SIMD3(0, 1, 0))
            SCNTransaction.commit()
        }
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
            turntable.removeAction(forKey: "sway")
            isSwaying = false
        }
        let identity = simd_quatf(angle: 0, axis: SIMD3(0, 1, 0))
        let damped = simd_slerp(identity, attitude, 0.65)
        turntable.simdOrientation = simd_slerp(turntable.simdOrientation, damped, 0.35)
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

    fileprivate enum Side {
        case left, right
        /// +1 for the left bud (its tip points to +x, toward the middle).
        var sign: CGFloat { self == .left ? 1 : -1 }
    }

    /// One bud: a compact angled head, a soft silicone tip, a short
    /// flat-sided stem canted off the head, and dark mesh insets.
    @MainActor
    private enum BudGeometry {
        static let head = Superellipsoid(a: 0.98, b: 0.84, c: 0.8, e1: 0.82, e2: 0.88)
        /// Meshed once per launch and shared by both buds and every card.
        static let headGeometry = head.mesh(material: Materials.gloss, rings: 64, segments: 96)

        static func make(side: Side) -> SCNNode {
            let s = Float(side.sign)
            let bud = SCNNode()

            // The head, tilted forward and down at the tip a little.
            let headNode = SCNNode(geometry: headGeometry)
            headNode.simdOrientation = simd_quatf(angle: -0.22 * s, axis: SIMD3(0, 0, 1))
            bud.addChildNode(headNode)

            // The ear tip: a short nozzle, then a soft grey silicone cone
            // narrowing toward the ear, with a rounded mouth.
            let tipAxis = simd_normalize(SIMD3<Float>(s, 0.12, 0.3))
            let tipBase = tipAxis * head.rayRadius(simd_act(headNode.simdOrientation.inverse, tipAxis)) * 0.92
            let nozzle = SCNNode(geometry: {
                let g = SCNCylinder(radius: 0.34, height: 0.34)
                g.radialSegmentCount = 48
                g.materials = [Materials.gloss]
                return g
            }())
            orient(nozzle, along: tipAxis, centre: tipBase + tipAxis * 0.12)
            bud.addChildNode(nozzle)

            let cone = SCNNode(geometry: {
                let g = SCNCone(topRadius: 0.4, bottomRadius: 0.6, height: 0.34)
                g.radialSegmentCount = 64
                g.materials = [Materials.silicone]
                return g
            }())
            orient(cone, along: tipAxis, centre: tipBase + tipAxis * 0.4)
            bud.addChildNode(cone)

            let mouth = SCNNode(geometry: {
                let g = SCNSphere(radius: 0.41)
                g.segmentCount = 48
                g.materials = [Materials.silicone]
                return g
            }())
            orient(mouth, along: tipAxis, centre: tipBase + tipAxis * 0.56)
            mouth.simdScale = SIMD3(1, 0.5, 1)
            bud.addChildNode(mouth)

            // The stem: short and flat-sided, canted about 17° out from the
            // head and a touch forward.
            let stemTilt = simd_quatf(angle: -0.3 * s, axis: SIMD3(0, 0, 1))
                * simd_quatf(angle: 0.1, axis: SIMD3(1, 0, 0))
            let stemLength: Float = 1.95
            let attach = SIMD3<Float>(-0.34 * s, -0.5, 0.02)
            let stemCentre = attach + simd_act(stemTilt, SIMD3(0, -stemLength / 2, 0))
            let stem = SCNNode(geometry: {
                let g = SCNBox(width: 0.6, height: CGFloat(stemLength), length: 0.48, chamferRadius: 0.235)
                g.chamferSegmentCount = 14
                g.materials = [Materials.gloss]
                return g
            }())
            stem.simdPosition = stemCentre
            stem.simdOrientation = stemTilt
            bud.addChildNode(stem)

            // Where the stem grows out of the head: a soft fillet.
            let shoulder = SCNNode(geometry: {
                let g = SCNSphere(radius: 0.36)
                g.segmentCount = 48
                g.materials = [Materials.gloss]
                return g
            }())
            shoulder.simdPosition = attach + simd_act(stemTilt, SIMD3(0, -0.08, 0))
            shoulder.simdScale = SIMD3(1, 1.25, 0.85)
            bud.addChildNode(shoulder)

            // Dark mesh insets: the vent up top on the outer face, and the
            // microphone at the foot of the stem.
            let ventAxis = simd_normalize(SIMD3<Float>(-0.55 * s, 0.7, 0.45))
            let ventPoint = simd_act(headNode.simdOrientation, ventAxis * head.rayRadius(ventAxis))
            bud.addChildNode(inset(at: ventPoint, normal: simd_act(headNode.simdOrientation, head.normal(at: ventAxis * head.rayRadius(ventAxis))), size: SIMD2(0.17, 0.1)))

            let foot = stemCentre + simd_act(stemTilt, SIMD3(0, -stemLength / 2 + 0.02, 0.05))
            bud.addChildNode(inset(at: foot, normal: simd_act(stemTilt, SIMD3(0, -1, 0)), size: SIMD2(0.19, 0.13)))
            return bud
        }

        /// Points a SceneKit primitive's y axis along `axis`.
        static func orient(_ node: SCNNode, along axis: SIMD3<Float>, centre: SIMD3<Float>) {
            node.simdOrientation = simd_quatf(from: SIMD3(0, 1, 0), to: axis)
            node.simdPosition = centre
        }

        /// A small dark oval set flush into the surface.
        static func inset(at point: SIMD3<Float>, normal: SIMD3<Float>, size: SIMD2<Float>) -> SCNNode {
            let node = SCNNode(geometry: {
                let g = SCNSphere(radius: 1)
                g.segmentCount = 32
                g.materials = [Materials.mesh]
                return g
            }())
            node.simdOrientation = simd_quatf(from: SIMD3(0, 1, 0), to: simd_normalize(normal))
            node.simdScale = SIMD3(size.x, 0.03, size.y)
            node.simdPosition = point - simd_normalize(normal) * 0.012
            return node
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
        m.diffuse.contents = NSColor(white: 0.1, alpha: 1)
        m.roughness.contents = 0.6
        m.metalness.contents = 0.25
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
