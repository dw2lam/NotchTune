import AppKit
import Testing
@testable import NotchTuneApp

struct MusicLaunchJudgeTests {
    private func data(key: Int, state: Int = 0x0A, isRepeat: Bool = false) -> Int { key << 16 | state << 8 | (isRepeat ? 1 : 0) }

    @Test
    func onlyFreshPressesOfMediaKeysCount() {
        for key in 16...20 { #expect(MusicLaunchJudge.isMediaKeyDown(subtype: 8, data1: data(key: key))) }
        #expect(!MusicLaunchJudge.isMediaKeyDown(subtype: 8, data1: data(key: 0)))
        #expect(!MusicLaunchJudge.isMediaKeyDown(subtype: 8, data1: data(key: 16, state: 0x0B)))
        #expect(!MusicLaunchJudge.isMediaKeyDown(subtype: 8, data1: data(key: 16, isRepeat: true)))
        #expect(!MusicLaunchJudge.isMediaKeyDown(subtype: 7, data1: data(key: 16)))
    }

    @Test
    func aKeyExplainsOneLaunch() {
        var judge = MusicLaunchJudge()
        judge.keyPressed(at: 100, musicIsOpen: false)
        let blocked1 = judge.shouldBlock(pid: 1, now: 100.6, sinceUserGesture: 40)
        #expect(blocked1)
        // The same process again, once it's up, and another soon after.
        let blocked2 = judge.shouldBlock(pid: 1, now: 100.9, sinceUserGesture: 40)
        #expect(!blocked2)
        let blocked3 = judge.shouldBlock(pid: 2, now: 101, sinceUserGesture: 40)
        #expect(!blocked3)
    }

    @Test
    func launchesTheUserWantedAreLeftAlone() {
        var judge = MusicLaunchJudge()
        // Siri, a script or a login item: no key.
        let blocked4 = judge.shouldBlock(pid: 1, now: 50, sinceUserGesture: .infinity)
        #expect(!blocked4)
        // A click after the key.
        judge.keyPressed(at: 100, musicIsOpen: false)
        let blocked5 = judge.shouldBlock(pid: 2, now: 101, sinceUserGesture: 0.2)
        #expect(!blocked5)
        // Too long after it.
        judge.keyPressed(at: 200, musicIsOpen: false)
        let blocked6 = judge.shouldBlock(pid: 3, now: 203, sinceUserGesture: 90)
        #expect(!blocked6)
        // Pressed while Music was open: it quits and is opened again.
        judge.keyPressed(at: 300, musicIsOpen: true)
        let blocked7 = judge.shouldBlock(pid: 4, now: 300.5, sinceUserGesture: 90)
        #expect(!blocked7)
        // A launch judged fine isn't judged again once the click is old.
        judge.keyPressed(at: 400, musicIsOpen: false)
        let blocked8 = judge.shouldBlock(pid: 5, now: 400.5, sinceUserGesture: 0.1)
        #expect(!blocked8)
        let blocked9 = judge.shouldBlock(pid: 5, now: 401.5, sinceUserGesture: 1.4)
        #expect(!blocked9)
    }
}

@MainActor
struct MusicBlockerModuleTests {
    @MainActor
    private final class World {
        var allowsTap = true
        var attempts = 0
        var usesMusic = false
        var now: TimeInterval = 100
        var gesture: TimeInterval = 60
        var quit: [pid_t] = []
        var opened: [URL] = []
        var onKey: ((TimeInterval) -> Void)?
        var onLost: (() -> Void)?
        var onLaunch: ((String?, pid_t) -> Void)?

        var system: MusicBlockerModule.System {
            .init(
                watchKeys: { [self] onKey, onLost in
                    attempts += 1
                    guard allowsTap else { return nil }
                    self.onKey = onKey
                    self.onLost = onLost
                    return { MainActor.assumeIsolated { self.onKey = nil } }
                },
                watchLaunches: { [self] onLaunch in
                    self.onLaunch = onLaunch
                    return { MainActor.assumeIsolated { self.onLaunch = nil } }
                },
                musicIsOpen: { false }, now: { self.now }, sinceUserGesture: { self.gesture },
                quit: { self.quit.append($0); return true }, open: { self.opened.append($0) },
                musicTabUsesMusic: { self.usesMusic })
        }

        func press(thenLaunch bundleID: String = "com.apple.Music", pid: pid_t) {
            onKey?(now)
            now += 0.5
            onLaunch?(bundleID, pid)
        }
    }

    /// Permission withdrawn, or another user at the Mac: it used to go on
    /// thinking it was watching, and never tried again.
    @Test
    func itTriesAgainAfterMacOSTakesTheKeysAway() {
        withScratchDefaults { defaults in
            let world = World()
            let module = MusicBlockerModule(context: audioContext(defaults), system: world.system)
            module.start()
            defer { module.stop() }
            world.onLost?()
            #expect(!module.isWatching && world.onKey == nil && world.onLaunch == nil)
            module.watch()
            #expect(module.isWatching && world.attempts == 2)
            world.press(pid: 7)
            #expect(world.quit == [7])
        }
    }

    @Test
    func itQuitsMusicAndOpensTheOtherApp() {
        withScratchDefaults { defaults in
            let world = World()
            let module = MusicBlockerModule(context: audioContext(defaults), system: world.system)
            module.start()
            #expect(module.isWatching)
            world.press(pid: 7)
            #expect(world.quit == [7] && world.opened.isEmpty)
            let app = URL(fileURLWithPath: "/System/Applications/Calculator.app")
            module.setReplacement(app)
            world.press(pid: 8)
            #expect(world.quit == [7, 8] && world.opened.map(\.path) == [app.path])
            // Another app's launch, and Music as its own replacement.
            world.press(thenLaunch: "com.spotify.client", pid: 9)
            #expect(world.quit.count == 2)
            module.setReplacement(URL(fileURLWithPath: "/System/Applications/Music.app"))
            #expect(module.replacement == app)
            module.stop()
            #expect(world.onKey == nil && world.onLaunch == nil && !module.isWatching)
        }
    }

    @Test
    func theMusicTabsOwnPlayerIsLeftAlone() {
        withScratchDefaults { defaults in
            let world = World()
            world.usesMusic = true
            let module = MusicBlockerModule(context: audioContext(defaults), system: world.system)
            module.start()
            world.press(pid: 7)
            #expect(world.quit.isEmpty && module.leavesMusicAlone)
            module.stop()
        }
    }

    /// macOS 27.3 can allow only the apps the user chose.
    @Test
    func chosenAppsOnlyIsSaidToBeTooLittle() {
        withScratchDefaults { defaults in
            let status = LockedBox(PermissionStatus.limited)
            let permissions = PermissionCenter(probe: PermissionProbe(
                status: { _ in status.withLock { $0 } }, notifications: { .allowed }))
            let world = World()
            let module = MusicBlockerModule(
                context: ToolContext(store: ToolFeatureStore(defaults: defaults), permissions: permissions), system: world.system)
            module.start()
            #expect(!module.isWatching && module.needsAllApps && world.attempts == 0)
            status.withLock { $0 = .allowed }
            module.watch()
            #expect(module.isWatching && !module.needsAllApps)
            module.stop()
        }
    }

    @Test
    func withoutPermissionItWaits() {
        withScratchDefaults { defaults in
            let world = World(), isTrusted = LockedBox(false)
            let module = MusicBlockerModule(context: audioContext(defaults, isTrusted: isTrusted), system: world.system)
            module.start()
            #expect(!module.isWatching && world.attempts == 0 && world.onLaunch == nil)
            // Allowed in System Settings, then back to NotchTune, but macOS
            // still refuses the tap: idle, without trying by itself.
            isTrusted.withLock { $0 = true }
            world.allowsTap = false
            module.watch()
            #expect(!module.isWatching && world.attempts == 1 && world.onLaunch == nil)
            world.allowsTap = true
            module.watch()
            #expect(module.isWatching)
            module.stop()
            module.stop()
        }
    }
}
