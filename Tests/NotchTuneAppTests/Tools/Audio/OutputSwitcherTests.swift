import CoreAudio
import Foundation
import Testing
@testable import NotchTuneApp

struct HeadphoneWatchTests {
    private func state(_ output: AudioDevice?, _ outputs: [AudioDevice]) -> AudioState {
        AudioState(outputs: outputs, outputUID: output?.uid)
    }

    @Test
    func noticesHeadphonesLeavingInAnyOrder() {
        // All at once.
        var watch = HeadphoneWatch()
        let left1 = watch.update(state(.headphones, [.speakers, .headphones]))
        #expect(!left1)
        let left2 = watch.update(state(.speakers, [.speakers]))
        #expect(left2)
        let left3 = watch.update(state(.speakers, [.speakers]))
        #expect(!left3)
        // The device first, then where the sound goes.
        watch = HeadphoneWatch()
        _ = watch.update(state(.headphones, [.speakers, .headphones]))
        let left4 = watch.update(state(nil, [.speakers]))
        #expect(!left4)
        let left5 = watch.update(state(.speakers, [.speakers]))
        #expect(left5)
        // The sound first, then the device.
        watch = HeadphoneWatch()
        _ = watch.update(state(.headphones, [.speakers, .headphones]))
        let left6 = watch.update(state(.speakers, [.speakers, .headphones]))
        #expect(!left6)
        let left7 = watch.update(state(.speakers, [.speakers]))
        #expect(left7)
    }

    @Test
    func aSwitchTheUserMadeIsNotADisconnect() {
        var watch = HeadphoneWatch()
        let start = ContinuousClock.now
        _ = watch.update(state(.headphones, [.speakers, .headphones]), now: start)
        let left8 = watch.update(state(.speakers, [.speakers, .headphones]), now: start)
        #expect(!left8)
        // They're switched off a while later.
        let left9 = watch.update(state(.speakers, [.speakers]), now: start + .seconds(20))
        #expect(!left9)
    }

    @Test
    func theJackOnAnOlderMac() {
        var watch = HeadphoneWatch()
        let jack = AudioDevice(uid: "builtin", object: 1, name: "Built-in Output", transport: .builtIn, isHeadphones: true)
        var speakers = jack
        speakers.isHeadphones = false
        _ = watch.update(state(jack, [jack]))
        let left10 = watch.update(state(speakers, [speakers]))
        #expect(left10)
    }

    @Test
    func headphonesAreKnownByWhatTheySay() {
        let looks = AudioOutputLogic.looksLikeHeadphones
        #expect(looks("Whatever", nil, [kAudioStreamTerminalTypeHeadphones]))
        #expect(!looks("Beats Pill", nil, [kAudioStreamTerminalTypeSpeaker]))
        #expect(looks("Ana’s AirPods Pro", nil, []) && looks("WH-1000XM5", nil, []))
        #expect(looks("Built-in Output", "Headphones", []))
        #expect(!looks("Studio Display Speakers", nil, []) && !looks("MacBook Pro Speakers", "Internal Speakers", []))
    }

    @Test
    func nextGoesAroundAndSkipsHiddenOnes() {
        let outputs = [AudioDevice.speakers, .headphones, .display]
        #expect(AudioOutputLogic.next(after: "speakers", in: outputs, hidden: [])?.uid == "airpods")
        #expect(AudioOutputLogic.next(after: "display", in: outputs, hidden: [])?.uid == "speakers")
        #expect(AudioOutputLogic.next(after: "speakers", in: outputs, hidden: ["airpods"])?.uid == "display")
        #expect(AudioOutputLogic.next(after: "airpods", in: outputs, hidden: ["airpods"])?.uid == "speakers")
        #expect(AudioOutputLogic.next(after: "speakers", in: [.speakers], hidden: []) == nil)
        #expect(AudioOutputLogic.next(after: nil, in: [], hidden: []) == nil)
    }
}

@MainActor
struct OutputSwitcherModuleTests {
    private let key = ToolShortcut(keyCode: 31, modifiers: [.command, .option])

    private func module(
        _ hardware: FakeAudioHardware, _ defaults: UserDefaults, _ shortcuts: ToolShortcutCenter = fakeShortcuts()
    ) -> OutputSwitcherModule {
        OutputSwitcherModule(context: audioContext(defaults), hub: audioHub(hardware), shortcuts: shortcuts)
    }

    @Test
    func shortcutsSwitchAndAreGivenBack() async {
        await withAudioDefaults { defaults in
            let hardware = FakeAudioHardware(), shortcuts = fakeShortcuts()
            hardware[\.outputs] = [.speakers, .headphones, .display]
            let module = module(hardware, defaults, shortcuts)
            module.start()
            await module.hub.settle()
            module.setNextShortcut(key)
            #expect(shortcuts.shortcut("outputSwitcher.next") == key)
            await module.useNext()?.value
            #expect(hardware[\.outputUID] == "airpods" && module.hub.state.outputUID == "airpods")

            let other = ToolShortcut(keyCode: 32, modifiers: [.command, .option])
            module.setShortcut(other, for: "display", name: "Studio Display")
            #expect(shortcuts.shortcut("outputSwitcher.device.display") == other)
            module.stop()
            #expect(shortcuts.shortcut("outputSwitcher.next") == nil && shortcuts.shortcut("outputSwitcher.device.display") == nil)
            #expect(!module.hub.isWatching)
            #expect(await becomesTrue { hardware[\.observers].isEmpty })
            // Saved for next time, and cleared for good when cleared.
            module.start()
            #expect(shortcuts.shortcut("outputSwitcher.device.display") == other)
            module.setShortcut(nil, for: "display", name: "Studio Display")
            #expect(shortcuts.shortcut("outputSwitcher.device.display") == nil && module.shortcutDevices.isEmpty)
            module.stop()
        }
    }

    /// The first switch is still under way at the second press.
    @Test
    func nextPressedTwiceGoesTwoSteps() async {
        await withAudioDefaults { defaults in
            let hardware = FakeAudioHardware()
            hardware[\.outputs] = [.speakers, .headphones, .display]
            let module = module(hardware, defaults)
            module.start()
            await module.hub.settle()
            let first = module.useNext(), second = module.useNext()
            await first?.value
            await second?.value
            #expect(hardware[\.outputUID] == "display")
            // Changed outside NotchTune since: the next one counts from there.
            hardware.change(.devices) { $0.outputUID = "speakers" }
            #expect(await becomesTrue { module.hub.state.outputUID == "speakers" })
            await module.useNext()?.value
            #expect(hardware[\.outputUID] == "airpods")
            module.stop()
        }
    }

    @Test
    func theSettingsRowsFollowTheirShortcuts() async {
        await withAudioDefaults { defaults in
            let module = module(FakeAudioHardware(), defaults)
            module.start()
            let next = OutputSwitcherModule.nextShortcut, display = OutputSwitcherModule.deviceShortcut("display")
            #expect(redraws { _ = module.shortcut(next) } when: { module.setNextShortcut(key) })
            #expect(module.shortcut(next) == key)
            #expect(redraws { _ = module.shortcut(display) } when: { module.setShortcut(key, for: "display", name: "Studio Display") })
            #expect(module.shortcut(display) == key)
            #expect(redraws { _ = module.shortcut(next) } when: { module.setNextShortcut(nil) })
            #expect(module.shortcut(next) == nil)
            module.stop()
            module.start()
            #expect(module.shortcut(next) == nil && module.shortcut(display) == key)
            module.stop()
        }
    }

    @Test
    func theVolumeSliderFollowsTheNewestValue() async {
        await withAudioDefaults { defaults in
            let hardware = FakeAudioHardware()
            let module = module(hardware, defaults)
            module.start()
            await module.hub.settle()
            for step in 1...20 { module.hub.setVolume(Double(step) / 40, .output) }
            #expect(module.hub.state.outputLevel.volume == 0.5)
            await module.hub.settle()
            #expect(hardware[\.volumes]["speakers"] == 0.5)
            #expect(hardware[\.log].count < 20)
            // The bottom of the slider mutes, and leaving it unmutes.
            module.hub.setVolume(0, .output)
            await module.hub.settle()
            #expect(await becomesTrue { hardware[\.mutes]["speakers"] == true })
            module.hub.setVolume(0.3, .output)
            await module.hub.settle()
            #expect(await becomesTrue { hardware[\.mutes]["speakers"] == false })
            module.stop()
        }
    }

    /// With the notch closed only the list of devices is followed, so a
    /// volume key doesn't wake NotchTune.
    @Test
    func theVolumeIsFollowedOnlyOnScreen() async {
        await withAudioDefaults { defaults in
            let hardware = FakeAudioHardware()
            let module = module(hardware, defaults)
            module.start()
            await module.hub.settle()
            #expect(hardware.watched == [.devices, .jack(1)])
            module.hub.setShown(module.id, true)
            await module.hub.settle()
            #expect(hardware.watched == [.devices, .jack(1), .level(1, .output), .level(11, .input)])
            hardware.change(.level(1, .output)) { $0.volumes["speakers"] = 0.35 }
            #expect(await becomesTrue { module.hub.state.outputLevel.volume == 0.35 })
            module.hub.setShown(module.id, false)
            await module.hub.settle()
            #expect(hardware.watched == [.devices, .jack(1)])
            module.stop()
            #expect(await becomesTrue { hardware.watched.isEmpty })
        }
    }

    private func disconnect(_ hardware: FakeAudioHardware) {
        hardware.change(.devices) { $0.outputs = [.speakers]; $0.outputUID = "speakers" }
    }

    private func connect(_ hardware: FakeAudioHardware) {
        hardware.change(.devices) { $0.outputs = [.speakers, .headphones]; $0.outputUID = "airpods" }
    }

    @Test
    func speakersTurnDownAndComeBackEvenAfterARelaunch() async {
        await withAudioDefaults { defaults in
            let hardware = FakeAudioHardware()
            hardware[\.outputUID] = "airpods"
            let module = module(hardware, defaults)
            module.start()
            await module.hub.settle()
            module.setTurnsDown(true)
            disconnect(hardware)
            #expect(await becomesTrue { hardware[\.volumes]["speakers"] == 0.25 })
            // Quitting doesn't make the room loud.
            module.stop()
            #expect(hardware[\.volumes]["speakers"] == 0.25)

            let again = self.module(hardware, defaults)
            again.start()
            await again.hub.settle()
            connect(hardware)
            #expect(await becomesTrue { hardware[\.volumes]["speakers"] == 0.6 })
            again.stop()
        }
    }

    /// One device for both, as on Macs with an older jack.
    @Test
    func unpluggingFromTheJackTurnsDownToo() async {
        await withAudioDefaults { defaults in
            let hardware = FakeAudioHardware()
            var jack = AudioDevice.speakers
            jack.isHeadphones = true
            hardware[\.outputs] = [jack]
            let module = module(hardware, defaults)
            module.start()
            await module.hub.settle()
            module.setTurnsDown(true)
            hardware.change(.jack(1)) { $0.outputs = [.speakers] }
            #expect(await becomesTrue { hardware[\.volumes]["speakers"] == 0.25 })
            module.stop()
        }
    }

    @Test
    func aLevelTheUserChoseSinceStays() async {
        await withAudioDefaults { defaults in
            let hardware = FakeAudioHardware()
            hardware[\.outputUID] = "airpods"
            let module = module(hardware, defaults)
            module.start()
            await module.hub.settle()
            module.setTurnsDown(true)
            module.setTurnDownLevel(0)
            disconnect(hardware)
            #expect(await becomesTrue { hardware[\.volumes]["speakers"] == 0 && hardware[\.mutes]["speakers"] == true })
            hardware.change(.level(1, .output)) { $0.volumes["speakers"] = 0.45; $0.mutes["speakers"] = false }
            connect(hardware)
            #expect(await becomesTrue { module.hub.state.outputUID == "airpods" })
            await module.hub.perform { _ in }
            #expect(hardware[\.volumes]["speakers"] == 0.45)
            module.stop()
        }
    }

    @Test
    func itOnlyEverTurnsDown() async {
        await withAudioDefaults { defaults in
            let hardware = FakeAudioHardware()
            hardware[\.outputUID] = "airpods"
            hardware[\.volumes]["speakers"] = 0.1
            let module = module(hardware, defaults)
            module.start()
            await module.hub.settle()
            module.setTurnsDown(true)
            disconnect(hardware)
            #expect(await becomesTrue { module.hub.state.outputUID == "speakers" })
            await module.hub.settle()
            #expect(hardware[\.volumes]["speakers"] == 0.1 && hardware[\.log].isEmpty)
            module.stop()
        }
    }

    @Test
    func hidingKeepsTheOneInUse() async {
        await withAudioDefaults { defaults in
            let hardware = FakeAudioHardware()
            let module = module(hardware, defaults)
            defaults.set(33, forKey: "tools.outputSwitcher.turnDownLevel")
            module.start()
            await module.hub.settle()
            #expect(module.turnDownLevel == 25)
            module.setHidden(.speakers, true)
            module.setHidden(.headphones, true)
            #expect(module.outputs == [.speakers])
            #expect(module.configurable.map(\.uid) == ["speakers", "airpods"])
            module.setHidden(.headphones, false)
            #expect(module.outputs == [.speakers, .headphones])
            module.stop()
        }
    }
}
