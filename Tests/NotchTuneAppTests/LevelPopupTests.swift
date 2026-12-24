import AppKit
import SwiftUI
import Testing
@testable import NotchTuneApp

/// The level as it's drawn, under a hand: what's under the pointer is what
/// it moves.
@MainActor
struct LevelPopupTests {
    private static let layouts = [PopupLayout.row, .wings(cutout: 200, top: 32)]

    private func row(_ look: NotchLevelLook, _ level: Double, _ layout: PopupLayout) -> some View {
        NotchLevelRow(reading: .init(kind: .volume, level: level), layout: layout).environment(\.levelLook, look).background(.black)
    }

    /// The brightest column of the meter: the dial's needle, or the bar's end.
    private func needle(_ look: NotchLevelLook, _ level: Double, _ layout: PopupLayout) throws -> CGFloat {
        let renderer = ImageRenderer(content: row(look, level, layout))
        renderer.scale = 2
        let image = try #require(renderer.cgImage), bitmap = NSBitmapImageRep(cgImage: image)
        func light(_ x: Int, _ y: Int) -> CGFloat { bitmap.colorAt(x: x, y: y)?.brightnessComponent ?? 0 }
        let meter = NotchLevelRow.meter(in: layout), columns = Int(meter.lowerBound * 2)..<Int(meter.upperBound * 2)
        // In points: the meter's middle, which is 24 tall.
        let middle: CGFloat = if case let .wings(_, top) = layout { top + 14 } else { NotchLevelRow.size(for: .init(kind: .volume, level: level), in: layout).height / 2 }
        if look == .dial {
            // Only the needle reaches this far from the middle.
            let lit = columns.filter { light($0, Int((middle - 10.5) * 2)) > 0.8 }
            return CGFloat(try #require(lit.first) + lit[lit.count - 1] + 1) / 4
        }
        return CGFloat(try #require(columns.last { light($0, Int(middle * 2)) > 0.6 }) + 1) / 2
    }

    @Test
    func theRowIsDrawnWhereTheHandExpectsIt() throws {
        for layout in Self.layouts {
            let meter = NotchLevelRow.meter(in: layout)
            #expect(abs(try needle(.dial, 0.4, layout) - (meter.lowerBound + meter.upperBound) / 2) < 1, "the needle is in the middle of the meter")
            for level in [0.25, 0.6, 1] {
                // The bead's middle, half a bead in from its end.
                let bead = try needle(.bar, level, layout) - 9.6
                #expect(abs(try #require(LevelTrack(look: .bar, meter: meter).clicking(0, at: bead)) - level) < 0.02, "\(level)")
            }
        }
    }
}
