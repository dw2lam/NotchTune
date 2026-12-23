import SwiftUI

/// The notch's surface as it's drawn now, from the middle of the cutout: a
/// pill with a name on one side reaches further on that side.
struct NotchOutline: Equatable, Sendable {
    var left: CGFloat
    var right: CGFloat
    var height: CGFloat
    var radius: CGFloat
    var isOpen = false
    /// See-through: nothing black can be joined to it.
    var isGlass = false
}

/// What hangs from the notch, joined to it by soft inner corners, or just
/// below it when the notch is glass.
struct NotchDropShape: Shape {
    enum Join: Hashable {
        /// Drawn with the notch's own outline behind it, whose corners give
        /// way where the two are about as wide.
        case closed
        /// Under the open notch, from its lower edge.
        case open
        case floating
    }

    var join: Join
    /// The closed notch's; zero height with nothing to hang from.
    var outline: NotchOutline
    /// Half of its width, a side each.
    var left: CGFloat
    var right: CGFloat
    /// How far it hangs.
    var drop: CGFloat
    var ear: CGFloat = 0

    /// Between the open glass notch and what floats below it.
    static let gap: CGFloat = 8

    var animatableData: DropVector {
        get { DropVector([outline.left, outline.right, outline.height, outline.radius, left, right, drop, ear].map(Double.init)) }
        set {
            let v = newValue.values
            (outline.left, outline.right, outline.height, outline.radius) = (CGFloat(v[0]), CGFloat(v[1]), CGFloat(v[2]), CGFloat(v[3]))
            (left, right, drop, ear) = (CGFloat(v[4]), CGFloat(v[5]), CGFloat(v[6]), CGFloat(v[7]))
        }
    }

    /// `rect`'s top middle is the middle of the cutout, or of the open
    /// notch's lower edge.
    func path(in rect: CGRect) -> Path {
        guard drop > 0.5, left + right > 1 else { return Path() }
        let path = switch join {
        case .closed: joinedPath(height: outline.height)
        case .open: joinedPath(height: 0)
        case .floating: floatingPath
        }
        return path.offsetBy(dx: rect.midX, dy: rect.minY)
    }

    private var floatingPath: Path {
        let top = min(Self.gap, drop / 2), height = drop - top
        let radius = min(24, height / 2, (left + right) / 2)
        return Path(roundedRect: CGRect(x: -left, y: top, width: left + right, height: height), cornerRadius: radius, style: .circular)
    }

    /// Where the notch goes on beyond the drop: its lower corner, and the
    /// inner one the two meet in.
    private func corners(from edge: CGFloat, to reach: CGFloat, height: CGFloat) -> (inner: CGFloat, outer: CGFloat)? {
        let beyond = reach - edge
        guard beyond > 0.5 else { return nil }
        let inner = min(16, drop * 0.45), outer = min(outline.radius, height / 2)
        let fits = min(1, beyond / max(1, inner + outer))
        return (inner * fits, outer * fits)
    }

    private func joinedPath(height: CGFloat) -> Path {
        let bottom = height + drop, radius = min(21, drop / 2 + 2, bottom / 2, (left + right) / 2)
        let ear = min(ear, max(0, bottom - radius))
        // The open notch covers whatever is above its edge.
        let isOpen = join == .open, reach = isOpen ? CGFloat.infinity : 0
        let onRight = corners(from: right, to: max(reach, outline.right), height: height)
        let onLeft = corners(from: left, to: max(reach, outline.left), height: height)
        let top: CGFloat = isOpen ? -1 : 0
        return Path { p in
            if let onRight, isOpen {
                p.move(to: CGPoint(x: right + onRight.inner, y: top))
                p.addLine(to: CGPoint(x: right + onRight.inner, y: 0))
            } else {
                let edge = onRight == nil ? right : outline.right
                p.move(to: CGPoint(x: edge + ear, y: 0))
                p.addQuadCurve(to: CGPoint(x: edge, y: ear), control: CGPoint(x: edge, y: 0))
                if let onRight {
                    p.addLine(to: CGPoint(x: edge, y: height - onRight.outer))
                    p.addArc(tangent1End: CGPoint(x: edge, y: height), tangent2End: CGPoint(x: right, y: height), radius: onRight.outer)
                    p.addLine(to: CGPoint(x: right + onRight.inner, y: height))
                }
            }
            if let onRight {
                p.addArc(tangent1End: CGPoint(x: right, y: height), tangent2End: CGPoint(x: right, y: bottom), radius: onRight.inner)
            }
            p.addLine(to: CGPoint(x: right, y: bottom - radius))
            p.addArc(tangent1End: CGPoint(x: right, y: bottom), tangent2End: CGPoint(x: -left, y: bottom), radius: radius)
            p.addLine(to: CGPoint(x: -left + radius, y: bottom))
            p.addArc(tangent1End: CGPoint(x: -left, y: bottom), tangent2End: CGPoint(x: -left, y: 0), radius: radius)
            if let onLeft {
                p.addLine(to: CGPoint(x: -left, y: height + onLeft.inner))
                p.addArc(
                    tangent1End: CGPoint(x: -left, y: height), tangent2End: CGPoint(x: -left - onLeft.inner - 1, y: height),
                    radius: onLeft.inner
                )
            }
            if let onLeft, isOpen {
                p.addLine(to: CGPoint(x: -left - onLeft.inner, y: top))
            } else {
                let edge = onLeft == nil ? -left : -outline.left
                if let onLeft {
                    p.addLine(to: CGPoint(x: edge + onLeft.outer, y: height))
                    p.addArc(tangent1End: CGPoint(x: edge, y: height), tangent2End: CGPoint(x: edge, y: 0), radius: onLeft.outer)
                }
                p.addLine(to: CGPoint(x: edge, y: ear))
                p.addQuadCurve(to: CGPoint(x: edge - ear, y: 0), control: CGPoint(x: edge, y: 0))
            }
            p.closeSubpath()
        }
    }
}

/// Eight numbers that move together.
struct DropVector: VectorArithmetic {
    var values: SIMD8<Double>

    init(_ values: [Double]) { self.values = SIMD8(values) }
    private init(_ values: SIMD8<Double>) { self.values = values }

    static let zero = DropVector(SIMD8<Double>.zero)
    static func + (a: Self, b: Self) -> Self { Self(a.values + b.values) }
    static func - (a: Self, b: Self) -> Self { Self(a.values - b.values) }
    mutating func scale(by factor: Double) { values *= factor }
    var magnitudeSquared: Double { (values * values).sum() }
}
