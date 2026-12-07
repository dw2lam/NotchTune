import SceneKit
import simd

/// Meshes a smooth solid given as a signed distance function (negative
/// inside): Surface Nets on a regular grid, each vertex pulled onto the
/// surface, with normals from the field's gradient. Lets organic shapes
/// (an AirPod's head flowing into its stem) be described as blended
/// primitives and still come out as one seamless, smoothly shaded mesh.
enum SurfaceNets {
    struct Mesh: Sendable {
        var vertices: [SIMD3<Float>] = []
        var normals: [SIMD3<Float>] = []
        /// Per vertex, 0 to 1: how far toward the dark colour (vents, the
        /// microphone). Interpolated across faces, so the edges stay soft.
        var shades: [Float] = []
        var indices: [UInt32] = []

        /// The material's diffuse is multiplied by white where the shade is
        /// 0 and by `dark` where it's 1.
        @MainActor
        func geometry(material: SCNMaterial, dark: SIMD3<Float> = SIMD3(repeating: 0.18)) -> SCNGeometry {
            var sources = [
                SCNGeometrySource(vertices: vertices.map { SCNVector3($0) }),
                SCNGeometrySource(normals: normals.map { SCNVector3($0) }),
            ]
            if shades.count == vertices.count {
                let colors = shades.map { SIMD3<Float>(repeating: 1) + (dark - SIMD3<Float>(repeating: 1)) * $0 }
                let data = colors.withUnsafeBufferPointer { buffer in
                    Data(bytes: buffer.baseAddress!, count: buffer.count * MemoryLayout<SIMD3<Float>>.stride)
                }
                sources.append(SCNGeometrySource(
                    data: data, semantic: .color, vectorCount: colors.count, usesFloatComponents: true,
                    componentsPerVector: 3, bytesPerComponent: MemoryLayout<Float>.size,
                    dataOffset: 0, dataStride: MemoryLayout<SIMD3<Float>>.stride
                ))
            }
            let geometry = SCNGeometry(sources: sources, elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)])
            geometry.materials = [material]
            return geometry
        }
    }

    /// - Parameters:
    ///   - lower, upper: a box that holds the whole solid with a cell to spare.
    ///   - cell: the grid spacing; detail finer than about two cells is lost.
    ///   - shade: how dark the surface is at a point, 0 to 1.
    static func mesh(
        lower: SIMD3<Float>,
        upper: SIMD3<Float>,
        cell: Float,
        sdf: (SIMD3<Float>) -> Float,
        shade: ((SIMD3<Float>) -> Float)? = nil
    ) -> Mesh {
        let counts = SIMD3<Int>(
            Int(((upper.x - lower.x) / cell).rounded(.up)) + 1,
            Int(((upper.y - lower.y) / cell).rounded(.up)) + 1,
            Int(((upper.z - lower.z) / cell).rounded(.up)) + 1
        )
        let nx = counts.x, ny = counts.y, nz = counts.z
        func point(_ i: Int, _ j: Int, _ k: Int) -> SIMD3<Float> {
            lower + SIMD3(Float(i), Float(j), Float(k)) * cell
        }

        // The field at every grid point.
        var field = [Float](repeating: 0, count: nx * ny * nz)
        for k in 0..<nz {
            for j in 0..<ny {
                for i in 0..<nx {
                    field[i + nx * (j + ny * k)] = sdf(point(i, j, k))
                }
            }
        }
        @inline(__always) func value(_ i: Int, _ j: Int, _ k: Int) -> Float {
            field[i + nx * (j + ny * k)]
        }

        // The gradient from four samples on a tetrahedron (rather than six).
        let h = cell * 0.25
        let k0 = SIMD3<Float>(1, -1, -1), k1 = SIMD3<Float>(-1, -1, 1)
        let k2 = SIMD3<Float>(-1, 1, -1), k3 = SIMD3<Float>(1, 1, 1)
        func gradient(_ p: SIMD3<Float>) -> SIMD3<Float> {
            let g = k0 * sdf(p + k0 * h) + k1 * sdf(p + k1 * h) + k2 * sdf(p + k2 * h) + k3 * sdf(p + k3 * h)
            let length = simd_length(g)
            return length < 1e-9 ? SIMD3(0, 1, 0) : g / length
        }

        // One vertex per cell the surface passes through: the mean of where
        // it crosses the cell's edges, then pulled onto the surface.
        var mesh = Mesh()
        let cx = nx - 1, cy = ny - 1, cz = nz - 1
        var cellVertex = [Int32](repeating: -1, count: cx * cy * cz)
        let corners: [SIMD3<Int>] = [
            SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(1, 1, 0),
            SIMD3(0, 0, 1), SIMD3(1, 0, 1), SIMD3(0, 1, 1), SIMD3(1, 1, 1),
        ]
        let edges: [(Int, Int)] = [
            (0, 1), (2, 3), (4, 5), (6, 7),
            (0, 2), (1, 3), (4, 6), (5, 7),
            (0, 4), (1, 5), (2, 6), (3, 7),
        ]
        var values = [Float](repeating: 0, count: 8)
        for k in 0..<cz {
            for j in 0..<cy {
                for i in 0..<cx {
                    var inside = 0
                    for (index, c) in corners.enumerated() {
                        let v = value(i + c.x, j + c.y, k + c.z)
                        values[index] = v
                        if v < 0 { inside += 1 }
                    }
                    guard inside > 0, inside < 8 else { continue }
                    var sum = SIMD3<Float>.zero
                    var crossings: Float = 0
                    for (a, b) in edges {
                        let va = values[a], vb = values[b]
                        guard (va < 0) != (vb < 0) else { continue }
                        let t = va / (va - vb)
                        let pa = SIMD3<Float>(corners[a]), pb = SIMD3<Float>(corners[b])
                        sum += pa + (pb - pa) * t
                        crossings += 1
                    }
                    var p = point(i, j, k) + (sum / crossings) * cell
                    var normal = gradient(p)
                    for _ in 0..<2 {
                        p -= sdf(p) * normal
                        normal = gradient(p)
                    }
                    cellVertex[i + cx * (j + cy * k)] = Int32(mesh.vertices.count)
                    mesh.vertices.append(p)
                    mesh.normals.append(normal)
                }
            }
        }

        // One quad per grid edge the surface crosses, joining the four cells
        // round that edge, wound to face out.
        func cellIndex(_ i: Int, _ j: Int, _ k: Int) -> Int32 {
            cellVertex[i + cx * (j + cy * k)]
        }
        func emit(_ quad: [Int32], outward: SIMD3<Float>) {
            guard quad.allSatisfy({ $0 >= 0 }) else { return }
            var q = quad.map { UInt32($0) }
            let p = q.map { mesh.vertices[Int($0)] }
            let n = simd_cross(p[2] - p[0], p[3] - p[1])
            if simd_dot(n, outward) < 0 { q.reverse() }
            mesh.indices.append(contentsOf: [q[0], q[1], q[2], q[0], q[2], q[3]])
        }
        for k in 0..<nz {
            for j in 0..<ny {
                for i in 0..<nx {
                    let v0 = value(i, j, k)
                    // Along x.
                    if i + 1 < nx, j >= 1, k >= 1, j < cy, k < cz {
                        let v1 = value(i + 1, j, k)
                        if (v0 < 0) != (v1 < 0) {
                            emit([cellIndex(i, j - 1, k - 1), cellIndex(i, j, k - 1), cellIndex(i, j, k), cellIndex(i, j - 1, k)],
                                 outward: SIMD3(v0 < 0 ? 1 : -1, 0, 0))
                        }
                    }
                    // Along y.
                    if j + 1 < ny, i >= 1, k >= 1, i < cx, k < cz {
                        let v1 = value(i, j + 1, k)
                        if (v0 < 0) != (v1 < 0) {
                            emit([cellIndex(i - 1, j, k - 1), cellIndex(i, j, k - 1), cellIndex(i, j, k), cellIndex(i - 1, j, k)],
                                 outward: SIMD3(0, v0 < 0 ? 1 : -1, 0))
                        }
                    }
                    // Along z.
                    if k + 1 < nz, i >= 1, j >= 1, i < cx, j < cy {
                        let v1 = value(i, j, k + 1)
                        if (v0 < 0) != (v1 < 0) {
                            emit([cellIndex(i - 1, j - 1, k), cellIndex(i, j - 1, k), cellIndex(i, j, k), cellIndex(i - 1, j, k)],
                                 outward: SIMD3(0, 0, v0 < 0 ? 1 : -1))
                        }
                    }
                }
            }
        }
        if let shade {
            mesh.shades = mesh.vertices.map { min(max(shade($0), 0), 1) }
        }
        return mesh
    }
}

/// Distance-field building blocks (after Inigo Quilez's formulas).
enum SDF {
    /// 0 below `edge0`, 1 above `edge1`, smooth between.
    static func smoothstep(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
        let t = min(max((x - edge0) / (edge1 - edge0), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// Smooth minimum: a union whose seam is a fillet about `k` wide.
    static func smoothUnion(_ a: Float, _ b: Float, _ k: Float) -> Float {
        let h = max(k - abs(a - b), 0) / k
        return min(a, b) - h * h * k * 0.25
    }

    /// Smooth maximum: an intersection with a rounded edge.
    static func smoothIntersection(_ a: Float, _ b: Float, _ k: Float) -> Float {
        -smoothUnion(-a, -b, k)
    }

    /// An ellipsoid (a close bound, exact on the axes).
    static func ellipsoid(_ p: SIMD3<Float>, radii r: SIMD3<Float>) -> Float {
        let k0 = simd_length(p / r)
        let k1 = simd_length(p / (r * r))
        return k1 < 1e-9 ? -min(r.x, r.y, r.z) : k0 * (k0 - 1) / k1
    }

    /// A capsule from `a` to `b` whose radius runs from `ra` to `rb`, with an
    /// oval cross-section: `squash` scales the radius along `side`.
    static func taperedCapsule(
        _ p: SIMD3<Float>, from a: SIMD3<Float>, to b: SIMD3<Float>,
        radius ra: Float, _ rb: Float, side: SIMD3<Float>, squash: Float
    ) -> Float {
        let ab = b - a
        let length = simd_length(ab)
        let axis = ab / length
        let t = min(max(simd_dot(p - a, axis) / length, 0), 1)
        let offset = p - (a + ab * t)
        let s = simd_dot(offset, side)
        let flattened = offset - side * s + side * (s / squash)
        return simd_length(flattened) - (ra + (rb - ra) * t)
    }

    /// A cone from a sphere of radius `r1` at `a` to one of `r2` at `b`,
    /// blended along their tangents.
    static func roundCone(_ p: SIMD3<Float>, _ a: SIMD3<Float>, _ b: SIMD3<Float>, _ r1: Float, _ r2: Float) -> Float {
        let ba = b - a
        let l2 = simd_dot(ba, ba)
        let rr = r1 - r2
        let a2 = l2 - rr * rr
        let il2 = 1 / l2
        let pa = p - a
        let y = simd_dot(pa, ba)
        let z = y - l2
        let xv = pa * l2 - ba * y
        let x2 = simd_dot(xv, xv)
        let y2 = y * y * l2
        let z2 = z * z * l2
        let k = (rr < 0 ? -1 : 1) * rr * rr * x2
        if (z < 0 ? -1 : 1) * a2 * z2 > k { return (x2 + z2).squareRoot() * il2 - r2 }
        if (y < 0 ? -1 : 1) * a2 * y2 < k { return (x2 + y2).squareRoot() * il2 - r1 }
        return ((x2 * a2 * il2).squareRoot() + y * rr) * il2 - r1
    }
}
