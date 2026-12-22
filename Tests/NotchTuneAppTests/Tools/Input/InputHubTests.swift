import AppKit
import Foundation
import Testing
@testable import NotchTuneApp

private let ms: UInt64 = 1_000_000

@MainActor
struct InputHubTests {
    /// `withScratchDefaults` for tests that wait.
    private func scratch(_ body: @MainActor (UserDefaults) async throws -> Void) async throws {
        let name = "input-hub-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: scratchSuite(name)))
        defer { defaults.removePersistentDomain(forName: scratchSuite(name)) }
        try await body(defaults)
    }

    @Test
    func makingTheModulesDoesNothing() async throws {
        try await scratch { defaults in
            let rig = InputRig(defaults)
            let modules = InputTools.modules(rig.hub)
            #expect(Set(modules.map(\.id)) == Set(InputTools.features))
            #expect(modules.count == 11)
            #expect(rig.fake.taps.isEmpty && rig.environment.onChange == nil && rig.deviceWatchers == 0)
            #expect(rig.keyboards.writes == 0 && rig.mice.writes == 0)
        }
    }

    @Test(arguments: InputTools.features)
    func onThenOffLeavesNothingBehind(_ feature: ToolFeatureID) async throws {
        try await scratch { defaults in
            let rig = InputRig(defaults)
            rig.hub.settings.assign(ToolShortcut(keyCode: 0, modifiers: .command), to: 3)
            let mice = rig.mice.contents
            let module = try #require(InputTools.modules(rig.hub).first { $0.id == feature })
            module.start()
            module.start()
            await rig.settle()
            if feature != .pointerAcceleration { #expect(!rig.hub.activeTaps.isEmpty) }
            #expect(rig.environment.onChange != nil)
            module.stop()
            module.stop()
            await rig.settle()
            #expect(rig.hub.activeTaps.isEmpty)
            #expect(rig.fake.taps.allSatisfy { !$0.isRunning && $0.stops == 1 })
            #expect(rig.environment.onChange == nil && rig.deviceWatchers == 0)
            #expect(rig.touches.onFrame == nil && rig.touches.change == nil && !rig.clock.isAttached)
            #expect(rig.keyboards.contents == [1: []] && rig.mice.contents == mice)
        }
    }

    @Test
    func eachFeatureUsesOnlyItsOwnTap() async throws {
        try await scratch { defaults in
            let rig = InputRig(defaults)
            let expected: [ToolFeatureID: Set<InputHub.Tap>] = [
                .smoothScroll: [.scroll], .linearScroll: [.scroll], .scrollDirection: [.scroll], .sidewaysScroll: [.scroll],
                .pointerAcceleration: [], .sideButtons: [.buttons], .middleClick: [.buttons], .clickFilter: [.buttons],
                .keyDebounce: [.keys], .superKey: [.keys, .buttons],
                // Nothing to listen for until a button has a job.
                .mouseButtons: [],
            ]
            for (feature, taps) in expected {
                rig.hub.start(feature)
                #expect(rig.hub.activeTaps == taps, "\(feature)")
                rig.hub.stop(feature)
            }
        }
    }

    @Test
    func aWholeScrollFeatureSetSharesOneTap() async throws {
        try await scratch { defaults in
            let rig = InputRig(defaults)
            for feature: ToolFeatureID in [.smoothScroll, .linearScroll, .scrollDirection, .sidewaysScroll] { rig.hub.start(feature) }
            #expect(rig.fake.taps.count == 1)
            #expect(rig.clock.isAttached)
            let tap = try #require(rig.fake.tap("scroll"))
            #expect(tap.send(.scrollWheel, inputWheelEvent(line: (1, 0))).isEmpty)
            #expect(rig.clock.isTicking)
            // Without smooth, linear takes over at once and the clock goes.
            rig.hub.stop(.smoothScroll)
            #expect(!rig.clock.isTicking && !rig.clock.isAttached)
            #expect(rig.fake.taps.count == 1)
            let out = tap.send(.scrollWheel, inputWheelEvent(line: (9, 0)))
            #expect(out.first?.getIntegerValueField(.scrollWheelEventDeltaAxis1) == -3)
        }
    }

    /// The glide's clock went with the old displays: added to it, the next
    /// notches would go nowhere.
    @Test
    func aDisplayChangeMidGlideDoesntSwallowTheWheel() async throws {
        try await scratch { defaults in
            let rig = InputRig(defaults)
            rig.hub.start(.smoothScroll)
            let tap = try #require(rig.fake.tap("scroll"))
            #expect(tap.send(.scrollWheel, inputWheelEvent(line: (1, 0))).isEmpty && rig.clock.isTicking)
            rig.environment.onChange?(.displays)
            #expect(rig.clock.isAttached && !rig.clock.isTicking)
            #expect(tap.send(.scrollWheel, inputWheelEvent(line: (1, 0))).isEmpty)
            #expect(rig.clock.isTicking)
        }
    }

    @Test
    func withoutPermissionItWaitsQuietly() async throws {
        try await scratch { defaults in
            let rig = InputRig(defaults)
            rig.permission.value = .denied
            for feature in InputTools.features { rig.hub.start(feature) }
            await rig.settle()
            #expect(rig.fake.taps.isEmpty)
            // Without its tap a mapped key would be dead.
            #expect(rig.keyboards.contents == [1: []])
            rig.permission.value = .allowed
            rig.environment.onChange?(.trust)
            await rig.settle()
            #expect(rig.hub.activeTaps == [.scroll, .buttons, .keys])
            #expect(rig.keyboards.contents == [1: [.superKey(.capsLock)]])
            #expect(rig.hub.superKeyResult == .mapped)
            // Withdrawn again.
            rig.permission.value = .denied
            rig.environment.onChange?(.trust)
            await rig.settle()
            #expect(rig.hub.activeTaps.isEmpty)
            #expect(rig.keyboards.contents == [1: []])
        }
    }

    @Test(arguments: [InputEnvironmentChange.session, .sleep])
    func lockedOrAsleepEverythingIsHandedBack(_ change: InputEnvironmentChange) async throws {
        try await scratch { defaults in
            let rig = InputRig(defaults)
            for feature in InputTools.features { rig.hub.start(feature) }
            await rig.settle()
            // Holding a middle press and the super key.
            rig.touches.onFrame?(3) { nil }
            rig.fake.now += 60 * ms
            let press = try #require(rig.fake.tap("buttons")).send(.leftMouseDown, inputButtonEvent(.leftMouseDown, 0, time: 1_000 * ms))
            #expect(press.map(\.type) == [.otherMouseDown])
            _ = try #require(rig.fake.tap("keys")).send(.keyDown, inputKeyEvent(SuperKey.triggerKeyCode, down: true, time: 1_000 * ms))
            #expect(rig.hub.keys.isSuperKeyHeld)

            rig.environment.isSessionActive = change != .session
            rig.environment.onChange?(change)
            await rig.settle()
            #expect(rig.hub.activeTaps.isEmpty)
            #expect(rig.fake.posted.map(\.event.type) == [.otherMouseUp])
            #expect(!rig.hub.keys.isSuperKeyHeld && !rig.hub.keys.isArmed)
            #expect(rig.keyboards.contents == [1: []])
            #expect(rig.mice.contents[9]?.values[PointerAcceleration.linearKey]?.raw == 0)
            #expect(rig.touches.onFrame == nil)

            rig.environment.isSessionActive = true
            rig.environment.onChange?(change == .sleep ? .wake : .session)
            await rig.settle()
            #expect(rig.hub.activeTaps == [.scroll, .buttons, .keys])
            #expect(rig.keyboards.contents == [1: [.superKey(.capsLock)]])
            #expect(rig.mice.contents[9]?.values[PointerAcceleration.linearKey]?.raw == 1)
        }
    }

    @Test
    func quittingPutsEverythingBackBeforeItReturns() async throws {
        try await scratch { defaults in
            let rig = InputRig(defaults)
            let modules = InputTools.modules(rig.hub)
            for module in modules { module.start() }
            await rig.settle()
            for module in modules { module.prepareForQuit() }
            #expect(rig.keyboards.contents == [1: []])
            #expect(rig.mice.contents[9]?.values[PointerAcceleration.linearKey]?.raw == 0)
            #expect(rig.hub.activeTaps.isEmpty)
            #expect(defaults.object(forKey: KeyMapper.journalKey) == nil)
            #expect(defaults.object(forKey: PointerAcceleration.journalKey) == nil)
        }
    }

    @Test
    func aCrashIsRepairedEvenWithoutPermission() async throws {
        try await scratch { defaults in
            let crashed = InputRig(defaults)
            crashed.hub.start(.superKey)
            await crashed.settle()
            #expect(crashed.keyboards.contents == [1: [.superKey(.capsLock)]])
            let next = InputRig(defaults, keyboards: crashed.keyboards.contents)
            next.permission.value = .denied
            next.hub.start(.superKey)
            await next.settle()
            #expect(next.keyboards.contents == [1: []])
        }
    }

    @Test
    func anAppOnTheListGetsItsCapsLockBack() async throws {
        try await scratch { defaults in
            let rig = InputRig(defaults)
            rig.hub.settings.superKeyLeavesAlone = [AppIdentity(rawValue: "com.example.game")]
            rig.hub.start(.superKey)
            await rig.settle()
            #expect(rig.hub.superKeyResult == .mapped)
            rig.environment.frontApp = InputApp(pid: 600, bundleID: "com.example.game")
            rig.environment.onChange?(.frontApp)
            await rig.settle()
            #expect(rig.keyboards.contents == [1: []] && rig.hub.superKeyResult == nil)
            rig.environment.frontApp = InputApp(pid: 500, bundleID: "com.example.editor")
            rig.environment.onChange?(.frontApp)
            await rig.settle()
            #expect(rig.keyboards.contents == [1: [.superKey(.capsLock)]])
        }
    }

    @Test
    func aKeyboardConnectedLaterIsMapped() async throws {
        try await scratch { defaults in
            let rig = InputRig(defaults)
            rig.hub.start(.superKey)
            await rig.settle()
            rig.keyboards.contents[2] = .some([])
            rig.onDevice?()
            await rig.settle()
            #expect(rig.keyboards.contents == [1: [.superKey(.capsLock)], 2: [.superKey(.capsLock)]])
        }
    }

    @Test
    func aConflictIsReportedAndTheKeyWorksAsBefore() async throws {
        try await scratch { defaults in
            let theirs = KeyMapping(source: SuperKey.Source.capsLock.usage, destination: 0x7_0000_0029)
            let rig = InputRig(defaults, keyboards: [1: [theirs]])
            rig.hub.start(.superKey)
            await rig.settle()
            #expect(rig.hub.superKeyResult == .conflict)
            #expect(!rig.hub.keys.isArmed)
            let f18 = inputKeyEvent(SuperKey.triggerKeyCode, down: true, time: 1)
            #expect(rig.fake.tap("keys")?.send(.keyDown, f18).count == 1)
            // Another key is free.
            rig.hub.settings.superKey.source = .rightCommand
            await rig.settle()
            #expect(rig.hub.superKeyResult == .mapped)
            #expect(rig.keyboards.contents == [1: [.superKey(.rightCommand), theirs]])
        }
    }

    @Test
    func aPressInProgressIsSeenThrough() async throws {
        try await scratch { defaults in
            let rig = InputRig(defaults)
            rig.hub.settings.assign(ToolShortcut(keyCode: 40, modifiers: .command), to: 3)
            rig.hub.start(.mouseButtons)
            let tap = try #require(rig.fake.tap("buttons"))
            #expect(tap.send(.otherMouseDown, inputButtonEvent(.otherMouseDown, 3, time: 1)).isEmpty)
            rig.hub.stop(.mouseButtons)
            #expect(tap.isRunning)
            #expect(tap.send(.otherMouseUp, inputButtonEvent(.otherMouseUp, 3, time: 2)).isEmpty)
            await rig.settle()
            #expect(!tap.isRunning && rig.hub.activeTaps.isEmpty)
            #expect(rig.fake.posted.map(\.event.type) == [.keyDown, .keyUp])
        }
    }

    @Test
    func aTapMacOSKeepsTurningOffRests() async throws {
        try await scratch { defaults in
            let rig = InputRig(defaults)
            rig.hub.start(.superKey)
            await rig.settle()
            let tap = try #require(rig.fake.tap("keys"))
            tap.request.onLost()
            await rig.settle()
            #expect(!tap.isRunning && !rig.hub.activeTaps.contains(.keys))
            #expect(rig.keyboards.contents == [1: []])
            rig.environment.onChange?(.frontApp)
            #expect(!rig.hub.activeTaps.contains(.keys))
            rig.environment.onChange?(.wake)
            #expect(rig.hub.activeTaps.contains(.keys))
        }
    }

    @Test
    func aTapThatWontStartMeansNothingIsMapped() async throws {
        try await scratch { defaults in
            let rig = InputRig(defaults)
            rig.fake.tapsStart = false
            rig.hub.start(.superKey)
            await rig.settle()
            #expect(rig.hub.activeTaps.isEmpty && rig.keyboards.writes == 0)
            // Not asked for again until NotchTune itself comes to the front.
            let tries = rig.fake.taps.count
            for _ in 0..<5 { rig.environment.onChange?(.frontApp) }
            #expect(rig.fake.taps.count == tries)
            rig.fake.tapsStart = true
            rig.environment.onChange?(.trust)
            #expect(rig.hub.activeTaps == [.keys, .buttons])
        }
    }

    @Test
    func whereTouchesCantBeReadMiddleClickStaysOff() async throws {
        try await scratch { defaults in
            let rig = InputRig(defaults)
            rig.touches.isAvailable = false
            let modules = InputTools.modules(rig.hub).compactMap { $0 as? InputModule }
            #expect(modules.filter { $0.unavailableReason != nil }.map(\.id) == [.middleClick])
            modules.first { $0.id == .middleClick }?.start()
            #expect(rig.hub.running.isEmpty && rig.fake.taps.isEmpty)
        }
    }

    @Test
    func theSharedListReachesTheMouseFeatures() async throws {
        try await scratch { defaults in
            let rig = InputRig(defaults)
            rig.environment.runningApps = [
                InputApp(pid: 500, bundleID: "com.example.cad", bundlePath: "/Applications/CAD.app"),
                InputApp(pid: 501, executablePath: "/Applications/CAD.app/Contents/Helpers/view"),
            ]
            rig.hub.start(.scrollDirection)
            rig.hub.settings.mouseLeavesAlone = [AppIdentity(rawValue: "com.example.cad")]
            let tap = try #require(rig.fake.tap("scroll"))
            for (pid, line) in [(pid_t(500), Int64(1)), (501, 1), (502, -1)] {
                #expect(tap.send(.scrollWheel, inputWheelEvent(line: (1, 0), target: pid)).first?
                    .getIntegerValueField(.scrollWheelEventDeltaAxis1) == line)
            }
            // The app starts again under another number.
            rig.environment.runningApps = [InputApp(pid: 502, bundleID: "com.example.cad")]
            rig.environment.onChange?(.runningApps)
            #expect(tap.send(.scrollWheel, inputWheelEvent(line: (1, 0), target: 502)).first?
                .getIntegerValueField(.scrollWheelEventDeltaAxis1) == 1)
        }
    }

    @Test
    func pickingAButtonTakesOnePressAndEnds() async throws {
        try await scratch { defaults in
            let rig = InputRig(defaults)
            rig.hub.start(.mouseButtons)
            #expect(rig.hub.activeTaps.isEmpty)
            var picked: [Int64] = []
            rig.hub.beginCapture { picked.append($0) }
            #expect(rig.hub.isCapturing && rig.hub.activeTaps == [.buttons, .scroll])
            let tap = try #require(rig.fake.tap("buttons"))
            #expect(tap.send(.otherMouseDown, inputButtonEvent(.otherMouseDown, 5, time: 1)).isEmpty)
            await rig.settle()
            #expect(picked == [5] && !rig.hub.isCapturing)
            #expect(tap.send(.otherMouseUp, inputButtonEvent(.otherMouseUp, 5, time: 2)).isEmpty)
            await rig.settle()
            #expect(rig.hub.activeTaps.isEmpty)
            rig.hub.beginCapture { picked.append($0) }
            rig.hub.stop(.mouseButtons)
            #expect(!rig.hub.isCapturing && rig.hub.activeTaps.isEmpty)
        }
    }

    @Test
    func sideButtonsWaitUntilTheAppIsKnown() async throws {
        try await scratch { defaults in
            let rig = InputRig(defaults) { $0.bundleID == "com.example.browser" }
            rig.fake.appUnder = nil
            rig.hub.start(.sideButtons)
            let tap = try #require(rig.fake.tap("buttons"))
            #expect(tap.send(.otherMouseDown, inputButtonEvent(.otherMouseDown, 3, time: 1)).count == 1)
            #expect(tap.send(.otherMouseUp, inputButtonEvent(.otherMouseUp, 3, time: 2)).count == 1)
            rig.environment.frontApp = InputApp(pid: 700, bundleID: "com.example.browser")
            rig.environment.onChange?(.frontApp)
            try await Task.sleep(for: .milliseconds(80))
            #expect(tap.send(.otherMouseDown, inputButtonEvent(.otherMouseDown, 3, time: 3)).count == 1)
            #expect(tap.send(.otherMouseUp, inputButtonEvent(.otherMouseUp, 3, time: 4)).count == 1)
        }
    }

    @Test
    func theTapActionsGoWhereTheyShould() async throws {
        try await scratch { defaults in
            let rig = InputRig(defaults)
            rig.hub.settings.superKey.tapAction = .inputSource
            rig.hub.start(.superKey)
            await rig.settle()
            let tap = try #require(rig.fake.tap("keys"))
            func press(_ time: UInt64) async {
                _ = tap.send(.keyDown, inputKeyEvent(SuperKey.triggerKeyCode, down: true, time: time * ms))
                _ = tap.send(.keyUp, inputKeyEvent(SuperKey.triggerKeyCode, down: false, time: (time + 80) * ms))
                await rig.settle()
            }
            await press(1_000)
            #expect(rig.inputSourceSwitches == 1)
            rig.hub.settings.superKey.tapAction = .capsLock
            await press(2_000)
            #expect(rig.keyboards.isCapsLockLit)
            await press(3_000)
            #expect(!rig.keyboards.isCapsLockLit)
            rig.hub.settings.superKey.tapAction = .escape
            await press(4_000)
            #expect(rig.fake.posted.map { $0.event.getIntegerValueField(.keyboardEventKeycode) } == [53, 53])
            #expect(rig.fake.posted.allSatisfy { $0.event.flags == [] })
        }
    }

    // MARK: Options

    @Test
    func optionsSurviveARoundTrip() throws {
        withScratchDefaults { defaults in
            #expect(InputSettings(defaults) == InputSettings())
            var settings = InputSettings()
            settings.smooth = .init(step: 80, response: 10, coast: 50)
            settings.linesPerNotch = 7
            settings.reverseVertical = false
            settings.reverseHorizontal = true
            settings.sidewaysKey = .command
            settings.assign(ToolShortcut(keyCode: 40, modifiers: [.command, .shift]), to: 3)
            settings.assign(ToolShortcut(keyCode: 41, modifiers: .control), to: MouseInput.sideWheelLeft)
            settings.dragButton = 4
            settings.dragMovesDesktop = true
            settings.tapFingers = 4
            settings.clickWindow = 60
            settings.keyDebounce = .init(window: 45, keyWindows: [14: 0])
            settings.superKey = .init(source: .rightOption, modifiers: [.maskControl], tapAction: .escape)
            settings.superKeyLeavesAlone = [AppIdentity(rawValue: "com.example.a")]
            settings.mouseLeavesAlone = [AppIdentity(rawValue: "/opt/game ")]
            settings.save(to: defaults, replacing: InputSettings())
            #expect(InputSettings(defaults) == settings)
            #expect(defaults.integer(forKey: "tools.smoothScroll.step") == 80)
        }
    }

    @Test
    func rubbishReadsAsTheDefaults() throws {
        withScratchDefaults { defaults in
            for (key, value) in [
                "tools.smoothScroll.step": 5_000, "tools.smoothScroll.response": "fast", "tools.smoothScroll.coast": -1,
                "tools.linearScroll.lines": 0, "tools.scrollDirection.vertical": "yes", "tools.sidewaysScroll.key": "hyper",
                "tools.mouseButtons.shortcuts": Data("[1]".utf8), "tools.mouseButtons.dragButton": 1,
                "tools.middleClick.tapFingers": 9, "tools.clickFilter.window": 5_000, "tools.keyDebounce.window": -5,
                "tools.keyDebounce.keys": 12, "tools.superKey.key": "f1", "tools.superKey.modifiers": "shift",
                "tools.superKey.tap": "", "tools.superKey.appsToLeaveAlone": "x", InputSettings.sharedAppsKey: [1, 2],
            ] as [String: Any] { defaults.set(value, forKey: key) }
            var read = InputSettings(defaults)
            // A number or word can pass for a list of one.
            read.superKeyLeavesAlone = []
            read.mouseLeavesAlone = []
            #expect(read == InputSettings())
        }
    }

    @Test
    func aButtonHasOneJob() {
        var settings = InputSettings()
        settings.dragButton = 3
        settings.assign(ToolShortcut(keyCode: 40, modifiers: .command), to: 3)
        #expect(settings.dragButton == nil)
        settings.assign(nil, to: 3)
        #expect(settings.buttonShortcuts.isEmpty)
        let good = InputSettings.encodeShortcuts([3: ToolShortcut(keyCode: 40, modifiers: .command)])
        #expect(InputSettings.decodeShortcuts(good).count == 1)
        #expect(InputSettings.decodeShortcuts(Data(#"{"2":{"keyCode":1,"modifiers":0},"x":3,"4":{}}"#.utf8)).isEmpty)
    }

    // MARK: Small parts

    @Test
    func eventTimesAreReadInEitherUnit() {
        let ticks: (numer: UInt64, denom: UInt64) = (125, 3)
        let nowTicks: UInt64 = 24_000_000 * 1_000
        let now: UInt64 = 1_000_000_000_000
        #expect(EventTime.nanoseconds(raw: nowTicks - 24_000, nowTicks: nowTicks, ticks: ticks) == now - 1_000_000)
        #expect(EventTime.nanoseconds(raw: now - 5_000, nowTicks: nowTicks, ticks: ticks) == now - 5_000)
        #expect(EventTime.nanoseconds(raw: 7, nowTicks: 9, ticks: (1, 1)) == 7)
    }

    @Test
    func theWindowUnderThePointer() {
        func window(_ pid: pid_t, _ layer: Int = 0, alpha: Double = 1, x: CGFloat = 0) -> WindowUnderPointer.Window {
            .init(pid: pid, layer: layer, alpha: alpha, frame: CGRect(x: x, y: 0, width: 100, height: 100))
        }
        let windows = [window(1, 25), window(9), window(2, alpha: 0), window(3), window(4)]
        #expect(WindowUnderPointer.owner(at: CGPoint(x: 5, y: 5), in: windows, own: 9) == 3)
        #expect(WindowUnderPointer.owner(at: CGPoint(x: 500, y: 5), in: windows, own: 9) == nil)
    }

    @Test
    func theNextInputSourceWrapsAround() {
        #expect(InputSource.next(after: "a", in: ["a", "b"]) == 1)
        #expect(InputSource.next(after: "b", in: ["a", "b"]) == 0)
        #expect(InputSource.next(after: "?", in: ["a", "b"]) == 0)
        #expect(InputSource.next(after: "a", in: ["a"]) == nil)
    }

    @Test
    func appListsAreCleanedUp() {
        #expect(AppIdentity.decode([" com.a ", "", "com.a", "/x/y "]).map(\.rawValue) == ["com.a", "/x/y "])
        #expect(AppIdentity.decode(nil).isEmpty)
        let apps = [InputApp(pid: 1, bundleID: "com.a", bundlePath: "/A.app", executablePath: "/A.app/Contents/MacOS/A"),
                    InputApp(pid: 2, bundleID: "com.a.helper", executablePath: "/A.app/Contents/Helpers/H"),
                    InputApp(pid: 3, executablePath: "/A.application/x"), InputApp(pid: 4, executablePath: "/x/y ")]
        #expect(AppsToLeaveAlone.processes(AppIdentity.decode(["com.a", "/x/y "]), running: apps) == [1, 2, 4])
        #expect(AppsToLeaveAlone.processes([], running: apps).isEmpty)
    }
}
