import CoreAudio
import Testing
@testable import NotchTuneHighStereo

/// Airband 9465ec1: 'shen' no longer gates Stereo HFP, 'shal' = 0 (a
/// Bluetooth keyboard or mouse) blocks it, and AirPods Max 2 are recognized.
struct AirbandSyncTests {
    private func headset(
        name: String = "AirPods Pro",
        modelUID: String? = nil,
        supported: Bool = true,
        allowed: Bool? = true,
        enabled: Bool = false,
        settable: Bool = true,
        isDefault: Bool = true
    ) -> BluetoothHeadsetDevice {
        BluetoothHeadsetDevice(
            outputDeviceID: 1, inputDeviceID: 2, name: name, outputUID: "aa:output", modelUID: modelUID,
            transportType: kAudioDeviceTransportTypeBluetooth, stereoHFPSupported: supported,
            stereoHFPAllowed: allowed, stereoHFPEnabled: enabled, formatSettable: settable,
            currentProfileRaw: BluetoothAudioProfile.a2dp.rawValue, nominalSampleRate: 48_000,
            isOutputRunning: false, isInputRunning: false, isDefaultOutput: isDefault
        )
    }

    @Test
    func airPodsProInA2DPCanSwitchThoughShenReadsZero() {
        #expect(headset(enabled: false).canUseStereoHFP)
        // AirPods Max 2 read shen = 1 in A2DP; that changes nothing either.
        #expect(headset(enabled: true).canUseStereoHFP)
    }

    @Test
    func aBluetoothKeyboardOrMouseBlocksIt() {
        let blocked = headset(allowed: false)
        #expect(blocked.isBlockedByHID)
        #expect(!blocked.canUseStereoHFP)
        // An older plug-in without 'shal' doesn't block.
        #expect(headset(allowed: nil).canUseStereoHFP)
        // Unsupported headsets are never "blocked".
        #expect(!headset(supported: false, allowed: false).isBlockedByHID)
    }

    @Test
    func usableHeadsetsComeFirstThenBlockedThenUnsupported() {
        let unsupported = headset(name: "A Speaker", supported: false)
        let blocked = headset(name: "B Max", allowed: false)
        let usable = headset(name: "C Pro", isDefault: false)
        let sorted = [unsupported, blocked, usable].sorted(by: BluetoothHeadsetDevice.discoveryOrder)
        #expect(sorted.map(\.name) == ["C Pro", "B Max", "A Speaker"])
    }

    @Test
    func airPodsMax2AreRecognizedByProductIDOrName() {
        #expect(headset(name: "Headphones", modelUID: "202d 4c").isAirPodsMax)
        #expect(headset(name: "David's AirPods Max").isAirPodsMax)
        #expect(!headset(name: "AirPods Pro", modelUID: "2014 4c").isAirPodsMax)
    }
}
