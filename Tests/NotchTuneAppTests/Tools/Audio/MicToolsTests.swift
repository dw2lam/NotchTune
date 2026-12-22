import Foundation
import Testing
@testable import NotchTuneApp

struct MicMuteLogicTests {
    private let both = [MicControl(kind: .mute, element: 0, value: 0), MicControl(kind: .gain, element: 0, value: 0.27)]
    private let levels = [MicControl(kind: .gain, element: 1, value: 0.8), MicControl(kind: .gain, element: 2, value: 0)]

    @Test
    func aMuteSwitchLeavesTheLevelAlone() {
        #expect(MicMuteLogic.silencing(both) == [MicControl(kind: .mute, element: 0, value: 1)])
        #expect(MicMuteLogic.claim(both) == [both[0]])
        #expect(MicMuteLogic.silencing(levels).allSatisfy { $0.value == 0 })
        // Only the channel that changes is remembered.
        #expect(MicMuteLogic.claim(levels) == [levels[0]])
        #expect(MicMuteLogic.claim([]) == nil)
    }

    @Test
    func outcomesAreHonest() {
        #expect(MicMuteLogic.outcome([]) == .unmuted && MicMuteLogic.outcome(both) == .unmuted)
        #expect(MicMuteLogic.outcome([MicControl(kind: .mute, element: 0, value: 1), both[1]]) == .muted)
        #expect(MicMuteLogic.outcome([MicControl(kind: .gain, element: 0, value: 0)]) == .turnedDown)
        let half = [MicControl(kind: .mute, element: 1, value: 1), MicControl(kind: .mute, element: 2, value: 0)]
        #expect(MicMuteLogic.outcome(half) == .unmuted)
    }

    @Test
    func aChangeMadeSinceWins() {
        let claim = [levels[0]]
        #expect(MicMuteLogic.restoring(claim, now: [MicControl(kind: .gain, element: 1, value: 0)]) == claim)
        #expect(MicMuteLogic.restoring(claim, now: [MicControl(kind: .gain, element: 1, value: 0.5)]).isEmpty)
        #expect(MicMuteLogic.restoring(claim, now: []).isEmpty)
    }
}

struct AudioMuteSwitchTests {
    private func writes(channels: UInt32, hasWhole: Bool) -> [UInt32] {
        var written: [UInt32] = []
        let worked = AudioMuteSwitches.set(channels: channels) { element in
            if element == 0, !hasWhole { return false }
            written.append(element)
            return true
        }
        #expect(worked)
        return written
    }

    /// Channels 3 and up of an audio interface stayed live.
    @Test
    func everyChannelIsMuted() {
        #expect(writes(channels: 8, hasWhole: false) == Array(1...8))
        #expect(writes(channels: 8, hasWhole: true) == [0, 1, 2])
        #expect(writes(channels: 1, hasWhole: false) == [1, 2])
        #expect(!AudioMuteSwitches.set(channels: 2) { _ in false })
    }

    @Test
    func oneLiveChannelIsNotMuted() {
        #expect(AudioMuteSwitches.isMuted(whole: nil, channels: [true, true, false]) == false)
        #expect(AudioMuteSwitches.isMuted(whole: nil, channels: [true, true]) == true)
        #expect(AudioMuteSwitches.isMuted(whole: true, channels: [false]) == true)
        #expect(AudioMuteSwitches.isMuted(whole: nil, channels: []) == nil)
    }
}

@MainActor
struct MicToolsModuleTests {
    private func module(
        _ hardware: FakeAudioHardware, _ defaults: UserDefaults, _ shortcuts: ToolShortcutCenter = fakeShortcuts()
    ) -> MicToolsModule {
        MicToolsModule(context: audioContext(defaults), hub: audioHub(hardware), shortcuts: shortcuts)
    }

    private func values(_ hardware: FakeAudioHardware, _ uid: String) -> [Float] {
        hardware[\.mics][uid]?.controls.map(\.value) ?? []
    }

    @Test
    func muteAllAndExactlyBack() async {
        await withAudioDefaults { defaults in
            let hardware = FakeAudioHardware()
            let module = module(hardware, defaults)
            module.start()
            await module.settle()
            await module.toggleMute().value
            #expect(module.isMuted && module.closedActivity?.symbol == "mic.slash.fill")
            #expect(values(hardware, "mic") == [1, 0.27] && values(hardware, "headset") == [0, 0])
            // The headset has no switch, so its silence can't be promised.
            #expect(module.unconfirmed.map(\.device.uid) == ["headset"])
            #expect(module.unconfirmed.first?.outcome == .turnedDown)

            await module.toggleMute().value
            #expect(values(hardware, "mic") == [0, 0.27] && values(hardware, "headset") == [0.8, 0.75])
            #expect(module.closedActivity == nil && module.unconfirmed.isEmpty)
            #expect(defaults.object(forKey: "tools.micTools.claims") == nil)
            module.stop()
        }
    }

    @Test
    func quittingTurnsMicsBackOnAtOnce() async {
        await withAudioDefaults { defaults in
            let hardware = FakeAudioHardware()
            let module = module(hardware, defaults)
            module.start()
            await module.settle()
            await module.setMuted(true).value
            module.prepareForQuit()
            #expect(values(hardware, "mic") == [0, 0.27] && values(hardware, "headset") == [0.8, 0.75])
            #expect(!module.isMuted && !module.hub.isWatching)
            #expect(await becomesTrue { hardware[\.observers].isEmpty })
            #expect(defaults.object(forKey: "tools.micTools.claims") == nil)
        }
    }

    @Test
    func aCrashWhileMutedIsRepaired() async {
        await withAudioDefaults { defaults in
            let hardware = FakeAudioHardware()
            let crashed = module(hardware, defaults)
            crashed.start()
            await crashed.settle()
            await crashed.setMuted(true).value
            #expect(defaults.data(forKey: "tools.micTools.claims") != nil)

            // The headset is away at the next launch, and returns later.
            hardware[\.inputs] = [.builtInMic]
            let module = module(hardware, defaults)
            module.start()
            await module.settle()
            #expect(!module.isMuted && values(hardware, "mic") == [0, 0.27])
            #expect(values(hardware, "headset") == [0, 0])
            hardware.change(.devices) { $0.inputs = [.builtInMic, .headsetMic] }
            #expect(await becomesTrue { values(hardware, "headset") == [0.8, 0.75] })
            #expect(await becomesTrue { defaults.object(forKey: "tools.micTools.claims") == nil })
            module.stop()
        }
    }

    /// Its driver was busy: what it was set to isn't forgotten.
    @Test
    func aMicThatWontUnmuteIsRepairedLater() async {
        await withAudioDefaults { defaults in
            let hardware = FakeAudioHardware()
            let stuck = module(hardware, defaults)
            stuck.restoreDelay = .zero
            stuck.start()
            await stuck.settle()
            await stuck.setMuted(true).value
            hardware[\.mics]["mic"]?.ignoresWrites = true
            await stuck.setMuted(false).value
            #expect(values(hardware, "mic") == [1, 0.27] && values(hardware, "headset") == [0.8, 0.75])
            stuck.stop()
            #expect(defaults.data(forKey: "tools.micTools.claims") != nil)

            hardware[\.mics]["mic"]?.ignoresWrites = false
            let module = module(hardware, defaults)
            module.start()
            #expect(await becomesTrue { values(hardware, "mic") == [0, 0.27] })
            #expect(await becomesTrue { defaults.object(forKey: "tools.micTools.claims") == nil })
            module.stop()
        }
    }

    @Test
    func aMicThatRefusesOnceIsAskedAgain() async {
        await withAudioDefaults { defaults in
            let hardware = FakeAudioHardware()
            let module = module(hardware, defaults)
            module.restoreDelay = .zero
            module.start()
            await module.settle()
            await module.setMuted(true).value
            hardware[\.mics]["mic"]?.refusals = 1
            await module.setMuted(false).value
            #expect(values(hardware, "mic") == [0, 0.27])
            #expect(defaults.object(forKey: "tools.micTools.claims") == nil)
            module.stop()
        }
    }

    /// One channel can't be read while the headset reconnects.
    @Test
    func aChannelThatWasAwayComesBackToo() async {
        await withAudioDefaults { defaults in
            let hardware = FakeAudioHardware()
            let module = module(hardware, defaults)
            module.restoreDelay = .zero
            module.start()
            await module.settle()
            await module.setMuted(true).value
            hardware[\.mics]["headset"]?.controls.removeLast()
            await module.setMuted(false).value
            #expect(values(hardware, "headset") == [0.8])

            hardware[\.mics]["headset"]?.controls.append(MicControl(kind: .gain, element: 2, value: 0))
            await module.setMuted(true).value
            #expect(values(hardware, "headset") == [0, 0])
            await module.setMuted(false).value
            #expect(values(hardware, "headset") == [0.8, 0.75])
            module.stop()
        }
    }

    /// Muted by hand after that, it stays muted.
    @Test
    func aMicSetByHandIsLeftAlone() async {
        await withAudioDefaults { defaults in
            let hardware = FakeAudioHardware()
            let module = module(hardware, defaults)
            module.restoreDelay = .zero
            module.start()
            await module.settle()
            await module.setMuted(true).value
            hardware[\.mics]["mic"]?.ignoresWrites = true
            await module.setMuted(false).value
            hardware[\.mics]["mic"]?.ignoresWrites = false
            module.takeOver()
            hardware.change(.devices) { $0.inputs = [.builtInMic] }
            #expect(await becomesTrue { module.hub.state.inputs.count == 1 })
            await module.settle()
            #expect(values(hardware, "mic") == [1, 0.27])
            module.stop()
        }
    }

    @Test
    func aMicThatConnectsOrUnmutesIsMutedAgain() async {
        await withAudioDefaults { defaults in
            let hardware = FakeAudioHardware()
            hardware[\.inputs] = [.builtInMic]
            let module = module(hardware, defaults)
            module.start()
            await module.settle()
            await module.setMuted(true).value
            hardware.change(.devices) { $0.inputs = [.builtInMic, .headsetMic] }
            #expect(await becomesTrue { values(hardware, "headset") == [0, 0] })
            hardware.change(.micControls(11)) { $0.mics["mic"]?.controls[0].value = 0 }
            #expect(await becomesTrue { values(hardware, "mic") == [1, 0.27] })
            module.stop()
            #expect(values(hardware, "headset") == [0.8, 0.75])
        }
    }

    @Test
    func aMicThatKeepsUnmutingIsNotFoughtForever() async {
        await withAudioDefaults { defaults in
            let hardware = FakeAudioHardware()
            hardware[\.inputs] = [.builtInMic]
            let module = module(hardware, defaults)
            module.start()
            await module.settle()
            module.fightWindow = .seconds(3600)
            await module.setMuted(true).value
            for _ in 0..<3 {
                hardware.change(.micControls(11)) { $0.mics["mic"]?.controls[0].value = 0 }
                #expect(await becomesTrue { values(hardware, "mic").first == 1 })
            }
            hardware.change(.micControls(11)) { $0.mics["mic"]?.controls[0].value = 0 }
            #expect(await becomesTrue { module.unconfirmed.first?.outcome == .unmuted })
            #expect(values(hardware, "mic").first == 0)
            module.stop()
        }
    }

    @Test
    func micsMutedBeforeAndVirtualOnesAreLeftAlone() async {
        await withAudioDefaults { defaults in
            let hardware = FakeAudioHardware()
            hardware[\.inputs] = [.builtInMic, .iPhoneMic, .loopback]
            hardware[\.mics]["mic"]?.controls[0].value = 1
            hardware[\.mics]["loopback"] = .init(controls: [MicControl(kind: .mute, element: 0, value: 0)])
            let module = module(hardware, defaults)
            module.start()
            await module.settle()
            await module.setMuted(true).value
            #expect(values(hardware, "loopback") == [0])
            #expect(module.unconfirmed.map(\.device.uid) == ["iphone"])
            // Used as the microphone, it counts as one.
            hardware.change(.devices) { $0.inputUID = "loopback" }
            #expect(await becomesTrue { values(hardware, "loopback") == [1] })
            await module.setMuted(false).value
            #expect(values(hardware, "mic") == [1, 0.27] && values(hardware, "loopback") == [0])
            module.stop()
        }
    }

    @Test
    func aDriverThatIgnoresTheMuteIsReported() async {
        await withAudioDefaults { defaults in
            let hardware = FakeAudioHardware()
            hardware[\.inputs] = [.builtInMic]
            hardware[\.mics]["mic"]?.ignoresWrites = true
            let module = module(hardware, defaults)
            module.start()
            await module.settle()
            await module.setMuted(true).value
            #expect(module.unconfirmed.first?.outcome == .unmuted)
            module.stop()
        }
    }

    @Test
    func thePreferredMicComesBackButNeverArgues() async {
        await withAudioDefaults { defaults in
            let hardware = FakeAudioHardware()
            let module = module(hardware, defaults)
            module.start()
            await module.settle()
            module.setPreferred("headset")
            #expect(await becomesTrue { hardware[\.inputUID] == "headset" })
            // It leaves, and returns.
            hardware.change(.devices) { $0.inputs = [.builtInMic]; $0.inputUID = "mic" }
            #expect(await becomesTrue { module.hub.state.inputs.count == 1 })
            #expect(module.preferredName == "USB Headset")
            hardware.change(.devices) { $0.inputs = [.builtInMic, .headsetMic] }
            #expect(await becomesTrue { hardware[\.inputUID] == "headset" })
            await module.settle()
            // The user picks another one: that stands.
            await module.use(.builtInMic).value
            await module.settle()
            #expect(hardware[\.inputUID] == "mic")
            module.stop()
        }
    }

    @Test
    func turningItOffGivesTheOriginalInputBack() async {
        await withAudioDefaults { defaults in
            let hardware = FakeAudioHardware()
            defaults.set("headset", forKey: "tools.micTools.preferred")
            let module = module(hardware, defaults)
            module.start()
            #expect(await becomesTrue { hardware[\.inputUID] == "headset" && module.hub.state.inputUID == "headset" })
            module.stop()
            #expect(hardware[\.inputUID] == "mic")
        }
    }

    /// Turned off before the switch to the preferred mic has even begun.
    @Test
    func turningItOffStopsASwitchThatHasNotBegun() async {
        await withAudioDefaults { defaults in
            let hardware = FakeAudioHardware()
            let module = module(hardware, defaults)
            module.start()
            await module.settle()
            module.setPreferred("headset")
            module.stop()
            for _ in 0..<20 { await Task.yield() }
            await module.hub.perform { _ in }
            #expect(hardware[\.inputUID] == "mic")
        }
    }

    /// The switch is on its way to a slow audio daemon, and what the hub
    /// last read still says the old mic is in use.
    @Test
    func turningItOffUndoesASwitchStillUnderWay() async {
        await withAudioDefaults { defaults in
            let hardware = FakeAudioHardware(), daemon = DispatchSemaphore(value: 0)
            let module = module(hardware, defaults)
            module.start()
            await module.settle()
            let busy = Task { await module.hub.perform { _ in daemon.wait() } }
            await Task.yield()
            module.setPreferred("headset")
            for _ in 0..<20 { await Task.yield() }
            #expect(module.hub.state.inputUID == "mic" && hardware[\.inputUID] == "mic")
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { daemon.signal() }
            module.stop()
            await busy.value
            await module.hub.perform { _ in }
            #expect(hardware[\.inputUID] == "mic")
        }
    }

    @Test
    func theOriginalInputComesBackEvenAfterACrash() async {
        await withAudioDefaults { defaults in
            let hardware = FakeAudioHardware()
            defaults.set("headset", forKey: "tools.micTools.preferred")
            let crashed = module(hardware, defaults)
            crashed.start()
            #expect(await becomesTrue { crashed.hub.state.inputUID == "headset" })

            let module = module(hardware, defaults)
            module.start()
            await module.settle()
            #expect(hardware[\.inputUID] == "headset")
            module.stop()
            #expect(hardware[\.inputUID] == "mic")
        }
    }

    /// Another mic was picked while NotchTune wasn't running: what it was
    /// before that no longer matters.
    @Test
    func anInputPickedSinceACrashIsTheOneThatComesBack() async {
        await withAudioDefaults { defaults in
            let hardware = FakeAudioHardware()
            hardware[\.inputs] = [.builtInMic, .headsetMic, .iPhoneMic]
            defaults.set("headset", forKey: "tools.micTools.preferred")
            let crashed = module(hardware, defaults)
            crashed.start()
            #expect(await becomesTrue { crashed.hub.state.inputUID == "headset" })

            hardware[\.inputUID] = "iphone"
            let module = module(hardware, defaults)
            module.start()
            #expect(await becomesTrue { module.hub.state.inputUID == "headset" })
            module.stop()
            #expect(hardware[\.inputUID] == "iphone")
        }
    }

    @Test
    func theSettingsRowFollowsTheShortcut() async {
        await withAudioDefaults { defaults in
            let module = module(FakeAudioHardware(), defaults)
            module.start()
            let shortcut = ToolShortcut(keyCode: 46, modifiers: [.command, .control])
            #expect(redraws { _ = module.shortcut } when: { module.setShortcut(shortcut) })
            #expect(module.shortcut == shortcut)
            #expect(redraws { _ = module.shortcut } when: { module.setShortcut(nil) })
            #expect(module.shortcut == nil)
            module.stop()
        }
    }

    @Test
    func theShortcutTogglesAndIsGivenBack() async {
        await withAudioDefaults { defaults in
            let hardware = FakeAudioHardware(), shortcuts = fakeShortcuts()
            let module = module(hardware, defaults, shortcuts)
            module.start()
            await module.settle()
            #expect(shortcuts.shortcut("micTools.mute") == nil)
            module.setShortcut(ToolShortcut(keyCode: 46, modifiers: [.command, .control]))
            #expect(shortcuts.shortcut("micTools.mute") != nil)
            shortcuts.fire(number: 1)
            #expect(await becomesTrue { values(hardware, "mic").first == 1 })
            #expect(module.tiles.first?.isActive == true)
            module.setShowsInClosedNotch(false)
            #expect(module.closedActivity == nil)
            module.stop()
            #expect(shortcuts.shortcut("micTools.mute") == nil)
        }
    }
}
