import AppKit
import SwiftUI
import Testing
@testable import NotchTuneApp

/// The level as it's drawn, under a hand: what's under the pointer is what
/// it moves.
@MainActor
struct LevelPopupTests {
    private func row(_ look: NotchLevelLook, _ level: Double) -> some View {
        NotchLevelRow(reading: .init(kind: .volume, level: level)).environment(\.levelLook, look).background(.black)
    }

    /// The brightest column of the meter: the dial's needle, or the bar's end.
    private func needle(_ look: NotchLevelLook, _ level: Double) throws -> CGFloat {
        let renderer = ImageRenderer(content: row(look, level))
        renderer.scale = 2
        let image = try #require(renderer.cgImage), bitmap = NSBitmapImageRep(cgImage: image)
        func light(_ x: Int, _ y: Int) -> CGFloat { bitmap.colorAt(x: x, y: y)?.brightnessComponent ?? 0 }
        let columns = Int(NotchLevelRow.meter.lowerBound * 2)..<Int(NotchLevelRow.meter.upperBound * 2)
        if look == .dial {
            // Only the needle reaches this far from the middle.
            let y = Int(NotchLevelRow.height) - 20
            let lit = columns.filter { light($0, y) > 0.8 }
            return CGFloat(try #require(lit.first) + lit[lit.count - 1] + 1) / 4
        }
        return CGFloat(try #require(columns.last { light($0, Int(NotchLevelRow.height)) > 0.6 }) + 1) / 2
    }

    @Test
    func theRowIsDrawnWhereTheHandExpectsIt() throws {
        #expect(abs(try needle(.dial, 0.4) - 130) < 1, "the needle is in the middle of the meter")
        for level in [0.25, 0.6, 1] {
            // The bead's middle, half a bead in from its end.
            let bead = try needle(.bar, level) - 9.6
            #expect(abs(try #require(LevelTrack(look: .bar).clicking(0, at: bead)) - level) < 0.02, "\(level)")
        }
    }
}
