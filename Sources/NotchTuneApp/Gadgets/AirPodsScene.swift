import AppKit
import SceneKit
import simd

/// The AirPods card's 3D model: an original, stylised pair of stemmed buds and
/// a charging case, built from SceneKit primitives (no Apple assets or
/// renders). Glossy white in a soft studio light, a soft contact shadow under
/// each piece, and a camera that sways gently rather than spins.
///
/// Units are centimetres, at roughly real proportions (case 6.1 × 4.5 × 2.2;
/// a bud about 3.1 tall).
@MainActor
final class AirPodsScene {
    let scene = SCNScene()

    /// Turns gently (idle sway) or follows the head; everything hangs off it.
    private let turntable = SCNNode()
    private let caseNode = SCNNode()
    private let leftBud: SCNNode
    private let rightBud: SCNNode
    private let leftShadow: SCNNode
    private let rightShadow: SCNNode
    let cameraNode = SCNNode()

    private static let groundY: Float = -2.26
    /// Buds are modelled about 4 cm tall; real ones are ~3.1 cm next to a
    /// 4.5 cm case.
    private static let budScale: Float = 0.78
    /// The stem's foot, in the bud's own coordinates.
    private static let budFoot = SCNVector3(-0.37, -3.15, 0.23)
    /// Out of an ear, a bud stands on the ground; in one, it lifts.
    private static let budRestY: Float = groundY + 3.15 * budScale
    private static let budLift: Float = 0.55
    private static let budX: Float = 2.6
    private static let budZ: Float = 1.6

    private(set) var isSwaying = false
    private var headTrackingActive = false

    /// Each bud's own white, so one can grey out alone.
    private let leftGloss = Materials.gloss.copy() as! SCNMaterial
    private let rightGloss = Materials.gloss.copy() as! SCNMaterial
    private var leftDimmed = false
    private var rightDimmed = false

    init() {
        leftBud = Self.makeBud(side: .left, gloss: leftGloss)
        rightBud = Self.makeBud(side: .right, gloss: rightGloss)
        leftShadow = Self.makeShadow(width: 1.7, depth: 1.0, opacity: 0.6)
        rightShadow = Self.makeShadow(width: 1.7, depth: 1.0, opacity: 0.6)

        scene.background.contents = NSColor.clear
        scene.lightingEnvironment.contents = Self.studioEnvironment()
        scene.lightingEnvironment.intensity = 1.35

        scene.rootNode.addChildNode(turntable)

        // The case, upright, a little behind the buds.
        Self.buildCase(into: caseNode)
        caseNode.position = SCNVector3(0, 0, -0.9)
        turntable.addChildNode(caseNode)
        let caseShadow = Self.makeShadow(width: 7.6, depth: 3.4, opacity: 0.7)
        caseShadow.position = SCNVector3(0, Self.groundY + 0.005, -0.9)
        turntable.addChildNode(caseShadow)

        for bud in [leftBud, rightBud] {
            bud.scale = SCNVector3(Self.budScale, Self.budScale, Self.budScale)
        }
        // Turned a little toward the camera, like a product shot.
        leftBud.eulerAngles = SCNVector3(0.05, 0.55, 0.04)
        rightBud.eulerAngles = SCNVector3(0.05, -0.55, -0.04)
        turntable.addChildNode(leftBud)
        turntable.addChildNode(rightBud)
        turntable.addChildNode(leftShadow)
        turntable.addChildNode(rightShadow)
        place(leftBud, shadow: leftShadow, side: .left, inEar: true)
        place(rightBud, shadow: rightShadow, side: .right, inEar: true)

        // Lights: a soft key from above-left, a cool fill and a rim, on top of
        // the studio environment that does most of the work.
        let key = SCNNode()
        key.light = SCNLight()
        key.light?.type = .directional
        key.light?.intensity = 650
        key.light?.color = NSColor(white: 1, alpha: 1)
        key.eulerAngles = SCNVector3(-0.95, -0.55, 0)
        scene.rootNode.addChildNode(key)

        let fill = SCNNode()
        fill.light = SCNLight()
        fill.light?.type = .directional
        fill.light?.intensity = 260
        fill.light?.color = NSColor(red: 0.86, green: 0.9, blue: 1.0, alpha: 1)
        fill.eulerAngles = SCNVector3(-0.25, 0.9, 0)
        scene.rootNode.addChildNode(fill)

        let rim = SCNNode()
        rim.light = SCNLight()
        rim.light?.type = .directional
        rim.light?.intensity = 420
        rim.eulerAngles = SCNVector3(-0.35, .pi, 0)
        scene.rootNode.addChildNode(rim)

        let camera = SCNCamera()
        camera.fieldOfView = 20.5
        camera.zNear = 1
        camera.zFar = 100
        camera.wantsHDR = false
        cameraNode.camera = camera
        cameraNode.position = SCNVector3(0, 4.4, 21.5)
        cameraNode.look(at: SCNVector3(0, 0.05, 0.2))
        scene.rootNode.addChildNode(cameraNode)
    }

    // MARK: State

    /// Moves the buds for in-ear state: in an ear, a bud lifts off the
    /// ground, bright; out, it settles onto the ground and greys, and its
    /// shadow tightens.
    func apply(leftInEar: Bool?, rightInEar: Bool?, animated: Bool) {
        SCNTransaction.begin()
        SCNTransaction.animationDuration = animated ? 0.6 : 0
        // A soft "back out": a touch of overshoot, like a spring.
        SCNTransaction.animationTimingFunction = CAMediaTimingFunction(controlPoints: 0.3, 1.2, 0.5, 1)
        place(leftBud, shadow: leftShadow, side: .left, inEar: leftInEar ?? true)
        place(rightBud, shadow: rightShadow, side: .right, inEar: rightInEar ?? true)
        SCNTransaction.commit()
        setDimmed(leftInEar == false, material: leftGloss, current: &leftDimmed, on: leftBud, animated: animated)
        setDimmed(rightInEar == false, material: rightGloss, current: &rightDimmed, on: rightBud, animated: animated)
    }

    private func place(_ bud: SCNNode, shadow: SCNNode, side: Side, inEar: Bool) {
        let x = side == .left ? -Self.budX : Self.budX
        bud.position = SCNVector3(x, Self.budRestY + (inEar ? Self.budLift : 0), Self.budZ)
        // The shadow sits under the stem's foot: soft and wide while the
        // bud hovers, tight and dark once it stands.
        let foot = Self.budFoot
        let local = SCNVector3(foot.x * side.sign, foot.y, foot.z)
        let ground = bud.convertPosition(local, to: turntable)
        shadow.position = SCNVector3(ground.x, CGFloat(Self.groundY) + 0.006, ground.z)
        shadow.opacity = inEar ? 0.4 : 0.75
        shadow.scale = inEar ? SCNVector3(1.35, 1, 1.35) : SCNVector3(0.85, 1, 0.85)
    }

    /// Greys a bud's white plastic (multiply, so it stays solid rather than
    /// going see-through), eased over the same 0.6 s as the move.
    private func setDimmed(_ dim: Bool, material: SCNMaterial, current: inout Bool, on node: SCNNode, animated: Bool) {
        guard dim != current else { return }
        current = dim
        let from: CGFloat = dim ? 1 : 0.7
        let to: CGFloat = dim ? 0.7 : 1
        node.removeAction(forKey: "dim")
        guard animated else {
            material.multiply.contents = NSColor(white: to, alpha: 1)
            return
        }
        let duration: TimeInterval = 0.6
        let action = SCNAction.customAction(duration: duration) { _, elapsed in
            let t = min(1, CGFloat(elapsed) / CGFloat(duration))
            let eased = t * t * (3 - 2 * t)
            material.multiply.contents = NSColor(white: from + (to - from) * eased, alpha: 1)
        }
        node.runAction(action, forKey: "dim")
    }

    /// The case's status light glows green while it charges, as on the
    /// real one; otherwise it's dark.
    func setCaseCharging(_ charging: Bool) {
        guard let light = caseNode.childNode(withName: "statusLight", recursively: false) else { return }
        guard light.isHidden == charging else { return }
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0.4
        light.isHidden = !charging
        SCNTransaction.commit()
    }

    /// The slow idle sway: ±14° over 14 s. Off with Reduce Motion or while
    /// the head drives the model.
    func setSwaying(_ sway: Bool) {
        guard sway != isSwaying else { return }
        isSwaying = sway
        turntable.removeAction(forKey: "sway")
        if sway {
            let amplitude: CGFloat = 0.24
            let half = SCNAction.rotateTo(x: 0, y: amplitude, z: 0, duration: 7, usesShortestUnitArc: true)
            half.timingMode = .easeInEaseOut
            let back = SCNAction.rotateTo(x: 0, y: -amplitude, z: 0, duration: 7, usesShortestUnitArc: true)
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
        let target = simd_slerp(turntable.simdOrientation, damped, 0.35)
        turntable.simdOrientation = target
    }

    // MARK: Snapshot

    /// Renders one frame offscreen (tests and the settings preview; SwiftUI's
    /// ImageRenderer can't draw an SCNView).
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

    // MARK: Geometry

    fileprivate enum Side {
        case left, right
        /// +1 for the left bud (its ear tip points to +x, toward the middle).
        var sign: CGFloat { self == .left ? 1 : -1 }
    }

    private static func makeBud(side: Side, gloss: SCNMaterial) -> SCNNode {
        let s = side.sign
        let bud = SCNNode()

        // The head: a rounded bean, a little deeper than tall.
        let head = SCNNode(geometry: smoothSphere(radius: 1.0, material: gloss))
        head.scale = SCNVector3(0.98, 0.9, 1.02)
        bud.addChildNode(head)

        // Ear-tip nozzle and the silicone tip, angled in and slightly forward.
        let nozzle = SCNNode(geometry: {
            let g = SCNCylinder(radius: 0.36, height: 0.55)
            g.radialSegmentCount = 64
            g.materials = [gloss]
            return g
        }())
        nozzle.position = SCNVector3(0.72 * s, 0.08, 0.2)
        nozzle.eulerAngles = SCNVector3(0, -0.35 * s, .pi / 2)
        bud.addChildNode(nozzle)

        let tip = SCNNode(geometry: smoothSphere(radius: 0.62, material: Materials.silicone))
        tip.scale = SCNVector3(0.62, 0.92, 0.92)
        tip.position = SCNVector3(1.06 * s, 0.1, 0.32)
        tip.eulerAngles = SCNVector3(0, -0.35 * s, 0)
        bud.addChildNode(tip)

        // A dark mesh vent on the outer face of the head.
        let vent = SCNNode(geometry: {
            let g = SCNCylinder(radius: 0.13, height: 0.03)
            g.radialSegmentCount = 48
            g.materials = [Materials.mesh]
            return g
        }())
        vent.position = SCNVector3(-0.62 * s, 0.38, 0.58)
        vent.eulerAngles = SCNVector3(0.9, 0, 0.75 * s)
        bud.addChildNode(vent)

        // The stem: an oval capsule, a little forward and canted in.
        let stem = SCNNode(geometry: {
            let g = SCNCapsule(capRadius: 0.3, height: 3.0)
            g.radialSegmentCount = 64
            g.heightSegmentCount = 4
            g.capSegmentCount = 32
            g.materials = [gloss]
            return g
        }())
        stem.scale = SCNVector3(1, 1, 0.82)
        stem.position = SCNVector3(-0.22 * s, -1.62, 0.18)
        stem.eulerAngles = SCNVector3(0.06, 0, 0.1 * s)
        bud.addChildNode(stem)

        // A soft shoulder where the stem meets the head.
        let shoulder = SCNNode(geometry: smoothSphere(radius: 0.42, material: gloss))
        shoulder.scale = SCNVector3(1, 1.2, 0.9)
        shoulder.position = SCNVector3(-0.14 * s, -0.62, 0.16)
        bud.addChildNode(shoulder)

        return bud
    }

    private static func buildCase(into node: SCNNode) {
        let shape = CaseShape()
        let body = SCNNode(geometry: shape.geometry(material: Materials.gloss))
        node.addChildNode(body)

        // The lid seam: a hairline band around the case, a quarter down,
        // following the surface's own cross-section.
        let seamY = shape.height / 2 - 1.12
        let outer = shape.crossSection(atY: seamY, scale: 1.004)
        let inner = shape.crossSection(atY: seamY, scale: 0.985)
        outer.append(inner)
        outer.windingRule = .evenOdd
        let seamShape = SCNShape(path: outer, extrusionDepth: 0.024)
        seamShape.materials = [Materials.seam]
        let seam = SCNNode(geometry: seamShape)
        seam.eulerAngles = SCNVector3(Float.pi / 2, 0, 0)
        seam.position = SCNVector3(0, Float(seamY), 0)
        node.addChildNode(seam)

        // The status light, centred on the front below the seam.
        let lightY = seamY - 0.62
        let light = SCNNode(geometry: {
            let g = SCNCylinder(radius: 0.07, height: 0.02)
            g.radialSegmentCount = 32
            g.materials = [Materials.statusLight]
            return g
        }())
        light.name = "statusLight"
        light.isHidden = true
        light.eulerAngles = SCNVector3(Float.pi / 2, 0, 0)
        light.position = SCNVector3(0, Float(lightY), Float(shape.frontZ(atY: lightY)) + 0.002)
        node.addChildNode(light)
    }

    /// The case as a superellipsoid: a squircle seen from the front, with
    /// sides that roll smoothly round to the back, no flat bevel anywhere.
    /// |x/a|^(2/e2) + |y/b|^(2/e2) makes the front outline; the depth rounds
    /// with e1.
    private struct CaseShape {
        let width: CGFloat = 6.06
        let height: CGFloat = 4.52
        let depth: CGFloat = 2.17
        /// Front outline: lower is boxier (0.5 ≈ the case's big corner radius).
        let e2: CGFloat = 0.5
        /// Depth: lower is a flatter front with tighter edges.
        let e1: CGFloat = 0.62

        private var a: CGFloat { width / 2 }
        private var b: CGFloat { height / 2 }
        private var c: CGFloat { depth / 2 }

        private func signedPow(_ value: CGFloat, _ exponent: CGFloat) -> CGFloat {
            value == 0 ? 0 : (value < 0 ? -1 : 1) * pow(abs(value), exponent)
        }

        func point(eta: CGFloat, omega: CGFloat) -> SIMD3<Float> {
            let ce = signedPow(cos(eta), e1)
            return SIMD3(
                Float(a * ce * signedPow(cos(omega), e2)),
                Float(b * ce * signedPow(sin(omega), e2)),
                Float(c * signedPow(sin(eta), e1))
            )
        }

        func geometry(material: SCNMaterial) -> SCNGeometry {
            let rings = 96
            let segments = 192
            var vertices: [SIMD3<Float>] = []
            vertices.reserveCapacity((rings + 1) * (segments + 1))
            for i in 0...rings {
                let eta = -CGFloat.pi / 2 + CGFloat.pi * CGFloat(i) / CGFloat(rings)
                for j in 0...segments {
                    let omega = -CGFloat.pi + 2 * CGFloat.pi * CGFloat(j) / CGFloat(segments)
                    vertices.append(point(eta: eta, omega: omega))
                }
            }
            var indices: [UInt32] = []
            var normals = [SIMD3<Float>](repeating: .zero, count: vertices.count)
            let row = segments + 1
            for i in 0..<rings {
                for j in 0..<segments {
                    let p0 = UInt32(i * row + j)
                    let p1 = p0 + 1
                    let p2 = p0 + UInt32(row)
                    let p3 = p2 + 1
                    for var triangle in [[p0, p2, p1], [p1, p2, p3]] {
                        let v0 = vertices[Int(triangle[0])]
                        let v1 = vertices[Int(triangle[1])]
                        let v2 = vertices[Int(triangle[2])]
                        var n = simd_cross(v1 - v0, v2 - v0)
                        guard simd_length(n) > 1e-9 else { continue }
                        // Counter-clockwise from outside (the shape is convex
                        // about its centre), so back-face culling keeps the
                        // near side.
                        if simd_dot(n, v0 + v1 + v2) < 0 {
                            triangle.swapAt(1, 2)
                            n = -n
                        }
                        indices.append(contentsOf: triangle)
                        for index in triangle { normals[Int(index)] += n }
                    }
                }
            }
            // The seam column (omega = ±π) shares positions: average across it.
            for i in 0...rings {
                let first = i * row
                let last = first + segments
                let shared = normals[first] + normals[last]
                normals[first] = shared
                normals[last] = shared
            }
            // Outward, unit length; the poles (front and back centres) face ±z.
            for index in normals.indices {
                let n = normals[index]
                normals[index] = simd_length(n) > 1e-9
                    ? simd_normalize(n)
                    : SIMD3(0, 0, vertices[index].z >= 0 ? 1 : -1)
                if simd_dot(normals[index], vertices[index]) < 0 { normals[index] = -normals[index] }
            }
            let positions = SCNGeometrySource(vertices: vertices.map { SCNVector3($0) })
            let normalSource = SCNGeometrySource(normals: normals.map { SCNVector3($0) })
            let element = SCNGeometryElement(indices: indices, primitiveType: .triangles)
            let geometry = SCNGeometry(sources: [positions, normalSource], elements: [element])
            geometry.materials = [material]
            return geometry
        }

        /// The outline where the plane at height `y` cuts the case, in x–z,
        /// as a path in x–y (for an SCNShape turned flat). `scale` grows it.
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

        /// How far the front surface stands out at height `y` on the centre line.
        func frontZ(atY y: CGFloat) -> CGFloat {
            radius(atY: y, direction: CGPoint(x: 0, y: 1))
        }

        /// The implicit form: below 1 inside, above outside.
        private func inside(_ x: CGFloat, _ y: CGFloat, _ z: CGFloat) -> CGFloat {
            let front = pow(abs(x / a), 2 / e2) + pow(abs(y / b), 2 / e2)
            return pow(front, e2 / e1) + pow(abs(z / c), 2 / e1)
        }

        /// Distance from the axis to the surface at height `y`, heading
        /// `direction` (x, z) in the horizontal plane. Bisection.
        private func radius(atY y: CGFloat, direction: CGPoint) -> CGFloat {
            var low: CGFloat = 0
            var high = max(a, c) * 1.5
            for _ in 0..<48 {
                let mid = (low + high) / 2
                if inside(mid * direction.x, y, mid * direction.y) < 1 { low = mid } else { high = mid }
            }
            return low
        }
    }

    private static func smoothSphere(radius: CGFloat, material: SCNMaterial) -> SCNSphere {
        let sphere = SCNSphere(radius: radius)
        sphere.segmentCount = 96
        sphere.materials = [material]
        return sphere
    }

    /// A soft elliptical contact shadow on the ground.
    private static func makeShadow(width: CGFloat, depth: CGFloat, opacity: CGFloat) -> SCNNode {
        let plane = SCNPlane(width: width, height: depth)
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = radialShadowImage()
        material.transparencyMode = .aOne
        material.writesToDepthBuffer = false
        material.isDoubleSided = false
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
                CGColor(gray: 0, alpha: 0.8),
                CGColor(gray: 0, alpha: 0.35),
                CGColor(gray: 0, alpha: 0),
            ] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceGray(), colors: colors, locations: [0, 0.45, 1]) {
                let centre = CGPoint(x: CGFloat(size) / 2, y: CGFloat(size) / 2)
                context.drawRadialGradient(gradient, startCenter: centre, startRadius: 0, endCenter: centre, endRadius: CGFloat(size) / 2, options: [])
            }
        }
        image.unlockFocus()
        return image
    }()

    private static func radialShadowImage() -> NSImage { shadowImage }

    /// A procedural studio: a big soft box overhead, a strip light to each
    /// side and a dim floor, as an equirectangular image for image-based
    /// lighting. It never shows; the background stays clear.
    private static func studioEnvironment() -> NSImage {
        let width = 512
        let height = 256
        let image = NSImage(size: NSSize(width: width, height: height))
        image.lockFocus()
        if let context = NSGraphicsContext.current?.cgContext {
            let space = CGColorSpaceCreateDeviceRGB()
            // Base: brighter sky fading to a dark floor.
            let base = [
                CGColor(red: 0.80, green: 0.81, blue: 0.84, alpha: 1),
                CGColor(red: 0.58, green: 0.59, blue: 0.62, alpha: 1),
                CGColor(red: 0.16, green: 0.16, blue: 0.18, alpha: 1),
            ] as CFArray
            if let gradient = CGGradient(colorsSpace: space, colors: base, locations: [0, 0.5, 1]) {
                context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: CGFloat(height)), end: CGPoint(x: 0, y: 0), options: [])
            }
            // Soft boxes: overhead, front-left, and a rim strip behind.
            func softBox(_ rect: CGRect, intensity: CGFloat) {
                let colors = [
                    CGColor(red: 1, green: 1, blue: 1, alpha: intensity),
                    CGColor(red: 1, green: 1, blue: 1, alpha: 0),
                ] as CFArray
                guard let gradient = CGGradient(colorsSpace: space, colors: colors, locations: [0, 1]) else { return }
                let centre = CGPoint(x: rect.midX, y: rect.midY)
                context.saveGState()
                context.translateBy(x: centre.x, y: centre.y)
                context.scaleBy(x: rect.width / rect.height, y: 1)
                context.drawRadialGradient(gradient, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: rect.height / 2, options: [])
                context.restoreGState()
            }
            softBox(CGRect(x: 150, y: 196, width: 212, height: 70), intensity: 1)
            softBox(CGRect(x: 300, y: 120, width: 90, height: 80), intensity: 0.85)
            softBox(CGRect(x: 120, y: 130, width: 70, height: 70), intensity: 0.6)
            softBox(CGRect(x: 0, y: 140, width: 60, height: 90), intensity: 0.55)
            softBox(CGRect(x: 452, y: 140, width: 60, height: 90), intensity: 0.55)
        }
        image.unlockFocus()
        return image
    }
}

/// Physically based materials: glossy white plastic, matte silicone, black mesh.
@MainActor
private enum Materials {
    static let gloss: SCNMaterial = {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = NSColor(white: 0.95, alpha: 1)
        m.roughness.contents = 0.3
        m.metalness.contents = 0.0
        m.clearCoat.contents = 0.85
        m.clearCoatRoughness.contents = 0.06
        return m
    }()

    static let silicone: SCNMaterial = {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = NSColor(white: 0.86, alpha: 1)
        m.roughness.contents = 0.62
        m.metalness.contents = 0.0
        return m
    }()

    static let mesh: SCNMaterial = {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = NSColor(white: 0.32, alpha: 1)
        m.roughness.contents = 0.75
        m.metalness.contents = 0.2
        return m
    }()

    static let seam: SCNMaterial = {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = NSColor(white: 0.55, alpha: 1)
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
