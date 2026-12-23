import Foundation
import Testing
import NotchTuneFanKit
@testable import NotchTuneApp

/// The helper's command handler (ownership, reset on disconnect, watchdog),
/// its XPC protocol on an anonymous listener, the client requirement, and
/// the install scripts.
struct FanCommandHandlerTests {
    final class ChangeLog: @unchecked Sendable {
        private let lock = NSLock()
        private var _values: [Bool] = []
        var values: [Bool] { lock.withLock { _values } }
        func append(_ value: Bool) { lock.withLock { _values.append(value) } }
    }

    private func handler(_ smc: FakeSMC, clock: FakeClock) -> FanCommandHandler {
        FanCommandHandler(engine: .testing(smc, clock: clock), watchdogInterval: 15, now: { clock.now })
    }

    @Test
    func theOwnersDisconnectPutsEveryFanBack() {
        let smc = FakeSMC.appleSilicon()
        let clock = FakeClock()
        let handler = handler(smc, clock: clock)
        let app = UUID()
        let response = handler.setTarget(from: app, fan: 0, rpm: 5000)
        #expect(response.error == nil)
        #expect(response.snapshot?.fans[0].isManual == true)
        #expect(handler.currentOwner == app)

        // Someone else connecting and leaving changes nothing.
        let other = UUID()
        _ = handler.readFans(from: other)
        handler.clientDisconnected(other)
        #expect(smc.value("F0md") == 1)
        #expect(handler.currentOwner == app)

        handler.clientDisconnected(app)
        #expect(smc.value("F0md") == 0)
        #expect(!handler.isManual)
        #expect(handler.currentOwner == nil)
    }

    @Test
    func theWatchdogResetsAfterSilenceButNotWhileTheAppTalks() {
        let smc = FakeSMC.appleSilicon()
        let clock = FakeClock()
        let handler = handler(smc, clock: clock)
        let app = UUID()
        let changes = ChangeLog()
        handler.onManualChange = { manual in changes.append(manual) }
        _ = handler.setTarget(from: app, fan: 1, rpm: 4000)

        for _ in 0..<10 {
            clock.now = clock.now.addingTimeInterval(2)
            _ = handler.readFans(from: app)
            #expect(!handler.watchdogCheck())
        }
        // A stranger's reads don't count as the app's heartbeat.
        clock.now = clock.now.addingTimeInterval(10)
        _ = handler.readFans(from: UUID())
        #expect(!handler.watchdogCheck())
        clock.now = clock.now.addingTimeInterval(6)
        #expect(handler.watchdogCheck())
        #expect(smc.value("F1md") == 0)
        #expect(changes.values == [true, false])
    }

    @Test
    func startUpAndShutDownHandBackWhateverIsManual() {
        let smc = FakeSMC.appleSilicon(lowercaseMode: false, ftst: true)
        smc.set("F0Md", type: "ui8 ", size: 1, value: 1)
        smc.set("Ftst", type: "ui8 ", size: 1, value: 1)
        let clock = FakeClock()
        let handler = handler(smc, clock: clock)
        handler.startUp()
        #expect(smc.value("F0Md") == 0)
        #expect(smc.value("Ftst") == 0)

        _ = handler.setTarget(from: UUID(), fan: 1, rpm: 3000)
        #expect(smc.value("F1Md") == 1)
        handler.shutDown()
        #expect(smc.value("F1Md") == 0)
        #expect(smc.value("Ftst") == 0)
    }

    /// No watchdog comes after an uninstall, and the app may still be talking.
    @Test
    func shuttingDownKeepsTryingAndTakesNoMoreFans() {
        let smc = FakeSMC.appleSilicon()
        let clock = FakeClock()
        let handler = handler(smc, clock: clock)
        let app = UUID()
        _ = handler.setTarget(from: app, fan: 0, rpm: 3000)
        smc.failWrite = { $0 == "F0md" ? .smc(SMCError.badCommand) : nil }
        clock.onSleep = { if clock.sleeps == 12 { smc.failWrite = nil } }
        let start = clock.now
        handler.shutDown()
        #expect(smc.value("F0md") == 0)
        #expect(clock.now.timeIntervalSince(start) < 4)

        #expect(handler.setTarget(from: app, fan: 1, rpm: 3000).error != nil)
        #expect(handler.setMode(from: app, fan: 1, manual: true).error != nil)
        #expect(smc.value("F1md") == 0)
        #expect(!handler.isManual)
    }

    /// launchd gives a helper 5 s to stop, and a first unlock can take 10.
    @Test
    func shuttingDownDoesntWaitForAnUnlock() {
        let smc = FakeSMC.appleSilicon(lowercaseMode: false, ftst: true)
        smc.modeWritesIgnoredAfterUnlock = .max
        let clock = FakeClock()
        let handler = handler(smc, clock: clock)
        let done = DispatchSemaphore(value: 0)
        clock.onSleep = {
            guard clock.sleeps == 3 else { return }
            Thread.detachNewThread {
                handler.shutDown()
                done.signal()
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
        #expect(handler.setTarget(from: UUID(), fan: 0, rpm: 3000).error != nil)
        #expect(done.wait(timeout: .now() + 60) == .success)
        #expect(clock.sleeps < 10)
        #expect(smc.value("Ftst") == 0)
        #expect(!handler.isManual)
    }

    /// The SMC can refuse the write that hands a fan back.
    @Test(arguments: ["disconnect", "reset", "automatic"])
    func aFanThatCouldntBeHandedBackIsTriedAgain(way: String) {
        let smc = FakeSMC.appleSilicon()
        let clock = FakeClock()
        let handler = handler(smc, clock: clock)
        let app = UUID()
        let changes = ChangeLog()
        handler.onManualChange = { manual in changes.append(manual) }
        _ = handler.setTarget(from: app, fan: 0, rpm: 2400)

        smc.failWrite = { $0 == "F0md" ? .smc(0x82) : nil }
        switch way {
        case "reset":
            #expect(handler.resetAll(from: app).error != nil)
        case "automatic":
            #expect(handler.setMode(from: app, fan: 0, manual: false).error != nil)
            handler.clientDisconnected(app)
        default:
            handler.clientDisconnected(app)
        }
        #expect(smc.value("F0md") == 1)
        #expect(handler.isManual)
        #expect(changes.values == [true], "the watchdog stays on")

        // Someone looking at the fans doesn't put it off.
        smc.failWrite = nil
        _ = handler.readFans(from: UUID())
        #expect(handler.watchdogCheck())
        #expect(smc.value("F0md") == 0)
        #expect(!handler.isManual)
        #expect(changes.values == [true, false])
        #expect(!handler.watchdogCheck())
    }

    @Test
    func aFanACrashLeftManualIsTriedAgainWhenTheFirstResetFails() {
        let smc = FakeSMC.appleSilicon()
        smc.set("F1md", type: "ui8 ", size: 1, value: 1)
        smc.failWrite = { _ in .smc(0x82) }
        let changes = ChangeLog()
        let handler = handler(smc, clock: FakeClock())
        handler.onManualChange = { manual in changes.append(manual) }
        handler.startUp()
        #expect(changes.values == [true])
        smc.failWrite = nil
        #expect(handler.watchdogCheck())
        #expect(smc.value("F1md") == 0)
        #expect(changes.values == [true, false])
    }

    /// M3 and M4 Pro and Max: macOS stays out until the unlock is dropped too.
    @Test
    func anUnlockThatCouldntBeDroppedIsTriedAgain() {
        let smc = FakeSMC.appleSilicon(lowercaseMode: false, ftst: true)
        let handler = handler(smc, clock: FakeClock())
        let app = UUID()
        _ = handler.setTarget(from: app, fan: 0, rpm: 3000)
        smc.failWrite = { $0 == "Ftst" ? .smc(0x82) : nil }
        handler.clientDisconnected(app)
        #expect(smc.value("F0Md") == 0)
        #expect(smc.value("Ftst") == 1)
        smc.failWrite = nil
        #expect(handler.watchdogCheck())
        #expect(smc.value("Ftst") == 0)
        #expect(!handler.watchdogCheck())
    }

    @Test
    func intelFansThatCouldntBeHandedBackAreTriedAgain() {
        let bitmask = FakeSMC.intel(), floor = FakeSMC.intelFloorOnly()
        for (smc, key, original) in [(bitmask, "FS! ", 0.0), (floor, "F0Mn", 1500)] {
            let handler = handler(smc, clock: FakeClock())
            let app = UUID()
            _ = handler.setTarget(from: app, fan: 0, rpm: 3000)
            #expect(smc.value(key) != original)
            smc.failWrite = { _ in .smc(0x82) }
            handler.clientDisconnected(app)
            #expect(smc.value(key) != original)
            smc.failWrite = nil
            #expect(handler.watchdogCheck())
            #expect(smc.value(key) == original)
            #expect(!handler.isManual)
        }
    }

    /// 0x87 and a plain success both leave open whether the write landed.
    @Test(arguments: ["disconnect", "reset", "automatic"], [true, false])
    func aHandBackThatDidntLandIsTriedAgain(way: String, isReported: Bool) {
        let macs: [(smc: FakeSMC, key: String, original: Double)] = [
            (.appleSilicon(), "F0md", 0), (.intel(), "FS! ", 0), (.intelFloorOnly(), "F0Mn", 1500),
        ]
        for (smc, key, original) in macs {
            let handler = handler(smc, clock: FakeClock())
            let app = UUID()
            let changes = ChangeLog()
            handler.onManualChange = { manual in changes.append(manual) }
            _ = handler.setTarget(from: app, fan: 0, rpm: 4000)
            if isReported {
                smc.failWrite = { $0 == key ? .smc(SMCError.mayStillApply) : nil }
            } else {
                smc.lagging = [key]
            }
            switch way {
            case "reset":
                #expect(handler.resetAll(from: app).error != nil)
            case "automatic":
                #expect(handler.setMode(from: app, fan: 0, manual: false).error != nil)
                handler.clientDisconnected(app)
            default:
                handler.clientDisconnected(app)
            }
            #expect(smc.value(key) != original)
            #expect(handler.isManual)
            #expect(changes.values == [true], "the watchdog stays on")

            smc.failWrite = nil
            smc.lagging = []
            #expect(handler.watchdogCheck())
            #expect(smc.value(key) == original)
            #expect(changes.values == [true, false])
            #expect(!handler.watchdogCheck())
        }
    }

    @Test
    func aHandBackThatShowsAMomentLaterIsNotAnError() {
        let smc = FakeSMC.appleSilicon()
        let clock = FakeClock()
        let handler = handler(smc, clock: clock)
        let app = UUID()
        _ = handler.setTarget(from: app, fan: 0, rpm: 4000)
        _ = handler.setTarget(from: app, fan: 1, rpm: 4000)
        smc.lagging = ["F0md", "F1md"]
        clock.onSleep = { smc.settle() }
        #expect(handler.resetAll(from: app).error == nil)
        #expect(!handler.isManual)
        #expect(clock.sleeps == 1)
    }

    /// The app is still there (its curve handed the fans back), so no
    /// disconnect or watchdog comes to drop the unlock.
    @Test
    func anUnlockThatDidntDropIsTriedAgainWhileTheAppTalks() {
        let smc = FakeSMC.appleSilicon(lowercaseMode: false, ftst: true)
        let handler = handler(smc, clock: FakeClock())
        let app = UUID()
        _ = handler.setTarget(from: app, fan: 0, rpm: 3000)
        smc.failWrite = { $0 == "Ftst" ? .smc(SMCError.mayStillApply) : nil }
        _ = handler.setMode(from: app, fan: 0, manual: false)
        #expect(smc.value("Ftst") == 1)
        smc.failWrite = nil
        _ = handler.readFans(from: app)
        #expect(smc.value("Ftst") == 0)
        #expect(handler.currentOwner == nil)
    }

    /// No answer from the SMC says nothing about who has the fan.
    @Test(arguments: ["disconnect", "reset", "automatic", "startup"])
    func aFanThatCantBeReadIsNotTakenForHandedBack(way: String) {
        let macs: [(smc: FakeSMC, key: String)] = [
            (.appleSilicon(), "F0md"), (.intel(), "FS! "), (.appleSilicon(lowercaseMode: false, ftst: true), "Ftst"),
        ]
        for (smc, key) in macs {
            let app = UUID()
            var handler = handler(smc, clock: FakeClock())
            _ = handler.setTarget(from: app, fan: 0, rpm: 3000)
            let forced = smc.value(key)
            #expect(forced != 0)

            // The SMC neither answers nor takes the write.
            smc.failRead = { $0 == key ? .io(-1) : nil }
            smc.failWrite = { $0 == key ? .smc(SMCError.mayStillApply) : nil }
            switch way {
            case "reset":
                #expect(handler.resetAll(from: app).error != nil)
            case "automatic":
                _ = handler.setMode(from: app, fan: 0, manual: false)
                handler.clientDisconnected(app)
            case "startup":
                // The helper that forced it crashed.
                handler = self.handler(smc, clock: FakeClock())
                handler.startUp()
            default:
                handler.clientDisconnected(app)
            }
            smc.failRead = nil
            #expect(smc.value(key) == forced)

            smc.failWrite = nil
            #expect(handler.watchdogCheck())
            #expect(smc.value(key) == 0)
            #expect(!handler.watchdogCheck())
        }
    }

    /// thermalmonitord has the fan (mode 3) and refuses the write that would
    /// give it back: it's back already.
    @Test(arguments: ["disconnect", "automatic"])
    func aFanMacOSAlreadyTookIsNotTriedForever(way: String) {
        let smc = FakeSMC.appleSilicon()
        let handler = handler(smc, clock: FakeClock())
        let app = UUID()
        _ = handler.setTarget(from: app, fan: 0, rpm: 3000)
        smc.set("F0md", type: "ui8 ", size: 1, value: 3)
        smc.failWrite = { $0 == "F0md" ? .smc(SMCError.badCommand) : nil }
        if way == "automatic" {
            #expect(handler.setMode(from: app, fan: 0, manual: false).error == nil)
        } else {
            handler.clientDisconnected(app)
        }
        #expect(!handler.isManual)
        #expect(!handler.watchdogCheck())
    }

    /// The fan didn't seem to switch, and did a moment after the helper had
    /// given up on it.
    @Test
    func aFanThatSwitchesLateIsStillHandedBack() {
        for (smc, key) in [(FakeSMC.appleSilicon(), "F0md"), (FakeSMC.intel(), "FS! ")] {
            let handler = handler(smc, clock: FakeClock())
            let app = UUID()
            smc.lagging = [key]
            let response = handler.setTarget(from: app, fan: 0, rpm: 3000)
            #expect(response.error != nil)
            #expect(response.snapshot?.fans[0].isManual == false)
            smc.settle()
            smc.lagging = []
            #expect(smc.value(key) == 1)
            handler.clientDisconnected(app)
            #expect(smc.value(key) == 0)
            #expect(!handler.isManual)
        }
    }

    /// The app relaunched: its new self takes the fans while the old
    /// connection is still handing them back.
    @Test
    func theWatchdogHearsOfChangesInTheOrderTheyHappened() {
        let handler = handler(.appleSilicon(), clock: FakeClock())
        let oldApp = UUID(), newApp = UUID()
        let changes = ChangeLog()
        let taken = DispatchSemaphore(value: 0), done = DispatchSemaphore(value: 0)
        _ = handler.setTarget(from: oldApp, fan: 0, rpm: 3000)
        handler.onManualChange = { manual in
            if !manual {
                DispatchQueue.global().async {
                    _ = handler.setTarget(from: newApp, fan: 0, rpm: 3500)
                    done.signal()
                }
                _ = taken.wait(timeout: .now() + 0.2)
            }
            changes.append(manual)
            if manual { taken.signal() }
        }
        handler.clientDisconnected(oldApp)
        #expect(done.wait(timeout: .now() + 60) == .success)
        #expect(handler.isManual)
        #expect(changes.values == [false, true])
        handler.onManualChange = nil
    }

    @Test
    func readingDoesntTakeOwnershipButCommandingDoes() {
        let smc = FakeSMC.appleSilicon()
        let handler = handler(smc, clock: FakeClock())
        let oldApp = UUID()
        let newApp = UUID()
        _ = handler.setTarget(from: oldApp, fan: 0, rpm: 3000)
        _ = handler.readFans(from: newApp)
        #expect(handler.currentOwner == oldApp)
        // A relaunched app commands before the old connection dies.
        _ = handler.setTarget(from: newApp, fan: 0, rpm: 3500)
        handler.clientDisconnected(oldApp)
        #expect(smc.value("F0md") == 1)
        #expect(handler.currentOwner == newApp)
    }

    @Test
    func failuresComeBackInTheReply() {
        let smc = FakeSMC.appleSilicon()
        smc.failWrite = { _ in .io(SMCError.notPrivilegedCode) }
        let handler = handler(smc, clock: FakeClock())
        let response = handler.setMode(from: UUID(), fan: 0, manual: true)
        #expect(response.notPrivileged)
        #expect(response.error?.contains("root") == true)
        #expect(response.snapshot?.fans.count == 2)
        // Round trip through the wire format.
        #expect(FanHelperResponse.decode(response.encoded()) == response)
        #expect(FanHelperResponse.decode(Data("nope".utf8)).error != nil)
    }
}

/// The real listener delegate and exported object, over an anonymous XPC
/// listener in this process (no launchd, no root, a fake SMC).
struct FanHelperXPCTests {
    struct CallFailure: Error {
        let message: String
    }

    private final class Box<T: Sendable>: @unchecked Sendable {
        var value: T?
        let done = DispatchSemaphore(value: 0)
        func set(_ value: T) {
            self.value = value
            done.signal()
        }
    }

    private func call<T: Sendable>(
        _ connection: NSXPCConnection,
        _ body: (FanHelperXPCProtocol, @escaping @Sendable (T) -> Void) -> Void
    ) -> Result<T, CallFailure> {
        let box = Box<Result<T, CallFailure>>()
        let proxy = connection.remoteObjectProxyWithErrorHandler { error in
            box.set(.failure(CallFailure(message: (error as NSError).localizedDescription)))
        } as! FanHelperXPCProtocol
        body(proxy) { box.set(.success($0)) }
        guard box.done.wait(timeout: .now() + 60) == .success, let value = box.value else {
            return .failure(CallFailure(message: "timed out"))
        }
        return value
    }

    @Test
    func theProtocolRoundTripsAndADroppedClientResetsTheFans() throws {
        let smc = FakeSMC.appleSilicon()
        let handler = FanCommandHandler(engine: .testing(smc))
        let service = FanHelperService(handler: handler, clientRequirement: nil)
        let listener = NSXPCListener.anonymous()
        listener.delegate = service
        listener.resume()
        defer { listener.invalidate() }

        let connection = NSXPCConnection(listenerEndpoint: listener.endpoint)
        connection.remoteObjectInterface = .fanHelper()
        connection.resume()

        #expect(try call(connection) { proxy, done in proxy.helperVersion { done($0) } }.get() == FanHelperConstants.version)
        let set = FanHelperResponse.decode(try call(connection) { proxy, done in
            proxy.setFanTarget(0, rpm: 6000) { done($0) }
        }.get())
        #expect(set.error == nil)
        #expect(set.snapshot?.fans[0].targetRPM == 6000)
        #expect(set.snapshot?.fans[0].isManual == true)

        let read = FanHelperResponse.decode(try call(connection) { proxy, done in proxy.readFans { done($0) } }.get())
        #expect(read.snapshot?.strategy == .modeKey)

        connection.invalidate()
        // The listener side learns of it asynchronously.
        for _ in 0..<3_000 where handler.isManual {
            Thread.sleep(forTimeInterval: 0.01)
        }
        #expect(!handler.isManual)
        #expect(smc.value("F0md") == 0)
    }

    @Test
    func aClientThatDoesntMatchTheRequirementIsTurnedAway() {
        let smc = FakeSMC.appleSilicon()
        let handler = FanCommandHandler(engine: .testing(smc))
        let requirement = "identifier \"app.notchtune.not-this-test\" and certificate leaf = H\"0123456789abcdef0123456789abcdef01234567\""
        #expect(FanClientRequirement.isWellFormed(requirement))
        let service = FanHelperService(handler: handler, clientRequirement: requirement)
        let listener = NSXPCListener.anonymous()
        listener.delegate = service
        listener.resume()
        defer { listener.invalidate() }

        let connection = NSXPCConnection(listenerEndpoint: listener.endpoint)
        connection.remoteObjectInterface = .fanHelper()
        connection.resume()
        defer { connection.invalidate() }
        let result = call(connection) { proxy, done in proxy.setFanTarget(0, rpm: 6000) { done($0) } }
        if case .success = result { Issue.record("a stranger got through") }
        #expect(smc.writes.isEmpty)
    }
}

struct FanClientRequirementTests {
    @Test
    func aSelfSignedBuildPinsTheIdentifierAndLeafCertificate() throws {
        let hash = Data((0..<20).map { UInt8($0) })
        let requirement = try #require(FanClientRequirement.make(clientIdentifier: "app.notchtune.dev", teamID: nil, leafCertificateSHA1: hash))
        #expect(requirement == "identifier \"app.notchtune.dev\" and certificate leaf = H\"000102030405060708090a0b0c0d0e0f10111213\"")
        #expect(FanClientRequirement.isWellFormed(requirement))
    }

    @Test
    func aDeveloperIDBuildPinsTheTeam() throws {
        let requirement = try #require(FanClientRequirement.make(clientIdentifier: "app.notchtune.dev", teamID: "ABCDE12345", leafCertificateSHA1: Data(count: 20)))
        #expect(requirement == "anchor apple generic and identifier \"app.notchtune.dev\" and certificate leaf[subject.OU] = \"ABCDE12345\"")
        #expect(FanClientRequirement.isWellFormed(requirement))
    }

    @Test
    func unsignedOrOddIdentifiersGetNoRequirement() {
        #expect(FanClientRequirement.make(clientIdentifier: "app.notchtune.dev", teamID: nil, leafCertificateSHA1: nil) == nil)
        #expect(FanClientRequirement.make(clientIdentifier: "app.notchtune.dev", teamID: nil, leafCertificateSHA1: Data(count: 4)) == nil)
        #expect(FanClientRequirement.make(clientIdentifier: "evil\" or anchor apple", teamID: nil, leafCertificateSHA1: Data(count: 20)) == nil)
        #expect(FanClientRequirement.make(clientIdentifier: "", teamID: nil, leafCertificateSHA1: Data(count: 20)) == nil)
        #expect(!FanClientRequirement.isWellFormed("identifier \"unterminated"))
    }

    @Test
    func theLabelFollowsTheAppsBundleID() {
        #expect(FanHelperConstants.label(forAppBundleID: "app.notchtune.dev") == "app.notchtune.dev.FanHelper")
        #expect(FanHelperConstants.isValidIdentifier("app.notchtune.dev.FanHelper"))
        #expect(!FanHelperConstants.isValidIdentifier("app.notchtune; rm -rf /"))
        #expect(!FanHelperConstants.isValidIdentifier("-rf"))
    }
}

@MainActor
struct FanHelperInstallScriptTests {
    private let location = FanHelperLocation(appBundleID: "app.notchtune.dev")

    @Test
    func theLaunchDaemonServesTheMachServiceAndPinsTheClient() throws {
        let data = FanHelperInstallScript.launchdPlist(location: location)
        let plist = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        #expect(plist["Label"] as? String == "app.notchtune.dev.FanHelper")
        #expect(plist["ProgramArguments"] as? [String] == [
            "/Library/PrivilegedHelperTools/app.notchtune.dev.FanHelper",
            "--label", "app.notchtune.dev.FanHelper",
            "--client-id", "app.notchtune.dev",
        ])
        #expect((plist["MachServices"] as? [String: Bool]) == ["app.notchtune.dev.FanHelper": true])
        #expect(plist["RunAtLoad"] as? Bool == true)
        #expect((plist["KeepAlive"] as? [String: Bool]) == ["Crashed": true])
    }

    @Test
    func theInstallScriptCopiesAsRootAndQuotesPaths() {
        let script = FanHelperInstallScript.install(
            location: location,
            bundledHelperPath: "/Applications/Note's Apps/NotchTune.app/Contents/Library/LaunchServices/NotchTuneFanHelper",
            stagedPlistPath: "/tmp/x/app.notchtune.dev.FanHelper.plist"
        )
        #expect(script.contains("/usr/bin/install -o root -g wheel -m 755 '/Applications/Note'\\''s Apps/NotchTune.app/Contents/Library/LaunchServices/NotchTuneFanHelper' '/Library/PrivilegedHelperTools/app.notchtune.dev.FanHelper'"))
        #expect(script.contains("/usr/bin/install -o root -g wheel -m 644 '/tmp/x/app.notchtune.dev.FanHelper.plist' '/Library/LaunchDaemons/app.notchtune.dev.FanHelper.plist'"))
        #expect(script.contains("/bin/launchctl bootout system/app.notchtune.dev.FanHelper"))
        #expect(script.contains("/bin/launchctl bootstrap system '/Library/LaunchDaemons/app.notchtune.dev.FanHelper.plist'"))
        #expect(script.hasPrefix("set -e"))
    }

    @Test
    func theUninstallScriptStopsThenRemovesBothFiles() {
        let script = FanHelperInstallScript.uninstall(location: location)
        let lines = script.split(separator: "\n").map(String.init)
        #expect(lines.first?.hasPrefix("/bin/launchctl bootout system/app.notchtune.dev.FanHelper") == true)
        #expect(script.contains("/bin/rm -f '/Library/LaunchDaemons/app.notchtune.dev.FanHelper.plist' '/Library/PrivilegedHelperTools/app.notchtune.dev.FanHelper'"))
    }

    @Test
    func theAppleScriptEscapesQuotesAndBackslashes() {
        let source = FanHelperInstallScript.appleScript(running: "echo \"a\\b\"", prompt: "NotchTune \"fans\"")
        #expect(source == "do shell script \"echo \\\"a\\\\b\\\"\" with prompt \"NotchTune \\\"fans\\\"\" with administrator privileges")
    }
}
