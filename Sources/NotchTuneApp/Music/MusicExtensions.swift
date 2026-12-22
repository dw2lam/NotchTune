import Foundation
import AppKit

// MARK: - NSImage

extension NSImage {
    func musicIsEmpty() -> Bool {
        // ScriptingBridge may return NSAppleEventDescriptor typed as NSImage; guard at runtime
        guard self.isKind(of: NSImage.self) else { return true }
        // Redrawn small in a known layout: a cover can be greyscale, and its
        // size in points isn't its size in pixels.
        guard let cgImage = self.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let context = cgImage.musicDrawn(maxSide: 256),
              let data = context.data else { return true }
        let pixels = UnsafeRawBufferPointer(start: data, count: context.bytesPerRow * context.height)
        for y in 0..<context.height {
            for x in 0..<context.width {
                let index = y * context.bytesPerRow + x * 4
                if pixels[index] != 0 || pixels[index + 1] != 0 || pixels[index + 2] != 0 { return false }
            }
        }
        return true
    }

    /// The cover at most `maxSide` pixels a side; itself when it already is.
    func musicScaled(toFit maxSide: Int) -> NSImage {
        guard let cgImage = cgImage(forProposedRect: nil, context: nil, hints: nil),
              max(cgImage.width, cgImage.height) > maxSide,
              let small = cgImage.musicDrawn(maxSide: maxSide)?.makeImage() else { return self }
        return NSImage(cgImage: small, size: NSSize(width: small.width, height: small.height))
    }

    var musicAverageColor: NSColor? {
        guard isValid else { return nil }
        var imageRect = CGRect(x: 0, y: 0, width: size.width, height: size.height)
        guard let cgImageRef = cgImage(forProposedRect: &imageRect, context: nil, hints: nil) else { return nil }
        let inputImage = CIImage(cgImage: cgImageRef)
        let extentVector = CIVector(x: inputImage.extent.origin.x, y: inputImage.extent.origin.y,
                                    z: inputImage.extent.size.width, w: inputImage.extent.size.height)
        guard let filter = CIFilter(name: "CIAreaAverage", parameters: [kCIInputImageKey: inputImage, kCIInputExtentKey: extentVector]),
              let outputImage = filter.outputImage else { return nil }
        var bitmap = [UInt8](repeating: 0, count: 4)
        let context = CIContext(options: [.workingColorSpace: kCFNull!])
        context.render(outputImage, toBitmap: &bitmap, rowBytes: 4,
                       bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
        return NSColor(red: CGFloat(bitmap[0]) / 255, green: CGFloat(bitmap[1]) / 255,
                       blue: CGFloat(bitmap[2]) / 255, alpha: CGFloat(bitmap[3]) / 255)
    }
}

// MARK: - CGImage

extension CGImage {
    /// The picture drawn into 8-bit RGBA, no side longer than `maxSide` pixels.
    func musicDrawn(maxSide: Int) -> CGContext? {
        let scale = min(1, CGFloat(maxSide) / CGFloat(max(width, height, 1)))
        let size = CGSize(width: max(1, (CGFloat(width) * scale).rounded()), height: max(1, (CGFloat(height) * scale).rounded()))
        guard let context = CGContext(
            data: nil,
            width: Int(size.width),
            height: Int(size.height),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        context.draw(self, in: CGRect(origin: .zero, size: size))
        return context
    }
}

// MARK: - NSError

extension NSError {
    static func musicCheckOSStatus(_ closure: () -> OSStatus) throws {
        guard let error = NSError(musicOsstatus: closure()) else { return }
        throw error
    }

    convenience init?(musicOsstatus osstatus: OSStatus) {
        guard osstatus != 0 else { return nil }
        self.init(domain: NSOSStatusErrorDomain, code: Int(osstatus), userInfo: nil)
    }
}

// MARK: - DateComponentsFormatter

extension DateComponentsFormatter {
    static let musicPlaybackTimeWithHours: DateComponentsFormatter = {
        let f = DateComponentsFormatter()
        f.allowedUnits = [.hour, .minute, .second]
        f.unitsStyle = .positional
        f.zeroFormattingBehavior = .pad
        return f
    }()

    static let musicPlaybackTime: DateComponentsFormatter = {
        let f = DateComponentsFormatter()
        f.allowedUnits = [.minute, .second]
        f.unitsStyle = .positional
        f.zeroFormattingBehavior = .pad
        return f
    }()
}

// MARK: - Comparable

extension Comparable {
    func musicClamped(to range: ClosedRange<Self>) -> Self {
        min(range.upperBound, max(range.lowerBound, self))
    }
}

// MARK: - BinaryFloatingPoint

extension BinaryFloatingPoint {
    func musicMap(from source: ClosedRange<Self>, to target: ClosedRange<Self>) -> Self {
        guard source.upperBound != source.lowerBound else { return target.lowerBound }
        let ratio = (self - source.lowerBound) / (source.upperBound - source.lowerBound)
        return target.lowerBound + ratio * (target.upperBound - target.lowerBound)
    }
}
