import AVFoundation
import SwiftUI
import Testing
@testable import NotchTuneApp

@MainActor
@Suite(.serialized)
struct RecordingTests {
    // MARK: Clock

    @Test
    func pausesLeaveNoGap() {
        let clock = RecordingClock()
        #expect(clock.position(start: 5, duration: 0) == nil, "Nothing before the first picture")
        clock.begin(at: 10)
        #expect(clock.position(start: 9.9, duration: 0) == nil)
        #expect(clock.position(start: 12, duration: 0) == 2)
        #expect(clock.pause(at: 13) && !clock.pause(at: 14))
        #expect(clock.position(start: 15, duration: 0) == nil)
        #expect(clock.elapsed(at: 20) == 3)
        #expect(clock.resume(at: 23) && !clock.resume(at: 24))
        #expect(clock.position(start: 23, duration: 0) == 3)
        #expect(clock.position(start: 22.99, duration: 0.02) == nil, "Sound across the edge goes whole")
        #expect(clock.position(start: 25, duration: 0.02) == 5)
        #expect(clock.elapsed(at: 25) == 5)
        #expect(RecordingClock.label(7.9) == "0:07" && RecordingClock.label(3723) == "1:02:03")
    }

    // MARK: Files

    private func tracks(_ url: URL) async throws -> (duration: Double, video: AVAssetTrack?, sound: [AVAssetTrack]) {
        let asset = AVURLAsset(url: url)
        return try await (asset.load(.duration).seconds, asset.loadTracks(withMediaType: .video).first, asset.loadTracks(withMediaType: .audio))
    }

    @Test(arguments: RecordingFormat.Container.allCases, RecordingFormat.Codec.allCases)
    func aRecordingPlays(container: RecordingFormat.Container, codec: RecordingFormat.Codec) async throws {
        let rig = CaptureRig()
        let url = rig.folder.appendingPathComponent("a.\(container.rawValue)")
        let source = FakeRecordingSource()
        let session = try await RecordingSession(
            source: source, request: RecordingRequest(target: .display(1), systemAudio: true, microphone: true),
            format: RecordingFormat(container: container, codec: codec), url: url
        )
        try await session.start {}
        #expect(await session.finish())
        #expect(await session.finish(), "Asking twice is harmless")
        #expect(source.stops == 1)
        let (duration, video, sound) = try await tracks(url)
        #expect(abs(duration - 2) < 0.4, "\(duration)")
        #expect(sound.count == 2)
        #expect(try await video?.load(.naturalSize) == CGSize(width: 320, height: 180))
        await MediaVideos.joinSound(in: url, container: container)
        let joined = try await tracks(url)
        #expect(joined.sound.count == 1 && joined.video != nil)
        #expect(abs(joined.duration - duration) < 0.2)
        #expect(rig.files() == ["a.\(container.rawValue)"])
    }

    @Test
    func aStillScreenIsAsLongAsItWasRecorded() async throws {
        let rig = CaptureRig()
        // One picture two seconds ago, and nothing since.
        let source = FakeRecordingSource(seconds: 2, frameRate: 0.5)
        let url = rig.folder.appendingPathComponent("still.mp4")
        let session = try await RecordingSession(
            source: source, request: RecordingRequest(target: .display(1)), format: RecordingFormat(), url: url
        )
        try await session.start {}
        #expect(await session.finish())
        #expect(try await tracks(url).duration > 1.8)
    }

    @Test
    func nothingRecordedLeavesNoFile() async throws {
        let rig = CaptureRig()
        let session = try await RecordingSession(
            source: FakeRecordingSource(seconds: 0), request: RecordingRequest(target: .display(1)), format: RecordingFormat(),
            url: rig.folder.appendingPathComponent("empty.mp4")
        )
        try await session.start {}
        #expect(await !session.finish())
        #expect(rig.files().isEmpty)
    }

    // MARK: The module

    final class Room {
        var free: Int64? = 50_000_000_000
        var targetExists = true
        var awake = 0
        /// Its own: every clipboard watcher in the tests stops at the Mac's.
        let workspace = NotificationCenter()
    }

    func module(
        _ rig: CaptureRig, _ room: Room = Room(), source: FakeRecordingSource = FakeRecordingSource(), countdown: Int = 0
    ) -> RecordingModule {
        let module = RecordingModule(
            context: rig.context, outlet: rig.outlet,
            surroundings: .init(
                freeBytes: { _ in room.free }, targetExists: { _ in room.targetExists },
                stayAwake: {
                    room.awake += 1
                    return { room.awake -= 1 }
                },
                workspace: room.workspace
            ),
            showsWindows: false, shortcuts: rig.shortcuts, makeSource: { source },
            pick: { _, done in done(.area(CaptureArea(display: 1, rect: CGRect(x: 0, y: 0, width: 160, height: 90)))) }
        )
        module.start()
        module.options.folder = rig.folder
        module.options.countdown = countdown
        module.options.format.codec = .h264
        return module
    }

    private func plays(_ rig: CaptureRig) async throws -> Bool {
        let name = try #require(rig.files().first)
        return try await AVURLAsset(url: rig.folder.appendingPathComponent(name)).load(.isPlayable)
    }

    private func firstPicture(_ module: RecordingModule) async throws {
        for _ in 0..<1_000 where module.elapsed == 0 {
            module.tick()
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    /// It showed "paused" and went on recording.
    @Test
    func pausingBeforeTheFirstPictureDoesntClaimToPause() async throws {
        let rig = CaptureRig()
        let module = module(rig, source: FakeRecordingSource(seconds: 0))
        module.record(.area)
        await module.settle()
        module.togglePause()
        #expect(module.phase == .recording(isPaused: false))
        module.finish()
        await module.settle()
    }

    @Test
    func recordingStartsStopsAndCleansUp() async throws {
        let rig = CaptureRig(), room = Room(), source = FakeRecordingSource()
        let module = module(rig, room, source: source)
        #expect(module.timer == nil && module.closedActivity == nil && module.tiles.count == 3)
        module.record(.area)
        await module.settle()
        #expect(module.phase == .recording(isPaused: false))
        #expect(module.timer?.tolerance == 0.1 && room.awake == 1)
        #expect(module.closedActivity?.text == "0:00")
        #expect(module.tiles.map(\.id) == ["recording.stop", "recording.pause"])
        #expect(source.asked?.microphone == false && source.asked?.systemAudio == false)
        try await firstPicture(module)
        module.togglePause()
        #expect(module.phase == .recording(isPaused: true))
        module.togglePause()
        module.tick()
        #expect(module.elapsed > 1)
        module.finish()
        #expect(module.timer == nil && room.awake == 0, "Nothing is kept while saving")
        await module.settle()
        #expect(module.phase == .idle && module.closedActivity == nil && source.isStopped)
        #expect(rig.files().count == 1)
        #expect(try await plays(rig))
    }

    @Test
    func quittingMidRecordingKeepsAPlayableFile() async throws {
        let rig = CaptureRig(), room = Room()
        let module = module(rig, room)
        module.options.systemAudio = true
        module.record(.area)
        await module.settle()
        module.prepareForQuit()
        #expect(module.phase == .idle && module.timer == nil && room.awake == 0)
        #expect(rig.files().count == 1)
        #expect(try await plays(rig))
    }

    @Test
    func aLostTargetSleepOrAFullDiskEndsIt() async throws {
        for reason in ["target", "sleep", "disk", "stream"] {
            let rig = CaptureRig(), room = Room(), source = FakeRecordingSource()
            let module = module(rig, room, source: source)
            module.record(.area)
            await module.settle()
            switch reason {
            case "target":
                room.targetExists = false
                for _ in 0..<2 { module.tick() }
            case "disk":
                room.free = 1_000
                for _ in 0..<10 { module.tick() }
            case "sleep":
                room.workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
            default:
                source.onStop?()
                while case .recording = module.phase { await Task.yield() }
            }
            #expect(module.phase == .finishing("Saving"), "\(reason)")
            await module.settle()
            #expect(try await plays(rig), "\(reason)")
        }
    }

    /// A disk that goes away or an encoder that gives up: it ends at once,
    /// and what was already written stays.
    @Test
    func aFailedWriteKeepsWhatWasRecorded() async throws {
        let rig = CaptureRig(), source = FakeRecordingSource(seconds: 24, frameRate: 4), model = rig.listen()
        source.breaks = true
        let module = module(rig, source: source)
        module.record(.area)
        await module.settle()
        #expect(module.phase == .recording(isPaused: false))
        for _ in 0..<500 where module.phase == .recording(isPaused: false) {
            try await Task.sleep(for: .milliseconds(10))
            module.tick()
        }
        #expect(module.phase == .finishing("Saving"))
        module.finish()
        await module.settle()
        #expect(module.phase == .idle)
        let name = try #require(rig.files().first)
        let asset = AVURLAsset(url: rig.folder.appendingPathComponent(name))
        #expect(try await asset.load(.duration).seconds > 9)
        #expect(model.notice?.message.contains("stopped early") == true)
        #expect(model.notice?.message.contains(rig.folder.lastPathComponent) == true)
    }

    @Test
    func aRecordingThatWasLostSaysSo() async throws {
        let rig = CaptureRig()
        #expect(await RecordingModule.earlyEnding(rig.folder.appendingPathComponent("Gone.mp4")) == "Nothing was recorded.")
        let onLostDisk = rig.folder.appendingPathComponent("Lost/Clip.mp4")
        #expect(await RecordingModule.earlyEnding(onLostDisk) == "The recording stopped because it couldn't be saved to “Lost”.")
        let junk = rig.folder.appendingPathComponent("Junk.mp4")
        try Data("x".utf8).write(to: junk)
        #expect(await RecordingModule.earlyEnding(junk).contains("couldn't be saved"))
    }

    /// Some disks answer the first question with 0.
    @Test
    func freeSpaceHasASecondSource() {
        typealias Surroundings = RecordingModule.Surroundings
        #expect(Surroundings.free(important: 9, plain: 5) == 9)
        #expect(Surroundings.free(important: 0, plain: 5) == 5)
        #expect(Surroundings.free(important: nil, plain: 5) == 5)
        #expect(Surroundings.free(important: 0, plain: 0) == 0)
        #expect(Surroundings.free(important: nil, plain: nil) == nil)
        #expect((Surroundings.live.freeBytes(FileManager.default.temporaryDirectory) ?? 0) > 0)
    }

    @Test
    func closingTheTrimmerEndsItsWork() async throws {
        let rig = CaptureRig()
        let module = module(rig)
        let window = module.prepareTrimmer(try await makeMovie(in: rig.folder))
        let model = window.model
        #expect(model.ready.count == 1)
        model.run()
        window.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        await model.settle()
        #expect(rig.files() == ["Clip.mp4"])
        #expect(module.prepareTrimmer(rig.folder.appendingPathComponent("Clip.mp4")) !== window)
    }

    /// Joining two sound tracks can take a while.
    @Test
    func turningItOffWhileSavingEndsWithTheFile() async throws {
        let rig = CaptureRig(), model = rig.listen()
        let module = module(rig)
        module.options.makesGIF = true
        module.options.showsResult = false
        module.record(.area)
        await module.settle()
        module.finish()
        module.stop()
        await module.settle()
        #expect(module.phase == .idle)
        #expect(rig.files().map { ($0 as NSString).pathExtension } == ["mp4"])
        #expect(model.notice == nil)
    }

    @Test
    func turningItOffKeepsTheRecording() async throws {
        let rig = CaptureRig()
        let module = module(rig)
        module.record(.area)
        await module.settle()
        module.stop()
        await module.settle()
        #expect(module.phase == .idle)
        #expect(try await plays(rig))
    }

    @Test
    func theCountdownCanBeCancelled() async {
        let rig = CaptureRig(), source = FakeRecordingSource()
        let module = module(rig, source: source, countdown: 10)
        module.record(.area)
        #expect(module.closedActivity?.endsAt != nil && module.closedActivity?.priority == .countdown)
        module.finish()
        #expect(module.phase == .idle)
        await module.settle()
        #expect(module.phase == .idle && source.asked == nil && rig.files().isEmpty)
    }

    @Test
    func aFailedStartLeavesNothing() async {
        let rig = CaptureRig(), source = FakeRecordingSource()
        source.startError = .notAllowed
        let module = module(rig, source: source)
        module.record(.area)
        await module.settle()
        #expect(module.phase == .idle && module.timer == nil && rig.files().isEmpty)
        let full = Room()
        full.free = 1_000_000
        let other = self.module(rig, full)
        other.record(.area)
        #expect(other.phase == .idle)
    }

    /// Cancelled in the moment before the capture begins: stopping finds
    /// nothing yet, and what starts right after would never end.
    @Test
    func aCancelJustBeforeTheCaptureBeginsStillEndsIt() async throws {
        let rig = CaptureRig(), source = FakeRecordingSource()
        let session = try await RecordingSession(
            source: source, request: RecordingRequest(target: .display(1)), format: RecordingFormat(codec: .h264),
            url: rig.folder.appendingPathComponent("early.mp4")
        )
        _ = await session.finish()
        await #expect(throws: CaptureFailure.self) { try await session.start {} }
        #expect(source.stops == 2)
    }

    @Test
    func theMicrophoneIsAskedForOnlyWhenItsOn() async {
        let rig = CaptureRig(microphone: .denied)
        let module = module(rig)
        module.record(.area)
        #expect(module.isBusy && rig.asked.isEmpty)
        await module.settle()
        module.finish()
        await module.settle()
        module.options.microphone = true
        module.record(.area)
        #expect(!module.isBusy && rig.asked == ["open"])

        let blocked = CaptureRig(screen: .denied)
        let other = self.module(blocked)
        other.record(.area)
        #expect(!other.isBusy && blocked.asked == ["screen"])
    }

    @Test
    func aGIFCanBeMadeToo() async throws {
        let rig = CaptureRig()
        let module = module(rig)
        module.options.makesGIF = true
        module.record(.area)
        await module.settle()
        module.finish()
        await module.settle()
        #expect(rig.files().map { ($0 as NSString).pathExtension }.sorted() == ["gif", "mp4"])
        #expect(module.phase == .idle)
    }

    /// It took the new recording's Stop button and never gave it back.
    @Test
    func aCardsGIFNeverTouchesANewRecording() async throws {
        let rig = CaptureRig()
        let module = module(rig)
        let old = try await makeMovie(in: rig.folder)
        module.record(.area)
        await module.settle()
        await module.makeGIFFromCard(of: old)
        #expect(module.phase == .recording(isPaused: false) && rig.revealed.isEmpty)
        module.finish()
        await module.settle()
        await module.makeGIFFromCard(of: old)
        #expect(module.phase == .idle && rig.revealed.map(\.pathExtension) == ["gif"])
    }

    /// Settings can change while it records; the file is as it was started.
    @Test
    func turningSoundOffMidRecordingStillJoinsIt() async throws {
        let rig = CaptureRig()
        let module = module(rig)
        module.options.systemAudio = true
        module.options.microphone = true
        module.record(.area)
        await module.settle()
        module.options.microphone = false
        module.options.format.container = .mov
        module.finish()
        await module.settle()
        let name = try #require(rig.files().first)
        #expect(name.hasSuffix(".mp4"))
        #expect(try await tracks(rig.folder.appendingPathComponent(name)).sound.count == 1)
    }

    @Test
    func badOptionsReadAsDefaults() {
        let rig = CaptureRig()
        rig.saved(.screenRecording).set("frameRate", 999)
        rig.saved(.screenRecording).set("codec", "divx")
        #expect(RecordingOptions(rig.saved(.screenRecording)) == RecordingOptions())
        var options = RecordingOptions()
        options.format = RecordingFormat(container: .mov, codec: .h264, quality: .high, frameRate: 60)
        options.microphone = true
        options.countdown = 0
        options.save(rig.saved(.screenRecording))
        #expect(RecordingOptions(rig.saved(.screenRecording)) == options)
    }

    // MARK: Renders

    @Test
    func recordingViewsRender() async throws {
        let rig = CaptureRig()
        let counting = module(rig, countdown: 3)
        counting.record(.area)
        let recording = module(CaptureRig())
        recording.record(.area)
        await recording.settle()
        recording.tick()
        try renderToolView(VStack(spacing: 0) {
            RecordingControls(module: counting)
            RecordingControls(module: recording)
        }, name: "recording-controls", width: 260)
        counting.finish()
        recording.finish()
        await recording.settle()
        try renderToolView(HStack(spacing: 10) {
            RecordingResultView(poster: Drawn.document(), file: URL(fileURLWithPath: "/a.mp4"), length: "0:42", size: 8_400_000, actions: .init())
            RecordingResultView(poster: Drawn.document(), file: URL(fileURLWithPath: "/a.mp4"), length: "0:42", size: 8_400_000, actions: .init(), showsButtons: true)
        }, name: "recording-result", width: 560)
        try renderToolView(SettingsCard(title: "Screen Recording") { RecordingSettings(module: module(CaptureRig())) }.settingsTheme(), name: "settings-recording", width: 620)
    }
}
