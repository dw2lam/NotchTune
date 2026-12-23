import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Observation

/// The styles' pictures. DotStudio draws one when a tile first comes into
/// view; what it sent is kept small (a few dozen KB each) while connected,
/// and what's drawn from that goes when the tab does.
@MainActor
final class DotStudioStills {
    /// One style's picture, so one landing redraws only its own tile.
    @MainActor
    @Observable
    final class Still {
        fileprivate(set) var tile: CGImage?
        fileprivate(set) var large: CGImage?
        /// Its colours, run together.
        fileprivate(set) var glow: CGImage?
        @ObservationIgnored fileprivate var stamp: String?
        @ObservationIgnored fileprivate var jpeg: Data?
        @ObservationIgnored fileprivate var isAsked = false
        /// What its stamp was when it was asked for.
        @ObservationIgnored fileprivate var asked: String?
    }

    /// Asks DotStudio for these.
    var request: (([UUID]) -> Void)?

    private var stills: [UUID: Still] = [:]
    private var stamps: [UUID: String] = [:]
    private var wanted: [UUID] = []
    private var viewers = 0

    func still(_ id: UUID) -> Still {
        if let still = stills[id] { return still }
        let still = Still()
        stills[id] = still
        return still
    }

    /// A view shows this style. Everything asked for together goes in one
    /// message.
    func show(_ id: UUID) {
        let still = still(id)
        if still.tile == nil, let jpeg = still.jpeg { draw(jpeg, into: still) }
        guard !still.isAsked, still.jpeg == nil || still.stamp != stamps[id] else { return }
        still.isAsked = true
        still.asked = stamps[id]
        wanted.append(id)
        guard wanted.count == 1 else { return }
        Task { [weak self] in
            guard let self, !wanted.isEmpty else { return }
            let ids = wanted
            wanted = []
            request?(ids)
        }
    }

    /// The styles there are now: pictures that changed are asked for again,
    /// and those of styles that are gone go too.
    func keep(_ styles: [DotStudioState.Style]) {
        stamps = Dictionary(styles.map { ($0.id, $0.stamp) }, uniquingKeysWith: { first, _ in first })
        for id in stills.keys where stamps[id] == nil { stills[id] = nil }
        for (id, still) in stills where still.tile != nil && still.stamp != stamps[id] { show(id) }
    }

    func arrived(_ id: UUID, stamp: String, jpeg: Data?) {
        guard let still = stills[id] else { return }
        still.isAsked = false
        // Even with no picture: asking again wouldn't change it.
        still.stamp = stamp
        still.jpeg = jpeg ?? still.jpeg ?? Data()
        if let jpeg { draw(jpeg, into: still) }
        // The style changed while its picture was on the way.
        if let now = stamps[id], now != still.asked, now != stamp { show(id) }
    }

    /// The tab came up somewhere, or went. Going can come after coming, when
    /// one view takes another's place.
    func beginShowing() { viewers += 1 }

    func endShowing() {
        viewers -= 1
        if viewers <= 0 { putAway() }
    }

    /// The tab is gone from the screen: only what DotStudio sent stays.
    func putAway() {
        for still in stills.values {
            still.tile = nil
            still.large = nil
            still.glow = nil
        }
    }

    func forget() {
        stills = [:]
        stamps = [:]
        wanted = []
    }

    private func draw(_ jpeg: Data, into still: Still) {
        guard !jpeg.isEmpty else { return }
        Task { [weak still] in
            let images = await Task.detached(priority: .userInitiated) {
                (Self.image(jpeg, widest: 240), Self.image(jpeg, widest: 448), Self.glow(jpeg))
            }.value
            still?.tile = images.0
            still?.large = images.1
            still?.glow = images.2
        }
    }

    /// Small, since there's no detail left in it; made once, so nothing is
    /// blurred while it's on screen.
    nonisolated static func glow(_ jpeg: Data) -> CGImage? {
        guard let small = image(jpeg, widest: 64) else { return nil }
        let colors = CIImage(cgImage: small)
        let blurred = colors.clampedToExtent().applyingGaussianBlur(sigma: 11).cropped(to: colors.extent)
        return CIContext(options: [.cacheIntermediates: false]).createCGImage(blurred, from: colors.extent)
    }

    nonisolated static func image(_ jpeg: Data, widest: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: widest,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    }
}
