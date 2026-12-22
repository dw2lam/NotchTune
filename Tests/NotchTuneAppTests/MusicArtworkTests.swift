import AppKit
import SwiftUI
import Testing
@testable import NotchTuneApp

/// Covers come in any pixel layout, resolution and size.
@MainActor
struct MusicArtworkTests {
    private enum Fill { case black, white, whiteRightHalf, whiteBottomHalf }

    private func cover(side: Int, gray: Bool = false, points: CGFloat? = nil, fill: Fill = .white) throws -> NSImage {
        let context = try #require(CGContext(
            data: nil,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: gray ? CGColorSpaceCreateDeviceGray() : CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: (gray ? CGImageAlphaInfo.none : .premultipliedLast).rawValue
        ))
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        if fill != .black {
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            let x = fill == .whiteRightHalf ? side / 2 : 0
            // Up is up here: the bottom half comes last in memory.
            context.fill(CGRect(x: x, y: 0, width: side - x, height: fill == .whiteBottomHalf ? side / 2 : side))
        }
        let image = try #require(context.makeImage())
        return NSImage(cgImage: image, size: NSSize(width: points ?? CGFloat(side), height: points ?? CGFloat(side)))
    }

    @Test
    func onlyAMissingOrBlackCoverIsEmpty() throws {
        #expect(NSImage().musicIsEmpty())
        #expect(try cover(side: 64, fill: .black).musicIsEmpty())
        #expect(try cover(side: 64, gray: true, fill: .black).musicIsEmpty())
        #expect(try !cover(side: 64).musicIsEmpty())
        #expect(try !cover(side: 64, fill: .whiteRightHalf).musicIsEmpty())
    }

    /// One byte a pixel: read as four, the scan ran far past the picture.
    @Test
    func aGreyscaleCoverIsReadInItsOwnLayout() throws {
        #expect(try !cover(side: 64, gray: true, fill: .whiteRightHalf).musicIsEmpty())
    }

    /// A 144 dpi file is half as wide in points as in pixels, a 36 dpi one
    /// twice. Scanned by points, the first only had its top quarter read, so
    /// a cover that is black there never showed.
    @Test
    func aCoverIsReadByItsPixelsNotItsPoints() throws {
        #expect(try !cover(side: 128, points: 64, fill: .whiteBottomHalf).musicIsEmpty())
        #expect(try !cover(side: 64, points: 128, fill: .whiteBottomHalf).musicIsEmpty())
    }
}
