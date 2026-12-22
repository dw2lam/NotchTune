import CoreGraphics
import Foundation
import Testing
@testable import NotchTuneApp

/// Features start once macOS allows them, however late it says so, and only
/// one that never does asks for a restart. Nothing here reaches macOS.
@MainActor
struct AccessWatchTests {
    @MainActor
    private final class Rig {
        let changed = FakeSignal(), returned = FakeSignal(), switched = FakeSignal()
        var isAllowed = true
        var isHere = true
        /// What each look finds; the last one stays.
        var answers = [true]
        var looks = 0
        var stuck: [Bool] = []

        func watch(_ delays: [TimeInterval] = [0.01, 0.01, 0.01, 0.01]) -> AccessWatch {
            var signals = AccessWatch.Signals(
                changed: changed.signal, returned: returned.signal, switched: switched.signal, delays: delays
            )
            signals.isHere = { self.isHere }
            return AccessWatch(
                signals,
                isAllowed: { self.isAllowed },
                attempt: {
                    self.looks += 1
                    return self.answers.count > 1 ? self.answers.removeFirst() : self.answers[0]
                },
                onStuck: { self.stuck.append($0) }
            )
        }
    }

    @Test
    func aLateAnswerIsWaitedForWithoutARestart() async {
        let rig = Rig(), watch = rig.watch()
        rig.answers = [false, false, false, true]
        watch.start()
        #expect(rig.looks == 1 && rig.switched.count == 1)
        await waitUntilTrue { rig.looks == 5 }
        #expect(rig.stuck.isEmpty && rig.switched.count == 0, "it works: nothing left to wait for")
        try? await Task.sleep(for: .milliseconds(60))
        #expect(rig.looks == 5, "then it's quiet")
        watch.stop()
        #expect(rig.changed.count == 0 && rig.returned.count == 0)
    }

    @Test
    func onlyWhatIsAllowedAndStillFailsNeedsARestart() async {
        let rig = Rig(), watch = rig.watch()
        rig.answers = [false]
        rig.isAllowed = false
        watch.start()
        await waitUntilTrue { rig.looks == 5 }
        try? await Task.sleep(for: .milliseconds(40))
        #expect(rig.stuck.isEmpty, "not allowed yet: it waits for the user")
        rig.isAllowed = true
        rig.changed.fire()
        await waitUntilTrue { rig.stuck == [true] }
        #expect(watch.isStuck)
        // It may come to life after all.
        rig.answers = [true]
        rig.returned.fire()
        #expect(rig.stuck == [true, false] && !watch.isStuck)
        watch.stop()
    }

    /// Nothing starts while another user has the screen: no reason to ask.
    @Test
    func anotherUsersSessionIsNoReasonToRestart() async {
        let rig = Rig(), watch = rig.watch()
        rig.answers = [false]
        rig.isHere = false
        watch.start()
        await waitUntilTrue { rig.looks == 5 }
        try? await Task.sleep(for: .milliseconds(40))
        rig.returned.fire()
        try? await Task.sleep(for: .milliseconds(60))
        #expect(rig.stuck.isEmpty && rig.looks == 6)
        rig.isHere = true
        rig.answers = [true]
        rig.returned.fire()
        #expect(rig.looks == 7 && rig.switched.count == 0)
        watch.stop()
    }

    @Test
    func aChangeOfThePermissionStartsAfresh() async {
        let rig = Rig(), watch = rig.watch()
        rig.answers = [false]
        watch.start()
        await waitUntilTrue { rig.stuck == [true] }
        rig.changed.fire()
        #expect(rig.stuck == [true, false])
        await waitUntilTrue { rig.stuck == [true, false, true] }
        watch.stop()
    }

    /// Allowed since before NotchTune opened, another restart would change
    /// nothing.
    @Test
    func theAdviceIsWhatWouldHelp() {
        let status = Locked(PermissionStatus.allowed)
        let permissions = PermissionCenter(probe: PermissionProbe(status: { _ in status.value }, notifications: { .denied }))
        #expect(permissions.remedy == .restart)
        permissions.noteAccessAtLaunch()
        #expect(permissions.remedy == .allowAgain)
        // Another app's permission.
        permissions.controlChanged()
        #expect(permissions.remedy == .allowAgain)
        // Switched off, and on again.
        status.value = .denied
        permissions.controlChanged()
        status.value = .allowed
        permissions.controlChanged()
        #expect(permissions.remedy == .restart)
        // The same, too quick to be seen.
        permissions.noteAccessAtLaunch()
        var told: [ToolFeatureID] = []
        permissions.onStuck = { told.append($0) }
        permissions.setStuck(.displays, true)
        permissions.setStuck(.windowLayout, true)
        #expect(told == [.displays], "one notice, not one each")
        permissions.controlChanged()
        #expect(permissions.remedy == .restart)

        let restart = AppNotice.needsRestart(.windowLayout), again = AppNotice.needsAllowingAgain(.displays, era: .accessibility)
        #expect(restart.action == .restart && restart.message == "Restart NotchTune to finish turning on Window Layout.")
        #expect(again.action == .openControlSettings && again.message.hasSuffix("Switch NotchTune off and on again."))
        #expect(PermissionGuide.allowAgain(era: .protectionOverride).contains("Remove NotchTune"))
    }

    @Test
    func oneBadLookAtTheEndProvesNothing() async {
        let rig = Rig(), watch = rig.watch()
        rig.answers = [true, true, true, true, false, true]
        watch.start()
        await waitUntilTrue { rig.looks == 5 }
        try? await Task.sleep(for: .milliseconds(40))
        #expect(rig.stuck.isEmpty)
        watch.stop()
    }

    /// Finder shortcuts start and stop with Finder: that mustn't start half a
    /// minute of looking each time.
    @Test
    func onceProvenItIsLeftInPeaceUntilThePermissionChanges() async {
        let rig = Rig(), watch = rig.watch()
        watch.start()
        await waitUntilTrue { rig.looks == 5 }
        try? await Task.sleep(for: .milliseconds(40))
        watch.stop()
        watch.start()
        try? await Task.sleep(for: .milliseconds(60))
        #expect(rig.looks == 6)
        rig.changed.fire()
        await waitUntilTrue { rig.looks == 11 }
        watch.stop()
        rig.changed.fire()
        rig.returned.fire()
        try? await Task.sleep(for: .milliseconds(60))
        #expect(rig.looks == 11 && rig.stuck.isEmpty)
    }

    @Test
    func aTapThatWasInTheWayIsNotTriedOnEveryAppSwitch() {
        let rig = Rig(), watch = rig.watch([])
        rig.answers = [false]
        watch.start()
        #expect(rig.switched.count == 1)
        watch.stopped()
        #expect(rig.switched.count == 0)
        rig.isAllowed = false
        watch.stopped()
        #expect(rig.switched.count == 1, "without permission it waits for it")
        watch.stop()
        #expect(rig.switched.count == 0)
    }

    @Test
    func theRestartWaitsForNotchTuneToEndBeforeOpeningIt() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("restart-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let said = folder.appendingPathComponent("opened")
        // A stand-in for `open`, and for NotchTune.
        let script = AppRestart.script.replacingOccurrences(of: "exec /usr/bin/open", with: "exec /usr/bin/touch")
        #expect(script != AppRestart.script)
        let app = Process(), restart = Process()
        app.executableURL = URL(fileURLWithPath: "/bin/sleep")
        app.arguments = ["30"]
        try app.run()
        restart.executableURL = URL(fileURLWithPath: "/bin/sh")
        restart.arguments = ["-c", script, "notchtune-restart", String(app.processIdentifier), said.path]
        try restart.run()
        try await Task.sleep(for: .milliseconds(300))
        #expect(!FileManager.default.fileExists(atPath: said.path), "still open")
        app.terminate()
        await waitUntilTrue { FileManager.default.fileExists(atPath: said.path) }
    }
}

struct TapPulseTests {
    private func mask(_ types: CGEventType...) -> CGEventMask { types.reduce(0) { $0 | (1 << CGEventMask($1.rawValue)) } }

    private func counted(_ value: UInt32?) -> TapPulse.Count { { _ in value } }

    @Test
    func silenceIsManyClicksThatNeverArrived() {
        var pulse = TapPulse(mask(.leftMouseDown), counted(100))
        let (few, enough) = (pulse.isSilent(counted(104)), pulse.isSilent(counted(105)))
        #expect(!few && enough, "a few could be by chance")
        let (unknown, afresh) = (pulse.isSilent(counted(nil)), pulse.isSilent(counted(3)))
        #expect(!unknown && !afresh)
        pulse.hasHeard = true
        let heard = pulse.isSilent(counted(900))
        #expect(!heard)
    }

    /// What's typed into a password field, and media keys, which macOS counts
    /// together with other things.
    @Test
    func onlyWhatEveryTapGetsCounts() {
        let password = TapPulse(mask(.keyDown), counted(nil)).isSilent(counted(900))
        let media = TapPulse(1 << 14, counted(0)).isSilent(counted(900))
        #expect(!password && !media)
    }
}
