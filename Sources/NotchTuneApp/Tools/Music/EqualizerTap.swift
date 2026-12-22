// Ported from Vorssaint (Services/Notch/NotchAudioLevelService.swift and
// CoreAudioTapCompat), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import CoreAudio
import Foundation

/// Something that hears the player and keeps the latest levels.
protocol SpectrumSource: AnyObject, Sendable {
    func start()
    func stop()
    /// The latest levels, and how many readings there have been.
    func read(into output: UnsafeMutableBufferPointer<Float>) -> UInt64
    var hasHeard: Bool { get }
}

/// Listens to one app's sound: a private tap on its processes, read through a
/// private aggregate device on the Mac's output. The app plays on untouched,
/// nothing is recorded, and both go away with this process.
///
/// Every Core Audio call runs on the tap's own queue: with a Bluetooth or USB
/// output one can take seconds, and the notch must never wait for it.
@available(macOS 14.4, *)
final class EqualizerTap: SpectrumSource, @unchecked Sendable {
    /// What a running tap was built from. Anything else needs a new one.
    private struct Route: Equatable {
        var processes: [AudioObjectID]
        var outputUID: String
        var sampleRate: Double
    }

    private struct Pipeline {
        var tap: AudioObjectID
        var aggregate: AudioObjectID
        var callback: AudioDeviceIOProcID
        var route: Route
    }

    private let bundleID: String
    private let bandCount: Int
    private let queue = DispatchQueue(label: "app.notchtune.equalizer", qos: .utility)
    private let analyser = EqualizerGuarded<SpectrumAnalyser?>(nil)
    // Touched only on `queue`.
    private var pipeline: Pipeline?
    private var listeners: EqualizerListeners?
    private var rateListener: EqualizerListeners?
    private var check: DispatchWorkItem?
    private var isRunning = false

    /// How long a burst of changes is left to settle: one app launching
    /// stirs the whole process list.
    private static let settle = 0.3

    init(bundleID: String, bandCount: Int) {
        self.bundleID = bundleID
        self.bandCount = bandCount
    }

    func start() {
        queue.async { [self] in
            guard !isRunning else { return }
            isRunning = true
            // Listening to a player must never be what keeps the Mac awake.
            _ = EqualizerHAL.write(EqualizerHAL.system, kAudioHardwarePropertySleepingIsAllowed, UInt32(1))
            listeners = EqualizerListeners([
                (EqualizerHAL.system, EqualizerHAL.address(kAudioHardwarePropertyDefaultOutputDevice)),
                (EqualizerHAL.system, EqualizerHAL.address(kAudioHardwarePropertyProcessObjectList)),
            ]) { [weak self] in self?.somethingChanged() }
            build()
        }
    }

    func stop() {
        queue.async { [self] in
            guard isRunning else { return }
            isRunning = false
            check?.cancel()
            check = nil
            listeners?.cancel()
            listeners = nil
            tearDown()
        }
    }

    func read(into output: UnsafeMutableBufferPointer<Float>) -> UInt64 {
        analyser.withLock { $0?.read(into: output) ?? 0 }
    }

    var hasHeard: Bool { analyser.withLock { $0?.hasHeard ?? false } }

    // MARK: Changes

    /// New headphones, a helper process that came or went, a rate changed
    /// for a call. Building again raises these notices too, so only a real
    /// difference counts.
    private func somethingChanged() {
        queue.async { [weak self] in
            guard let self, self.isRunning else { return }
            self.check?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.rebuildIfNeeded() }
            self.check = work
            self.queue.asyncAfter(deadline: .now() + Self.settle, execute: work)
        }
    }

    private func rebuildIfNeeded() {
        check = nil
        guard isRunning else { return }
        if let pipeline {
            let rate = EqualizerHAL.read(pipeline.aggregate, kAudioDevicePropertyNominalSampleRate, Float64(0))
            guard processes() != pipeline.route.processes || EqualizerHAL.outputUID() != pipeline.route.outputUID
                || rate != pipeline.route.sampleRate else { return }
        }
        tearDown()
        build()
    }

    // MARK: Building

    private func processes() -> [AudioObjectID] {
        EqualizerHAL.objects(EqualizerHAL.system, kAudioHardwarePropertyProcessObjectList).filter {
            EqualizerProcesses.belongs(EqualizerHAL.string($0, kAudioProcessPropertyBundleID), to: bundleID)
        }.sorted()
    }

    /// Without a process to hear yet, the process list says when there is.
    private func build() {
        let processes = processes()
        guard pipeline == nil, !processes.isEmpty, let outputUID = EqualizerHAL.outputUID(),
              let (tap, tapUID) = EqualizerTapDescription.makeTap(of: processes) else { return }

        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "NotchTune Equalizer",
            kAudioAggregateDeviceUIDKey: "app.notchtune.equalizer.\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: tapUID, kAudioSubTapDriftCompensationKey: true]],
            // Runs only while the player makes a sound.
            kAudioAggregateDeviceTapAutoStartKey: true,
        ]
        var aggregate = AudioObjectID(kAudioObjectUnknown)
        guard AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregate) == noErr,
              aggregate != kAudioObjectUnknown else {
            AudioHardwareDestroyProcessTap(tap)
            return
        }
        func undo() {
            AudioHardwareDestroyAggregateDevice(aggregate)
            AudioHardwareDestroyProcessTap(tap)
        }

        // The callback reads 32-bit float and nothing else.
        guard let format = EqualizerHAL.read(tap, kAudioTapPropertyFormat, AudioStreamBasicDescription()),
              format.mFormatID == kAudioFormatLinearPCM, format.mBitsPerChannel == 32,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0, format.mChannelsPerFrame > 0,
              format.mChannelsPerFrame == 1 || format.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0,
              let rate = EqualizerHAL.read(aggregate, kAudioDevicePropertyNominalSampleRate, Float64(0)), rate > 0,
              let analyser = SpectrumAnalyser(
                  bandCount: bandCount, channels: Int(format.mChannelsPerFrame), sampleRate: rate)
        else { return undo() }

        // Fewer, larger buffers: about forty wake-ups a second, not a hundred.
        EqualizerHAL.useLargeBuffers(aggregate, seconds: 1.0 / 45, rate: rate)

        var callback: AudioDeviceIOProcID?
        guard AudioDeviceCreateIOProcID(aggregate, equalizerCallback, analyser.core, &callback) == noErr, let callback
        else { return undo() }
        // A headset's microphone is part of its device: leave it off.
        EqualizerHAL.useOnlyTapInput(aggregate, callback)

        let pipeline = Pipeline(
            tap: tap, aggregate: aggregate, callback: callback,
            route: Route(processes: processes, outputUID: outputUID, sampleRate: rate))
        self.pipeline = pipeline
        self.analyser.withLock { $0 = analyser }
        guard AudioDeviceStart(aggregate, callback) == noErr else { return tearDown() }
        rateListener = EqualizerListeners([
            (aggregate, EqualizerHAL.address(kAudioDevicePropertyNominalSampleRate)),
        ]) { [weak self] in self?.somethingChanged() }
    }

    private func tearDown() {
        rateListener?.cancel()
        rateListener = nil
        guard let pipeline else { return }
        self.pipeline = nil
        AudioDeviceStop(pipeline.aggregate, pipeline.callback)
        AudioDeviceDestroyIOProcID(pipeline.aggregate, pipeline.callback)
        // No callback runs past this point: its memory can go.
        analyser.withLock { $0 = nil }
        AudioHardwareDestroyAggregateDevice(pipeline.aggregate)
        AudioHardwareDestroyProcessTap(pipeline.tap)
    }
}

/// The audio thread. The output half belongs to the real device underneath,
/// which would play whatever this memory last held.
private let equalizerCallback: AudioDeviceIOProc = { _, _, input, _, output, _, client in
    let buffers = UnsafeMutableAudioBufferListPointer(output)
    var index = 0
    while index < buffers.count {
        if let data = buffers[index].mData { memset(data, 0, Int(buffers[index].mDataByteSize)) }
        index += 1
    }
    if let client { client.assumingMemoryBound(to: SpectrumCore.self).pointee.process(input) }
    return noErr
}

/// `CATapDescription` is missing from early macOS 14, though its header says
/// otherwise: named here directly, the whole app would fail to launch there.
/// So the class and the call are both looked up as they're used.
enum EqualizerTapDescription {
    private typealias Create = @convention(c) (AnyObject, UnsafeMutablePointer<AudioObjectID>) -> OSStatus

    /// A private stereo mix of `processes`, which play on as they were.
    static func make(_ processes: [AudioObjectID]) -> NSObject? {
        guard let type = NSClassFromString("CATapDescription") as? NSObject.Type else { return nil }
        let description = type.init()
        let values: [(String, String, Any)] = [
            ("setProcesses:", "processes", processes.map { NSNumber(value: $0) }),
            ("setMixdown:", "mixdown", true), ("setMono:", "mono", false), ("setExclusive:", "exclusive", false),
            ("setPrivate:", "private", true), ("setMuteBehavior:", "muteBehavior", 0),
            ("setName:", "name", "NotchTune Equalizer"),
        ]
        for (setter, key, value) in values {
            guard description.responds(to: NSSelectorFromString(setter)) else { return nil }
            description.setValue(value, forKey: key)
        }
        return description
    }

    static func uid(_ description: NSObject) -> String? { (description.value(forKey: "UUID") as? UUID)?.uuidString }

    static func makeTap(of processes: [AudioObjectID]) -> (tap: AudioObjectID, uid: String)? {
        guard let description = make(processes), let uid = uid(description),
              let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "AudioHardwareCreateProcessTap") else { return nil }
        var tap = AudioObjectID(kAudioObjectUnknown)
        guard unsafeBitCast(symbol, to: Create.self)(description, &tap) == noErr, tap != kAudioObjectUnknown else { return nil }
        return (tap, uid)
    }
}

/// The Core Audio property calls the tap is made of.
enum EqualizerHAL {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(
        _ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func read<T: BitwiseCopyable>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ initial: T) -> T? {
        var address = address(selector), value = initial, size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0) }
        return status == noErr ? value : nil
    }

    static func write<T: BitwiseCopyable>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: T) -> Bool {
        var address = address(selector), value = value
        return AudioObjectSetPropertyData(object, &address, 0, nil, UInt32(MemoryLayout<T>.size), &value) == noErr
    }

    static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0) }
        guard status == noErr, let text = value?.takeRetainedValue() as String?, !text.isEmpty else { return nil }
        return text
    }

    static func objects(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
        var address = address(selector), size: UInt32 = 0
        let stride = MemoryLayout<AudioObjectID>.size
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, Int(size) >= stride else { return [] }
        var list = [AudioObjectID](repeating: 0, count: Int(size) / stride)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &list) == noErr else { return [] }
        return list.prefix(Int(size) / stride).filter { $0 != 0 }
    }

    static func outputUID() -> String? {
        guard let device = read(system, kAudioHardwarePropertyDefaultOutputDevice, AudioObjectID(0)), device != 0 else { return nil }
        return string(device, kAudioDevicePropertyDeviceUID)
    }

    /// Only this process's callback gets the larger size.
    static func useLargeBuffers(_ device: AudioObjectID, seconds: Double, rate: Double) {
        guard let range = read(device, kAudioDevicePropertyBufferFrameSizeRange, AudioValueRange()),
              range.mMaximum >= range.mMinimum, range.mMaximum > 0 else { return }
        let frames = min(range.mMaximum, max(range.mMinimum, seconds * rate))
        _ = write(device, kAudioDevicePropertyBufferFrameSize, UInt32(frames))
    }

    /// Turns off every input but the last, the tap, for this callback.
    static func useOnlyTapInput(_ device: AudioObjectID, _ callback: AudioDeviceIOProcID) {
        var address = address(kAudioDevicePropertyIOProcStreamUsage, kAudioObjectPropertyScopeInput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr,
              Int(size) >= MemoryLayout<AudioHardwareIOProcStreamUsage>.size else { return }
        let storage = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size), alignment: MemoryLayout<AudioHardwareIOProcStreamUsage>.alignment)
        defer { storage.deallocate() }
        storage.initializeMemory(as: UInt8.self, repeating: 0, count: Int(size))
        let usage = storage.assumingMemoryBound(to: AudioHardwareIOProcStreamUsage.self)
        usage.pointee.mIOProc = unsafeBitCast(callback, to: UnsafeMutableRawPointer.self)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, storage) == noErr,
              usage.pointee.mNumberStreams > 1,
              let flags = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mStreamIsOn) else { return }
        let isOn = (storage + flags).assumingMemoryBound(to: UInt32.self)
        for stream in 0..<Int(usage.pointee.mNumberStreams) - 1 { isOn[stream] = 0 }
        AudioObjectSetPropertyData(device, &address, 0, nil, size, storage)
    }
}

/// Core Audio listeners in their plain C form: listener blocks can keep
/// firing after they were removed. The client pointer is a number looked up
/// here, never an address, so a late callback finds nothing.
final class EqualizerListeners: @unchecked Sendable {
    private struct Registry {
        var handlers: [UInt: @Sendable () -> Void] = [:]
        var last: UInt = 0
    }

    private static let registry = EqualizerGuarded(Registry())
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
        for (object, address) in registered {
            var address = address
            AudioObjectRemovePropertyListener(object, &address, Self.callback, UnsafeMutableRawPointer(bitPattern: number))
        }
    }

    private static let callback: AudioObjectPropertyListenerProc = { _, _, _, client in
        let number = UInt(bitPattern: client)
        registry.withLock { $0.handlers[number] }?()
        return noErr
    }
}

/// A value behind a lock.
final class EqualizerGuarded<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) { self.value = value }

    func withLock<T>(_ body: (inout Value) throws -> T) rethrows -> T {
        try lock.withLock { try body(&value) }
    }
}
