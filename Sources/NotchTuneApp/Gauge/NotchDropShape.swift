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

/// A popup's surface. Closed, it's the notch itself that grows; under the
/// open one it hangs from its edge by soft inner corners, or just below it
/// when that's glass.
struct NotchDropShape: Shape {
    enum Join: Hashable {
        /// The closed notch, or the bare cutout, growing.
        case closed
        /// Under the open notch, from its lower edge.
        case open
        case floating
    }

    var join: Join
    /// What it reaches to each side of the middle.
    var left: CGFloat
    var right: CGFloat
    /// The closed notch's own height; 0 under the open one.
    var height: CGFloat = 0
    /// Its corners, at rest.
    var radius: CGFloat = 0
    /// How far it comes down from there.
    var drop: CGFloat
    var ear: CGFloat = 0

    /// Between the open glass notch and what floats below it.
    static let gap: CGFloat = 8

    var animatableData: DropVector {
        get { DropVector([left, right, height, radius, drop, ear, 0, 0].map(Double.init)) }
        set {
            let v = newValue.values
            (left, right, height) = (CGFloat(v[0]), CGFloat(v[1]), CGFloat(v[2]))
            (radius, drop, ear) = (CGFloat(v[3]), CGFloat(v[4]), CGFloat(v[5]))
        }
    }

    /// `rect`'s top middle is the middle of the cutout, or of the open
    /// notch's lower edge.
    func path(in rect: CGRect) -> Path {
        guard drop > 0.5, left + right > 1 else { return Path() }
        let path = switch join {
        case .closed: grownPath
        case .open: hangingPath
        case .floating: floatingPath
        }
        return path.offsetBy(dx: rect.midX, dy: rect.minY)
    }

    /// The notch's own outline, only larger: its corners soften as it grows.
    private var grownPath: Path {
        let bottom = height + drop, soft = radius + (max(radius, 20) - radius) * min(1, drop / 24)
        let corner = min(soft, bottom / 2, (left + right) / 2)
        return GrowingNotchShape.surfacePath(
            x: -left, width: left + right, height: bottom, bottomRadius: corner, earRadius: min(ear, max(0, bottom - corner))
        )
    }

    private var floatingPath: Path {
        let top = min(Self.gap, drop / 2), height = drop - top
        let radius = min(22, height / 2, (left + right) / 2)
        return Path(roundedRect: CGRect(x: -left, y: top, width: left + right, height: height), cornerRadius: radius, style: .circular)
    }

    private var hangingPath: Path {
        let radius = min(20, drop / 2, (left + right) / 2), inner = min(14, drop * 0.4)
        return Path { p in
            // The open notch covers what's above its edge.
            p.move(to: CGPoint(x: right + inner, y: -1))
            p.addLine(to: CGPoint(x: right + inner, y: 0))
            p.addArc(tangent1End: CGPoint(x: right, y: 0), tangent2End: CGPoint(x: right, y: drop), radius: inner)
            p.addArc(tangent1End: CGPoint(x: right, y: drop), tangent2End: CGPoint(x: -left, y: drop), radius: radius)
            p.addArc(tangent1End: CGPoint(x: -left, y: drop), tangent2End: CGPoint(x: -left, y: 0), radius: radius)
            p.addLine(to: CGPoint(x: -left, y: inner))
            p.addArc(tangent1End: CGPoint(x: -left, y: 0), tangent2End: CGPoint(x: -left - inner - 1, y: 0), radius: inner)
            p.addLine(to: CGPoint(x: -left - inner, y: -1))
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
