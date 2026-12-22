import CoreAudio
import SwiftUI
import Testing
@testable import NotchTuneApp

/// Draws every section and options list offscreen, in the states that
/// matter.
@MainActor
struct AudioViewTests {
    private let directory = MixerDirectory(
        app: { pid in AudioViewTests.names[pid].map { .init(name: $0.1, bundleID: $0.0) } }, responsible: { $0 }, parent: { _ in 1 })
    private nonisolated static let names: [pid_t: (String, String)] = [
        90001: ("com.apple.Safari", "Safari"), 90002: ("com.apple.Music", "Music"), 90003: ("com.apple.podcasts", "Podcasts"),
        90004: ("com.hnc.Discord", "Discord"), 90005: ("com.apple.TV", "TV"), 90006: ("com.apple.QuickTimePlayerX", "QuickTime Player"),
    ]

    private func hardware() -> FakeAudioHardware {
        let hardware = FakeAudioHardware()
        hardware[\.outputs] = [.speakers, .headphones, .display]
        hardware[\.inputs] = [.builtInMic, .headsetMic, .iPhoneMic]
        hardware[\.processes] = [90001, 90002, 90003, 90004].map { AudioProcess(object: AudioObjectID($0), pid: $0, isPlaying: true) }
            + [90005, 90006].map { AudioProcess(object: AudioObjectID($0), pid: $0, isPlaying: false) }
        return hardware
    }

    /// Room for a row and its controls, and nothing squeezed to nothing.
    private func expectDrawn(_ size: CGSize, atLeast height: CGFloat) {
        #expect(size.height >= height && size.height < 900)
    }

    @Test
    func mixerCard() async throws {
        try await withAudioDefaults { defaults in
            let hardware = hardware()
            let mixer = VolumeMixerModule(context: audioContext(defaults), hub: audioHub(hardware), directory: directory)
            mixer.start()
            mixer.setLive(true)
            await mixer.settle()
            for app in mixer.apps {
                switch app.name {
                case "Music": mixer.setVolume(0.55, for: app); mixer.setOutput("airpods", for: app); mixer.togglePin(app.id)
                case "Podcasts": mixer.toggleMute(app)
                case "Safari": mixer.setVolume(1.4, for: app)
                default: break
                }
            }
            await mixer.settle()
            expectDrawn(try renderToolView(VolumeMixerCard(module: mixer, isLive: true), name: "audio-mixer"), atLeast: 160)
            mixer.setAllowsBoost(false)
            mixer.setAdjustsCallApps(true)
            mixer.setShowsQuietApps(true)
            await mixer.settle()
            expectDrawn(try renderToolView(VolumeMixerCard(module: mixer, isLive: true), name: "audio-mixer-all"), atLeast: 200)
            mixer.hide(try #require(mixer.apps.first { $0.name == "TV" }))
            expectDrawn(try renderToolView(VStack(spacing: 0) { VolumeMixerSettings(module: mixer) }, name: "audio-mixer-settings"), atLeast: 220)
            mixer.stop()
        }
    }

    @Test
    func mixerCardWithoutPermissionSoundOrSupport() async throws {
        try await withAudioDefaults { defaults in
            let hardware = hardware()
            hardware[\.access] = .denied
            let mixer = VolumeMixerModule(context: audioContext(defaults), hub: audioHub(hardware), directory: directory)
            mixer.start()
            mixer.setLive(true)
            await mixer.settle()
            #expect(await becomesTrue { mixer.access == .denied })
            expectDrawn(try renderToolView(VolumeMixerCard(module: mixer, isLive: true), name: "audio-mixer-denied"), atLeast: 160)
            hardware[\.access] = .granted
            hardware.change(.processList) { $0.processes = [] }
            mixer.setLive(false)
            mixer.setLive(true)
            await mixer.settle()
            #expect(await becomesTrue { mixer.apps.isEmpty && mixer.access == .granted })
            expectDrawn(try renderToolView(VolumeMixerCard(module: mixer, isLive: true), name: "audio-mixer-empty"), atLeast: 60)
            mixer.stop()

            let old = VolumeMixerModule(context: audioContext(defaults), hub: audioHub(FakeAudioHardware(supportsEngines: false)))
            old.start()
            expectDrawn(try renderToolView(VolumeMixerCard(module: old, isLive: true), name: "audio-mixer-old-macos"), atLeast: 60)
            old.stop()
        }
    }

    @Test
    func outputCard() async throws {
        try await withAudioDefaults { defaults in
            let module = OutputSwitcherModule(context: audioContext(defaults), hub: audioHub(hardware()), shortcuts: fakeShortcuts())
            module.start()
            await module.hub.settle()
            expectDrawn(try renderToolView(OutputSwitcherCard(module: module, isLive: true), name: "audio-outputs"), atLeast: 90)
            module.setTurnsDown(true)
            module.setNextShortcut(ToolShortcut(keyCode: 31, modifiers: [.command, .option]))
            module.setHidden(.display, true)
            expectDrawn(try renderToolView(VStack(spacing: 0) { OutputSwitcherSettings(module: module) }, name: "audio-outputs-settings"), atLeast: 300)
            module.stop()
        }
    }

    @Test
    func microphoneCard() async throws {
        try await withAudioDefaults { defaults in
            let module = MicToolsModule(context: audioContext(defaults), hub: audioHub(hardware()), shortcuts: fakeShortcuts())
            module.start()
            await module.settle()
            module.setPreferred("mic")
            expectDrawn(try renderToolView(MicToolsCard(module: module, isLive: true), name: "audio-mic"), atLeast: 90)
            await module.setMuted(true).value
            await module.settle()
            expectDrawn(try renderToolView(MicToolsCard(module: module, isLive: true), name: "audio-mic-muted"), atLeast: 120)
            expectDrawn(try renderToolView(VStack(spacing: 0) { MicToolsSettings(module: module) }, name: "audio-mic-settings"), atLeast: 160)
            module.stop()
        }
    }

    @Test
    func blockerOptions() throws {
        try withScratchDefaults { defaults in
            let system = MusicBlockerModule.System(
                watchKeys: { _, _ in nil }, watchLaunches: { _ in {} }, musicIsOpen: { false }, now: { 0 }, sinceUserGesture: { 0 },
                quit: { _ in false }, open: { _ in }, musicTabUsesMusic: { true })
            let module = MusicBlockerModule(context: audioContext(defaults), system: system)
            expectDrawn(try renderToolView(VStack(spacing: 0) { MusicBlockerSettings(module: module) }, name: "audio-blocker-settings"), atLeast: 100)
        }
    }
}
