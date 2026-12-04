import Foundation
@testable import NotchTuneApp

/// A Bluetooth desk in memory: no IOBluetooth, I/O Kit or CoreAudio.
@MainActor
final class FakeGadgetsReader: GadgetsReading {
    var snapshot = BluetoothSnapshot()
    // Read off the main actor by the monitor; set them before a refresh.
    nonisolated(unsafe) var hid: [HIDBatteryReading] = []
    nonisolated(unsafe) var spatial: SpatialAudioMode?
    nonisolated(unsafe) var hints: AirPodsChargingHints?
    var acceptsModeChanges = true
    private(set) var modeWrites: [ListeningMode] = []
    private(set) var isObserving = false
    private var onChange: (@MainActor () -> Void)?

    func readBluetooth() -> BluetoothSnapshot { snapshot }
    nonisolated func readHIDBatteries() -> [HIDBatteryReading] { hid }
    nonisolated func readSpatialAudio(address: String) -> SpatialAudioMode? { spatial }
    nonisolated func readChargingHints(address: String, productID: UInt32?) -> AirPodsChargingHints? { hints }

    func setListeningMode(_ mode: ListeningMode, deviceID: String) -> Bool {
        guard acceptsModeChanges else { return false }
        modeWrites.append(mode)
        return true
    }

    func startObserving(onChange: @escaping @MainActor () -> Void) {
        isObserving = true
        self.onChange = onChange
    }

    func stopObserving() {
        isObserving = false
        onChange = nil
    }

    /// A device connecting or disconnecting.
    func fireChange() { onChange?() }
}
