import CoreAudio
import Foundation
import Testing
@testable import NotchTuneApp

struct MixerLogicTests {
    @Test
    func theCurveFollowsHearing() {
        #expect(MixerLogic.gain(0) == 0 && MixerLogic.gain(0.5) == 0.25 && MixerLogic.gain(1) == 1 && MixerLogic.gain(2) == 4)
        #expect(MixerLogic.gain(-1) == 0 && MixerLogic.gain(.nan) == 1 && MixerLogic.gain(50) == 1)
        #expect(MixerLogic.isUnity(1) && !MixerLogic.isUnity(0.98))
    }

    @Test
    func aHundredPercentMeansUntouched() {
        #expect(MixerLogic.percent(1) == 100)
        #expect(MixerLogic.percent(0.996) == 99 && MixerLogic.percent(1.004) == 101)
        #expect(MixerLogic.percent(.nan) == 0 && MixerLogic.percent(9) == 200)
        #expect(MixerLogic.snapped(0.96, maximum: 2) == 1 && MixerLogic.snapped(1.04, maximum: 2) == 1)
        #expect(MixerLogic.snapped(0.9, maximum: 2) == 0.9 && MixerLogic.snapped(5, maximum: 2) == 2)
    }

    @Test
    func wideOutputsGetTheirLevelBack() {
        #expect(MixerLogic.compensation(outputWidths: []) == 1)
        #expect(MixerLogic.compensation(outputWidths: [2]) == 1)
        #expect(MixerLogic.compensation(outputWidths: [8]) == 4)
        #expect(MixerLogic.compensation(outputWidths: [64]) == 4)
        // Never louder than it was anywhere it plays.
        #expect(MixerLogic.compensation(outputWidths: [8, 2]) == 1)
        #expect(MixerLogic.stereoStreamWidth([2, 8], leftChannel: 2) == 8)
        #expect(MixerLogic.stereoStreamWidth([], leftChannel: 0) == 2)
    }

    /// 100 Safari, 101 its helper, 200 Firefox, 201 a helper detached from
    /// it, 300 a menu bar player, 400 an Apple agent, 500 Discord.
    private var directory: MixerDirectory {
        MixerDirectory(
            app: { pid in
                switch pid {
                case 100: .init(name: "Safari", bundleID: "com.apple.Safari")
                case 200: .init(name: "Firefox", bundleID: "org.mozilla.firefox")
                case 300: .init(name: "Tiny Radio", bundleID: "com.example.radio", isRegular: false)
                case 400: .init(name: "Siri", bundleID: "com.apple.Siri", isRegular: false)
                case 500: .init(name: "Discord", bundleID: "com.hnc.Discord")
                case 600: .init(name: "Old Game", bundleID: nil)
                default: nil
                }
            },
            responsible: { $0 == 101 ? 100 : $0 },
            parent: { $0 == 201 ? 200 : 1 })
    }

    @Test
    func helpersJoinTheirApp() {
        let apps = MixerLogic.apps([
            AudioProcess(object: 9, pid: 101, isPlaying: true, outputWidths: [2]),
            AudioProcess(object: 3, pid: 100, isPlaying: false),
            AudioProcess(object: 4, pid: 201, isPlaying: false),
            AudioProcess(object: 5, pid: 300, isPlaying: true),
            AudioProcess(object: 6, pid: 400, isPlaying: true),
            AudioProcess(object: 7, pid: 500, isPlaying: false),
            AudioProcess(object: 8, pid: 600, isPlaying: false),
            AudioProcess(object: 10, pid: 999, isPlaying: true),
        ], in: directory, ownPid: 1)
        #expect(apps.map(\.name) == ["Discord", "Firefox", "Old Game", "Safari", "Tiny Radio"])
        let safari = apps.first { $0.name == "Safari" }
        #expect(safari?.objects == [3, 9] && safari?.isPlaying == true && safari?.outputWidths == [2])
        #expect(apps.first { $0.name == "Old Game" }?.id == "Old Game")
        #expect(apps.first { $0.name == "Discord" }?.protection == .call)
    }

    @Test
    func thisAppIsNeverListed() {
        #expect(MixerLogic.apps([AudioProcess(object: 3, pid: 101, isPlaying: true)], in: directory, ownPid: 100).isEmpty)
    }

    @Test
    func protectedAppsAreRecognized() {
        #expect(MixerLogic.protection(bundleID: "us.zoom.xos", name: "zoom.us") == .zoom)
        #expect(MixerLogic.protection(bundleID: "com.apple.logic10", name: "Logic Pro") == .proAudio)
        #expect(MixerLogic.protection(bundleID: "com.microsoft.teams2", name: "Microsoft Teams") == .call)
        #expect(MixerLogic.protection(bundleID: "com.microsoft.teamsters", name: "Teamsters") == nil)
        #expect(MixerLogic.protection(bundleID: nil, name: "Music") == nil)
    }

    private func app(_ id: String) -> MixerApp { MixerApp(id: id, name: id, pid: 1) }

    @Test
    func pinsAndOrderKeepAppsThatAreAway() {
        var arrangement = MixerArrangement()
        let apps = ["a", "b", "c", "d"].map(app)
        arrangement.togglePin("c")
        #expect(arrangement.sorted(apps).map(\.id) == ["c", "a", "b", "d"])
        let shown = ["c", "a", "b", "d"]
        #expect(!arrangement.canMove("c", by: 1, shown: shown) && !arrangement.canMove("a", by: -1, shown: shown))
        arrangement.move("b", by: -1, shown: shown)
        #expect(arrangement.sorted(apps).map(\.id) == ["c", "b", "a", "d"])
        // "a" quits; moving the others leaves its place alone.
        arrangement.move("d", by: -1, shown: ["c", "b", "d"])
        #expect(arrangement.sorted(apps).map(\.id) == ["c", "d", "a", "b"])
        #expect(MixerArrangement(data: arrangement.data) == arrangement)
        #expect(MixerArrangement(data: Data("nonsense".utf8)) == MixerArrangement())
    }
}

/// A directory where every process is an app of its own.
private let players = MixerDirectory(
    app: { .init(name: "Player \($0)", bundleID: "com.example.player\($0)") }, responsible: { $0 }, parent: { _ in 1 })

@MainActor
struct VolumeMixerModuleTests {
    private func mixer(_ hardware: FakeAudioHardware, _ defaults: UserDefaults) -> VolumeMixerModule {
        let mixer = VolumeMixerModule(context: audioContext(defaults), hub: audioHub(hardware), directory: players)
        mixer.engines.restDelay = .milliseconds(20)
        return mixer
    }

    private func playing(_ pids: [pid_t], quiet: [pid_t] = []) -> FakeAudioHardware {
        let hardware = FakeAudioHardware()
        hardware[\.processes] = pids.map { AudioProcess(object: AudioObjectID($0), pid: $0, isPlaying: true) }
            + quiet.map { AudioProcess(object: AudioObjectID($0), pid: $0, isPlaying: false) }
        return hardware
    }

    private func app(_ mixer: VolumeMixerModule, _ pid: pid_t) throws -> MixerApp {
        try #require(mixer.apps.first { $0.pid == pid })
    }

    @Test
    func sharedCallOutputRequiresSeparateConsent() async throws {
        try await withAudioDefaults { defaults in
            let hardware = FakeAudioHardware()
            let directory = MixerDirectory(
                app: { $0 == 40 ? .init(name: "FaceTime", bundleID: "com.apple.FaceTime") : nil },
                responsible: { $0 }, parent: { _ in 1 })
            let service = AudioProcess(object: 7, pid: 41, bundleID: "com.apple.avconferenced",
                                       isPlaying: true, outputWidths: [2])
            hardware[\.processes] = [service, AudioProcess(object: 3, pid: 40, isPlaying: false),
                AudioProcess(object: 8, pid: 42, bundleID: "com.apple.avconferenced.other", isPlaying: true)]
            let mixer = VolumeMixerModule(context: audioContext(defaults), hub: audioHub(hardware), directory: directory)
            mixer.start()
            defer { mixer.stop() }
            mixer.setLive(true)
            mixer.setAdjustsCallApps(true)
            await mixer.settle()
            let calls = try #require(mixer.list.shown.first)
            #expect(mixer.apps.count == 1 && calls.pid == 40 && calls.outputWidths == [2])
            #expect(mixer.protection(calls) == .appleCalls)
            mixer.setVolume(0.5, for: calls)
            #expect(mixer.volume(calls.id) == 1)
            mixer.setAdjustsAppleCalls(true)
            mixer.setVolume(0.5, for: calls)
            await mixer.settle()
            #expect(hardware.runningEngines.first?.path.objects == [3, 7])
            hardware[\.processes] = [service]
            await mixer.refresh().value
            await mixer.settle()
            #expect(hardware.runningEngines.first?.path.objects == [7])
            mixer.setAdjustsAppleCalls(false)
            #expect(!mixer.hasAdjustments)
            #expect(await becomesTrue { hardware.runningEngines.isEmpty })
        }
    }

    @Test
    func anAppIsTappedOnlyWhileItDiffers() async throws {
        try await withAudioDefaults { defaults in
            let hardware = playing([40, 41])
            let mixer = mixer(hardware, defaults)
            mixer.start()
            mixer.setLive(true)
            await mixer.settle()
            #expect(mixer.apps.count == 2 && hardware[\.engines].isEmpty)

            mixer.setVolume(0.5, for: try app(mixer, 40))
            await mixer.settle()
            let engine = try #require(hardware.runningEngines.first)
            #expect(hardware.runningEngines.count == 1)
            #expect(engine.path == AudioEnginePath(objects: [40], outputUID: "speakers") && engine.gain == 0.25)

            // A drag changes the gain of the same engine.
            mixer.setVolume(1.5, for: try app(mixer, 40))
            await mixer.settle()
            #expect(engine.gain == 2.25 && hardware[\.engines].count == 1)
            mixer.toggleMute(try app(mixer, 40))
            await mixer.settle()
            #expect(engine.gain == 0 && mixer.volume("com.example.player40") == 1.5)

            // Back to 100%: its own sound again.
            mixer.setVolume(1, for: try app(mixer, 40))
            await mixer.settle()
            #expect(await becomesTrue { hardware.runningEngines.isEmpty })
            mixer.stop()
        }
    }

    @Test
    func anotherOutputNeedsAnEngineAndTheMacsOwnDoesNot() async throws {
        try await withAudioDefaults { defaults in
            let hardware = playing([40])
            let mixer = mixer(hardware, defaults)
            mixer.start()
            mixer.setLive(true)
            await mixer.settle()
            mixer.setOutput("speakers", for: try app(mixer, 40))
            await mixer.settle()
            #expect(hardware[\.engines].isEmpty)

            mixer.setOutput("airpods", for: try app(mixer, 40))
            await mixer.settle()
            #expect(hardware.runningEngines.map(\.path.outputUID) == ["airpods"])
            #expect(hardware.runningEngines.first?.gain == 1)

            // They disconnect: the app goes back to the Mac's output, untouched.
            hardware.change(.devices) { $0.outputs = [.speakers] }
            #expect(await becomesTrue { hardware.runningEngines.isEmpty })
            #expect(mixer.outputNames["airpods"] == "AirPods Pro")
            // And moves again when they return.
            hardware.change(.devices) { $0.outputs = [.speakers, .headphones] }
            #expect(await becomesTrue { hardware.runningEngines.map(\.path.outputUID) == ["airpods"] })
            mixer.stop()
        }
    }

    @Test
    func engineFollowTheMacsOutputWithoutAGap() async throws {
        try await withAudioDefaults { defaults in
            let hardware = playing([40])
            let mixer = mixer(hardware, defaults)
            mixer.start()
            mixer.setLive(true)
            await mixer.settle()
            mixer.setVolume(0.5, for: try app(mixer, 40))
            await mixer.settle()
            hardware.change(.devices) { $0.outputUID = "airpods" }
            #expect(await becomesTrue { hardware.runningEngines.map(\.path.outputUID) == ["airpods"] })
            // The new one waited in silence until the old one stopped.
            let engine = try #require(hardware.runningEngines.first)
            #expect(engine.firstGain == 0 && engine.gain == 0.25)
            mixer.stop()
        }
    }

    @Test
    func nothingIsLeftBehind() async throws {
        try await withAudioDefaults { defaults in
            let hardware = playing([40, 41])
            let mixer = mixer(hardware, defaults)
            mixer.start()
            mixer.start()
            mixer.setLive(true)
            await mixer.settle()
            mixer.setVolume(0.5, for: try app(mixer, 40))
            mixer.toggleMute(try app(mixer, 41))
            await mixer.settle()
            #expect(hardware.runningEngines.count == 2)
            // Stopped before this returns: nothing plays through NotchTune.
            mixer.stop()
            #expect(hardware.runningEngines.isEmpty && !mixer.hub.isWatching)
            #expect(await becomesTrue { hardware[\.observers].isEmpty })
            mixer.stop()

            // The volumes were kept, and come back with the notch closed.
            let again = self.mixer(hardware, defaults)
            again.start()
            #expect(await becomesTrue { hardware.runningEngines.count == 2 })
            #expect(Set(hardware.runningEngines.map(\.gain)) == [0, 0.25])
            again.prepareForQuit()
            #expect(hardware.runningEngines.isEmpty)
        }
    }

    @Test
    func anEngineStillBeingBuiltIsStoppedToo() async throws {
        try await withAudioDefaults { defaults in
            let hardware = playing([40])
            let gate = DispatchSemaphore(value: 0)
            hardware[\.engineGate] = gate
            let mixer = mixer(hardware, defaults)
            mixer.start()
            mixer.setLive(true)
            #expect(await becomesTrue { mixer.apps.count == 1 && mixer.access == .granted })
            mixer.setVolume(0.5, for: try app(mixer, 40))
            #expect(await becomesTrue { hardware[\.buildsStarted] == 1 })
            // It finishes while NotchTune is already stopping.
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(50)) { gate.signal() }
            mixer.stop()
            #expect(hardware[\.engines].count == 1 && hardware.runningEngines.isEmpty)
            // Finished, but the main thread hasn't heard of it yet.
            hardware[\.engineGate] = nil
            let engines = MixerEngines(hardware: hardware)
            let path = AudioEnginePath(objects: [40], outputUID: "speakers")
            for _ in 0..<20 {
                let started = hardware[\.buildsStarted]
                engines.update(["a": .init(path: path, gain: 0.5, isPlaying: true)], outputs: ["speakers"])
                while hardware[\.buildsStarted] == started { await Task.yield() }
                engines.stopAll()
                let isSilent = hardware.runningEngines.isEmpty
                #expect(isSilent && engines.isIdle)
            }
        }
    }

    /// The usual case, all day long: no tap, no listener, no timer.
    @Test
    func withNothingAdjustedNothingRuns() async throws {
        try await withAudioDefaults { defaults in
            let hardware = playing([40])
            let mixer = mixer(hardware, defaults)
            mixer.start()
            await mixer.settle()
            #expect(hardware.watched.isEmpty && mixer.apps.isEmpty && !mixer.hub.isWatching)
            mixer.setLive(true)
            await mixer.settle()
            #expect(hardware.watched == [.devices, .jack(1), .processList, .process(40)] && hardware[\.engines].isEmpty)
            mixer.setLive(false)
            await mixer.settle()
            #expect(hardware.watched.isEmpty)

            // An adjusted app is followed with the notch closed, until reset.
            mixer.setLive(true)
            await mixer.settle()
            mixer.setVolume(0.5, for: try app(mixer, 40))
            mixer.setLive(false)
            await mixer.settle()
            #expect(hardware.watched == [.devices, .jack(1), .processList, .process(40)] && hardware.runningEngines.count == 1)
            mixer.resetAll()
            await mixer.settle()
            #expect(await becomesTrue { hardware.watched.isEmpty && hardware.runningEngines.isEmpty })
            mixer.stop()
        }
    }

    @Test
    func anEngineThatFailsLeavesTheAppAlone() async throws {
        try await withAudioDefaults { defaults in
            let hardware = playing([40])
            hardware[\.enginesWork] = false
            let mixer = mixer(hardware, defaults)
            mixer.start()
            mixer.setLive(true)
            await mixer.settle()
            mixer.setVolume(0.5, for: try app(mixer, 40))
            #expect(await becomesTrue { mixer.engines.failed == ["com.example.player40"] })
            #expect(hardware.runningEngines.isEmpty)
            // Touching it tries again.
            hardware[\.enginesWork] = true
            mixer.setVolume(0.6, for: try app(mixer, 40))
            #expect(await becomesTrue { hardware.runningEngines.count == 1 && mixer.engines.failed.isEmpty })
            mixer.stop()
        }
    }

    @Test
    func aStalledEngineGivesTheSoundBack() async throws {
        try await withAudioDefaults { defaults in
            let hardware = playing([40])
            let mixer = mixer(hardware, defaults)
            mixer.engines.stallWindow = .milliseconds(10)
            mixer.start()
            mixer.setLive(true)
            await mixer.settle()
            mixer.setVolume(0.5, for: try app(mixer, 40))
            await mixer.settle()
            // Stuck, and so is the one that replaces it.
            hardware.runningEngines.first?.isHealthy.withLock { $0 = false }
            #expect(await becomesTrue { hardware[\.engines].count == 2 })
            hardware[\.engines].last?.isHealthy.withLock { $0 = false }
            #expect(await becomesTrue { hardware.runningEngines.isEmpty && !mixer.engines.failed.isEmpty })
            #expect(hardware[\.engines].count == 2)
            mixer.stop()
        }
    }

    /// Two hiccups hours apart aren't an app that can't be adjusted.
    @Test
    func aStallLongAfterAnotherIsStillRepaired() async throws {
        try await withAudioDefaults { defaults in
            let hardware = playing([40])
            let mixer = mixer(hardware, defaults)
            mixer.engines.stallWindow = .milliseconds(10)
            mixer.start()
            mixer.setLive(true)
            await mixer.settle()
            mixer.setVolume(0.5, for: try app(mixer, 40))
            await mixer.settle()
            hardware.runningEngines.first?.isHealthy.withLock { $0 = false }
            #expect(await becomesTrue { hardware[\.engines].count == 2 })
            let second = try #require(hardware[\.engines].last)
            #expect(await becomesTrue { second.signalCycles > 60 })
            second.isHealthy.withLock { $0 = false }
            #expect(await becomesTrue { second.isStopped })
            #expect(await becomesTrue { hardware.runningEngines.count == 1 || !mixer.engines.failed.isEmpty })
            #expect(hardware[\.engines].count == 3 && mixer.engines.failed.isEmpty)
            mixer.stop()
        }
    }

    @Test
    func aChangedFormatGetsANewEngine() async throws {
        try await withAudioDefaults { defaults in
            let hardware = playing([40])
            let mixer = mixer(hardware, defaults)
            mixer.start()
            mixer.setLive(true)
            await mixer.settle()
            mixer.setVolume(0.5, for: try app(mixer, 40))
            await mixer.settle()
            hardware.runningEngines.first?.outputChanged()
            #expect(await becomesTrue { hardware[\.engines].count == 2 && hardware.runningEngines.count == 1 })
            mixer.stop()
        }
    }

    @Test
    func aQuietAppLetsItsOutputSleep() async throws {
        try await withAudioDefaults { defaults in
            let hardware = playing([40])
            let mixer = mixer(hardware, defaults)
            mixer.start()
            mixer.setLive(true)
            await mixer.settle()
            mixer.setVolume(0.5, for: try app(mixer, 40))
            await mixer.settle()
            hardware.change(.process(40)) { $0.processes[0].isPlaying = false }
            // A fresh one, asleep until the app plays.
            #expect(await becomesTrue { hardware[\.engines].count == 2 && hardware.runningEngines.count == 1 })
            mixer.stop()
        }
    }

    /// A drag moves the slider many times a second.
    @Test
    func aDragIsSavedOnceAndNeverLost() async throws {
        try await withAudioDefaults { defaults in
            let mixer = mixer(playing([40]), defaults)
            func saved() -> Double? {
                (defaults.dictionary(forKey: "tools.volumeMixer.volumes") as? [String: Double])?["com.example.player40"]
            }
            mixer.start()
            mixer.setLive(true)
            await mixer.settle()
            let app = try app(mixer, 40)
            let writes = LockedBox(0)
            let observer = NotificationCenter.default.addObserver(
                forName: UserDefaults.didChangeNotification, object: defaults, queue: nil
            ) { _ in writes.withLock { $0 += 1 } }
            defer { NotificationCenter.default.removeObserver(observer) }
            for step in 1...40 { mixer.setVolume(Double(step) / 50, for: app) }
            #expect(await becomesTrue { saved() == 0.8 })
            #expect(writes.withLock { $0 } < 20)
            // Turned off, or quit, right after the last move.
            mixer.setVolume(0.3, for: app)
            mixer.stop()
            #expect(saved() == 0.3)
        }
    }

    @Test
    func macOSAsksOnlyWhenAnAppIsChanged() async throws {
        try await withAudioDefaults { defaults in
            let hardware = playing([40])
            hardware[\.access] = .notAsked
            hardware[\.answer] = .denied
            let mixer = mixer(hardware, defaults)
            mixer.start()
            mixer.setLive(true)
            await mixer.settle()
            #expect(hardware[\.requests] == 0)
            mixer.setVolume(0.5, for: try app(mixer, 40))
            #expect(await becomesTrue { mixer.access == .denied })
            #expect(hardware[\.requests] == 1 && hardware[\.engines].isEmpty)
            // A denied permission isn't asked for again.
            mixer.setVolume(0.4, for: try app(mixer, 40))
            await mixer.settle()
            #expect(hardware[\.requests] == 1 && hardware[\.engines].isEmpty)
            mixer.stop()

            // Nor at launch, with a volume saved.
            hardware[\.access] = .notAsked
            let again = self.mixer(hardware, defaults)
            again.start()
            await again.settle()
            #expect(hardware[\.requests] == 1 && hardware[\.engines].isEmpty)
            again.stop()
        }
    }

    @Test
    func silenceMeansNoPermissionWhenMacOSWontSay() async throws {
        try await withAudioDefaults { defaults in
            let hardware = playing([40])
            hardware[\.access] = .unknown
            let mixer = mixer(hardware, defaults)
            mixer.engines.stallWindow = .milliseconds(30)
            mixer.start()
            mixer.setLive(true)
            await mixer.settle()
            mixer.setVolume(0.5, for: try app(mixer, 40))
            #expect(await becomesTrue { !hardware[\.engines].isEmpty })
            hardware[\.engines].first?.hearsSound.withLock { $0 = false }
            #expect(await becomesTrue { hardware.runningEngines.isEmpty && mixer.access == .denied })
            mixer.stop()
        }
    }

    @Test
    func theListKeepsToWhatMatters() async throws {
        try await withAudioDefaults { defaults in
            let hardware = playing([40], quiet: [41, 42, 43])
            let mixer = mixer(hardware, defaults)
            mixer.start()
            mixer.setLive(true)
            await mixer.settle()
            #expect(mixer.list.shown.map(\.pid) == [40] && mixer.list.quiet.map(\.pid) == [41, 42, 43])
            mixer.togglePin("com.example.player43")
            mixer.setVolume(0.3, for: try app(mixer, 41))
            await mixer.settle()
            #expect(mixer.list.shown.map(\.pid) == [43, 40, 41] && mixer.list.quiet.map(\.pid) == [42])
            // Pausing doesn't make a row jump away.
            hardware.change(.process(40)) { $0.processes[0].isPlaying = false }
            #expect(await becomesTrue { mixer.apps.allSatisfy { !$0.isPlaying } })
            #expect(mixer.list.shown.map(\.pid) == [43, 40, 41])
            // A hidden app is let go of.
            mixer.hide(try app(mixer, 41))
            await mixer.settle()
            #expect(await becomesTrue { hardware.runningEngines.isEmpty })
            #expect(!mixer.list.shown.contains { $0.pid == 41 } && mixer.hidden.count == 1)
            mixer.setShowsQuietApps(true)
            #expect(mixer.list.quiet.isEmpty)
            mixer.stop()
        }
    }

    @Test
    func optionsHoldTheirLimits() async {
        await withAudioDefaults { defaults in
            defaults.set(["com.example.player40": 1.8, "com.example.player41": 77.0], forKey: "tools.volumeMixer.volumes")
            defaults.set("yes", forKey: "tools.volumeMixer.boost")
            let hardware = playing([40, 41])
            let mixer = mixer(hardware, defaults)
            mixer.start()
            await mixer.settle()
            #expect(mixer.allowsBoost && mixer.volume("com.example.player40") == 1.8 && mixer.volume("com.example.player41") == 1)
            #expect(await becomesTrue { hardware.runningEngines.count == 1 })
            mixer.setAllowsBoost(false)
            // 180% is now 100%, which needs no engine.
            #expect(await becomesTrue { hardware.runningEngines.isEmpty })
            mixer.stop()
        }
    }

    @Test
    func anEarlierMacOSSaysSo() async {
        await withAudioDefaults { defaults in
            let hardware = FakeAudioHardware(supportsEngines: false)
            let mixer = VolumeMixerModule(context: audioContext(defaults), hub: audioHub(hardware), directory: players)
            mixer.start()
            mixer.setLive(true)
            await mixer.settle()
            #expect(mixer.unavailableReason != nil && mixer.settingsView == nil && !mixer.isRunning)
            #expect(hardware.watched.isEmpty)
            mixer.stop()
        }
    }
}
