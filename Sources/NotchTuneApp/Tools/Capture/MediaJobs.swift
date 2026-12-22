// Ported from Vorssaint (Services/Media/MediaService.swift, MediaSupport.swift, MediaVideoTargetEncoder.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

enum MediaFailure: Error, Equatable {
    case cancelled
    case unreadable
    case noVideo, noSound, noText
    case tooLarge
    /// The GIF would have too many frames; holds the longest it can be.
    case tooLong(seconds: Int)
    /// The size asked for leaves too little for each second.
    case targetTooSmall
    case failed(String)

    var message: String {
        switch self {
        case .cancelled: "Cancelled"
        case .unreadable: "This file can't be read"
        case .noVideo: "No video in this file"
        case .noSound: "No sound in this file"
        case .noText: "No text found"
        case .tooLarge: "This image is too large"
        case .tooLong(let seconds): "Too long for a GIF. Trim it to \(RecordingClock.label(Double(seconds))) or less"
        case .targetTooSmall: "Too long to fit that size"
        case .failed(let reason): reason
        }
    }
}

/// How a job reports back and hears it was cancelled, from any thread.
struct MediaProgress: Sendable {
    var isCancelled: @Sendable () -> Bool = { false }
    var report: @Sendable (Double) -> Void = { _ in }

    func check() throws {
        if isCancelled() { throw MediaFailure.cancelled }
    }
}

// MARK: - Files

enum MediaFiles {
    /// Makes a file in a private folder on the same disk, then moves it into
    /// place under a free name. A failed or cancelled job leaves nothing,
    /// and nothing is ever replaced.
    static func make(
        from input: URL, in folder: URL?, fileExtension: String, _ work: (URL) async throws -> Void
    ) async throws -> URL {
        let folder = folder ?? input.deletingLastPathComponent()
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let staging = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: folder, create: true)
        defer { try? manager.removeItem(at: staging) }
        let staged = staging.appendingPathComponent("Output").appendingPathExtension(fileExtension)
        try await work(staged)
        for _ in 0..<50 {
            let output = CaptureFiles.freeURL(
                in: folder, name: input.deletingPathExtension().lastPathComponent, fileExtension: fileExtension
            )
            let moved = staged.withUnsafeFileSystemRepresentation { from in
                output.withUnsafeFileSystemRepresentation { to in renamex_np(from!, to!, UInt32(RENAME_EXCL)) }
            }
            if moved == 0 { return output }
            if errno == ENOTSUP {
                // Some network disks can't promise it; `moveItem` refuses to
                // replace a file as well.
                try manager.moveItem(at: staged, to: output)
                return output
            }
            guard errno == EEXIST else { throw MediaFailure.failed("The file couldn't be written") }
        }
        throw MediaFailure.failed("The file couldn't be written")
    }

    static func size(_ url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
    }
}

// MARK: - Images

struct MediaImageOptions: Equatable, Sendable {
    enum Format: String, CaseIterable, Sendable {
        case jpeg, heic, png, pdf

        var title: String { rawValue.uppercased() }
        var fileExtension: String { self == .jpeg ? "jpg" : rawValue }
        var type: UTType {
            switch self {
            case .jpeg: .jpeg
            case .heic: .heic
            case .png: .png
            case .pdf: .pdf
            }
        }
        var hasQuality: Bool { self == .jpeg || self == .heic }
    }

    enum Resize: String, CaseIterable, Sendable { case none, longest, width, height }
    enum Place: String, CaseIterable, Sendable { case topLeft, topRight, center, bottomLeft, bottomRight }

    var format = Format.jpeg
    var quality = 0.75
    var resize = Resize.none
    var side = 1920
    var stripsMetadata = false
    var watermark = ""
    var logo: URL?
    var place = Place.bottomRight
    var opacity = 0.5

    static let qualities = [0.4, 0.6, 0.75, 0.9, 1.0]
    static let sides = [640, 1024, 1280, 1600, 1920, 2560, 3840]
    static let opacities = [0.25, 0.5, 0.75, 1.0]

    func size(for source: CGSize) -> CGSize {
        let factor: CGFloat = switch resize {
        case .none: 1
        case .longest: min(1, CGFloat(side) / max(source.width, source.height, 1))
        // Never larger than it was: that only adds weight.
        case .width: min(1, CGFloat(side) / max(source.width, 1))
        case .height: min(1, CGFloat(side) / max(source.height, 1))
        }
        return CGSize(width: max(1, (source.width * factor).rounded()), height: max(1, (source.height * factor).rounded()))
    }
}

enum MediaImages {
    static let maxSide: CGFloat = 20_000
    static let maxPixels: CGFloat = 8_192 * 8_192

    static func convert(_ input: URL, to folder: URL?, options: MediaImageOptions, progress: MediaProgress) async throws -> URL {
        try await MediaFiles.make(from: input, in: folder, fileExtension: options.format.fileExtension) { output in
            try autoreleasepool {
                try progress.check()
                guard let source = CGImageSourceCreateWithURL(input as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                      let sourceSize = displaySize(properties) else { throw MediaFailure.unreadable }
                let size = options.size(for: sourceSize)
                guard size.width <= maxSide, size.height <= maxSide, size.width * size.height <= maxPixels else { throw MediaFailure.tooLarge }
                // Decoded straight at the size it's needed.
                guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: Int(max(size.width, size.height)),
                ] as CFDictionary) else { throw MediaFailure.unreadable }
                try progress.check()
                progress.report(0.5)
                let finished = try render(image, options: options)
                try progress.check()
                try write(finished, properties: options.stripsMetadata ? [:] : kept(properties), to: output, options: options)
                progress.report(1)
            }
        }
    }

    /// The size it's shown at, after its orientation.
    static func displaySize(_ properties: [CFString: Any]) -> CGSize? {
        guard let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue, width >= 1, height >= 1 else { return nil }
        let turned = (5...8).contains((properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1)
        return turned ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }

    /// What to carry over. Not the orientation or the pixel sizes: the
    /// picture is already turned and scaled.
    static func kept(_ properties: [CFString: Any]) -> [CFString: Any] {
        var result: [CFString: Any] = [:]
        for key in [kCGImagePropertyExifDictionary, kCGImagePropertyGPSDictionary, kCGImagePropertyTIFFDictionary, kCGImagePropertyIPTCDictionary] {
            guard var group = properties[key] as? [CFString: Any] else { continue }
            group[kCGImagePropertyTIFFOrientation] = nil
            group[kCGImagePropertyExifPixelXDimension] = nil
            group[kCGImagePropertyExifPixelYDimension] = nil
            result[key] = group
        }
        for key in [kCGImagePropertyDPIWidth, kCGImagePropertyDPIHeight] { result[key] = properties[key] }
        return result
    }

    static func render(_ image: CGImage, options: MediaImageOptions) throws -> CGImage {
        let text = options.watermark.trimmingCharacters(in: .whitespacesAndNewlines)
        let needsWhite = options.format == .jpeg || options.format == .pdf
        guard !text.isEmpty || options.logo != nil || needsWhite else { return image }
        guard let context = CaptureFiles.context(width: image.width, height: image.height) else { throw MediaFailure.tooLarge }
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        if needsWhite {
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(bounds)
        }
        context.draw(image, in: bounds)
        try watermark(text, logo: options.logo, in: bounds, options: options, context: context)
        guard let result = context.makeImage() else { throw MediaFailure.tooLarge }
        return result
    }

    private static func watermark(_ text: String, logo: URL?, in bounds: CGRect, options: MediaImageOptions, context: CGContext) throws {
        let side = min(bounds.width, bounds.height)
        let margin = max(6, side * 0.035)
        let room = bounds.width - margin * 2
        guard room > 10 else { return }
        var logoImage: CGImage?, logoSize = CGSize.zero
        if let logo {
            guard let image = CaptureFiles.thumbnail(logo, maxPixels: 2048) else {
                throw MediaFailure.failed("The watermark image can't be read")
            }
            let factor = min(side * 0.16 / CGFloat(max(image.width, image.height)), room / CGFloat(image.width))
            logoImage = image
            logoSize = CGSize(width: CGFloat(image.width) * factor, height: CGFloat(image.height) * factor)
        }
        func styled(_ size: CGFloat) -> NSAttributedString {
            let shadow = NSShadow()
            shadow.shadowBlurRadius = size * 0.18
            shadow.shadowOffset = .zero
            shadow.shadowColor = NSColor(white: 0, alpha: 0.5)
            return NSAttributedString(string: text, attributes: [
                .font: NSFont.systemFont(ofSize: size, weight: .semibold), .foregroundColor: NSColor.white, .shadow: shadow,
            ])
        }
        let gap = logoImage != nil && !text.isEmpty ? side * 0.015 : 0
        var words = styled(max(9, side * 0.045))
        let space = room - logoSize.width - gap
        if !text.isEmpty, words.size().width > space { words = styled(max(6, side * 0.045 * space / words.size().width)) }
        let wordSize = text.isEmpty ? .zero : words.size()
        let size = CGSize(width: logoSize.width + gap + wordSize.width, height: max(logoSize.height, wordSize.height))
        let origin = place(size, in: bounds, margin: margin, at: options.place)
        context.saveGState()
        defer { context.restoreGState() }
        context.setAlpha(options.opacity)
        // One layer, so the shadow and the letters fade together.
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        if let logoImage {
            context.draw(logoImage, in: CGRect(origin: CGPoint(x: origin.x, y: origin.y + (size.height - logoSize.height) / 2), size: logoSize))
        }
        if !text.isEmpty {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            words.draw(at: CGPoint(x: origin.x + logoSize.width + gap, y: origin.y + (size.height - wordSize.height) / 2))
            NSGraphicsContext.restoreGraphicsState()
        }
        context.endTransparencyLayer()
    }

    /// Bottom left origin, like the context.
    static func place(_ size: CGSize, in bounds: CGRect, margin: CGFloat, at place: MediaImageOptions.Place) -> CGPoint {
        let right = bounds.maxX - size.width - margin, top = bounds.maxY - size.height - margin
        return switch place {
        case .topLeft: CGPoint(x: margin, y: top)
        case .topRight: CGPoint(x: right, y: top)
        case .center: CGPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2)
        case .bottomLeft: CGPoint(x: margin, y: margin)
        case .bottomRight: CGPoint(x: right, y: margin)
        }
    }

    private static func write(_ image: CGImage, properties: [CFString: Any], to output: URL, options: MediaImageOptions) throws {
        if options.format == .pdf {
            var page = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            guard let context = CGContext(output as CFURL, mediaBox: &page, nil) else { throw MediaFailure.failed("The file couldn't be written") }
            context.beginPDFPage(nil)
            context.draw(image, in: page)
            context.endPDFPage()
            context.closePDF()
            return
        }
        guard let destination = CGImageDestinationCreateWithURL(output as CFURL, options.format.type.identifier as CFString, 1, nil) else {
            throw MediaFailure.failed("This Mac can't write \(options.format.title)")
        }
        var properties = properties
        properties[kCGImageDestinationLossyCompressionQuality] = options.quality
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw MediaFailure.failed("The file couldn't be written") }
    }
}

// MARK: - Video and sound

struct MediaVideoOptions: Equatable, Sendable {
    enum Quality: String, CaseIterable, Sendable {
        /// The same picture data, only cut: instant and lossless.
        case original
        case high, balanced, small
        /// Aims for `targetMB`.
        case target

        var bitsPerPixel: Double {
            switch self {
            case .original, .high: 0.14
            case .balanced, .target: 0.08
            case .small: 0.045
            }
        }
    }

    var container = RecordingFormat.Container.mp4
    var codec = RecordingFormat.Codec.h264
    var quality = Quality.balanced
    /// The longest side in pixels; 0 keeps the size.
    var maxSide = 0
    /// Frames a second at most; 0 keeps them all.
    var maxFrameRate = 0
    var targetMB = 25
    var keepsSound = true

    static let sides = [0, 3840, 2560, 1920, 1280, 854]
    static let frameRates = [0, 60, 30, 24, 15]
    static let targets = [5, 8, 10, 25, 50, 100, 200]
}

struct MediaGIFOptions: Equatable, Sendable {
    var width = 640
    var frameRate = 12
    var loops = true

    static let widths = [320, 480, 640, 800, 1080]
    static let frameRates = [8, 10, 12, 15, 20, 25]
    static let maxFrames = 3000
}

enum MediaSoundFormat: String, CaseIterable, Sendable {
    case m4a, wav
    var title: String { self == .m4a ? "M4A (AAC)" : "WAV" }
    var fileType: AVFileType { self == .m4a ? .m4a : .wav }
}

/// What a cut keeps, in seconds.
struct MediaTrim: Equatable, Sendable {
    var start: Double
    var end: Double
    var length: Double { max(0, end - start) }

    /// The part of `duration` it covers; everything when it makes no sense.
    static func sane(_ trim: MediaTrim?, duration: Double) -> MediaTrim {
        guard let trim, trim.start.isFinite, trim.end.isFinite else { return MediaTrim(start: 0, end: duration) }
        let start = min(max(0, trim.start), duration), end = min(max(0, trim.end), duration)
        return end - start >= 0.05 ? MediaTrim(start: start, end: end) : MediaTrim(start: 0, end: duration)
    }
}

/// A file size is a bit rate times a duration, so a target size is a bit
/// rate budget, and the budget decides how many pixels are worth keeping.
struct MediaSizePlan: Equatable, Sendable {
    var size: CGSize
    var videoRate: Int
    var soundRate: Int

    static let minimumVideoRate = 160_000

    static func fitting(
        bytes: Int64, seconds: Double, source: CGSize, frameRate: Double, hasSound: Bool, scale: Double = 1
    ) -> MediaSizePlan? {
        guard bytes > 0, seconds > 0, seconds.isFinite, source.width > 0, source.height > 0 else { return nil }
        let total = Double(bytes) * 8 / seconds
        let sound = !hasSound ? 0 : total < 1_200_000 ? 64_000 : 128_000
        // A little under, for what the container and rate control add.
        let video = Int((total * 0.94 - Double(sound)) * min(1, scale))
        guard video >= minimumVideoRate else { return nil }
        let affordable = Double(video) / (max(1, frameRate) * 0.07)
        let ratio = min(1, (affordable / (source.width * source.height)).squareRoot())
        // Below 480 a tiny picture is worse than a soft one.
        let longest = max(source.width, source.height)
        let side = Int(longest * max(ratio, min(1, 480 / longest)))
        return MediaSizePlan(size: CaptureGeometry.fitted(source, longestSide: side), videoRate: video, soundRate: sound)
    }

    /// How much less to ask for after a pass came out too large.
    static func retryScale(_ current: Double, actual: Int64, wanted: Int64) -> Double {
        min(current * 0.9, current * Double(wanted) / Double(max(actual, 1)) * 0.94)
    }
}

/// Reads a file and writes it again: the one engine behind compressing,
/// extracting sound and joining a recording's two sound tracks.
struct MediaTranscoder: Sendable {
    enum Picture: Equatable, Sendable {
        case none
        /// The encoded frames as they are.
        case copy
        case encode(codec: RecordingFormat.Codec, size: CGSize, bitRate: Int, maxFrameRate: Double)
    }

    enum Sound: Equatable, Sendable { case none, aac(bitRate: Int), wav }

    var picture: Picture
    var sound: Sound
    var fileType: AVFileType
    var trim: MediaTrim?

    private static let queue = DispatchQueue(label: "app.notchtune.media", qos: .utility, attributes: .concurrent)

    /// The tracks a pass needs, loaded once.
    struct Source: @unchecked Sendable {
        // Loaded tracks are only read afterwards.
        let asset: AVURLAsset
        let duration: Double
        let video: AVAssetTrack?
        let sound: [AVAssetTrack]
        var size = CGSize.zero
        var transform = CGAffineTransform.identity
        var frameRate = 30.0
        var bitRate = 0.0
        var videoFormat: CMFormatDescription?

        init(_ url: URL) async throws {
            asset = AVURLAsset(url: url)
            do {
                duration = try await asset.load(.duration).seconds
                video = try await asset.loadTracks(withMediaType: .video).first
                sound = try await asset.loadTracks(withMediaType: .audio)
                if let video {
                    let (size, transform, rate, bits, formats) = try await video.load(
                        .naturalSize, .preferredTransform, .nominalFrameRate, .estimatedDataRate, .formatDescriptions
                    )
                    self.size = size
                    self.transform = transform
                    if rate > 0 { frameRate = Double(rate) }
                    bitRate = Double(bits)
                    videoFormat = formats.first
                }
            } catch {
                throw MediaFailure.unreadable
            }
            guard duration.isFinite, duration > 0 else { throw MediaFailure.unreadable }
        }
    }

    func run(_ source: Source, to output: URL, progress: MediaProgress) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            Self.queue.async { continuation.resume(with: Result { try pass(source, to: output, progress: progress) }) }
        }
    }

    private func pass(_ source: Source, to output: URL, progress: MediaProgress) throws {
        try? FileManager.default.removeItem(at: output)
        guard let reader = try? AVAssetReader(asset: source.asset), let writer = try? AVAssetWriter(outputURL: output, fileType: fileType)
        else { throw MediaFailure.unreadable }
        let trim = MediaTrim.sane(trim, duration: source.duration)
        let start = CMTime(seconds: trim.start, preferredTimescale: 600)
        reader.timeRange = CMTimeRange(start: start, duration: CMTime(seconds: trim.length, preferredTimescale: 600))
        writer.shouldOptimizeForNetworkUse = fileType == .mp4

        var lanes: [Lane] = []
        if picture != .none, let track = source.video { lanes.append(try videoLane(track, source: source)) }
        if sound != .none, !source.sound.isEmpty { lanes.append(soundLane(source.sound)) }
        guard !lanes.isEmpty else { throw picture == .none ? MediaFailure.noSound : MediaFailure.noVideo }
        for lane in lanes {
            guard reader.canAdd(lane.output), writer.canAdd(lane.input) else { throw MediaFailure.unreadable }
            lane.output.alwaysCopiesSampleData = false
            reader.add(lane.output)
            writer.add(lane.input)
        }
        guard reader.startReading() else { throw MediaFailure.unreadable }
        guard writer.startWriting() else { throw MediaFailure.failed("The file couldn't be written") }
        writer.startSession(atSourceTime: start)

        func fail() -> MediaFailure { .failed("The file couldn't be converted") }
        // The earlier sample goes first, as from a live source. The writer
        // holds one input back while it waits for the other, so a pass takes
        // whichever input is ready rather than wait for the one it prefers.
        for lane in lanes {
            lane.advance()
            // Nothing in this part: the writer would wait for it forever.
            if lane.next == nil { lane.input.markAsFinished() }
        }
        var reported = 0.0
        while lanes.contains(where: { $0.next != nil }) {
            if progress.isCancelled() {
                reader.cancelReading()
                writer.cancelWriting()
                throw MediaFailure.cancelled
            }
            let ready = lanes.filter { $0.next != nil && $0.input.isReadyForMoreMediaData }
            guard let lane = ready.min(by: { $0.time < $1.time }) else {
                guard writer.status == .writing else { throw fail() }
                Thread.sleep(forTimeInterval: 0.003)
                continue
            }
            guard let sample = lane.next else { continue }
            if lane.keeps(sample), !lane.input.append(sample) { throw fail() }
            let done = min(0.99, max(0, (lane.time.seconds - trim.start) / max(trim.length, 0.01)))
            if done - reported >= 0.01 {
                reported = done
                progress.report(done)
            }
            lane.advance()
            if lane.next == nil { lane.input.markAsFinished() }
        }
        guard reader.status != .failed else {
            writer.cancelWriting()
            throw MediaFailure.unreadable
        }
        let closed = DispatchSemaphore(value: 0)
        writer.finishWriting { closed.signal() }
        closed.wait()
        guard writer.status == .completed else { throw fail() }
        progress.report(1)
    }

    /// One track on its way from the reader to the writer.
    private final class Lane {
        let output: AVAssetReaderOutput
        let input: AVAssetWriterInput
        /// The least time between frames, when frames are dropped.
        let spacing: Double
        private(set) var next: CMSampleBuffer?
        private var due = -Double.infinity

        init(output: AVAssetReaderOutput, input: AVAssetWriterInput, spacing: Double = 0) {
            self.output = output
            self.input = input
            self.spacing = spacing
            input.expectsMediaDataInRealTime = false
        }

        var time: CMTime { next.map(CMSampleBufferGetPresentationTimeStamp) ?? .positiveInfinity }
        func advance() { next = output.copyNextSampleBuffer() }

        func keeps(_ sample: CMSampleBuffer) -> Bool {
            guard spacing > 0 else { return true }
            let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            // Half a millisecond absorbs rounding in the timestamps.
            guard time >= due - 0.0005 else { return false }
            due = max(due + spacing, time + spacing * 0.5)
            return true
        }
    }

    private func videoLane(_ track: AVAssetTrack, source: Source) throws -> Lane {
        guard case .encode(let codec, let size, let bitRate, let maxFrameRate) = picture else {
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: source.videoFormat)
            input.transform = source.transform
            return Lane(output: AVAssetReaderTrackOutput(track: track, outputSettings: nil), input: input)
        }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ])
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: bitRate, AVVideoMaxKeyFrameIntervalDurationKey: 4,
            AVVideoExpectedSourceFrameRateKey: Int(min(source.frameRate, maxFrameRate > 0 ? maxFrameRate : 120).rounded()),
        ]
        if codec == .h264 { compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: codec == .hevc ? AVVideoCodecType.hevc : .h264,
            AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
            AVVideoScalingModeKey: AVVideoScalingModeResizeAspectFill,
            AVVideoCompressionPropertiesKey: compression,
        ])
        // Encoded the way it was filmed, with the turn as a note, so a
        // portrait video stays portrait.
        input.transform = source.transform
        let drops = maxFrameRate > 0 && source.frameRate > maxFrameRate + 0.5
        return Lane(output: output, input: input, spacing: drops ? 1 / maxFrameRate : 0)
    }

    private func soundLane(_ tracks: [AVAssetTrack]) -> Lane {
        let isWAV = sound == .wav
        // Every track mixed into one: most players only play the first.
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: isWAV ? 16 : 32, AVLinearPCMIsFloatKey: !isWAV,
            AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
        ])
        var settings: [String: Any] = [AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2]
        if case .aac(let bitRate) = sound {
            settings[AVFormatIDKey] = kAudioFormatMPEG4AAC
            settings[AVEncoderBitRateKey] = bitRate
        } else {
            settings.merge([
                AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
            ]) { $1 }
        }
        return Lane(output: output, input: AVAssetWriterInput(mediaType: .audio, outputSettings: settings))
    }
}

enum MediaVideos {
    static func convert(
        _ input: URL, to folder: URL?, options: MediaVideoOptions, trim: MediaTrim?, progress: MediaProgress
    ) async throws -> URL {
        let source = try await MediaTranscoder.Source(input)
        guard source.video != nil else { throw MediaFailure.noVideo }
        return try await MediaFiles.make(from: input, in: folder, fileExtension: options.container.rawValue) { output in
            switch options.quality {
            case .original: try await cut(source, to: output, options: options, trim: trim, progress: progress)
            case .target: try await fit(source, to: output, options: options, trim: trim, progress: progress)
            default:
                let size = CaptureGeometry.fitted(source.size, longestSide: options.maxSide > 0 ? options.maxSide : nil)
                try await MediaTranscoder(
                    picture: .encode(
                        codec: options.codec, size: size, bitRate: bitRate(for: options, source: source, size: size),
                        maxFrameRate: Double(options.maxFrameRate)
                    ),
                    sound: options.keepsSound ? .aac(bitRate: 160_000) : .none, fileType: options.container.fileType, trim: trim
                ).run(source, to: output, progress: progress)
            }
        }
    }

    /// Never more than the source has: a "compressed" file shouldn't grow.
    static func bitRate(for options: MediaVideoOptions, source: MediaTranscoder.Source, size: CGSize) -> Int {
        bitRate(for: options, sourceRate: source.bitRate, frameRate: source.frameRate, size: size)
    }

    static func bitRate(for options: MediaVideoOptions, sourceRate: Double, frameRate: Double, size: CGSize) -> Int {
        let rate = options.maxFrameRate > 0 ? min(frameRate, Double(options.maxFrameRate)) : frameRate
        let wanted = size.width * size.height * min(rate, 60) * options.quality.bitsPerPixel * (options.codec == .hevc ? 0.65 : 1)
        let limit = sourceRate > 0 ? sourceRate : .infinity
        return Int(max(120_000, min(wanted, limit, 80_000_000)))
    }

    private static func fit(
        _ source: MediaTranscoder.Source, to output: URL, options: MediaVideoOptions, trim: MediaTrim?, progress: MediaProgress
    ) async throws {
        let wanted = Int64(options.targetMB) * 1_000_000
        let seconds = MediaTrim.sane(trim, duration: source.duration).length
        let limit = CaptureGeometry.fitted(source.size, longestSide: options.maxSide > 0 ? options.maxSide : nil)
        let frameRate = options.maxFrameRate > 0 ? min(source.frameRate, Double(options.maxFrameRate)) : source.frameRate
        var scale = 1.0
        // Rate control lands near the budget, not on it.
        for _ in 0..<3 {
            guard var plan = MediaSizePlan.fitting(
                bytes: wanted, seconds: seconds, source: limit, frameRate: frameRate,
                hasSound: options.keepsSound && !source.sound.isEmpty, scale: scale
            ) else { throw MediaFailure.targetTooSmall }
            if source.bitRate > 0 { plan.videoRate = min(plan.videoRate, Int(source.bitRate)) }
            try await MediaTranscoder(
                picture: .encode(codec: options.codec, size: plan.size, bitRate: plan.videoRate, maxFrameRate: Double(options.maxFrameRate)),
                sound: options.keepsSound ? .aac(bitRate: max(plan.soundRate, 64_000)) : .none,
                fileType: options.container.fileType, trim: trim
            ).run(source, to: output, progress: progress)
            let size = MediaFiles.size(output)
            if size <= wanted { return }
            scale = MediaSizePlan.retryScale(scale, actual: size, wanted: wanted)
        }
        throw MediaFailure.targetTooSmall
    }

    /// Cuts without encoding again. The export session handles frames that
    /// depend on ones before the cut.
    private static func cut(
        _ source: MediaTranscoder.Source, to output: URL, options: MediaVideoOptions, trim: MediaTrim?, progress: MediaProgress
    ) async throws {
        let trim = MediaTrim.sane(trim, duration: source.duration)
        var asset: AVAsset = source.asset
        if !options.keepsSound, let video = source.video {
            let silent = AVMutableComposition()
            let whole = CMTimeRange(start: .zero, duration: CMTime(seconds: source.duration, preferredTimescale: 600))
            guard let track = silent.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
                  (try? track.insertTimeRange(whole, of: video, at: .zero)) != nil else { throw MediaFailure.unreadable }
            track.preferredTransform = source.transform
            asset = silent
        }
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough),
              session.supportedFileTypes.contains(options.container.fileType) else {
            throw MediaFailure.failed("This video can't be cut without converting it. Pick another quality")
        }
        session.outputURL = output
        session.outputFileType = options.container.fileType
        session.timeRange = CMTimeRange(
            start: CMTime(seconds: trim.start, preferredTimescale: 600), duration: CMTime(seconds: trim.length, preferredTimescale: 600)
        )
        let box = MediaExportBox(session)
        let done = CaptureFlag()
        box.session.exportAsynchronously { done.raise() }
        while !done.isRaised {
            if progress.isCancelled() { box.session.cancelExport() }
            progress.report(Double(box.session.progress))
            try? await Task.sleep(for: .milliseconds(120), tolerance: .milliseconds(60))
        }
        try progress.check()
        guard box.session.status == .completed else {
            throw MediaFailure.failed("This video can't be cut without converting it. Pick another quality")
        }
    }

    private struct MediaExportBox: @unchecked Sendable {
        // Its status, progress and cancel may be used from any thread.
        let session: AVAssetExportSession
        init(_ session: AVAssetExportSession) { self.session = session }
    }

    static func sound(
        _ input: URL, to folder: URL?, format: MediaSoundFormat, trim: MediaTrim?, progress: MediaProgress
    ) async throws -> URL {
        let source = try await MediaTranscoder.Source(input)
        guard !source.sound.isEmpty else { throw MediaFailure.noSound }
        return try await MediaFiles.make(from: input, in: folder, fileExtension: format.rawValue) { output in
            try await MediaTranscoder(
                picture: .none, sound: format == .m4a ? .aac(bitRate: 192_000) : .wav, fileType: format.fileType, trim: trim
            ).run(source, to: output, progress: progress)
        }
    }

    static func gif(
        _ input: URL, to folder: URL?, options: MediaGIFOptions, trim: MediaTrim?, progress: MediaProgress
    ) async throws -> URL {
        let source = try await MediaTranscoder.Source(input)
        guard source.video != nil else { throw MediaFailure.noVideo }
        let trim = MediaTrim.sane(trim, duration: source.duration)
        let count = max(1, Int((trim.length * Double(options.frameRate)).rounded()))
        guard count <= MediaGIFOptions.maxFrames else {
            throw MediaFailure.tooLong(seconds: MediaGIFOptions.maxFrames / options.frameRate)
        }
        return try await MediaFiles.make(from: input, in: folder, fileExtension: "gif") { output in
            let generator = AVAssetImageGenerator(asset: source.asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: options.width, height: options.width * 4)
            // Exact: a screen recording may hold one frame for seconds.
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            let writer = try CaptureGIFWriter(url: output, fps: options.frameRate, loops: options.loops)
            let times = (0..<count).map {
                CMTime(seconds: min(trim.start + Double($0) / Double(options.frameRate), trim.end), preferredTimescale: 600)
            }
            defer { generator.cancelAllCGImageGeneration() }
            var made = 0, last: CGImage?
            // All at once, so the decoder runs straight through the file.
            for await result in generator.images(for: times) {
                try progress.check()
                // The very end may have no frame of its own: hold the last.
                guard let frame = (try? result.image) ?? last else { throw MediaFailure.unreadable }
                last = frame
                try writer.append(frame)
                made += 1
                progress.report(Double(made) / Double(count + 1))
            }
            try writer.finish()
        }
    }

    /// Joins a recording's sound tracks into one, leaving the picture data
    /// as it is, then swaps the file. On any trouble the original stays.
    static func joinSound(in url: URL, container: RecordingFormat.Container) async {
        guard let source = try? await MediaTranscoder.Source(url), source.sound.count > 1,
              let folder = try? FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
        else { return }
        defer { try? FileManager.default.removeItem(at: folder) }
        let output = folder.appendingPathComponent(url.lastPathComponent)
        let transcoder = MediaTranscoder(picture: .copy, sound: .aac(bitRate: 192_000), fileType: container.fileType)
        guard (try? await transcoder.run(source, to: output, progress: MediaProgress())) != nil else { return }
        _ = try? FileManager.default.replaceItemAt(url, withItemAt: output)
    }

    /// A frame for a result card.
    static func poster(_ url: URL, maxPixels: CGFloat) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixels, height: maxPixels)
        return try? await generator.image(at: .zero).image
    }
}
