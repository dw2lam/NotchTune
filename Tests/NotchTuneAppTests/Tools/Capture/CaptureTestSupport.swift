import AppKit
import AVFoundation
import SwiftUI
@testable import NotchTuneApp

/// Everything a capture module needs, with nothing real behind it: scratch
/// defaults, a scratch folder, fake permissions, no pasteboard, no windows.
@MainActor
final class CaptureRig {
    let name = "notchtune.tests.\(UUID().uuidString)"
    let defaults: UserDefaults
    let folder: URL
    private let settings: URL
    let context: ToolContext
    let shortcuts: ToolShortcutCenter
    private(set) var asked: [String] = []
    private(set) var copiedTexts: [String] = []
    private(set) var copiedImages: [CaptureImage] = []
    private(set) var revealed: [URL] = []
    private(set) var opened: [URL] = []

    init(screen: PermissionStatus = .allowed, microphone: PermissionStatus = .allowed) {
        // By path, in a folder of its own: a named domain leaves an empty
        // file in ~/Library/Preferences for every test.
        let settings = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).settings", isDirectory: true)
        try? FileManager.default.createDirectory(at: settings, withIntermediateDirectories: true)
        self.settings = settings
        defaults = UserDefaults(suiteName: settings.appendingPathComponent("tests").path)!
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let permissions = PermissionCenter(probe: PermissionProbe(
            status: { $0 == .screenRecording ? screen : $0 == .microphone ? microphone : .denied }, notifications: { .allowed }
        ))
        context = ToolContext(store: ToolFeatureStore(defaults: defaults), permissions: permissions)
        shortcuts = ToolShortcutCenter(registrar: .init(register: { _, number in OpaquePointer(bitPattern: Int(number)) }, unregister: { _ in }))
        permissions.requester = .init(
            control: { [weak self] _, _ in self?.asked.append("control") },
            screenRecording: { [weak self] in self?.asked.append("screen") },
            inputMonitoring: { [weak self] in self?.asked.append("input") },
            open: { [weak self] _ in self?.asked.append("open") }
        )
        permissions.refresh()
    }

    deinit {
        try? FileManager.default.removeItem(at: settings)
        try? FileManager.default.removeItem(at: folder)
    }

    func saved(_ feature: ToolFeatureID) -> CaptureDefaults { CaptureDefaults(defaults: defaults, feature: feature) }

    /// Collects the notices; nothing is shown. Hold on to it.
    func listen() -> AppModel {
        let model = AppModel()
        // Open already, so a notice doesn't open the notch.
        model.notchStatus = .opened
        model.notchOpenReason = .click
        context.model = model
        return model
    }

    var outlet: CaptureOutlet {
        CaptureOutlet(
            copyText: { [weak self] in self?.copiedTexts.append($0) },
            copyImage: { [weak self] in self?.copiedImages.append($0) },
            copyFile: { _ in },
            reveal: { [weak self] in self?.revealed += $0 },
            open: { [weak self] in self?.opened.append($0) }
        )
    }

    func files(_ sub: String = "") -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent(sub).path)) ?? []).sorted()
    }
}

enum Drawn {
    /// A picture drawn in memory, top left origin.
    static func image(_ width: Int, _ height: Int, _ draw: (CGContext) -> Void) -> CGImage {
        let context = CaptureFiles.context(width: width, height: height)!
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        draw(context)
        return context.makeImage()!
    }

    static func plain(_ width: Int, _ height: Int, _ color: CGColor = CGColor(srgbRed: 0.2, green: 0.5, blue: 0.9, alpha: 1)) -> CGImage {
        image(width, height) {
            $0.setFillColor(color)
            $0.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
    }

    static func text(_ lines: [String], size: CGFloat = 34, width: Int = 900) -> CGImage {
        image(width, Int(CGFloat(lines.count) * size * 1.8 + size)) { context in
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 5000, height: 5000))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            for (index, line) in lines.enumerated() {
                (line as NSString).draw(
                    at: CGPoint(x: size, y: size * 0.6 + CGFloat(index) * size * 1.8),
                    withAttributes: [.font: NSFont.systemFont(ofSize: size), .foregroundColor: NSColor.black]
                )
            }
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    /// A made-up document window, for renders.
    static func document(_ width: Int = 1200, _ height: Int = 760) -> CGImage {
        image(width, height) { context in
            context.setFillColor(CGColor(gray: 0.97, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.setFillColor(CGColor(srgbRed: 0.88, green: 0.9, blue: 0.95, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width / 4, height: height))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            for (index, line) in ["Quarterly plan", "Account 4417 0092 8831", "Ship the new layout by Friday", "Review with the design team"].enumerated() {
                (line as NSString).draw(at: CGPoint(x: width / 4 + 50, y: 60 + index * 90), withAttributes: [
                    .font: NSFont.systemFont(ofSize: index == 0 ? 48 : 30, weight: index == 0 ? .bold : .regular), .foregroundColor: NSColor.black,
                ])
            }
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    /// Red, green, blue and alpha at a point, top left origin.
    static func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 4)
        let context = CGContext(
            data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
        return bytes
    }
}

struct FakeStill: CaptureStillSource {
    var result: Result<CaptureImage, CaptureFailure>
    func picture(of target: CaptureTarget, options: CaptureStillOptions) async throws -> CaptureImage { try result.get() }
}

// MARK: - Made-up samples

enum FakeSamples {
    /// A gray frame that gets lighter with `index`.
    /// `broken` is in a format no encoder takes, which makes the writer fail
    /// as it does when a disk goes away.
    static func frame(_ size: CGSize, at time: Double, index: Int, broken: Bool = false) -> CMSampleBuffer {
        var buffer: CVPixelBuffer?
        let pixelFormat = broken ? kCVPixelFormatType_DisparityFloat32 : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        CVPixelBufferCreate(nil, Int(size.width), Int(size.height), pixelFormat, [
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ] as CFDictionary, &buffer)
        let pixels = buffer!
        if !broken {
            CVPixelBufferLockBaseAddress(pixels, [])
            memset(CVPixelBufferGetBaseAddressOfPlane(pixels, 0), Int32(40 + index * 6 % 180), CVPixelBufferGetBytesPerRowOfPlane(pixels, 0) * Int(size.height))
            memset(CVPixelBufferGetBaseAddressOfPlane(pixels, 1), 128, CVPixelBufferGetBytesPerRowOfPlane(pixels, 1) * Int(size.height) / 2)
            CVPixelBufferUnlockBaseAddress(pixels, [])
        }
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixels, formatDescriptionOut: &format)
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTime(seconds: time, preferredTimescale: 600_000), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixels, formatDescription: format!, sampleTiming: &timing, sampleBufferOut: &sample)
        return sample!
    }

    /// 1024 samples of a quiet tone. Separate channels, as macOS delivers
    /// the system's sound, unless `integer`, like some USB microphones.
    static func sound(at time: Double, integer: Bool = false) -> CMSampleBuffer {
        let format = integer
            ? AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000, channels: 1, interleaved: true)!
            : AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: false)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024)!
        buffer.frameLength = 1024
        for index in 0..<1024 {
            let value = sin(Double(index) / 1024 * 20 * .pi) * 0.2
            if integer { buffer.int16ChannelData![0][index] = Int16(value * 32_000) } else {
                buffer.floatChannelData![0][index] = Float(value)
                buffer.floatChannelData![1][index] = Float(value)
            }
        }
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 48_000), presentationTimeStamp: CMTime(seconds: time, preferredTimescale: 48_000), decodeTimeStamp: .invalid
        )
        var sample: CMSampleBuffer?
        CMSampleBufferCreate(
            allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil, formatDescription: format.formatDescription,
            sampleCount: 1024, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sample
        )
        CMSampleBufferSetDataBufferFromAudioBufferList(sample!, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, bufferList: buffer.audioBufferList)
        CMSampleBufferSetDataReady(sample!)
        return sample!
    }
}

/// Plays `seconds` of made-up pictures and sound that "happened" just before
/// now, all at once, so tests needn't wait for them.
final class FakeRecordingSource: RecordingSource, @unchecked Sendable {
    let size: CGSize
    let seconds: Double
    let frameRate: Double
    /// Sound that ends before the pictures do.
    var soundSeconds: Double?
    /// The writer fails at the end, with a few more pictures to come.
    var breaks = false
    var startError: CaptureFailure?
    private let lock = NSLock()
    private var request: RecordingRequest?
    private(set) var stops = 0
    private(set) var onStop: (@Sendable () -> Void)?

    init(size: CGSize = CGSize(width: 320, height: 180), seconds: Double = 2, frameRate: Double = 10) {
        self.size = size
        self.seconds = seconds
        self.frameRate = frameRate
    }

    var asked: RecordingRequest? { lock.withLock { request } }
    var isStopped: Bool { lock.withLock { stops > 0 } }

    func prepare(_ request: RecordingRequest) async throws -> CGSize {
        lock.withLock { self.request = request }
        return size
    }

    func start(on queue: DispatchQueue, onSample: @escaping @Sendable (RecordingSample) -> Void, onStop: @escaping @Sendable () -> Void) async throws {
        if let startError { throw startError }
        lock.withLock { self.onStop = onStop }
        let request = asked!
        let start = RecordingClock.now - seconds
        queue.async { [size, seconds, frameRate, soundSeconds, breaks] in
            var events: [(Double, RecordingSample.Kind, Int)] = (0..<Int(seconds * frameRate)).map { (Double($0) / frameRate, .video, $0) }
            let sounds = Int((soundSeconds ?? seconds) * 48_000 / 1024)
            for index in 0..<sounds {
                let time = Double(index) * 1024 / 48_000
                if request.systemAudio { events.append((time, .systemAudio, index)) }
                if request.microphone { events.append((time, .microphone, index)) }
            }
            for (time, kind, index) in events.sorted(by: { $0.0 < $1.0 }) {
                let sample = switch kind {
                case .video: FakeSamples.frame(size, at: start + time, index: index)
                case .systemAudio: FakeSamples.sound(at: start + time)
                case .microphone: FakeSamples.sound(at: start + time, integer: true)
                }
                onSample(RecordingSample(buffer: sample, kind: kind))
                // The encoder isn't given time to keep up in real time here.
                if kind == .video { Thread.sleep(forTimeInterval: 0.002) }
            }
            guard breaks else { return }
            for index in 0..<40 {
                onSample(RecordingSample(buffer: FakeSamples.frame(size, at: start + seconds + Double(index) / 100, index: index, broken: index == 0), kind: .video))
                Thread.sleep(forTimeInterval: 0.01)
            }
        }
    }

    func stop() async { stopNow() }
    func stopNow() { lock.withLock { stops += 1 } }
}

/// A small movie, made with the recorder's own writer.
func makeMovie(
    in folder: URL, name: String = "Clip", seconds: Double = 2, size: CGSize = CGSize(width: 320, height: 180), sound: Bool = true, microphone: Bool = false,
    soundSeconds: Double? = nil
) async throws -> URL {
    let url = folder.appendingPathComponent("\(name).mp4")
    let source = FakeRecordingSource(size: size, seconds: seconds)
    source.soundSeconds = soundSeconds
    let request = RecordingRequest(target: .display(1), systemAudio: sound, microphone: microphone)
    let session = try await RecordingSession(source: source, request: request, format: RecordingFormat(codec: .h264, quality: .high), url: url)
    try await session.start {}
    guard await session.finish() else { throw CaptureFailure.failed }
    return url
}

// MARK: - Renders

/// Draws a view with its Core Animation layers, which `renderToolView`
/// leaves out, over a made-up desktop. Offscreen only.
@MainActor
func renderLayers(_ view: NSView, size: CGSize, name: String, backdrop: CGImage? = nil) throws {
    let window = NSWindow(contentRect: CGRect(x: -20000, y: -20000, width: size.width, height: size.height), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: .darkAqua)
    window.contentView = view
    defer {
        window.contentView = nil
        window.close()
    }
    view.frame = CGRect(origin: .zero, size: size)
    view.wantsLayer = true
    view.layoutSubtreeIfNeeded()
    view.displayIfNeeded()
    CATransaction.flush()
    guard let folder = ProcessInfo.processInfo.environment["NOTCHTUNE_TOOLS_RENDER_DIR"],
          let context = CaptureFiles.context(width: Int(size.width * 2), height: Int(size.height * 2)) else { return }
    context.scaleBy(x: 2, y: 2)
    if let backdrop { context.draw(backdrop, in: CGRect(origin: .zero, size: size)) }
    if view.isFlipped {
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
    }
    view.layer?.render(in: context)
    let data = try CaptureFiles.encode(CaptureImage(image: context.makeImage()!, scale: 2), as: .png)
    try data.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
}
