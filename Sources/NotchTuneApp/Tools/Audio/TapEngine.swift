// Ported from Vorssaint (Services/Audio/AppVolumeMixer.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import CoreAudio
import Foundation
import NotchTuneAudioTap

/// One adjusted app's audio path: a private tap that mutes the app while it
/// is read, feeding a private aggregate device whose callback plays it again
/// at the chosen gain on the chosen output. Both are private to this process,
/// so macOS removes them, and the app plays normally, if NotchTune dies.
@available(macOS 14.4, *)
final class TapEngine: AudioEngine, @unchecked Sendable {
    /// What the callback was built for. Anything else needs a new engine.
    private struct Format: Equatable {
        var tapChannels: UInt32
        var tapRate: Double
        var outputRate: Double
        var outputChannels: [Int]
    }

    private let mixer: OpaquePointer
    private let tap: AudioObjectID
    private let aggregate: AudioObjectID
    private let callback: AudioDeviceIOProcID
    private let output: AudioObjectID
    private let format: Format
    private let onInvalidated: @Sendable () -> Void
    private let state = LockedBox(State())
    private let listeners = LockedBox<HALListeners?>(nil)
    /// Holds the callback's memory until Core Audio has let go of it.
    private let inUse = DispatchGroup()

    private struct State {
        var isStopped = false
        /// Counts format notices, so an older check can't end a newer pause.
        var notices = 0
    }

    /// Destroying a broken tap can hang, so it never happens on the caller's
    /// thread, and one that hangs doesn't hold up the next.
    private static let teardown = DispatchQueue(label: "app.notchtune.mixer.teardown", qos: .utility, attributes: .concurrent)
    private static let checks = DispatchQueue(label: "app.notchtune.mixer.format", qos: .userInitiated)

    /// The mixer must never be what keeps the Mac awake: the app playing
    /// already does that itself.
    private static let allowSleep: Void = {
        _ = HAL.write(HAL.system, HAL.address(kAudioHardwarePropertySleepingIsAllowed), UInt32(1))
    }()

    init?(_ path: AudioEnginePath, gain: Float, compensation: Float, onInvalidated: @escaping @Sendable () -> Void) {
        _ = Self.allowSleep
        guard !path.objects.isEmpty, let output = HAL.device(uid: path.outputUID) else { return nil }

        var tap = AudioObjectID(kAudioObjectUnknown)
        guard let tapUID = NTCreateProcessTap(path.objects.map { NSNumber(value: $0) }, "NotchTune Mixer", &tap) else { return nil }

        var aggregate = AudioObjectID(kAudioObjectUnknown)
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "NotchTune Mixer",
            kAudioAggregateDeviceUIDKey: "app.notchtune.mixer.\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceMainSubDeviceKey: path.outputUID,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: path.outputUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: tapUID, kAudioSubTapDriftCompensationKey: true]],
            // Runs only once the app plays.
            kAudioAggregateDeviceTapAutoStartKey: true,
        ]
        guard AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregate) == noErr,
              aggregate != kAudioObjectUnknown
        else {
            AudioHardwareDestroyProcessTap(tap)
            return nil
        }

        let pair = HAL.stereoPair(output)
        guard let format = Self.format(tap: tap, aggregate: aggregate),
              let mixer = nt_mixer_create(
                  format.tapChannels, UInt32(format.outputChannels.reduce(0, +)), pair.left, pair.right, format.outputRate)
        else {
            AudioHardwareDestroyAggregateDevice(aggregate)
            AudioHardwareDestroyProcessTap(tap)
            return nil
        }
        nt_mixer_set_gain(mixer, gain)
        nt_mixer_set_compensation(mixer, compensation)

        var callback: AudioDeviceIOProcID?
        guard AudioDeviceCreateIOProcID(aggregate, nt_mixer_io_proc, UnsafeMutableRawPointer(mixer), &callback) == noErr,
              let callback
        else {
            AudioHardwareDestroyAggregateDevice(aggregate)
            AudioHardwareDestroyProcessTap(tap)
            nt_mixer_destroy(mixer)
            return nil
        }
        // A headset's microphone is part of its device: leave it off.
        nt_use_only_tap_input(aggregate, callback)

        self.mixer = mixer
        self.tap = tap
        self.aggregate = aggregate
        self.callback = callback
        self.output = output
        self.format = format
        self.onInvalidated = onInvalidated
        inUse.enter()

        let streams = HAL.objects(aggregate, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput)
        let watched = [
            (tap, HAL.address(kAudioTapPropertyFormat)),
            (aggregate, HAL.address(kAudioDevicePropertyNominalSampleRate)),
            (aggregate, HAL.address(kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeOutput)),
            (output, HAL.address(kAudioDevicePropertyDeviceIsAlive)),
        ] + streams.map { ($0, HAL.address(kAudioStreamPropertyVirtualFormat)) }
        listeners.withLock { $0 = HALListeners(watched) { [weak self] in self?.formatMayHaveChanged() } }

        // Anything that changed before the listeners were in place.
        guard Self.format(tap: tap, aggregate: aggregate) == format, AudioDeviceStart(aggregate, callback) == noErr else {
            stop()
            return nil
        }
    }

    deinit {
        stop()
        let mixer = mixer
        inUse.notify(queue: Self.teardown) { nt_mixer_destroy(mixer) }
    }

    /// Nil unless both ends are plain 32-bit float, the only thing the
    /// callback reads and writes.
    private static func format(tap: AudioObjectID, aggregate: AudioObjectID) -> Format? {
        guard let tapFormat = HAL.read(tap, HAL.address(kAudioTapPropertyFormat), AudioStreamBasicDescription()),
              isFloat(tapFormat), (1...2).contains(tapFormat.mChannelsPerFrame),
              tapFormat.mChannelsPerFrame == 1 || tapFormat.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0,
              let rate = HAL.read(aggregate, HAL.address(kAudioDevicePropertyNominalSampleRate), Float64(0)), rate > 0
        else { return nil }
        let streams = HAL.objects(aggregate, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput)
        let channels = HAL.streamChannels(aggregate, .output)
        guard !streams.isEmpty, channels.contains(where: { $0 > 0 }), streams.allSatisfy({
            HAL.read($0, HAL.address(kAudioStreamPropertyVirtualFormat), AudioStreamBasicDescription()).map(isFloat) ?? false
        }) else { return nil }
        return Format(tapChannels: tapFormat.mChannelsPerFrame, tapRate: tapFormat.mSampleRate, outputRate: rate, outputChannels: channels)
    }

    private static func isFloat(_ format: AudioStreamBasicDescription) -> Bool {
        format.mFormatID == kAudioFormatLinearPCM && format.mBitsPerChannel == 32
            && format.mFormatFlags & kAudioFormatFlagIsFloat != 0
            && format.mFormatFlags & kAudioFormatFlagIsBigEndian == 0
    }

    /// AirPods change their format when a call starts, and an unplugged
    /// output has none. Quiet until it's known to be the same; otherwise the
    /// app gets its own sound back and the mixer builds a new engine.
    private func formatMayHaveChanged() {
        let notice = state.withLock { state -> Int? in
            guard !state.isStopped else { return nil }
            nt_mixer_set_suspended(mixer, true)
            state.notices += 1
            return state.notices
        }
        guard let notice else { return }
        Self.checks.async { [weak self] in
            guard let self else { return }
            let isAlive = HAL.read(output, HAL.address(kAudioDevicePropertyDeviceIsAlive), UInt32(0)) == 1
            if isAlive, Self.format(tap: tap, aggregate: aggregate) == format {
                state.withLock {
                    if !$0.isStopped, $0.notices == notice { nt_mixer_set_suspended(self.mixer, false) }
                }
            } else if stopIfRunning() {
                onInvalidated()
            }
        }
    }

    func setGain(_ gain: Float) { nt_mixer_set_gain(mixer, gain) }
    func setCompensation(_ compensation: Float) { nt_mixer_set_compensation(mixer, compensation) }
    var cycles: UInt64 { nt_mixer_cycles(mixer) }
    var signalCycles: UInt64 { nt_mixer_signal_cycles(mixer) }

    func stop() { _ = stopIfRunning() }

    private func stopIfRunning() -> Bool {
        guard state.withLock({ state in
            defer { state.isStopped = true }
            return !state.isStopped
        }) else { return false }
        listeners.withLock { $0?.cancel(); $0 = nil }
        // The app is muted only while its tap is read: stopping hands the
        // sound back at once. The rest may wait on Core Audio.
        AudioDeviceStop(aggregate, callback)
        let (aggregate, callback, tap, inUse) = (aggregate, callback, tap, inUse)
        Self.teardown.async {
            AudioDeviceDestroyIOProcID(aggregate, callback)
            inUse.leave()
            AudioHardwareDestroyAggregateDevice(aggregate)
            AudioHardwareDestroyProcessTap(tap)
        }
        return true
    }
}
