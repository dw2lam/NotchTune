import Foundation
import Testing
@testable import NotchTuneApp

/// A level set here, and a read that began before it.
@MainActor
struct AudioHubTests {
    private func hub(_ hardware: FakeAudioHardware) async -> AudioHub {
        let hub = AudioHub(hardware: hardware)
        hub.levelHold = .zero
        hub.attach(.volumeMixer) { _, _ in }
        await hub.settle()
        return hub
    }

    /// Starts a read, and has it answered while the read is held back.
    private func during(_ hub: AudioHub, _ hardware: FakeAudioHardware, _ change: () -> Void) async {
        let gate = DispatchSemaphore(value: 0)
        hardware[\.readGate] = gate
        let read = hub.refresh()
        await waitUntilTrue { hardware[\.readsHeld] == 1 }
        hardware[\.readGate] = nil
        change()
        gate.signal()
        await read.value
    }

    @Test
    func anOldReadDoesNotUndoAMute() async {
        let hardware = FakeAudioHardware(), hub = await hub(hardware)
        await during(hub, hardware) { hub.setMuted(true, .output) }
        #expect(hub.state.outputLevel.isMuted == true, "the read was from before")
        // Dragged right away, it's heard again.
        hub.setVolume(0.4, .output)
        await waitUntilTrue { hardware[\.volumes]["speakers"] == 0.4 && hardware[\.mutes]["speakers"] == false }
        await hub.settle()
        #expect(hub.state.outputLevel == AudioLevel(volume: 0.4, isMuted: false))
    }

    @Test
    func anOldReadDoesNotUndoAVolume() async {
        let hardware = FakeAudioHardware(), hub = await hub(hardware)
        await during(hub, hardware) { hub.setVolume(0, .output) }
        #expect(hub.state.outputLevel == AudioLevel(volume: 0, isMuted: true))
        await waitUntilTrue { hardware[\.volumes]["speakers"] == 0 && hardware[\.mutes]["speakers"] == true }
        await hub.settle()
        #expect(hub.state.outputLevel == AudioLevel(volume: 0, isMuted: true))
    }

    /// What's changed elsewhere afterwards still counts.
    @Test
    func aNewReadSaysHowItIs() async {
        let hardware = FakeAudioHardware(), hub = await hub(hardware)
        await during(hub, hardware) { hub.setMuted(true, .output) }
        await waitUntilTrue { hardware[\.mutes]["speakers"] == true }
        await hub.settle()
        hardware.world.withLock { $0.volumes["speakers"] = 0.9; $0.mutes["speakers"] = false }
        await hub.refresh().value
        await waitUntilTrue { hub.state.outputLevel == AudioLevel(volume: 0.9, isMuted: false) }
    }
}
