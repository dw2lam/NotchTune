// Ported from Vorssaint (Services/Audio/AppVolumeMixer.swift and MixerRoutingSupport.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import AudioToolbox
import CoreAudio
import NotchTuneAudioTap

/// The Core Audio property calls everything here is made of.
enum HAL {
    static let system = AudioObjectID(kAudioObjectSystemObject)
    static let main = kAudioObjectPropertyElementMain

    static func address(
        _ selector: AudioObjectPropertySelector,
        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        _ element: AudioObjectPropertyElement = main
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    static func scope(_ direction: AudioDirection) -> AudioObjectPropertyScope {
        direction == .output ? kAudioObjectPropertyScopeOutput : kAudioObjectPropertyScopeInput
    }

    static func read<T: BitwiseCopyable>(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, _ initial: T) -> T? {
        var address = address, value = initial
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0)
        }
        return status == noErr ? value : nil
    }

    static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0)
        }
        guard status == noErr, let text = value?.takeRetainedValue() as String?, !text.isEmpty else { return nil }
        return text
    }

    static func objects(
        _ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> [AudioObjectID] {
        var address = address(selector, scope)
        var size: UInt32 = 0
        let stride = MemoryLayout<AudioObjectID>.size
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, Int(size) >= stride else { return [] }
        var list = [AudioObjectID](repeating: 0, count: Int(size) / stride)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &list) == noErr else { return [] }
        return list.prefix(Int(size) / stride).filter { $0 != 0 }
    }

    static func isSettable(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> Bool {
        var address = address
        var settable = DarwinBoolean(false)
        return AudioObjectHasProperty(object, &address)
            && AudioObjectIsPropertySettable(object, &address, &settable) == noErr && settable.boolValue
    }

    static func write<T: BitwiseCopyable>(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, _ value: T) -> Bool {
        var address = address, value = value
        return AudioObjectSetPropertyData(object, &address, 0, nil, UInt32(MemoryLayout<T>.size), &value) == noErr
    }

    static func device(uid: String) -> AudioObjectID? {
        var address = address(kAudioHardwarePropertyTranslateUIDToDevice)
        var qualifier = uid as CFString
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafePointer(to: &qualifier) {
            AudioObjectGetPropertyData(system, &address, UInt32(MemoryLayout<CFString>.size), $0, &size, &device)
        }
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }

    /// How many channels each stream of a device carries, in order.
    static func streamChannels(_ device: AudioObjectID, _ direction: AudioDirection) -> [Int] {
        var address = address(kAudioDevicePropertyStreamConfiguration, scope(direction))
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr,
              Int(size) >= MemoryLayout<AudioBufferList>.size else { return [] }
        let storage = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { storage.deallocate() }
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, storage) == noErr else { return [] }
        return UnsafeMutableAudioBufferListPointer(storage.assumingMemoryBound(to: AudioBufferList.self))
            .map { Int($0.mNumberChannels) }
    }

    /// Where a stereo app plays on a device, counting channels from 0.
    static func stereoPair(_ device: AudioObjectID) -> (left: UInt32, right: UInt32) {
        let pair = read(device, address(kAudioDevicePropertyPreferredChannelsForStereo, kAudioObjectPropertyScopeOutput),
                        SIMD2<UInt32>(1, 2)) ?? SIMD2(1, 2)
        guard pair.x > 0, pair.y > 0 else { return (0, 1) }
        return (pair.x - 1, pair.y - 1)
    }
}

/// Core Audio listeners in their plain C form: listener blocks can keep
/// firing after they were removed. The client pointer is a number looked up
/// here, never an address, so a late callback finds nothing.
final class HALListeners: AudioObservation, @unchecked Sendable {
    private struct Registry: @unchecked Sendable {
        var handlers: [UInt: @Sendable () -> Void] = [:]
        var last: UInt = 0
    }

    private static let registry = LockedBox(Registry())
    /// Removing a listener can wait on a busy audio daemon.
    private static let removal = DispatchQueue(label: "app.notchtune.audio.listeners", qos: .utility)

    private let number: UInt
    private let registered: [(object: AudioObjectID, address: AudioObjectPropertyAddress)]

    init(_ properties: [(AudioObjectID, AudioObjectPropertyAddress)], _ handler: @escaping @Sendable () -> Void) {
        let number = Self.registry.withLock { registry in
            registry.last += 1
            registry.handlers[registry.last] = handler
            return registry.last
        }
        self.number = number
        registered = properties.filter { object, address in
            var address = address
            return AudioObjectAddPropertyListener(object, &address, Self.callback, UnsafeMutableRawPointer(bitPattern: number)) == noErr
        }.map { (object: $0.0, address: $0.1) }
    }

    deinit { cancel() }

    func cancel() {
        let number = number
        guard Self.registry.withLock({ $0.handlers.removeValue(forKey: number) }) != nil else { return }
        let box = LockedBox(registered)
        Self.removal.async {
            for (object, address) in box.withLock({ $0 }) {
                var address = address
                AudioObjectRemovePropertyListener(object, &address, Self.callback, UnsafeMutableRawPointer(bitPattern: number))
            }
        }
    }

    private static let callback: AudioObjectPropertyListenerProc = { _, _, _, client in
        let number = UInt(bitPattern: client)
        registry.withLock { $0.handlers[number] }?()
        return noErr
    }
}

/// A value behind a lock.
final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) { self.value = value }

    func withLock<T>(_ body: (inout Value) throws -> T) rethrows -> T {
        try lock.withLock { try body(&value) }
    }
}

/// The mute switch sits on the whole device or on each channel, depending on
/// the driver. An audio interface can have many channels, all of them live.
enum AudioMuteSwitches {
    static func isMuted(whole: Bool?, channels: @autoclosure () -> [Bool]) -> Bool? {
        if let whole { return whole }
        let channels = channels()
        return channels.isEmpty ? nil : channels.allSatisfy { $0 }
    }

    /// Flips the device's own switch, or else every channel's. `write`
    /// answers whether an element (0 is the whole device) took it.
    static func set(channels: UInt32, write: (UInt32) -> Bool) -> Bool {
        let whole = write(HAL.main)
        // The first pair is set along with it, for drivers that keep both.
        let written = (1...max(whole ? 2 : channels, 2)).filter(write)
        return whole || !written.isEmpty
    }
}

final class LiveAudioHardware: AudioHardware {
    // MARK: Devices

    func readState() -> AudioState {
        var state = AudioState()
        for object in HAL.objects(HAL.system, kAudioHardwarePropertyDevices) {
            let hasOutput = !HAL.objects(object, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput).isEmpty
            let hasInput = !HAL.objects(object, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput).isEmpty
            guard hasOutput || hasInput, isListed(object),
                  let uid = HAL.string(object, kAudioDevicePropertyDeviceUID) else { continue }
            if hasOutput, canBeDefault(object, .output) { state.outputs.append(device(object, uid, .output)) }
            if hasInput, canBeDefault(object, .input) { state.inputs.append(device(object, uid, .input)) }
        }
        state.outputs.sort(by: Self.isBefore)
        state.inputs.sort(by: Self.isBefore)
        state.outputUID = defaultUID(kAudioHardwarePropertyDefaultOutputDevice)
        state.inputUID = defaultUID(kAudioHardwarePropertyDefaultInputDevice)
        if let output = state.output { state.outputLevel = level(of: output, .output) }
        if let input = state.input { state.inputLevel = level(of: input, .input) }
        return state
    }

    private static func isBefore(_ a: AudioDevice, _ b: AudioDevice) -> Bool {
        if (a.transport == .builtIn) != (b.transport == .builtIn) { return a.transport == .builtIn }
        if (a.transport == .virtual) != (b.transport == .virtual) { return b.transport == .virtual }
        let order = a.name.localizedStandardCompare(b.name)
        return order == .orderedSame ? a.uid < b.uid : order == .orderedAscending
    }

    private func isListed(_ object: AudioObjectID) -> Bool {
        if HAL.read(object, HAL.address(kAudioDevicePropertyDeviceIsAlive), UInt32(1)) == 0 { return false }
        if let hidden = HAL.read(object, HAL.address(kAudioDevicePropertyIsHidden), UInt32(0)), hidden != 0 { return false }
        // The mixer's own aggregates are listed to this process.
        return !isPrivateAggregate(object)
    }

    private func isPrivateAggregate(_ object: AudioObjectID) -> Bool {
        guard HAL.read(object, HAL.address(kAudioDevicePropertyTransportType), UInt32(0)) == kAudioDeviceTransportTypeAggregate
        else { return false }
        var address = HAL.address(kAudioAggregateDevicePropertyComposition)
        var value: Unmanaged<CFDictionary>?
        var size = UInt32(MemoryLayout<Unmanaged<CFDictionary>?>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0)
        }
        guard status == noErr, let composition = value?.takeRetainedValue() as? [String: Any] else { return false }
        return (composition[kAudioAggregateDeviceIsPrivateKey] as? NSNumber)?.boolValue ?? false
    }

    private func canBeDefault(_ object: AudioObjectID, _ direction: AudioDirection) -> Bool {
        HAL.read(object, HAL.address(kAudioDevicePropertyDeviceCanBeDefaultDevice, HAL.scope(direction)), UInt32(0)) == 1
    }

    private func defaultUID(_ selector: AudioObjectPropertySelector) -> String? {
        guard let object = HAL.read(HAL.system, HAL.address(selector), AudioObjectID(0)), object != 0 else { return nil }
        return HAL.string(object, kAudioDevicePropertyDeviceUID)
    }

    private func device(_ object: AudioObjectID, _ uid: String, _ direction: AudioDirection) -> AudioDevice {
        let name = HAL.string(object, kAudioObjectPropertyName) ?? uid
        let transport: AudioDevice.Transport
        switch HAL.read(object, HAL.address(kAudioDevicePropertyTransportType), UInt32(0)) {
        case kAudioDeviceTransportTypeBuiltIn: transport = .builtIn
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: transport = .bluetooth
        case kAudioDeviceTransportTypeUSB: transport = .usb
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: transport = .display
        case kAudioDeviceTransportTypeAirPlay: transport = .airPlay
        case kAudioDeviceTransportTypeContinuityCaptureWired, kAudioDeviceTransportTypeContinuityCaptureWireless:
            transport = .iPhone
        case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate, kAudioDeviceTransportTypeAutoAggregate:
            transport = .virtual
        default: transport = .other
        }
        var isHeadphones = false
        if direction == .output {
            let terminals = HAL.objects(object, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput).compactMap {
                HAL.read($0, HAL.address(kAudioStreamPropertyTerminalType), UInt32(0))
            }
            isHeadphones = AudioOutputLogic.looksLikeHeadphones(
                name: name, dataSource: dataSourceName(object), terminals: terminals)
        }
        return AudioDevice(uid: uid, object: object, name: name, transport: transport, isHeadphones: isHeadphones)
    }

    /// "Headphones" or "Internal Speakers", on Macs where the jack isn't a
    /// device of its own.
    private func dataSourceName(_ object: AudioObjectID) -> String? {
        guard var source = HAL.read(object, HAL.address(kAudioDevicePropertyDataSource, kAudioObjectPropertyScopeOutput), UInt32(0))
        else { return nil }
        var address = HAL.address(kAudioDevicePropertyDataSourceNameForIDCFString, kAudioObjectPropertyScopeOutput)
        var name: Unmanaged<CFString>?
        let status = withUnsafeMutablePointer(to: &source) { input in
            withUnsafeMutablePointer(to: &name) { output in
                var translation = AudioValueTranslation(
                    mInputData: UnsafeMutableRawPointer(input), mInputDataSize: UInt32(MemoryLayout<UInt32>.size),
                    mOutputData: UnsafeMutableRawPointer(output),
                    mOutputDataSize: UInt32(MemoryLayout<Unmanaged<CFString>?>.size))
                var size = UInt32(MemoryLayout<AudioValueTranslation>.size)
                return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &translation)
            }
        }
        return status == noErr ? name?.takeRetainedValue() as String? : nil
    }

    func use(_ device: AudioDevice, as direction: AudioDirection) -> Bool {
        // Object numbers don't survive a reconnect.
        guard let object = HAL.device(uid: device.uid) else { return false }
        return HAL.write(HAL.system, HAL.address(
            direction == .output ? kAudioHardwarePropertyDefaultOutputDevice : kAudioHardwarePropertyDefaultInputDevice), object)
    }

    // MARK: Levels

    private static let volumeSelectors = [
        kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyVolumeScalar,
    ]

    private static func channelCount(_ device: AudioDevice, _ direction: AudioDirection) -> UInt32 {
        UInt32(min(max(HAL.streamChannels(device.object, direction).reduce(0, +), 2), 64))
    }

    func level(of device: AudioDevice, _ direction: AudioDirection) -> AudioLevel {
        let scope = HAL.scope(direction)
        // A level that can't be set gets no slider.
        let volume = Self.volumeSelectors.lazy.map { HAL.address($0, scope) }
            .filter { HAL.isSettable(device.object, $0) }
            .compactMap { HAL.read(device.object, $0, Float32(0)) }.first
        func isMuted(_ element: AudioObjectPropertyElement) -> Bool? {
            HAL.read(device.object, HAL.address(kAudioDevicePropertyMute, scope, element), UInt32(0)).map { $0 != 0 }
        }
        let muted = AudioMuteSwitches.isMuted(
            whole: isMuted(HAL.main), channels: (1...Self.channelCount(device, direction)).compactMap(isMuted))
        return AudioLevel(volume: volume.flatMap { $0.isFinite ? Double(min(max($0, 0), 1)) : nil }, isMuted: muted)
    }

    func setVolume(_ volume: Double, of device: AudioDevice, _ direction: AudioDirection) -> Bool {
        let value = Float32(min(max(volume, 0), 1))
        return Self.volumeSelectors.map { HAL.address($0, HAL.scope(direction)) }
            .contains { HAL.isSettable(device.object, $0) && HAL.write(device.object, $0, value) }
    }

    func setMuted(_ muted: Bool, of device: AudioDevice, _ direction: AudioDirection) -> Bool {
        AudioMuteSwitches.set(channels: Self.channelCount(device, direction)) { element in
            let address = HAL.address(kAudioDevicePropertyMute, HAL.scope(direction), element)
            return HAL.isSettable(device.object, address) && HAL.write(device.object, address, UInt32(muted ? 1 : 0))
        }
    }

    // MARK: Microphones

    func micControls(of device: AudioDevice) -> [MicControl] {
        (0...Self.channelCount(device, .input)).flatMap { element -> [MicControl] in
            var controls: [MicControl] = []
            let mute = Self.micAddress(.mute, element), gain = Self.micAddress(.gain, element)
            if HAL.isSettable(device.object, mute), let value = HAL.read(device.object, mute, UInt32(0)) {
                controls.append(MicControl(kind: .mute, element: element, value: value == 0 ? 0 : 1))
            }
            if HAL.isSettable(device.object, gain), let value = HAL.read(device.object, gain, Float32(0)), value.isFinite {
                controls.append(MicControl(kind: .gain, element: element, value: value))
            }
            return controls
        }
    }

    func write(_ control: MicControl, to device: AudioDevice) -> Bool {
        let address = Self.micAddress(control.kind, control.element)
        return switch control.kind {
        case .mute: HAL.write(device.object, address, UInt32(control.value == 0 ? 0 : 1))
        case .gain: HAL.write(device.object, address, control.value)
        }
    }

    private static func micAddress(_ kind: MicControl.Kind, _ element: UInt32) -> AudioObjectPropertyAddress {
        HAL.address(kind == .mute ? kAudioDevicePropertyMute : kAudioDevicePropertyVolumeScalar,
                    kAudioObjectPropertyScopeInput, element)
    }

    // MARK: Changes

    func observe(_ topics: Set<AudioTopic>, _ handler: @escaping @Sendable () -> Void) -> any AudioObservation {
        var properties: [(AudioObjectID, AudioObjectPropertyAddress)] = []
        for topic in topics {
            switch topic {
            case .devices:
                properties += [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice,
                               kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyServiceRestarted]
                    .map { (HAL.system, HAL.address($0)) }
            case let .jack(object):
                properties.append((object, HAL.address(kAudioDevicePropertyDataSource, kAudioObjectPropertyScopeOutput)))
            case let .level(object, direction):
                let scope = HAL.scope(direction)
                properties += (Self.volumeSelectors + [kAudioDevicePropertyMute])
                    .map { (object, HAL.address($0, scope, kAudioObjectPropertyElementWildcard)) }
            case let .micControls(object):
                properties += [kAudioDevicePropertyMute, kAudioDevicePropertyVolumeScalar]
                    .map { (object, HAL.address($0, kAudioObjectPropertyScopeInput, kAudioObjectPropertyElementWildcard)) }
            case .processList:
                properties.append((HAL.system, HAL.address(kAudioHardwarePropertyProcessObjectList)))
            case let .process(object):
                properties.append((object, HAL.address(kAudioProcessPropertyIsRunningOutput)))
                properties.append((object, HAL.address(kAudioProcessPropertyDevices, kAudioObjectPropertyScopeOutput)))
            }
        }
        return HALListeners(properties, handler)
    }

    // MARK: Apps

    var supportsEngines: Bool {
        if #available(macOS 14.4, *) { true } else { false }
    }

    func processes() -> [AudioProcess] {
        guard supportsEngines else { return [] }
        var widths: [AudioObjectID: Int] = [:]
        return HAL.objects(HAL.system, kAudioHardwarePropertyProcessObjectList).compactMap { object in
            guard let pid = HAL.read(object, HAL.address(kAudioProcessPropertyPID), pid_t(-1)), pid > 0 else { return nil }
            let isPlaying = HAL.read(object, HAL.address(kAudioProcessPropertyIsRunningOutput), UInt32(0)) == 1
            let outputs = isPlaying
                ? HAL.objects(object, kAudioProcessPropertyDevices, kAudioObjectPropertyScopeOutput) : []
            return AudioProcess(
                object: object, pid: pid, bundleID: HAL.string(object, kAudioProcessPropertyBundleID), isPlaying: isPlaying,
                outputWidths: outputs.map { output in
                    if let width = widths[output] { return width }
                    let width = MixerLogic.stereoStreamWidth(
                        HAL.streamChannels(output, .output), leftChannel: Int(HAL.stereoPair(output).left))
                    widths[output] = width
                    return width
                })
        }
    }

    func makeEngine(
        _ path: AudioEnginePath, gain: Float, compensation: Float, onInvalidated: @escaping @Sendable () -> Void
    ) -> (any AudioEngine)? {
        guard #available(macOS 14.4, *) else { return nil }
        return TapEngine(path, gain: gain, compensation: compensation, onInvalidated: onInvalidated)
    }

    // MARK: Permission

    /// macOS has no public way to read this one permission, and a tap
    /// without it plays silence in place of the app. These two calls are
    /// what System Settings' own list answers to; without them the mixer
    /// falls back to listening for sound.
    private enum TCC {
        typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int32
        typealias Request = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void

        static var service: CFString { "kTCCServiceAudioCapture" as CFString }

        static func function(_ name: String) -> UnsafeMutableRawPointer? {
            guard let handle = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW) else { return nil }
            return dlsym(handle, name)
        }
    }

    func captureAccess() -> AudioCaptureAccess {
        guard let symbol = TCC.function("TCCAccessPreflight") else { return .unknown }
        return switch unsafeBitCast(symbol, to: TCC.Preflight.self)(TCC.service, nil) {
        case 0: .granted
        case 1: .denied
        case 2: .notAsked
        default: .unknown
        }
    }

    func requestCaptureAccess(_ done: @escaping @Sendable (AudioCaptureAccess) -> Void) {
        guard let symbol = TCC.function("TCCAccessRequest") else { return done(.unknown) }
        unsafeBitCast(symbol, to: TCC.Request.self)(TCC.service, nil) { done($0 ? .granted : .denied) }
    }
}
