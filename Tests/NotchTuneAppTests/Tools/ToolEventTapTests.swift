import CoreGraphics
import Foundation
import Testing
@testable import NotchTuneApp

/// The tap's own life, with a plain port in place of a real tap: nothing is
/// listened to and macOS is never asked.
struct ToolEventTapTests {
    private final class Rig: @unchecked Sendable {
        let isAllowed = Locked(true)
        let enables = Locked<[Bool]>([])
        let ports = Locked<[Port]>([])
        let losses = Locked(0)
        /// What macOS answers when asked whether the tap is on.
        let isEnabled = Locked(true)
        let clicks = Locked(UInt32(0))

        struct Port: @unchecked Sendable { let port: CFMachPort }

        var system: ToolEventTap.System {
            ToolEventTap.System(
                isAllowed: { [isAllowed] in isAllowed.value },
                makePort: { [ports] _, _, _, _, _ in
                    let port = CFMachPortCreate(nil, { _, _, _, _ in }, nil, nil)!
                    ports.withLock { $0.append(Port(port: port)) }
                    return port
                },
                enable: { [enables] _, isOn in enables.withLock { $0.append(isOn) } },
                isEnabled: { [isEnabled] _ in isEnabled.value }, count: { [clicks] _ in clicks.value }
            )
        }

        func tap() -> ToolEventTap {
            ToolEventTap(events: [.keyDown], system: system, onLost: { [losses] in
                losses.withLock { $0 += 1 }
            }) { _, event in event }
        }

        var openPorts: Int { ports.value.filter { CFMachPortIsValid($0.port) }.count }
    }

    /// What macOS sends when it has turned the tap off.
    private func interrupt(_ tap: ToolEventTap) {
        _ = tap.handle(.tapDisabledByTimeout, CGEvent(source: nil)!)
    }

    private func eventually(_ condition: () -> Bool) async {
        for _ in 0..<600 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(condition())
    }

    @Test
    func aSlowMomentIsForgiven() async {
        let rig = Rig(), tap = rig.tap()
        #expect(tap.start() && tap.isRunning)
        for _ in 0..<ToolEventTap.interruptionLimit { interrupt(tap) }
        #expect(rig.enables.value == Array(repeating: true, count: ToolEventTap.interruptionLimit))
        #expect(tap.isRunning && rig.losses.value == 0)
        tap.stop()
        await eventually { rig.openPorts == 0 }
        #expect(rig.losses.value == 0, "stopping it isn't losing it")
    }

    /// Turned back on, it would hold up every key and click on the Mac.
    @Test
    func withoutPermissionItStaysOffAndSaysSo() async {
        let rig = Rig(), tap = rig.tap()
        tap.start()
        rig.isAllowed.value = false
        interrupt(tap)
        #expect(!tap.isRunning && rig.enables.value == [false] && rig.losses.value == 1)
        await eventually { rig.openPorts == 0 }
        // Turning it off is reported like any other interruption.
        interrupt(tap)
        #expect(rig.enables.value == [false] && rig.losses.value == 1)
        #expect(!tap.start())
        rig.isAllowed.value = true
        #expect(tap.start() && tap.isRunning)
        tap.stop()
        await eventually { rig.openPorts == 0 }
    }

    @Test
    func oneThatKeepsBeingTurnedOffGivesUp() async {
        let rig = Rig(), tap = rig.tap()
        tap.start()
        for _ in 0..<20 { interrupt(tap) }
        #expect(!tap.isRunning && rig.losses.value == 1)
        #expect(rig.enables.value.filter { $0 }.count == ToolEventTap.interruptionLimit)
        await eventually { rig.openPorts == 0 }
    }

    /// Around a change of the permission macOS makes some that stay off.
    @Test
    func oneThatIsMadeSwitchedOffDoesNotCount() async {
        let rig = Rig(), tap = rig.tap()
        rig.isEnabled.value = false
        #expect(!tap.start() && !tap.isRunning && !tap.isWorking)
        #expect(rig.enables.value == [true], "it was asked to")
        await eventually { rig.openPorts == 0 }
        rig.isEnabled.value = true
        #expect(tap.start() && tap.isWorking)
        tap.stop()
    }

    /// macOS still says yes for a moment while the permission is being
    /// switched off, and doesn't turn it back on.
    @Test
    func oneThatWillNotTurnBackOnIsLost() async {
        let rig = Rig(), tap = rig.tap()
        tap.start()
        rig.isEnabled.value = false
        #expect(tap.isRunning && !tap.isWorking)
        interrupt(tap)
        #expect(!tap.isRunning && rig.losses.value == 1)
        await eventually { rig.openPorts == 0 }
    }

    @Test
    func oneThatHearsNothingIsNotWorking() async {
        let rig = Rig(), tap = rig.tap()
        tap.start()
        rig.clicks.value = 9
        #expect(tap.isRunning && !tap.isWorking)
        _ = tap.handle(.keyDown, CGEvent(source: nil)!)
        #expect(tap.isWorking)
        tap.stop()
        await eventually { rig.openPorts == 0 }
    }

    /// A callback may be about to run as the owner lets go.
    @Test
    func aRunningTapOutlivesItsOwnerUntilStopped() async {
        let rig = Rig()
        var tap: ToolEventTap? = rig.tap()
        weak var held: ToolEventTap?
        held = tap
        tap?.start()
        tap = nil
        #expect(held?.isRunning == true)
        held?.stop()
        await eventually { held == nil && rig.openPorts == 0 }
    }

    @Test
    func stoppingRightAwayLeavesNothingBehind() async {
        let rig = Rig()
        for _ in 0..<200 {
            let tap = rig.tap()
            tap.start()
            tap.stop()
        }
        await eventually { rig.openPorts == 0 }
    }
}
