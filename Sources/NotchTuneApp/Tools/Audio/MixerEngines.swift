// Ported from Vorssaint (Services/Audio/AppVolumeMixer.swift and MixerRoutingSupport.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import CoreAudio
import Foundation
import Observation

/// Keeps one audio engine per adjusted app: builds, swaps, checks and stops
/// them. An engine that fails is dropped, which gives the app its own sound
/// back; after two failures on the same path the app is left alone.
@MainActor
@Observable
final class MixerEngines {
    struct Target: Equatable, Sendable {
        var path: AudioEnginePath
        var gain: Float
        var compensation: Float = 1
        var isPlaying: Bool
    }

    private struct Running {
        let engine: any AudioEngine
        let path: AudioEnginePath
        /// Callbacks at the last look, and whether the app was playing then.
        var cyclesSeen: UInt64?
        /// Checks in a row that found it running without a sound.
        var silentChecks = 0
        /// Waiting to be replaced by one that starts asleep.
        var rest: Task<Void, Never>?
    }

    private struct Build {
        let token: Int
        let path: AudioEnginePath
    }

    private struct Failure {
        let path: AudioEnginePath
        var count: Int
    }

    /// Apps whose sound can't be changed right now.
    private(set) var failed: Set<String> = []

    /// An engine this long without a callback while its app plays is only
    /// muting it. A healthy one runs hundreds a second.
    @ObservationIgnored var stallWindow: Duration = .milliseconds(1500)
    /// An app quiet this long lets its engine, and the output, sleep.
    @ObservationIgnored var restDelay: Duration = .seconds(8)
    /// Checks in a row, about half a minute, after which an engine has proved
    /// itself and an earlier failure no longer counts.
    private static let provenChecks = 20

    @ObservationIgnored private let hardware: any AudioHardware
    @ObservationIgnored private var targets: [String: Target] = [:]
    @ObservationIgnored private var running: [String: Running] = [:]
    @ObservationIgnored private var builds: [String: Build] = [:]
    @ObservationIgnored private var failures: [String: Failure] = [:]
    @ObservationIgnored private var outputs: Set<String> = []
    @ObservationIgnored private var lastToken = 0
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    /// Building or stopping one can wait on Core Audio; the others go on.
    @ObservationIgnored private let queue = DispatchQueue(
        label: "app.notchtune.mixer.engines", qos: .userInitiated, attributes: .concurrent)
    /// Every build and stop under way, so `stopAll` can wait for them.
    @ObservationIgnored private let work = DispatchGroup()
    /// Engines built but not in `running` yet. Each `stopAll` starts a new
    /// generation; a build from an older one stops what it made by itself.
    @ObservationIgnored private let nursery = LockedBox<(generation: Int, engines: [Int: any AudioEngine])>((0, [:]))
    /// Without the audio permission a tap hears only silence. While that
    /// can't be ruled out, engines that never hear a thing are stopped, and
    /// `onSilence` says so.
    @ObservationIgnored var provesSound = false
    @ObservationIgnored private var hasHeardSound = false
    @ObservationIgnored var onSilence: () -> Void = {}
    /// An engine stopped itself: read the devices again.
    @ObservationIgnored var onInvalidated: () -> Void = {}

    init(hardware: any AudioHardware) {
        self.hardware = hardware
    }

    var runningIDs: Set<String> { Set(running.keys) }
    var isIdle: Bool { running.isEmpty && builds.isEmpty }
    var isBuilding: Bool { !builds.isEmpty }

    /// Brings the engines in line: exactly one for each target.
    func update(_ targets: [String: Target], outputs: Set<String>) {
        self.targets = targets
        self.outputs = outputs
        for id in Set(running.keys).union(builds.keys).union(failures.keys) where targets[id] == nil { drop(id) }
        for id in targets.keys { reconcile(id) }
        updateWatchdog()
    }

    /// The user touched this app: whatever failed may work now.
    func forgetFailures(_ id: String? = nil) {
        if let id {
            failures[id] = nil
            failed.remove(id)
        } else {
            failures = [:]
            failed = []
        }
    }

    /// Hands every app its own sound back before returning, waiting at most
    /// `timeout` for a stuck audio daemon.
    func stopAll(timeout: TimeInterval = 1) {
        targets = [:]
        builds = [:]
        forgetFailures()
        watchdog?.cancel()
        watchdog = nil
        let unclaimed = nursery.withLock { nursery in
            let engines = Array(nursery.engines.values)
            nursery = (nursery.generation + 1, [:])
            return engines
        }
        for engine in unclaimed { queue.async(group: work) { engine.stop() } }
        for engine in running.values { stop(engine) }
        running = [:]
        _ = work.wait(timeout: .now() + timeout)
    }

    private func drop(_ id: String) {
        builds[id] = nil
        forgetFailures(id)
        if let old = running.removeValue(forKey: id) { stop(old) }
    }

    private func stop(_ running: Running) {
        running.rest?.cancel()
        let engine = running.engine
        queue.async(group: work) { engine.stop() }
    }

    private func reconcile(_ id: String) {
        guard let target = targets[id] else { return drop(id) }
        if let current = running[id] {
            if current.path == target.path {
                builds[id] = nil
                current.engine.setGain(target.gain)
                current.engine.setCompensation(target.compensation)
                updateRest(id)
                return
            }
            // Its output is gone, so it can only mute.
            if !outputs.contains(current.path.outputUID) {
                running[id] = nil
                stop(current)
            }
        }
        guard builds[id]?.path != target.path else { return }
        builds[id] = nil
        if let failure = failures[id] {
            if failure.path == target.path, failure.count >= 2 {
                if let current = running.removeValue(forKey: id) { stop(current) }
                failed.insert(id)
                return
            }
            if failure.path != target.path { forgetFailures(id) }
        }
        build(id, target)
    }

    private func build(_ id: String, _ target: Target) {
        lastToken += 1
        let token = lastToken
        builds[id] = Build(token: token, path: target.path)
        // Two engines on one app would play it twice, so a replacement stays
        // quiet until the old one has stopped.
        let gain = running[id] == nil ? target.gain : 0
        let hardware = hardware
        let generation = nursery.withLock { $0.generation }
        Task { [weak self, queue, work, nursery] in
            let engine = await withCheckedContinuation { continuation in
                queue.async(group: work) {
                    let engine = nursery.withLock { $0.generation == generation } ? hardware.makeEngine(
                        target.path, gain: gain, compensation: target.compensation,
                        onInvalidated: { Task { @MainActor in self?.invalidated(id) } }) : nil
                    let isWanted = nursery.withLock { nursery in
                        guard nursery.generation == generation else { return false }
                        nursery.engines[token] = engine
                        return true
                    }
                    if !isWanted { engine?.stop() }
                    continuation.resume(returning: isWanted ? engine : nil)
                }
            }
            nursery.withLock { _ = $0.engines.removeValue(forKey: token) }
            guard let self else {
                engine?.stop()
                return
            }
            install(id, token, engine)
        }
    }

    private func install(_ id: String, _ token: Int, _ engine: (any AudioEngine)?) {
        guard let build = builds[id], build.token == token, let target = targets[id], target.path == build.path else {
            // Too late: something else is wanted by now.
            if let engine { queue.async(group: work) { engine.stop() } }
            return
        }
        builds[id] = nil
        guard let engine else { return fail(id, build.path) }
        let old = running[id]
        running[id] = Running(engine: engine, path: build.path)
        engine.setCompensation(target.compensation)
        engine.setGain(target.gain)
        if let old { stop(old) }
        failed.remove(id)
        updateRest(id)
        updateWatchdog()
    }

    private func fail(_ id: String, _ path: AudioEnginePath) {
        failures[id] = Failure(path: path, count: failures[id]?.path == path ? (failures[id]?.count ?? 0) + 1 : 1)
        reconcile(id)
    }

    /// The output changed under an engine, which has already stopped.
    private func invalidated(_ id: String) {
        guard running[id] != nil || builds[id] != nil else { return }
        if let current = running.removeValue(forKey: id) { stop(current) }
        builds[id] = nil
        onInvalidated()
    }

    // MARK: Checks

    private func updateWatchdog() {
        let isNeeded = running.keys.contains { targets[$0]?.isPlaying == true }
        guard isNeeded != (watchdog != nil) else { return }
        watchdog?.cancel()
        watchdog = nil
        guard isNeeded else { return }
        let window = stallWindow
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: window, tolerance: window / 4)
                guard !Task.isCancelled else { return }
                self?.checkForStalls()
            }
        }
    }

    private func checkForStalls() {
        for (id, current) in running {
            guard targets[id]?.isPlaying == true else {
                running[id]?.cyclesSeen = nil
                continue
            }
            let cycles = current.engine.cycles
            if current.cyclesSeen == cycles {
                running[id] = nil
                stop(current)
                fail(id, current.path)
            } else {
                running[id]?.cyclesSeen = cycles
                if current.engine.signalCycles > 0 { hasHeardSound = true }
                running[id]?.silentChecks += 1
                if current.silentChecks >= Self.provenChecks { failures[id] = nil }
                if provesSound, !hasHeardSound, current.silentChecks >= 2 { return onSilence() }
            }
        }
        updateWatchdog()
    }

    /// A running engine keeps its output awake even while the app is quiet.
    /// After a while a fresh one takes its place, which sleeps until the app
    /// plays again.
    private func updateRest(_ id: String) {
        guard let current = running[id] else { return }
        let isQuiet = targets[id]?.isPlaying == false && current.engine.cycles > 0
        guard isQuiet != (current.rest != nil) else { return }
        current.rest?.cancel()
        guard isQuiet else {
            running[id]?.rest = nil
            return
        }
        let delay = restDelay
        running[id]?.rest = Task { [weak self] in
            try? await Task.sleep(for: delay, tolerance: .seconds(1))
            guard !Task.isCancelled, let self, let target = targets[id], !target.isPlaying,
                  let current = running.removeValue(forKey: id) else { return }
            stop(current)
            reconcile(id)
        }
    }
}
