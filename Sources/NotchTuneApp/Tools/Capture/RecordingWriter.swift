// Ported from Vorssaint (Services/Recorder/RecorderWriter.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AVFoundation
import VideoToolbox

struct RecordingFormat: Equatable, Sendable {
    enum Container: String, CaseIterable, Sendable {
        case mp4, mov
        var fileType: AVFileType { self == .mp4 ? .mp4 : .mov }
    }

    enum Codec: String, CaseIterable, Sendable {
        case hevc, h264
        var title: String { self == .hevc ? "HEVC" : "H.264" }
    }

    enum Quality: String, CaseIterable, Sendable {
        case small, balanced, high

        /// Bits for each pixel of each frame. Screens need few: most of the
        /// picture stays the same.
        var bitsPerPixel: Double {
            switch self {
            case .small: 0.035
            case .balanced: 0.06
            case .high: 0.1
            }
        }
    }

    static let frameRates = [15, 24, 30, 60]

    var container = Container.mp4
    var codec = Codec.hevc
    var quality = Quality.balanced
    var frameRate = 30

    /// Floored so a tiny area still looks right, capped so a full Retina
    /// display doesn't ask for more than the encoder sustains.
    func bitRate(size: CGSize, codec: Codec) -> Int {
        let raw = size.width * size.height * Double(frameRate) * quality.bitsPerPixel * (codec == .hevc ? 0.7 : 1)
        return Int(min(max(raw, 800_000), 60_000_000))
    }
}

/// One sample on its way from the capture queue to the writer.
struct RecordingSample: @unchecked Sendable {
    // Sample buffers aren't changed once delivered.
    enum Kind: Sendable { case video, systemAudio, microphone }
    let buffer: CMSampleBuffer
    let kind: Kind
}

/// Writes a recording to its file as it happens. Everything runs on the one
/// queue the samples arrive on.
final class RecordingWriter: @unchecked Sendable {
    let url: URL
    private let clock: RecordingClock
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private let systemAudio: AVAssetWriterInput?
    private let microphone: AVAssetWriterInput?
    private var converters: [RecordingSample.Kind: AVAudioConverter] = [:]
    private var lastFrame: CMSampleBuffer?
    private var lastTime = CMTime.zero
    private(set) var frames = 0
    private(set) var hasFailed = false
    private var isFinished = false

    init(url: URL, size: CGSize, format: RecordingFormat, systemAudio wantsSystem: Bool, microphone wantsMicrophone: Bool, clock: RecordingClock) throws {
        self.url = url
        self.clock = clock
        writer = try AVAssetWriter(outputURL: url, fileType: format.container.fileType)
        // Written in pieces, so a crash or a power cut leaves a file that
        // still plays up to the last ten seconds.
        writer.movieFragmentInterval = CMTime(seconds: 10, preferredTimescale: 600)

        let hevc = Self.settings(size: size, format: format, codec: .hevc)
        let settings = format.codec == .hevc && writer.canApply(outputSettings: hevc, forMediaType: .video) && Self.encodesHEVC(size)
            ? hevc : Self.settings(size: size, format: format, codec: .h264)
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else { throw CaptureFailure.failed }
        video = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        video.expectsMediaDataInRealTime = true
        guard writer.canAdd(video) else { throw CaptureFailure.failed }
        writer.add(video)

        func soundInput(_ wanted: Bool, _ writer: AVAssetWriter) throws -> AVAssetWriterInput? {
            guard wanted else { return nil }
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: Self.sound)
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else { throw CaptureFailure.failed }
            writer.add(input)
            return input
        }
        systemAudio = try soundInput(wantsSystem, writer)
        microphone = try soundInput(wantsMicrophone, writer)
        guard writer.startWriting() else { throw writer.error ?? CaptureFailure.failed }
        writer.startSession(atSourceTime: .zero)
    }

    private static var sound: [String: Any] { [
        AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 160_000,
    ] }

    private static func settings(size: CGSize, format: RecordingFormat, codec: RecordingFormat.Codec) -> [String: Any] {
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: format.bitRate(size: size, codec: codec),
            AVVideoExpectedSourceFrameRateKey: format.frameRate,
            AVVideoMaxKeyFrameIntervalDurationKey: 4,
            AVVideoAllowFrameReorderingKey: false,
        ]
        if codec == .h264 { compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel }
        return [
            AVVideoCodecKey: codec == .hevc ? AVVideoCodecType.hevc : .h264,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: compression,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ]
    }

    /// `canApply` says yes to HEVC sizes some Intel Macs then reject on the
    /// first frame, which ruins the file. Encoding one blank frame tells.
    static func encodesHEVC(_ size: CGSize) -> Bool {
        var made: VTCompressionSession?
        guard VTCompressionSessionCreate(
            allocator: nil, width: Int32(size.width), height: Int32(size.height), codecType: kCMVideoCodecType_HEVC,
            encoderSpecification: nil, imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil, refcon: nil,
            compressionSessionOut: &made
        ) == noErr, let session = made else { return false }
        defer { VTCompressionSessionInvalidate(session) }
        var frame: CVPixelBuffer?
        CVPixelBufferCreate(nil, Int(size.width), Int(size.height), kCVPixelFormatType_32BGRA, nil, &frame)
        guard let frame else { return false }
        let produced = CaptureFlag()
        let status = VTCompressionSessionEncodeFrame(
            session, imageBuffer: frame, presentationTimeStamp: .zero, duration: .invalid, frameProperties: nil, infoFlagsOut: nil
        ) { status, _, sample in
            if status == noErr, sample != nil { produced.raise() }
        }
        return status == noErr
            && VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid) == noErr && produced.isRaised
    }

    // MARK: Writing

    func append(_ sample: RecordingSample) {
        guard !hasFailed, !isFinished else { return }
        // It can also give up between two samples, and then takes no more.
        guard writer.status == .writing else { return hasFailed = true }
        let start = CMSampleBufferGetPresentationTimeStamp(sample.buffer).seconds
        // The first picture starts the clock; sound from before it goes.
        if sample.kind == .video { clock.begin(at: start) }
        let length = CMSampleBufferGetDuration(sample.buffer)
        guard let position = clock.position(start: start, duration: length.isNumeric ? length.seconds : 0) else { return }
        let time = CMTime(seconds: position, preferredTimescale: 600_000)
        switch sample.kind {
        case .video:
            guard video.isReadyForMoreMediaData, frames == 0 || time > lastTime,
                  let moved = RecordingTiming.moved(sample.buffer, to: time) else { return }
            guard video.append(moved) else { return hasFailed = true }
            frames += 1
            lastFrame = sample.buffer
            lastTime = time
        case .systemAudio, .microphone:
            guard let input = sample.kind == .systemAudio ? systemAudio : microphone, input.isReadyForMoreMediaData,
                  let plain = Self.interleaved(sample.buffer, converter: &converters[sample.kind]),
                  let moved = RecordingTiming.moved(plain, to: time) else { return }
            if !input.append(moved) { hasFailed = true }
        }
    }

    /// Closes the file and says whether it can be played. The last picture
    /// is written once more at the end, or a recording that ended on a still
    /// screen would be as short as its last change.
    func finish(at end: Double, completion: @escaping @Sendable (Bool) -> Void) {
        guard !isFinished else { return completion(false) }
        isFinished = true
        guard frames > 0 else {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            return completion(false)
        }
        // After a failed append there's nothing to close properly, but what
        // was already written in pieces stays on disk.
        guard writer.status == .writing else { return completion(false) }
        systemAudio?.markAsFinished()
        microphone?.markAsFinished()
        let time = CMTime(seconds: clock.elapsed(at: end), preferredTimescale: 600_000)
        if let lastFrame, time > lastTime, let tail = RecordingTiming.moved(lastFrame, to: time) {
            // The encoder may still be busy with the last burst.
            var tries = 0
            while !video.isReadyForMoreMediaData, writer.status == .writing, tries < 50 {
                Thread.sleep(forTimeInterval: 0.005)
                tries += 1
            }
            if video.isReadyForMoreMediaData { _ = video.append(tail) }
        }
        lastFrame = nil
        video.markAsFinished()
        guard writer.status == .writing else { return completion(false) }
        writer.endSession(atSourceTime: max(time, lastTime))
        writer.finishWriting { [self] in completion(writer.status == .completed) }
    }

    /// One layout for the encoder, whatever the device delivers: Float32,
    /// interleaved. Keeps the timing, sample rate and channels.
    static func interleaved(_ sample: CMSampleBuffer, converter: inout AVAudioConverter?) -> CMSampleBuffer? {
        guard CMSampleBufferDataIsReady(sample), let description = CMSampleBufferGetFormatDescription(sample),
              var format = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
              format.mFormatID == kAudioFormatLinearPCM, format.mSampleRate > 0, format.mChannelsPerFrame > 0 else { return nil }
        let count = CMSampleBufferGetNumSamples(sample)
        guard count > 0 else { return nil }
        // Some devices don't label their channels, and AVAudioFormat needs a
        // layout above stereo.
        let layout = CMAudioFormatDescriptionGetChannelLayout(description, sizeOut: nil).map { AVAudioChannelLayout(layout: $0) }
            ?? AVAudioChannelLayout(layoutTag: format.mChannelsPerFrame == 1 ? kAudioChannelLayoutTag_Mono
                : format.mChannelsPerFrame == 2 ? kAudioChannelLayoutTag_Stereo
                : kAudioChannelLayoutTag_DiscreteInOrder | format.mChannelsPerFrame)
        guard let layout else { return nil }
        let source = AVAudioFormat(streamDescription: &format, channelLayout: layout)
        guard let source else { return nil }
        if source.commonFormat == .pcmFormatFloat32, source.isInterleaved { return sample }
        if converter?.inputFormat != source {
            converter = AVAudioConverter(from: source, to: AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: format.mSampleRate, interleaved: true, channelLayout: layout
            ))
        }
        guard let converter, let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(count)),
              let output = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: AVAudioFrameCount(count)) else { return nil }
        input.frameLength = AVAudioFrameCount(count)
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(count), into: input.mutableAudioBufferList) == noErr,
              (try? converter.convert(to: output, from: input)) != nil,
              var timing = try? sample.sampleTimingInfos() else { return nil }
        var result: CMSampleBuffer?
        guard CMSampleBufferCreate(
            allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil,
            formatDescription: output.format.formatDescription, sampleCount: Int(output.frameLength),
            sampleTimingEntryCount: timing.count, sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil,
            sampleBufferOut: &result
        ) == noErr, let result,
            CMSampleBufferSetDataBufferFromAudioBufferList(
                result, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, bufferList: output.audioBufferList
            ) == noErr, CMSampleBufferSetDataReady(result) == noErr else { return nil }
        return result
    }
}

/// A yes that can be given from any thread.
final class CaptureFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var raised = false
    var isRaised: Bool { lock.withLock { raised } }
    func raise() { lock.withLock { raised = true } }
}
