// Ported from Airband (https://tangled.org/kaeden.codes/airband), Sources/Airband/Audio/InputKeeper.swift.
// Copyright (c) 2026 Kaeden Murphy. MIT License; see THIRD_PARTY_NOTICES.md.
// Changes: EventLog -> HighStereoLog, NotchTune queue labels.

import CoreAudio
import Foundation

/// Keeps an AirPods CoreAudio input device warm for <100ms mic startup by attaching a silent
/// dummy IOProc with `kAudioDevicePropertyIOProcStreamUsage` zeroed out for every input and output stream.
final class InputKeeper: @unchecked Sendable {
    private let lock = NSLock()
    private let listenerQueue = DispatchQueue(label: "app.notchtune.highStereo.inputKeeper", qos: .utility)

    private var heldDeviceID: AudioDeviceID = 0
    private var ioProcID: AudioDeviceIOProcID?
    private var aliveListener: CoreAudioListenerToken?

    var onDeviceDied: (@Sendable (AudioDeviceID) -> Void)?

    var isHolding: Bool {
        lock.lock()
        defer { lock.unlock() }
        return ioProcID != nil && heldDeviceID != 0
    }

    var currentHeldDeviceID: AudioDeviceID {
        lock.lock()
        defer { lock.unlock() }
        return heldDeviceID
    }

    @discardableResult
    func startHolding(inputDeviceID: AudioDeviceID) -> Bool {
        lock.lock()
        if heldDeviceID == inputDeviceID && ioProcID != nil {
            lock.unlock()
            return true
        }
        lock.unlock()

        stopHolding()

        guard inputDeviceID != 0 else { return false }

        var procID: AudioDeviceIOProcID?
        let createStatus = AudioDeviceCreateIOProcIDWithBlock(&procID, inputDeviceID, nil) { _, _, _, _, _ in
            // Intentional no-op: all streams are disabled via IOProcStreamUsage.
        }
        guard createStatus == noErr, let validProcID = procID else {
            HighStereoLog.log("InputKeeper: AudioDeviceCreateIOProcIDWithBlock failed on device \(inputDeviceID) (\(createStatus))")
            return false
        }

        // Disable all input and output streams on this IOProc so we hold the transport warm without pulling audio buffers.
        guard disableAllStreams(deviceID: inputDeviceID, procID: validProcID, scope: kAudioDevicePropertyScopeInput),
              disableAllStreams(deviceID: inputDeviceID, procID: validProcID, scope: kAudioDevicePropertyScopeOutput)
        else {
            _ = AudioDeviceDestroyIOProcID(inputDeviceID, validProcID)
            return false
        }

        let startStatus = AudioDeviceStart(inputDeviceID, validProcID)
        guard startStatus == noErr else {
            HighStereoLog.log("InputKeeper: AudioDeviceStart failed on device \(inputDeviceID) (\(startStatus))")
            _ = AudioDeviceDestroyIOProcID(inputDeviceID, validProcID)
            return false
        }

        let aliveAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let token = CoreAudioBluetoothHardware.shared.addPropertyListener(
            objectID: inputDeviceID,
            address: aliveAddress,
            queue: listenerQueue
        ) { [weak self] in
            guard let self else { return }
            if !CoreAudioBluetoothHardware.shared.isAlive(inputDeviceID) {
                HighStereoLog.log("InputKeeper: device \(inputDeviceID) died; releasing hold")
                self.stopHolding()
                self.onDeviceDied?(inputDeviceID)
            }
        }

        lock.lock()
        heldDeviceID = inputDeviceID
        ioProcID = validProcID
        aliveListener = token
        lock.unlock()

        HighStereoLog.log("InputKeeper: holding input device \(inputDeviceID) with zero-stream IOProc")
        return true
    }

    func stopHolding() {
        lock.lock()
        let deviceID = heldDeviceID
        let procID = ioProcID
        let token = aliveListener
        heldDeviceID = 0
        ioProcID = nil
        aliveListener = nil
        lock.unlock()

        token?.invalidate()

        if let procID, deviceID != 0 {
            _ = AudioDeviceStop(deviceID, procID)
            _ = AudioDeviceDestroyIOProcID(deviceID, procID)
            HighStereoLog.log("InputKeeper: released input device \(deviceID)")
        }
    }

    deinit {
        stopHolding()
    }

    private func disableAllStreams(
        deviceID: AudioDeviceID,
        procID: AudioDeviceIOProcID,
        scope: AudioObjectPropertyScope
    ) -> Bool {
        var streamsAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var streamsSize: UInt32 = 0
        let sizeStatus = AudioObjectGetPropertyDataSize(deviceID, &streamsAddr, 0, nil, &streamsSize)
        guard sizeStatus == noErr else {
            // Some scopes may legitimately have no streams property; treat empty as fine.
            return true
        }
        let streamCount = Int(streamsSize) / MemoryLayout<AudioStreamID>.size
        guard streamCount > 0 else { return true }

        // Layout of AudioHardwareIOProcStreamUsage:
        // offset 0: mIOProc (UnsafeMutableRawPointer, 8 bytes)
        // offset 8: mNumberStreams (UInt32, 4 bytes)
        // offset 12: mStreamIsOn[mNumberStreams] (UInt32[N], 4 * N bytes)
        let headerSize = MemoryLayout<UnsafeMutableRawPointer>.size + MemoryLayout<UInt32>.size
        let totalSize = headerSize + streamCount * MemoryLayout<UInt32>.size
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: totalSize,
            alignment: MemoryLayout<UnsafeMutableRawPointer>.alignment
        )
        defer { raw.deallocate() }

        // Zero-fill entire buffer (so every mStreamIsOn[i] = 0)
        raw.initializeMemory(as: UInt8.self, repeating: 0, count: totalSize)
        raw.storeBytes(of: procID, toByteOffset: 0, as: AudioDeviceIOProcID.self)
        raw.storeBytes(of: UInt32(streamCount), toByteOffset: MemoryLayout<UnsafeMutableRawPointer>.size, as: UInt32.self)

        var usageAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyIOProcStreamUsage,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectSetPropertyData(deviceID, &usageAddr, 0, nil, UInt32(totalSize), raw)
        if status != noErr {
            HighStereoLog.log(
                "InputKeeper: AudioObjectSetPropertyData(kAudioDevicePropertyIOProcStreamUsage, scope=\(scope)) failed on device \(deviceID) (\(status))"
            )
            return false
        }
        return true
    }
}
