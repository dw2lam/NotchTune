// Ported from Vorssaint (Services/Recorder/RecorderCaptureEngine.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AVFoundation
import ScreenCaptureKit

struct RecordingRequest: Equatable, Sendable {
    var target: CaptureTarget
    var frameRate = 30
    var systemAudio = false
    var microphone = false
    var showsCursor = true
    var showsClicks = false
    var hidesNotchTune = true
    /// The recording controls, never in the picture.
    var ownTools: Set<CGWindowID> = []
}

/// Where a recording's samples come from. Injected, so tests feed made-up
/// ones and never capture.
protocol RecordingSource: AnyObject, Sendable {
    /// Finds what to record and returns its size in pixels.
    func prepare(_ request: RecordingRequest) async throws -> CGSize
    /// Samples arrive on `queue`, timed on the host clock. `onStop`: macOS
    /// ended it (the display left, the user stopped it from the menu bar).
    func start(
        on queue: DispatchQueue, onSample: @escaping @Sendable (RecordingSample) -> Void, onStop: @escaping @Sendable () -> Void
    ) async throws
    func stop() async
    /// For quitting: asks it to stop without waiting.
    func stopNow()
}

/// The ScreenCaptureKit stream of one recording, and the microphone if it's
/// wanted. Made when a recording starts and let go when it ends.
final class ScreenRecordingSource: NSObject, RecordingSource, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    // Set up before the stream starts; `lock` guards what stops share.
    private let lock = NSLock()
    private var stream: SCStream?
    private var microphone: RecordingMicrophone?
    private var prepared: (filter: SCContentFilter, configuration: SCStreamConfiguration)?
    private var wantsSystemAudio = false
    private var onSample: (@Sendable (RecordingSample) -> Void)?
    private var onStop: (@Sendable () -> Void)?

    func prepare(_ request: RecordingRequest) async throws -> CGSize {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let filter = try ScreenStillSource.filter(
                for: request.target, in: content, hidesNotchTune: request.hidesNotchTune, ownTools: request.ownTools
            )
            let scale = CGFloat(filter.pointPixelScale)
            let configuration = SCStreamConfiguration()
            let size: CGSize
            switch request.target {
            case .area(let area):
                let rect = CaptureGeometry.videoRect(area.rect, scale: scale, display: filter.contentRect.size)
                size = rect.size
                configuration.sourceRect = CGRect(
                    x: rect.minX / scale, y: rect.minY / scale, width: rect.width / scale, height: rect.height / scale
                )
            case .window, .display:
                size = CaptureGeometry.evenSize(CGSize(width: filter.contentRect.width * scale, height: filter.contentRect.height * scale))
            }
            configuration.width = Int(size.width)
            configuration.height = Int(size.height)
            configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(request.frameRate))
            // What the encoder takes as it is, at under half the memory of RGB.
            configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            configuration.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
            configuration.colorSpaceName = CGColorSpace.sRGB
            // A window keeps the size it had at the start; if it's resized it
            // is scaled into it.
            configuration.scalesToFit = true
            configuration.preservesAspectRatio = true
            configuration.captureResolution = .best
            configuration.showsCursor = request.showsCursor
            configuration.shouldBeOpaque = true
            configuration.ignoreShadowsSingleWindow = true
            configuration.queueDepth = 5
            if #available(macOS 15, *) { configuration.showMouseClicks = request.showsClicks }
            if request.systemAudio {
                configuration.capturesAudio = true
                configuration.sampleRate = 48_000
                configuration.channelCount = 2
                configuration.excludesCurrentProcessAudio = true
            }
            wantsSystemAudio = request.systemAudio
            if request.microphone { microphone = RecordingMicrophone() }
            prepared = (filter, configuration)
            return size
        } catch {
            throw CaptureFailure(error)
        }
    }

    func start(
        on queue: DispatchQueue, onSample: @escaping @Sendable (RecordingSample) -> Void, onStop: @escaping @Sendable () -> Void
    ) async throws {
        guard let prepared else { throw CaptureFailure.failed }
        self.onSample = onSample
        self.onStop = onStop
        let stream = SCStream(filter: prepared.filter, configuration: prepared.configuration, delegate: self)
        do {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
            if wantsSystemAudio { try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue) }
            lock.withLock { self.stream = stream }
            if let microphone, await !microphone.start(on: queue, onSample: onSample) { throw CaptureFailure.microphone }
            try await stream.startCapture()
            // Cancelled while it was starting: `stop` came too early for
            // this stream, and nothing else would ever end it.
            guard lock.withLock({ self.stream === stream }) else {
                try? await stream.stopCapture()
                throw CaptureFailure.gone
            }
        } catch {
            await stop()
            throw CaptureFailure(error)
        }
    }

    private func takeStream() -> SCStream? {
        lock.withLock {
            defer { stream = nil }
            return stream
        }
    }

    func stop() async {
        if let stream = takeStream() { try? await stream.stopCapture() }
        await microphone?.stop()
    }

    func stopNow() {
        takeStream()?.stopCapture { _ in }
        microphone?.stopNow()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard CMSampleBufferIsValid(sample), let clock = stream.synchronizationClock else { return }
        let kind: RecordingSample.Kind
        switch type {
        case .screen:
            guard Self.hasPicture(sample) else { return }
            kind = .video
        case .audio: kind = .systemAudio
        default: return
        }
        guard let timed = RecordingTiming.converted(sample, from: clock, to: CMClockGetHostTimeClock()) else { return }
        onSample?(RecordingSample(buffer: timed, kind: kind))
    }

    /// Only when something changed: a still screen costs nothing, and an
    /// idle or blank frame would make the writer fail.
    private static func hasPicture(_ sample: CMSampleBuffer) -> Bool {
        guard CMSampleBufferGetImageBuffer(sample) != nil,
              let info = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = info.first?[.status] as? Int, let status = SCFrameStatus(rawValue: raw) else { return false }
        return status == .complete || status == .started
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        guard takeStream() != nil else { return }
        onStop?()
    }
}

/// The default microphone, open only while a recording uses it.
final class RecordingMicrophone: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let control = DispatchQueue(label: "app.notchtune.recording.microphone", qos: .userInitiated)
    private let session = AVCaptureSession()
    private var onSample: (@Sendable (RecordingSample) -> Void)?

    func start(on queue: DispatchQueue, onSample: @escaping @Sendable (RecordingSample) -> Void) async -> Bool {
        await withCheckedContinuation { continuation in
            control.async { [self] in
                guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
                      let device = AVCaptureDevice.default(for: .audio), let input = try? AVCaptureDeviceInput(device: device)
                else { return continuation.resume(returning: false) }
                self.onSample = onSample
                let output = AVCaptureAudioDataOutput()
                // USB microphones may deliver integers; ask for one format.
                output.audioSettings = [
                    AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
                    AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
                ]
                session.beginConfiguration()
                guard session.canAddInput(input), session.canAddOutput(output) else {
                    session.commitConfiguration()
                    return continuation.resume(returning: false)
                }
                session.addInput(input)
                session.addOutput(output)
                output.setSampleBufferDelegate(self, queue: queue)
                session.commitConfiguration()
                session.startRunning()
                continuation.resume(returning: session.isRunning)
            }
        }
    }

    func stop() async {
        await withCheckedContinuation { continuation in
            control.async { [self] in
                session.stopRunning()
                continuation.resume()
            }
        }
    }

    func stopNow() { control.async { [self] in session.stopRunning() } }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard CMSampleBufferIsValid(sample), let clock = session.synchronizationClock,
              let timed = RecordingTiming.converted(sample, from: clock, to: CMClockGetHostTimeClock()) else { return }
        onSample?(RecordingSample(buffer: timed, kind: .microphone))
    }
}

/// One recording, from the first frame to the closed file.
final class RecordingSession: @unchecked Sendable {
    let url: URL
    let request: RecordingRequest
    let format: RecordingFormat
    let clock = RecordingClock()
    private let source: any RecordingSource
    private let queue = DispatchQueue(label: "app.notchtune.recording", qos: .userInitiated)
    /// Confined to `queue` once started.
    private let writer: RecordingWriter
    private let lock = NSLock()
    private var isEnding = false
    private let done = DispatchGroup()
    private var succeeded = false

    init(source: any RecordingSource, request: RecordingRequest, format: RecordingFormat, url: URL) async throws {
        self.source = source
        self.url = url
        self.request = request
        self.format = format
        let size = try await source.prepare(request)
        writer = try RecordingWriter(
            url: url, size: size, format: format, systemAudio: request.systemAudio, microphone: request.microphone, clock: clock
        )
        done.enter()
    }

    /// `onStop`: macOS ended it, or the file can't be written any more.
    func start(onStop: @escaping @Sendable () -> Void) async throws {
        do {
            try await source.start(on: queue, onSample: { [weak self] sample in
                guard let writer = self?.writer, !writer.hasFailed else { return }
                writer.append(sample)
                if writer.hasFailed { onStop() }
            }, onStop: onStop)
            // Ended just before it began, when there was nothing to stop
            // yet: it would go on capturing with nobody to end it.
            if lock.withLock({ isEnding }) {
                await source.stop()
                throw CaptureFailure.gone
            }
        } catch {
            _ = await finish()
            throw error
        }
    }

    private func beginEnding() -> Bool {
        lock.withLock {
            defer { isEnding = true }
            return !isEnding
        }
    }

    private func close(at end: Double) {
        writer.finish(at: end) { [self] ok in
            lock.withLock { succeeded = ok }
            done.leave()
        }
    }

    /// Stops and closes the file. True when it can be played.
    func finish() async -> Bool {
        let end = RecordingClock.now
        if beginEnding() {
            await source.stop()
            queue.async { [self] in close(at: end) }
        }
        return await withCheckedContinuation { continuation in
            done.notify(queue: queue) { [self] in continuation.resume(returning: lock.withLock { succeeded }) }
        }
    }

    /// The same while NotchTune quits: waits here until the file is closed,
    /// but never for long.
    @discardableResult
    func finishNow(timeout: TimeInterval = 5) -> Bool {
        let end = RecordingClock.now
        if beginEnding() {
            source.stopNow()
            queue.async { [self] in close(at: end) }
        }
        return done.wait(timeout: .now() + timeout) == .success && lock.withLock { succeeded }
    }
}
