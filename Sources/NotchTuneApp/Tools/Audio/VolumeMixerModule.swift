// Ported from Vorssaint (Services/Audio/AppVolumeMixer.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import Observation
import SwiftUI

/// A volume, a mute and an output for each app. Only an app set to something
/// other than its own sound is ever touched.
@MainActor
@Observable
final class VolumeMixerModule: ToolModule {
    let id = ToolFeatureID.volumeMixer

    /// Apps with an audio connection, by name.
    private(set) var apps: [MixerApp] = []
    private(set) var hasLoaded = false
    /// Nil until read.
    private(set) var access: AudioCaptureAccess?

    /// Saved by app: positions other than 100%, mutes, and outputs other
    /// than the Mac's.
    private(set) var volumes: [String: Double] = [:]
    private(set) var muted: Set<String> = []
    private(set) var outputs: [String: String] = [:]
    /// What to call a chosen output while it's away.
    private(set) var outputNames: [String: String] = [:]
    private(set) var arrangement = MixerArrangement()
    /// Name by identifier.
    private(set) var hidden: [String: String] = [:]

    private(set) var allowsBoost = true
    private(set) var showsQuietApps = false
    private(set) var adjustsCallApps = false
    private(set) var adjustsAppleCalls = false

    let hub: AudioHub
    let engines: MixerEngines

    @ObservationIgnored private let context: ToolContext
    @ObservationIgnored private let directory: MixerDirectory
    @ObservationIgnored private let reads = LatestJob()
    @ObservationIgnored private var observation: (any AudioObservation)?
    @ObservationIgnored private var topics: Set<AudioTopic> = []
    @ObservationIgnored private var observers: [(NotificationCenter, any NSObjectProtocol)] = []
    @ObservationIgnored private(set) var isRunning = false
    @ObservationIgnored private var followsDevices = false
    @ObservationIgnored private var isAsking = false
    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    private var isLive = false
    /// Apps that played since the notch opened: they keep their row when
    /// they pause.
    private var heard: Set<String> = []

    private var options: AudioOptions { AudioOptions(feature: id, defaults: context.defaults) }

    init(context: ToolContext, hub: AudioHub, directory: MixerDirectory = .live) {
        self.context = context
        self.hub = hub
        self.directory = directory
        engines = MixerEngines(hardware: hub.hardware)
    }

    var isSupported: Bool { hub.hardware.supportsEngines }

    /// Why this Mac can't do it, if it can't.
    var unavailableReason: String? { isSupported ? nil : "A volume for each app needs macOS 14.4 or later." }

    // MARK: Lifecycle

    func start() {
        guard !isRunning, unavailableReason == nil else { return }
        isRunning = true
        load()
        engines.onInvalidated = { [weak self] in
            self?.hub.refresh()
            self?.refresh(after: .milliseconds(150))
        }
        observe(NotificationCenter.default, NSApplication.didBecomeActiveNotification) { [weak self] in
            // Back from System Settings, perhaps with the permission.
            guard let self, isLive || hasAdjustments else { return }
            Task { await self.readAccess() }
        }
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification) { [weak self] in
            self?.engines.forgetFailures()
            self?.refresh(after: .seconds(1))
        }
        refresh()
    }

    /// The devices matter only while an app is adjusted or listed. With every
    /// app at its own volume and the notch closed, nothing is watched.
    private func followDevices(_ follow: Bool) {
        guard followsDevices != follow else { return }
        followsDevices = follow
        if follow { hub.attach(id) { [weak self] _, _ in self?.updateEngines() } } else { hub.detach(id) }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        if pendingSave != nil { save() }
        for (center, observer) in observers { center.removeObserver(observer) }
        observers = []
        reads.cancel()
        observation?.cancel()
        observation = nil
        topics = []
        engines.stopAll()
        followDevices(false)
        apps = []
        heard = []
        hasLoaded = false
        access = nil
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ action: @escaping @MainActor () -> Void) {
        observers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated(action)
        }))
    }

    /// The notch is open on the Audio tab. Apps are followed only then, or
    /// while one is adjusted.
    func setLive(_ live: Bool) {
        guard isLive != live else { return }
        isLive = live
        heard = []
        guard isRunning else { return }
        if live { Task { await readAccess() } }
        refresh()
    }

    // MARK: Apps

    @discardableResult
    func refresh(after delay: Duration = .zero) -> Task<Void, Never> {
        reads.run(after: delay) { [weak self] in
            guard let self, isRunning else { return }
            guard isLive || hasAdjustments else {
                apps = []
                updateEngines()
                followDevices(false)
                return await watch([])
            }
            followDevices(true)
            let directory = directory
            let ownPid = ProcessInfo.processInfo.processIdentifier
            let read = await hub.perform { MixerLogic.apps($0.processes(), in: directory, ownPid: ownPid) }
            guard isRunning else { return }
            if read != apps { apps = read }
            hasLoaded = true
            if isLive { heard.formUnion(read.lazy.filter(\.isPlaying).map(\.id)) }
            await watch(read)
            guard isRunning else { return }
            if access == nil, hasAdjustments { await readAccess() }
            updateEngines()
        }
    }

    private func watch(_ apps: [MixerApp]) async {
        var wanted: Set<AudioTopic> = []
        if isLive || hasAdjustments {
            wanted.insert(.processList)
            for app in apps where isLive || isAdjusted(app.id) { wanted.formUnion(app.objects.map(AudioTopic.process)) }
        }
        guard wanted != topics else { return }
        topics = wanted
        let old = observation, new = wanted
        let changed: @Sendable () -> Void = { [weak self] in
            Task { @MainActor in self?.refresh(after: .milliseconds(60)) }
        }
        observation = await hub.perform { hardware in
            old?.cancel()
            return new.isEmpty ? nil : hardware.observe(new, changed)
        }
        if !isRunning {
            observation?.cancel()
            observation = nil
            topics = []
        }
    }

    /// For tests: waits until reads and engines have caught up.
    func settle() async {
        for _ in 0..<200 {
            await reads.finish()
            await hub.settle()
            guard engines.isBuilding || isAsking else { return }
            try? await Task.sleep(for: .milliseconds(2))
        }
    }

    /// What the card lists, and what waits behind "quiet apps".
    var list: (shown: [MixerApp], quiet: [MixerApp]) {
        let visible = arrangement.sorted(apps.filter { hidden[$0.id] == nil })
        if showsQuietApps { return (visible, []) }
        let isShown = { [self] (app: MixerApp) in
            app.isPlaying || heard.contains(app.id) || isAdjusted(app.id) || arrangement.isPinned(app.id)
        }
        return (visible.filter(isShown), visible.filter { !isShown($0) })
    }

    // MARK: One app's settings

    var maximumVolume: Double { allowsBoost ? 2 : 1 }

    func volume(_ id: String) -> Double { min(volumes[id] ?? 1, maximumVolume) }
    func isMuted(_ id: String) -> Bool { muted.contains(id) }

    func isAdjusted(_ id: String) -> Bool {
        hidden[id] == nil && (muted.contains(id) || !MixerLogic.isUnity(volume(id)) || outputs[id] != nil)
    }

    var hasAdjustments: Bool { Set(volumes.keys).union(muted).union(outputs.keys).contains(where: isAdjusted) }

    /// Why this app can't be adjusted, if it can't.
    func protection(_ app: MixerApp) -> MixerProtection? {
        if app.protection == .appleCalls && adjustsAppleCalls { return nil }
        return app.protection == .call && adjustsCallApps ? nil : app.protection
    }

    func setVolume(_ volume: Double, for app: MixerApp) {
        guard protection(app) == nil else { return }
        let volume = MixerLogic.snapped(volume, maximum: maximumVolume)
        volumes[app.id] = MixerLogic.isUnity(volume) ? nil : volume
        muted.remove(app.id)
        saveSoon()
        applied(app.id)
    }

    func toggleMute(_ app: MixerApp) {
        guard protection(app) == nil else { return }
        if muted.remove(app.id) == nil {
            // Dragged down to nothing: the speaker brings it back.
            if volume(app.id) < 0.005 { volumes[app.id] = nil } else { muted.insert(app.id) }
        }
        changed(app.id)
    }

    /// Nil follows the Mac's output.
    func setOutput(_ uid: String?, for app: MixerApp) {
        guard protection(app) == nil else { return }
        outputs[app.id] = uid
        if let uid, let device = hub.state.outputs.first(where: { $0.uid == uid }) { outputNames[uid] = device.name }
        changed(app.id)
    }

    func reset(_ app: MixerApp) {
        forget(app.id)
        changed(app.id)
    }

    func resetAll() {
        volumes = [:]
        muted = []
        outputs = [:]
        save()
        engines.forgetFailures()
        refresh()
    }

    private func forget(_ id: String) {
        volumes[id] = nil
        muted.remove(id)
        outputs[id] = nil
    }

    func togglePin(_ id: String) {
        arrangement.togglePin(id)
        save()
    }

    func canMove(_ id: String, by offset: Int) -> Bool {
        arrangement.canMove(id, by: offset, shown: list.shown.map(\.id))
    }

    func move(_ id: String, by offset: Int) {
        arrangement.move(id, by: offset, shown: list.shown.map(\.id))
        save()
    }

    /// A hidden app always plays as it is.
    func hide(_ app: MixerApp) {
        forget(app.id)
        hidden[app.id] = app.name
        changed(app.id)
    }

    func unhide(_ id: String) {
        hidden[id] = nil
        save()
        refresh()
    }

    // MARK: Options

    func setAllowsBoost(_ on: Bool) {
        allowsBoost = on
        options.save(on, "boost")
        refresh()
    }

    func setShowsQuietApps(_ on: Bool) {
        showsQuietApps = on
        options.save(on, "quietApps")
    }

    func setAdjustsCallApps(_ on: Bool) {
        adjustsCallApps = on
        options.save(on, "callApps")
        refresh()
    }

    func setAdjustsAppleCalls(_ on: Bool) {
        adjustsAppleCalls = on
        options.save(on, "appleCalls")
        if !on {
            // Don't leave a hidden mute or output override for a later call.
            forget(MixerLogic.appleCallsID)
            save()
        }
        updateEngines()
        refresh()
    }

    private func load() {
        adjustsAppleCalls = options.value("appleCalls", false)
        volumes = options.value("volumes", [String: Double]()).filter { $0.value.isFinite && (0...2).contains($0.value) }
        muted = Set(options.value("muted", [String]()))
        outputs = options.value("outputs", [String: String]())
        outputNames = options.value("outputNames", [String: String]())
        hidden = options.value("hidden", [String: String]())
        arrangement = MixerArrangement(data: options.data("arrangement"))
        allowsBoost = options.value("boost", true)
        showsQuietApps = options.value("quietApps", false)
        adjustsCallApps = options.value("callApps", false)
    }

    /// A drag changes a volume many times a second: it's saved once it
    /// pauses, or when the feature stops.
    private func saveSoon() {
        pendingSave?.cancel()
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    private func save() {
        pendingSave?.cancel()
        pendingSave = nil
        outputNames = outputNames.filter { outputs.values.contains($0.key) }
        options.save(volumes.isEmpty ? nil : volumes, "volumes")
        options.save(muted.isEmpty ? nil : muted.sorted(), "muted")
        options.save(outputs.isEmpty ? nil : outputs, "outputs")
        options.save(outputNames.isEmpty ? nil : outputNames, "outputNames")
        options.save(hidden.isEmpty ? nil : hidden, "hidden")
        options.save(arrangement == MixerArrangement() ? nil : arrangement.data, "arrangement")
    }

    // MARK: Engines

    private func changed(_ id: String) {
        save()
        applied(id)
    }

    private func applied(_ id: String) {
        engines.forgetFailures(id)
        if isAdjusted(id), access != .granted {
            Task { await askForAccess() }
        }
        updateEngines()
        // With the notch closed, the first change starts following apps and
        // the last one ends it.
        if !isLive || topics.isEmpty { refresh() }
    }

    private func updateEngines() {
        guard isRunning else { return }
        let state = hub.state
        let available = Set(state.outputs.map(\.uid))
        guard hub.isLoaded, access?.allowsEngines == true else {
            engines.update([:], outputs: available)
            return
        }
        var targets: [String: MixerEngines.Target] = [:]
        for app in apps where !app.objects.isEmpty && protection(app) == nil && isAdjusted(app.id) {
            // An output that's away leaves the app on the Mac's.
            let chosen = outputs[app.id].flatMap { available.contains($0) && $0 != state.outputUID ? $0 : nil }
            let isSilent = isMuted(app.id)
            guard isSilent || chosen != nil || !MixerLogic.isUnity(volume(app.id)),
                  let output = chosen ?? state.outputUID, available.contains(output) else { continue }
            targets[app.id] = MixerEngines.Target(
                path: AudioEnginePath(objects: app.objects, outputUID: output),
                gain: isSilent ? 0 : MixerLogic.gain(volume(app.id)),
                compensation: MixerLogic.compensation(outputWidths: app.outputWidths),
                isPlaying: app.isPlaying
            )
        }
        // Without a straight answer about the permission, silence is one.
        engines.provesSound = access == .unknown
        engines.onSilence = { [weak self] in
            self?.access = .denied
            self?.updateEngines()
        }
        engines.update(targets, outputs: available)
    }

    // MARK: Permission

    private func readAccess() async {
        let read = await hub.perform { $0.captureAccess() }
        guard isRunning, !isAsking else { return }
        if access != read { access = read }
        updateEngines()
    }

    /// The user just moved a slider, so macOS may ask.
    func askForAccess() async {
        guard isRunning, !isAsking else { return }
        await readAccess()
        guard access == .notAsked, !isAsking, context.ensurePermissions(for: id) else { return }
        isAsking = true
        let hardware = hub.hardware
        let answer = await withCheckedContinuation { continuation in
            hardware.requestCaptureAccess { continuation.resume(returning: $0) }
        }
        isAsking = false
        guard isRunning else { return }
        access = answer
        updateEngines()
    }

    func openPermission() {
        context.permissions.openSettings(.audioCapture)
    }

    // MARK: Views

    func notchSection(isLive: Bool) -> AnyView? {
        AnyView(VolumeMixerCard(module: self, isLive: isLive))
    }

    var settingsView: AnyView? { unavailableReason == nil ? AnyView(VolumeMixerSettings(module: self)) : nil }
}
