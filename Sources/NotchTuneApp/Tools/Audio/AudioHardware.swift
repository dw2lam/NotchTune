// Ported from Vorssaint (Services/Audio/AppVolumeMixer.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import CoreAudio
import Foundation

enum AudioDirection: Sendable { case output, input }

/// A speaker, headphones or microphone macOS lists.
struct AudioDevice: Identifiable, Equatable, Sendable {
    enum Transport: Equatable, Sendable {
        case builtIn, bluetooth, usb, display, airPlay, iPhone, virtual, other
    }

    /// Stays the same when the device comes back; `object` doesn't.
    let uid: String
    let object: AudioObjectID
    let name: String
    var transport: Transport = .other
    var isHeadphones = false

    var id: String { uid }

    func symbol(_ direction: AudioDirection) -> String {
        let name = name.lowercased()
        if name.contains("airpods max") { return "airpodsmax" }
        if name.contains("airpods pro") { return "airpodspro" }
        if name.contains("airpods") { return "airpods" }
        if direction == .input {
            switch transport {
            case .iPhone: return "iphone"
            case .bluetooth: return "headphones"
            case .virtual: return "waveform"
            default: return "mic"
            }
        }
        if isHeadphones { return "headphones" }
        switch transport {
        case .builtIn: return "laptopcomputer"
        case .display: return "display"
        case .airPlay: return "airplayaudio"
        case .iPhone: return "iphone"
        case .virtual: return "waveform"
        case .bluetooth, .usb, .other: return "hifispeaker"
        }
    }
}

/// Nil where the device has no such control.
struct AudioLevel: Equatable, Sendable {
    /// 0…1
    var volume: Double?
    var isMuted: Bool?
}

/// What's plugged in, what's in use, and how loud it is.
struct AudioState: Equatable, Sendable {
    var outputs: [AudioDevice] = []
    var inputs: [AudioDevice] = []
    var outputUID: String?
    var inputUID: String?
    var outputLevel = AudioLevel()
    var inputLevel = AudioLevel()

    var output: AudioDevice? { outputs.first { $0.uid == outputUID } }
    var input: AudioDevice? { inputs.first { $0.uid == inputUID } }

    func current(_ direction: AudioDirection) -> AudioDevice? { direction == .output ? output : input }

    func level(_ direction: AudioDirection) -> AudioLevel { direction == .output ? outputLevel : inputLevel }

    mutating func setLevel(_ level: AudioLevel, _ direction: AudioDirection) {
        if direction == .output { outputLevel = level } else { inputLevel = level }
    }
}

/// One mute switch or gain of a microphone: the whole device (element 0) or
/// one channel.
struct MicControl: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case mute, gain }

    var kind: Kind
    var element: UInt32
    var value: Float
}

/// A process that holds an audio connection.
struct AudioProcess: Equatable, Sendable {
    let object: AudioObjectID
    let pid: pid_t
    var bundleID: String?
    /// It has output running now, even if what it plays is silence.
    var isPlaying: Bool
    /// For each output it plays to, how many channels the stream carrying
    /// the stereo pair has.
    var outputWidths: [Int] = []
}

/// Something in the audio system that can change.
enum AudioTopic: Hashable, Sendable {
    /// The device list, and which devices are in use.
    case devices
    /// What's plugged into an output's jack, on Macs where headphones and
    /// speakers share one device.
    case jack(AudioObjectID)
    case level(AudioObjectID, AudioDirection)
    /// Every mute and gain of a microphone, by channel.
    case micControls(AudioObjectID)
    case processList
    /// Whether a process plays, and where.
    case process(AudioObjectID)
}

/// Notifies until cancelled (or let go).
protocol AudioObservation: AnyObject, Sendable {
    func cancel()
}

/// macOS's System Audio Recording permission, which process taps need.
enum AudioCaptureAccess: Sendable {
    case granted, denied, notAsked
    /// This macOS won't say.
    case unknown

    var allowsEngines: Bool { self == .granted || self == .unknown }
}

/// Which audio a mixer engine takes and where it plays it.
struct AudioEnginePath: Equatable, Sendable {
    var objects: [AudioObjectID]
    var outputUID: String
}

/// One app's audio, taken by a tap and played at another volume or on
/// another output. While it runs, the app's own sound is muted.
protocol AudioEngine: AnyObject, Sendable {
    func setGain(_ gain: Float)
    func setCompensation(_ compensation: Float)
    /// How many callbacks have played the app.
    var cycles: UInt64 { get }
    /// How many of those carried sound.
    var signalCycles: UInt64 { get }
    /// Hands the app its own sound back before returning. Safe to repeat.
    func stop()
}

/// Core Audio, behind an interface so tests never touch it. Calls can block
/// for as long as the audio daemon is busy: make them off the main thread.
protocol AudioHardware: AnyObject, Sendable {
    func readState() -> AudioState

    /// Makes it the Mac's output or input.
    func use(_ device: AudioDevice, as direction: AudioDirection) -> Bool
    func level(of device: AudioDevice, _ direction: AudioDirection) -> AudioLevel
    func setVolume(_ volume: Double, of device: AudioDevice, _ direction: AudioDirection) -> Bool
    func setMuted(_ muted: Bool, of device: AudioDevice, _ direction: AudioDirection) -> Bool

    /// The mute switches and gains that can be set, with their values.
    func micControls(of device: AudioDevice) -> [MicControl]
    func write(_ control: MicControl, to device: AudioDevice) -> Bool

    /// `handler` runs on a Core Audio thread.
    func observe(_ topics: Set<AudioTopic>, _ handler: @escaping @Sendable () -> Void) -> any AudioObservation

    // Per-app volume, macOS 14.4 and later.
    var supportsEngines: Bool { get }
    func processes() -> [AudioProcess]
    /// Reads the permission; never asks.
    func captureAccess() -> AudioCaptureAccess
    /// Asks for it. Only after a click.
    func requestCaptureAccess(_ done: @escaping @Sendable (AudioCaptureAccess) -> Void)
    /// Starts an engine. `onInvalidated` runs, on any thread, after an engine
    /// stopped itself because its output changed.
    func makeEngine(
        _ path: AudioEnginePath, gain: Float, compensation: Float, onInvalidated: @escaping @Sendable () -> Void
    ) -> (any AudioEngine)?
}
