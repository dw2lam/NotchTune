// Ported from Airband (https://tangled.org/kaeden.codes/airband), Sources/Airband/Audio/BluetoothAudioHardware.swift.
// Copyright (c) 2026 Kaeden Murphy. MIT License; see THIRD_PARTY_NOTICES.md.
// Synced with Airband 9465ec1 (2026-12-05): shal/HID blocking, model UID, AirPods Max 2.
// Changes: EventLog -> HighStereoLog, NotchTune queue labels.

import AudioToolbox
import CoreAudio
import Foundation

/// Undocumented CoreAudio selectors implemented by Apple's BTAudioHALPlugin.driver.
enum BluetoothAudioProperty {
    /// `'shsp'` — kBluetoothAudioDevicePropertyStereoHFPSupported (UInt32: 0 or 1).
    /// The headset's capability flag (`mStereoHfpCodecIDSupported != 0`).
    static let stereoHFPSupported: AudioObjectPropertySelector = 0x7368_7370
    /// `'shal'` — kBluetoothAudioDevicePropertyStereoHFPAllowed (UInt32: 0 or 1).
    /// 0 while a connected Bluetooth HID device (keyboard, mouse, controller) blocks Stereo HFP.
    static let stereoHFPAllowed: AudioObjectPropertySelector = 0x7368_616C
    /// `'shen'` — kBluetoothAudioDevicePropertyStereoHFPEnabled (UInt32: 0 or 1).
    /// Says nothing about whether Stereo HFP can be turned on: AirPods Pro read 0 in A2DP, while
    /// AirPods Max 2 read 1 in A2DP, so it can't be relied on either way.
    static let stereoHFPEnabled: AudioObjectPropertySelector = 0x7368_656E
    /// `'btfo'` — kBluetoothAudioDevicePropertyFormat (CFDictionary { "kBluetoothAudioDevicePropertyFormat": NSNumber(UInt32) })
    static let format: AudioObjectPropertySelector = 0x6274_666F
    /// `'avcp'` — kBluetoothAudioDevicePropertyCurrentAudioProfile (UInt32 FourCC)
    static let currentAudioProfile: AudioObjectPropertySelector = 0x6176_6370

    static let formatDictKey = "kBluetoothAudioDevicePropertyFormat"

    /// Format value 0 returns the device to standard A2DP ('tacl').
    static let formatA2DP: UInt32 = 0
    /// Format value 1 requests Stereo HFP / High Stereo ('tsco' with mSCOFormatUpgradeStereo = true).
    static let formatStereoHFP: UInt32 = 1
}

/// Active Bluetooth audio profile FourCC values returned by `'avcp'`.
enum BluetoothAudioProfile: UInt32, Equatable, Sendable {
    /// `'tacl'` — A2DP (ACL output-only stereo)
    case a2dp = 0x7461_636C
    /// `'tsco'` — SCO / Stereo HFP (bidirectional)
    case sco = 0x7473_636F
    /// `'tlea'` — LE Audio
    case leAudio = 0x746C_6561
    /// `'leca'` — LE Connected Audio
    case leConnectedAudio = 0x6C65_6361

    var displayName: String {
        switch self {
        case .a2dp: return "A2DP (tacl)"
        case .sco: return "Stereo HFP (tsco)"
        case .leAudio: return "LE Audio (tlea)"
        case .leConnectedAudio: return "LE Connected (leca)"
        }
    }

    static func fourCCString(_ raw: UInt32) -> String {
        let bytes: [UInt8] = [
            UInt8((raw >> 24) & 0xFF),
            UInt8((raw >> 16) & 0xFF),
            UInt8((raw >> 8) & 0xFF),
            UInt8(raw & 0xFF)
        ]
        if bytes.allSatisfy({ $0 >= 32 && $0 < 127 }) {
            return String(bytes: bytes, encoding: .ascii) ?? String(format: "0x%08x", raw)
        }
        return String(format: "0x%08x", raw)
    }
}

struct BluetoothHeadsetDevice: Equatable, Identifiable, Sendable {
    var id: AudioDeviceID { outputDeviceID }

    let outputDeviceID: AudioDeviceID
    let inputDeviceID: AudioDeviceID?
    let name: String
    let outputUID: String
    /// `kAudioDevicePropertyModelUID`, e.g. `"202d 4c"` (product ID, then vendor ID, in hex).
    let modelUID: String?
    let transportType: UInt32
    let stereoHFPSupported: Bool
    /// `'shal'`; `nil` when the property isn't published (older BTAudioHALPlugin).
    let stereoHFPAllowed: Bool?
    let stereoHFPEnabled: Bool
    let formatSettable: Bool
    let currentProfileRaw: UInt32?
    let nominalSampleRate: Double
    let isOutputRunning: Bool
    let isInputRunning: Bool
    let isDefaultOutput: Bool

    init(
        outputDeviceID: AudioDeviceID,
        inputDeviceID: AudioDeviceID?,
        name: String,
        outputUID: String,
        modelUID: String? = nil,
        transportType: UInt32,
        stereoHFPSupported: Bool,
        stereoHFPAllowed: Bool? = nil,
        stereoHFPEnabled: Bool,
        formatSettable: Bool,
        currentProfileRaw: UInt32?,
        nominalSampleRate: Double,
        isOutputRunning: Bool,
        isInputRunning: Bool,
        isDefaultOutput: Bool
    ) {
        self.outputDeviceID = outputDeviceID
        self.inputDeviceID = inputDeviceID
        self.name = name
        self.outputUID = outputUID
        self.modelUID = modelUID
        self.transportType = transportType
        self.stereoHFPSupported = stereoHFPSupported
        self.stereoHFPAllowed = stereoHFPAllowed
        self.stereoHFPEnabled = stereoHFPEnabled
        self.formatSettable = formatSettable
        self.currentProfileRaw = currentProfileRaw
        self.nominalSampleRate = nominalSampleRate
        self.isOutputRunning = isOutputRunning
        self.isInputRunning = isInputRunning
        self.isDefaultOutput = isDefaultOutput
    }

    /// The headset supports Stereo HFP, but a connected Bluetooth keyboard/mouse/controller blocks it (`shal=0`).
    var isBlockedByHID: Bool {
        stereoHFPSupported && stereoHFPAllowed == false
    }

    /// `shen` isn't required: AirPods Pro read 0 in A2DP, and AirPods Max 2 read 1 there.
    var canUseStereoHFP: Bool {
        stereoHFPSupported && formatSettable && !isBlockedByHID
    }

    /// Usable headsets first, then HID-blocked ones (usable once the keyboard/mouse disconnects),
    /// then unsupported; within each group the default output, then by name.
    static func discoveryOrder(_ lhs: BluetoothHeadsetDevice, _ rhs: BluetoothHeadsetDevice) -> Bool {
        if lhs.discoveryRank != rhs.discoveryRank {
            return lhs.discoveryRank < rhs.discoveryRank
        }
        if lhs.isDefaultOutput != rhs.isDefaultOutput {
            return lhs.isDefaultOutput
        }
        return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
    }

    private var discoveryRank: Int {
        if canUseStereoHFP { return 0 }
        if isBlockedByHID { return 1 }
        return 2
    }

    /// Apple product IDs (from `modelUID`) of AirPods Max models seen reporting Stereo HFP support.
    static let airPodsMaxProductIDs: Set<String> = [
        "202d" // AirPods Max 2
    ]

    /// AirPods Max, by product ID, or by name when the model UID is missing or unknown.
    var isAirPodsMax: Bool {
        if let productID = modelUID?.split(separator: " ").first?.lowercased(),
           Self.airPodsMaxProductIDs.contains(productID) {
            return true
        }
        return name.localizedCaseInsensitiveContains("AirPods Max")
    }

    var currentProfile: BluetoothAudioProfile? {
        currentProfileRaw.flatMap(BluetoothAudioProfile.init(rawValue:))
    }

    var profileLabel: String {
        if let profile = currentProfile {
            return profile.displayName
        }
        if let raw = currentProfileRaw {
            return BluetoothAudioProfile.fourCCString(raw)
        }
        return "Unknown"
    }

    var isInSCO: Bool {
        currentProfileRaw == BluetoothAudioProfile.sco.rawValue
    }

    var isInA2DP: Bool {
        currentProfileRaw == BluetoothAudioProfile.a2dp.rawValue
    }

    var isDegradedMono: Bool {
        isInSCO && nominalSampleRate > 0 && nominalSampleRate <= 16_000.0
    }

    var isLowStereo: Bool {
        isInSCO && nominalSampleRate > 16_000.0 && nominalSampleRate < 44_100.0
    }

    var isHighStereo: Bool {
        isInSCO && nominalSampleRate >= 44_100.0
    }

    var formattedSampleRate: String {
        guard nominalSampleRate > 0 else { return "—" }
        let khz = nominalSampleRate / 1000.0
        if abs(khz.rounded() - khz) < 0.05 {
            return String(format: "%.0f kHz", khz)
        }
        return String(format: "%.1f kHz", khz)
    }
}

protocol BluetoothAudioHardwareProviding: AnyObject, Sendable {
    func allDevices() -> [AudioDeviceID]
    func defaultOutputDeviceID() -> AudioDeviceID
    func defaultInputDeviceID() -> AudioDeviceID
    func isAlive(_ deviceID: AudioDeviceID) -> Bool
    func isRunningSomewhere(_ deviceID: AudioDeviceID) -> Bool
    func transportType(_ deviceID: AudioDeviceID) -> UInt32?
    func deviceName(_ deviceID: AudioDeviceID) -> String?
    func deviceUID(_ deviceID: AudioDeviceID) -> String?
    /// `kAudioDevicePropertyModelUID`; fakes that don't care get `nil` from the default below.
    func deviceModelUID(_ deviceID: AudioDeviceID) -> String?
    func nominalSampleRate(_ deviceID: AudioDeviceID) -> Double
    func streamCount(_ deviceID: AudioDeviceID, scope: AudioObjectPropertyScope) -> Int
    func relatedDevices(_ deviceID: AudioDeviceID) -> [AudioDeviceID]
    func stereoHFPSupported(_ deviceID: AudioDeviceID) -> Bool
    /// `'shal'`: `nil` when the property is missing or the read fails.
    func stereoHFPAllowed(_ deviceID: AudioDeviceID) -> Bool?
    func stereoHFPEnabled(_ deviceID: AudioDeviceID) -> Bool
    func isFormatSettable(_ deviceID: AudioDeviceID) -> Bool
    func currentAudioProfile(_ deviceID: AudioDeviceID) -> UInt32?
    @discardableResult
    func setBluetoothFormat(_ deviceID: AudioDeviceID, format: UInt32) -> OSStatus

    func getVirtualMainVolume(_ deviceID: AudioDeviceID) -> Float?
    func hasSettableVirtualMainVolume(_ deviceID: AudioDeviceID) -> Bool
    func hasSettableVolume(_ deviceID: AudioDeviceID, element: AudioObjectPropertyElement) -> Bool
    func getChannelVolume(_ deviceID: AudioDeviceID, element: AudioObjectPropertyElement) -> Float?
    func setChannelVolume(_ deviceID: AudioDeviceID, element: AudioObjectPropertyElement, volume: Float) -> OSStatus
    func setVirtualMainVolume(_ deviceID: AudioDeviceID, volume: Float) -> OSStatus

    func addPropertyListener(
        objectID: AudioObjectID,
        address: AudioObjectPropertyAddress,
        queue: DispatchQueue,
        block: @escaping @Sendable () -> Void
    ) -> CoreAudioListenerToken?

    /// Blocking: dozens of CoreAudio XPC calls. Never call on the main thread.
    func discoverBluetoothHeadsets() -> [BluetoothHeadsetDevice]
}

final class CoreAudioListenerToken: @unchecked Sendable {
    private let objectID: AudioObjectID
    private var address: AudioObjectPropertyAddress
    private let queue: DispatchQueue
    private let listenerBlock: AudioObjectPropertyListenerBlock
    private let lock = NSLock()
    private var invalidated = false

    init(
        objectID: AudioObjectID,
        address: AudioObjectPropertyAddress,
        queue: DispatchQueue,
        listenerBlock: @escaping AudioObjectPropertyListenerBlock
    ) {
        self.objectID = objectID
        self.address = address
        self.queue = queue
        self.listenerBlock = listenerBlock
    }

    func invalidate() {
        lock.lock()
        if invalidated {
            lock.unlock()
            return
        }
        invalidated = true
        lock.unlock()

        var addr = address
        _ = AudioObjectRemovePropertyListenerBlock(objectID, &addr, queue, listenerBlock)
    }

    deinit {
        invalidate()
    }
}

final class CoreAudioBluetoothHardware: BluetoothAudioHardwareProviding, @unchecked Sendable {
    static let shared = CoreAudioBluetoothHardware()

    func allDevices() -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size
        ) == noErr, size > 0 else {
            return []
        }

        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var devices = [AudioDeviceID](repeating: 0, count: count)
        let status = devices.withUnsafeMutableBytes { buf in
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                0,
                nil,
                &size,
                buf.baseAddress!
            )
        }
        return status == noErr ? devices : []
    }

    func defaultOutputDeviceID() -> AudioDeviceID {
        getUInt32Property(
            objectID: AudioObjectID(kAudioObjectSystemObject),
            selector: kAudioHardwarePropertyDefaultOutputDevice
        ) ?? 0
    }

    func defaultInputDeviceID() -> AudioDeviceID {
        getUInt32Property(
            objectID: AudioObjectID(kAudioObjectSystemObject),
            selector: kAudioHardwarePropertyDefaultInputDevice
        ) ?? 0
    }

    func isAlive(_ deviceID: AudioDeviceID) -> Bool {
        guard deviceID != 0 else { return false }
        return (getUInt32Property(objectID: deviceID, selector: kAudioDevicePropertyDeviceIsAlive) ?? 0) != 0
    }

    func isRunningSomewhere(_ deviceID: AudioDeviceID) -> Bool {
        guard deviceID != 0 else { return false }
        return (getUInt32Property(objectID: deviceID, selector: kAudioDevicePropertyDeviceIsRunningSomewhere) ?? 0) != 0
    }

    func transportType(_ deviceID: AudioDeviceID) -> UInt32? {
        guard deviceID != 0 else { return nil }
        return getUInt32Property(objectID: deviceID, selector: kAudioDevicePropertyTransportType)
    }

    func deviceName(_ deviceID: AudioDeviceID) -> String? {
        guard deviceID != 0 else { return nil }
        return getCFStringProperty(objectID: deviceID, selector: kAudioObjectPropertyName)
    }

    func deviceUID(_ deviceID: AudioDeviceID) -> String? {
        guard deviceID != 0 else { return nil }
        return getCFStringProperty(objectID: deviceID, selector: kAudioDevicePropertyDeviceUID)
    }

    func deviceModelUID(_ deviceID: AudioDeviceID) -> String? {
        guard deviceID != 0 else { return nil }
        return getCFStringProperty(objectID: deviceID, selector: kAudioDevicePropertyModelUID)
    }

    func nominalSampleRate(_ deviceID: AudioDeviceID) -> Double {
        guard deviceID != 0 else { return 0 }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var rate: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &rate)
        return status == noErr ? rate : 0
    }

    func streamCount(_ deviceID: AudioDeviceID, scope: AudioObjectPropertyScope) -> Int {
        guard deviceID != 0 else { return 0 }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr else {
            return 0
        }
        return Int(size) / MemoryLayout<AudioStreamID>.size
    }

    func relatedDevices(_ deviceID: AudioDeviceID) -> [AudioDeviceID] {
        guard deviceID != 0 else { return [] }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyRelatedDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr, size > 0 else {
            return []
        }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var devices = [AudioDeviceID](repeating: 0, count: count)
        let status = devices.withUnsafeMutableBytes { buf in
            AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, buf.baseAddress!)
        }
        return status == noErr ? devices : []
    }

    func stereoHFPSupported(_ deviceID: AudioDeviceID) -> Bool {
        guard deviceID != 0 else { return false }
        return getUInt32Property(objectID: deviceID, selector: BluetoothAudioProperty.stereoHFPSupported) == 1
    }

    func stereoHFPAllowed(_ deviceID: AudioDeviceID) -> Bool? {
        guard deviceID != 0 else { return nil }
        return getUInt32Property(objectID: deviceID, selector: BluetoothAudioProperty.stereoHFPAllowed).map { $0 == 1 }
    }

    func stereoHFPEnabled(_ deviceID: AudioDeviceID) -> Bool {
        guard deviceID != 0 else { return false }
        return getUInt32Property(objectID: deviceID, selector: BluetoothAudioProperty.stereoHFPEnabled) == 1
    }

    func isFormatSettable(_ deviceID: AudioDeviceID) -> Bool {
        guard deviceID != 0 else { return false }
        var address = AudioObjectPropertyAddress(
            mSelector: BluetoothAudioProperty.format,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var settable: DarwinBoolean = false
        let status = AudioObjectIsPropertySettable(deviceID, &address, &settable)
        return status == noErr && settable.boolValue
    }

    func currentAudioProfile(_ deviceID: AudioDeviceID) -> UInt32? {
        guard deviceID != 0 else { return nil }
        return getUInt32Property(objectID: deviceID, selector: BluetoothAudioProperty.currentAudioProfile)
    }

    @discardableResult
    func setBluetoothFormat(_ deviceID: AudioDeviceID, format: UInt32) -> OSStatus {
        guard deviceID != 0 else { return kAudioHardwareBadDeviceError }
        var address = AudioObjectPropertyAddress(
            mSelector: BluetoothAudioProperty.format,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let dict: CFDictionary = [
            BluetoothAudioProperty.formatDictKey: NSNumber(value: format)
        ] as NSDictionary
        var rawRef = Unmanaged.passUnretained(dict)
        let status = withExtendedLifetime(dict) {
            withUnsafePointer(to: &rawRef) { ptr in
                AudioObjectSetPropertyData(
                    deviceID,
                    &address,
                    0,
                    nil,
                    UInt32(MemoryLayout<Unmanaged<CFDictionary>>.size),
                    ptr
                )
            }
        }
        if status != noErr {
            HighStereoLog.log("StereoHFP: set btfo=\(format) on device \(deviceID) failed (\(status))")
        } else {
            HighStereoLog.log("StereoHFP: set btfo=\(format) on device \(deviceID)")
        }
        return status
    }

    func getVirtualMainVolume(_ deviceID: AudioDeviceID) -> Float? {
        guard deviceID != 0 else { return nil }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioHardwareServiceHasProperty(deviceID, &address) {
            var volume: Float32 = 0
            var size = UInt32(MemoryLayout<Float32>.size)
            if AudioHardwareServiceGetPropertyData(deviceID, &address, 0, nil, &size, &volume) == noErr {
                return volume
            }
        }
        if let main = getChannelVolume(deviceID, element: kAudioObjectPropertyElementMain) {
            return main
        }
        if let left = getChannelVolume(deviceID, element: 1),
           let right = getChannelVolume(deviceID, element: 2) {
            return (left + right) * 0.5
        }
        return nil
    }

    func hasSettableVirtualMainVolume(_ deviceID: AudioDeviceID) -> Bool {
        guard deviceID != 0 else { return false }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioHardwareServiceHasProperty(deviceID, &address) else { return false }
        var settable: DarwinBoolean = false
        let status = AudioHardwareServiceIsPropertySettable(deviceID, &address, &settable)
        return status == noErr && settable.boolValue
    }

    func hasSettableVolume(_ deviceID: AudioDeviceID, element: AudioObjectPropertyElement) -> Bool {
        guard deviceID != 0 else { return false }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: element
        )
        guard AudioObjectHasProperty(deviceID, &address) else { return false }
        var settable: DarwinBoolean = false
        let status = AudioObjectIsPropertySettable(deviceID, &address, &settable)
        return status == noErr && settable.boolValue
    }

    func getChannelVolume(_ deviceID: AudioDeviceID, element: AudioObjectPropertyElement) -> Float? {
        guard deviceID != 0 else { return nil }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: element
        )
        guard AudioObjectHasProperty(deviceID, &address) else { return nil }
        var volume: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &volume)
        return status == noErr ? volume : nil
    }

    func setChannelVolume(_ deviceID: AudioDeviceID, element: AudioObjectPropertyElement, volume: Float) -> OSStatus {
        guard deviceID != 0 else { return kAudioHardwareBadDeviceError }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: element
        )
        var value: Float32 = min(max(volume, 0.0), 1.0)
        return AudioObjectSetPropertyData(
            deviceID,
            &address,
            0,
            nil,
            UInt32(MemoryLayout<Float32>.size),
            &value
        )
    }

    func setVirtualMainVolume(_ deviceID: AudioDeviceID, volume: Float) -> OSStatus {
        guard deviceID != 0 else { return kAudioHardwareBadDeviceError }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Float32 = min(max(volume, 0.0), 1.0)
        return AudioHardwareServiceSetPropertyData(
            deviceID,
            &address,
            0,
            nil,
            UInt32(MemoryLayout<Float32>.size),
            &value
        )
    }

    func addPropertyListener(
        objectID: AudioObjectID,
        address: AudioObjectPropertyAddress,
        queue: DispatchQueue,
        block: @escaping @Sendable () -> Void
    ) -> CoreAudioListenerToken? {
        var addr = address
        let listenerBlock: AudioObjectPropertyListenerBlock = { _, _ in
            block()
        }
        let status = AudioObjectAddPropertyListenerBlock(objectID, &addr, queue, listenerBlock)
        guard status == noErr else { return nil }
        return CoreAudioListenerToken(
            objectID: objectID,
            address: address,
            queue: queue,
            listenerBlock: listenerBlock
        )
    }

    // MARK: - Helpers

    private func getUInt32Property(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> UInt32? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: element
        )
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &value)
        return status == noErr ? value : nil
    }

    private func getCFStringProperty(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector
    ) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfStr: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &cfStr)
        guard status == noErr, let retained = cfStr?.takeRetainedValue() else {
            return nil
        }
        return retained as String
    }
}

extension BluetoothAudioHardwareProviding {
    func deviceModelUID(_ deviceID: AudioDeviceID) -> String? { nil }

    // MARK: - Device Discovery

    func discoverBluetoothHeadsets() -> [BluetoothHeadsetDevice] {
        let devices = allDevices()
        let defaultOut = defaultOutputDeviceID()

        var byUID: [String: AudioDeviceID] = [:]
        for dev in devices {
            if let uid = deviceUID(dev) {
                byUID[uid] = dev
            }
        }

        var results: [BluetoothHeadsetDevice] = []
        for dev in devices {
            guard isAlive(dev),
                  let transport = transportType(dev),
                  transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE,
                  streamCount(dev, scope: kAudioDevicePropertyScopeOutput) > 0,
                  let uid = deviceUID(dev)
            else {
                continue
            }

            let inputID = findPairedInputDevice(outputDeviceID: dev, outputUID: uid, byUID: byUID)
            let name = deviceName(dev) ?? "Bluetooth Audio"

            results.append(BluetoothHeadsetDevice(
                outputDeviceID: dev,
                inputDeviceID: inputID,
                name: name,
                outputUID: uid,
                modelUID: deviceModelUID(dev),
                transportType: transport,
                stereoHFPSupported: stereoHFPSupported(dev),
                stereoHFPAllowed: stereoHFPAllowed(dev),
                stereoHFPEnabled: stereoHFPEnabled(dev),
                formatSettable: isFormatSettable(dev),
                currentProfileRaw: currentAudioProfile(dev),
                nominalSampleRate: nominalSampleRate(dev),
                isOutputRunning: isRunningSomewhere(dev),
                isInputRunning: inputID.map { isRunningSomewhere($0) } ?? false,
                isDefaultOutput: dev == defaultOut
            ))
        }

        return results.sorted(by: BluetoothHeadsetDevice.discoveryOrder)
    }

    fileprivate func findPairedInputDevice(
        outputDeviceID: AudioDeviceID,
        outputUID: String,
        byUID: [String: AudioDeviceID]
    ) -> AudioDeviceID? {
        // 1. Check kAudioDevicePropertyRelatedDevices first
        for related in relatedDevices(outputDeviceID) where related != outputDeviceID && related != 0 {
            if let transport = transportType(related),
               transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE,
               streamCount(related, scope: kAudioDevicePropertyScopeInput) > 0 {
                return related
            }
        }
        // 2. Fallback: swap ":output" suffix -> ":input" on UID
        if outputUID.hasSuffix(":output") {
            let inputUID = String(outputUID.dropLast(":output".count)) + ":input"
            if let candidate = byUID[inputUID],
               streamCount(candidate, scope: kAudioDevicePropertyScopeInput) > 0 {
                return candidate
            }
        }
        // 3. Unified device may expose input streams on the same AudioDeviceID
        if streamCount(outputDeviceID, scope: kAudioDevicePropertyScopeInput) > 0 {
            return outputDeviceID
        }
        return nil
    }
}
