import AVFoundation
import ImageIO
import SwiftUI
import Testing
@testable import NotchTuneApp

@MainActor
@Suite(.serialized)
struct MediaToolsTests {
    func photo(_ rig: CaptureRig, name: String = "Photo", orientation: Int = 1) throws -> URL {
        let url = rig.folder.appendingPathComponent("\(name).jpg")
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, Drawn.document(1200, 600), [
            kCGImagePropertyOrientation: orientation,
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 43.4, kCGImagePropertyGPSLatitudeRef: "N"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "hi"],
        ] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    private func info(_ url: URL) throws -> [CFString: Any] {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        return try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    }

    // MARK: Images

    @Test
    func imagesConvertNextToTheOriginal() async throws {
        let rig = CaptureRig()
        let url = try photo(rig)
        let before = try Data(contentsOf: url)
        for format in MediaImageOptions.Format.allCases {
            let made = try await MediaImages.convert(url, to: nil, options: MediaImageOptions(format: format, resize: .longest, side: 640), progress: MediaProgress())
            if format != .pdf {
                #expect(try info(made)[kCGImagePropertyPixelWidth] as? Int == 640)
                #expect(try info(made)[kCGImagePropertyPixelHeight] as? Int == 320)
            }
        }
        #expect(rig.files() == ["Photo 2.jpg", "Photo.heic", "Photo.jpg", "Photo.pdf", "Photo.png"])
        #expect(try Data(contentsOf: url) == before, "The original is untouched")
    }

    @Test
    func turnedPhotosComeOutUpright() async throws {
        let rig = CaptureRig()
        let made = try await MediaImages.convert(photo(rig, orientation: 6), to: nil, options: MediaImageOptions(), progress: MediaProgress())
        let info = try info(made)
        #expect(info[kCGImagePropertyPixelWidth] as? Int == 600 && info[kCGImagePropertyPixelHeight] as? Int == 1200)
        #expect((info[kCGImagePropertyOrientation] as? Int ?? 1) == 1)
    }

    @Test
    func locationGoesWhenAsked() async throws {
        let rig = CaptureRig()
        let url = try photo(rig)
        let kept = try await MediaImages.convert(url, to: nil, options: MediaImageOptions(), progress: MediaProgress())
        #expect(try info(kept)[kCGImagePropertyGPSDictionary] != nil)
        let stripped = try await MediaImages.convert(url, to: nil, options: MediaImageOptions(stripsMetadata: true), progress: MediaProgress())
        #expect(try info(stripped)[kCGImagePropertyGPSDictionary] == nil)
        #expect((try info(stripped)[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifUserComment] == nil)
    }

    @Test
    func aWatermarkLandsInItsCorner() throws {
        let plain = Drawn.plain(800, 400, CGColor(srgbRed: 0.1, green: 0.2, blue: 0.4, alpha: 1))
        let marked = try MediaImages.render(plain, options: MediaImageOptions(watermark: "NotchTune", place: .topLeft, opacity: 1))
        func isBright(_ xs: Range<Int>, _ ys: Range<Int>) -> Bool {
            ys.contains { y in xs.contains { Drawn.pixel(marked, $0, y)[0] > 200 } }
        }
        #expect(isBright(14..<120, 20..<30))
        #expect(!isBright(600..<790, 370..<390))
    }

    // MARK: Video

    @Test
    func videoIsConvertedCutAndSilenced() async throws {
        let rig = CaptureRig()
        let url = try await makeMovie(in: rig.folder)
        let options = MediaVideoOptions(container: .mov, codec: .hevc, quality: .small, maxSide: 0, maxFrameRate: 5, keepsSound: false)
        let made = try await MediaVideos.convert(url, to: nil, options: options, trim: MediaTrim(start: 0.5, end: 1.5), progress: MediaProgress())
        #expect(made.lastPathComponent == "Clip.mov")
        let source = try await MediaTranscoder.Source(made)
        #expect(abs(source.duration - 1) < 0.25, "\(source.duration)")
        #expect(source.sound.isEmpty && source.frameRate < 6.5)

        let cut = try await MediaVideos.convert(url, to: nil, options: MediaVideoOptions(quality: .original), trim: MediaTrim(start: 0, end: 1), progress: MediaProgress())
        #expect(cut.lastPathComponent == "Clip 2.mp4")
        let short = try await MediaTranscoder.Source(cut)
        #expect(abs(short.duration - 1) < 0.25 && short.sound.count == 1)
        let quiet = try await MediaVideos.convert(url, to: nil, options: MediaVideoOptions(quality: .original, keepsSound: false), trim: nil, progress: MediaProgress())
        #expect(try await MediaTranscoder.Source(quiet).sound.isEmpty)
    }

    /// The writer waits for the sound, so it has to hear there's none.
    @Test
    func aCutPastTheSoundStillFinishes() async throws {
        let rig = CaptureRig()
        let url = try await makeMovie(in: rig.folder, seconds: 8, soundSeconds: 1)
        let deadline = Date.now.addingTimeInterval(20)
        let progress = MediaProgress(isCancelled: { Date.now > deadline })
        let made = try await MediaVideos.convert(url, to: nil, options: MediaVideoOptions(), trim: MediaTrim(start: 3, end: 8), progress: progress)
        #expect(abs(try await MediaTranscoder.Source(made).duration - 5) < 0.4)
    }

    @Test
    func aTargetSizeIsKept() async throws {
        let rig = CaptureRig()
        let url = try await makeMovie(in: rig.folder, seconds: 3, size: CGSize(width: 640, height: 360))
        let made = try await MediaVideos.convert(url, to: nil, options: MediaVideoOptions(quality: .target, targetMB: 5), trim: nil, progress: MediaProgress())
        #expect(MediaFiles.size(made) <= 5_000_000)
        let source = CGSize(width: 3840, height: 2160)
        let plan = try #require(MediaSizePlan.fitting(bytes: 10_000_000, seconds: 60, source: source, frameRate: 30, hasSound: true))
        #expect(plan.size.width < 1920 && Double(plan.videoRate + plan.soundRate) * 60 / 8 < 10_000_000)
        #expect(MediaSizePlan.fitting(bytes: 5_000_000, seconds: 7200, source: source, frameRate: 30, hasSound: true) == nil)
        #expect(MediaVideos.bitRate(for: MediaVideoOptions(), sourceRate: 900_000, frameRate: 30, size: source) == 900_000, "Never more than the source")
    }

    @Test
    func soundIsTakenOut() async throws {
        let rig = CaptureRig()
        let url = try await makeMovie(in: rig.folder)
        for format in MediaSoundFormat.allCases {
            let made = try await MediaVideos.sound(url, to: nil, format: format, trim: nil, progress: MediaProgress())
            let file = try AVAudioFile(forReading: made)
            #expect(abs(Double(file.length) / file.fileFormat.sampleRate - 2) < 0.3)
        }
        let silent = try await makeMovie(in: rig.folder, name: "Silent", sound: false)
        await #expect(throws: MediaFailure.noSound) {
            try await MediaVideos.sound(silent, to: nil, format: .m4a, trim: nil, progress: MediaProgress())
        }
        #expect(rig.files() == ["Clip.m4a", "Clip.mp4", "Clip.wav", "Silent.mp4"])
    }

    @Test
    func aGIFHasEveryFrameAndItsLength() async throws {
        let rig = CaptureRig()
        let url = try await makeMovie(in: rig.folder)
        for loops in [true, false] {
            let made = try await MediaVideos.gif(url, to: nil, options: MediaGIFOptions(width: 160, frameRate: 10, loops: loops), trim: MediaTrim(start: 0, end: 1.5), progress: MediaProgress())
            let source = try #require(CGImageSourceCreateWithURL(made as CFURL, nil))
            let count = CGImageSourceGetCount(source)
            #expect(count >= 14 && count <= 15, "\(count)")
            let seconds = (0..<count).reduce(0.0) { total, index in
                let gif = (CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any])?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
                return total + (gif?[kCGImagePropertyGIFDelayTime] as? Double ?? 0)
            }
            #expect(abs(seconds - 1.5) < 0.15, "\(seconds)")
            #expect(CGImageSourceCreateImageAtIndex(source, 0, nil)?.width == 160)
            #expect((try Data(contentsOf: made).range(of: Data("NETSCAPE2.0".utf8)) != nil) == loops)
        }
    }

    @Test
    func aCancelledJobLeavesNothing() async throws {
        let rig = CaptureRig()
        let url = try await makeMovie(in: rig.folder)
        let progress = MediaProgress(isCancelled: { true })
        await #expect(throws: MediaFailure.cancelled) { try await MediaVideos.convert(url, to: nil, options: MediaVideoOptions(), trim: nil, progress: progress) }
        await #expect(throws: MediaFailure.cancelled) { try await MediaVideos.gif(url, to: nil, options: MediaGIFOptions(), trim: nil, progress: progress) }
        #expect(rig.files() == ["Clip.mp4"])
        let junk = rig.folder.appendingPathComponent("junk.mp4")
        try Data("nope".utf8).write(to: junk)
        await #expect(throws: MediaFailure.unreadable) { try await MediaVideos.convert(junk, to: nil, options: MediaVideoOptions(), trim: nil, progress: MediaProgress()) }
    }

    // MARK: The window's model

    @Test
    func theModelRunsEveryFileAndShowsProgress() async throws {
        let rig = CaptureRig()
        let model = MediaToolsModel(saved: rig.saved(.mediaTools), outlet: rig.outlet)
        let first = try photo(rig), second = try photo(rig, name: "Other"), movie = try await makeMovie(in: rig.folder)
        #expect(!model.add([rig.folder.appendingPathComponent("notes.txt")]))
        #expect(model.add([first, second, movie, first]))
        #expect(model.items.count == 3 && model.operations == [.image, .text, .video, .gif, .sound])
        model.operation = .image
        #expect(model.ready.count == 2)
        let output = rig.folder.appendingPathComponent("out")
        model.folder = output
        model.run()
        #expect(model.isRunning && !model.add([first]))
        await model.settle()
        #expect(!model.isRunning && model.progress == 1)
        #expect(rig.files("out") == ["Other.jpg", "Photo.jpg"])
        #expect(rig.revealed.count == 2)

        model.operation = .text
        model.run()
        await model.settle()
        let text = try String(contentsOf: output.appendingPathComponent("Photo.txt"), encoding: .utf8)
        #expect(text.contains("Quarterly plan"))

        model.operation = .gif
        model.run()
        model.cancel()
        await model.settle()
        #expect(!model.isRunning && !rig.files("out").contains("Clip.gif"))
        model.remove(model.items[2].id)
        #expect(model.operation == .image)
    }

    @Test
    func theModuleHoldsNothingUntilOpened() {
        let rig = CaptureRig()
        let module = MediaToolsModule(context: rig.context, outlet: rig.outlet, shortcuts: rig.shortcuts)
        module.start()
        #expect(module.model == nil && module.closedActivity == nil)
        #expect(module.prepare() === module.prepare())
        module.stop()
        #expect(module.model == nil)
        #expect(MediaTrim.sane(MediaTrim(start: 5, end: 2), duration: 10) == MediaTrim(start: 0, end: 10))
        #expect(MediaFileRow.saving(from: 100, to: 38) == ", 62% smaller" && MediaFileRow.saving(from: 10, to: 20).isEmpty)
    }

    @Test
    func theSummaryCountsWhatFailed() {
        #expect(MediaToolsModule.summary(made: 1, of: 1) == "Converted 1 file.")
        #expect(MediaToolsModule.summary(made: 5, of: 5) == "Converted 5 files.")
        #expect(MediaToolsModule.summary(made: 3, of: 5) == "Converted 3 of 5 files.")
        #expect(MediaToolsModule.summary(made: 0, of: 5) == "The files couldn't be converted.")
    }

    @Test
    func theTrimmerKnowsWhatItCantOpen() async throws {
        let rig = CaptureRig()
        let junk = rig.folder.appendingPathComponent("Broken.mp4")
        try Data("x".utf8).write(to: junk)
        #expect(await !MediaTrimSheet.plays(junk))
        let movie = try await makeMovie(in: rig.folder)
        #expect(await MediaTrimSheet.plays(movie))
    }

    @Test
    func optionsPersist() {
        let rig = CaptureRig()
        let model = MediaToolsModel(saved: rig.saved(.mediaTools), outlet: rig.outlet)
        model.image.format = .heic
        model.video.targetMB = 50
        model.gif.loops = false
        let again = MediaToolsModel(saved: rig.saved(.mediaTools), outlet: rig.outlet)
        #expect(again.image.format == .heic && again.video.targetMB == 50 && !again.gif.loops)
    }

    @Test
    func theWindowRenders() async throws {
        let rig = CaptureRig()
        let empty = MediaToolsModel(saved: rig.saved(.mediaTools), outlet: rig.outlet)
        try renderLayers(NSHostingView(rootView: MediaToolsView(model: empty)), size: MediaToolsView.size, name: "media-empty")
        let model = MediaToolsModel(saved: rig.saved(.mediaTools), outlet: rig.outlet)
        let movie = try await makeMovie(in: rig.folder, name: "Demo of the new layout")
        let junk = rig.folder.appendingPathComponent("Broken.png")
        try Data("x".utf8).write(to: junk)
        model.add([try photo(rig), junk, movie])
        model.image.watermark = "© 2026"
        model.run()
        await model.settle()
        model.setTrim(MediaTrim(start: 0.5, end: 1.6), for: model.items[2].id)
        try renderLayers(NSHostingView(rootView: MediaToolsView(model: model)), size: MediaToolsView.size, name: "media-images")
        model.operation = .video
        try renderLayers(NSHostingView(rootView: MediaToolsView(model: model)), size: MediaToolsView.size, name: "media-video")
    }
}
