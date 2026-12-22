// Ported from Vorssaint (Services/QuickTools/MicMuteService.swift, MicMuteSupport.swift and
// Services/Audio/AudioInputDeviceManager.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import Observation
import SwiftUI

/// What one microphone was set to before it was muted. Only what was changed.
struct MicClaim: Codable, Equatable, Sendable {
    let name: String
    var controls: [MicControl]
}

enum MicMuteLogic {
    enum Outcome: Equatable, Sendable {
        /// Its mute switch is on.
        case muted
        /// No mute switch: its level is at zero, which some mics still hear at.
        case turnedDown
        /// Nothing about it can be set, or it didn't stay muted.
        case unmuted
    }

    /// What to write for silence: the mute switches, or the levels of a mic
    /// that has none.
    static func silencing(_ controls: [MicControl]) -> [MicControl] {
        let switches = controls.filter { $0.kind == .mute }
        let used = switches.isEmpty ? controls : switches
        return used.map { MicControl(kind: $0.kind, element: $0.element, value: $0.kind == .mute ? 1 : 0) }
    }

    static func outcome(_ controls: [MicControl]) -> Outcome {
        let switches = controls.filter { $0.kind == .mute }
        if let whole = switches.first(where: { $0.element == 0 }), whole.value != 0 { return .muted }
        if !switches.isEmpty { return switches.allSatisfy { $0.value != 0 } ? .muted : .unmuted }
        return !controls.isEmpty && controls.allSatisfy { $0.value == 0 } ? .turnedDown : .unmuted
    }

    /// What muting `controls` would change, to be put back later. Nil for a
    /// mic that is silent already: that was someone's choice.
    static func claim(_ controls: [MicControl]) -> [MicControl]? {
        guard outcome(controls) == .unmuted else { return nil }
        let silent = silencing(controls)
        let changed = controls.filter { control in
            silent.contains { $0.kind == control.kind && $0.element == control.element && $0.value != control.value }
        }
        return changed.isEmpty ? nil : changed
    }

    /// The writes that put a claim back. A control that no longer reads as
    /// muted was changed by someone since, and stays.
    static func restoring(_ claim: [MicControl], now: [MicControl]) -> [MicControl] {
        claim.filter { saved in
            guard let current = now.first(where: { $0.kind == saved.kind && $0.element == saved.element }) else { return false }
            return saved.kind == .mute ? current.value != 0 : current.value == 0
        }
    }

    /// Mutes one mic and says how that went.
    static func mute(_ device: AudioDevice, on hardware: any AudioHardware) -> Outcome {
        let controls = hardware.micControls(of: device)
        guard outcome(controls) == .unmuted else { return outcome(controls) }
        for control in silencing(controls) { _ = hardware.write(control, to: device) }
        return outcome(hardware.micControls(of: device))
    }

    /// Puts a claim back and says what still isn't: controls that kept their
    /// silence, or can't be read right now.
    static func restore(_ claim: MicClaim, to device: AudioDevice, on hardware: any AudioHardware) -> [MicControl] {
        for control in restoring(claim.controls, now: hardware.micControls(of: device)) {
            _ = hardware.write(control, to: device)
        }
        let now = hardware.micControls(of: device)
        let silent = restoring(claim.controls, now: now)
        return claim.controls.filter { silent.contains($0) || !contains($0, in: now) }
    }

    /// Whether the same switch or gain is there, whatever its value.
    static func contains(_ control: MicControl, in controls: [MicControl]) -> Bool {
        controls.contains { $0.kind == control.kind && $0.element == control.element }
    }
}

/// The microphone in use, its level, one that is always preferred, and a
/// mute for all of them.
@MainActor
@Observable
final class MicToolsModule: ToolModule {
    let id = ToolFeatureID.micTools
    let hub: AudioHub

    private(set) var isMuted = false
    /// How each mic took the mute, by identifier.
    private(set) var outcomes: [String: MicMuteLogic.Outcome] = [:]

    private(set) var preferredUID: String?
    /// What to call it while it's away.
    private(set) var preferredName: String?
    private(set) var showsInClosedNotch = true

    @ObservationIgnored private let context: ToolContext
    @ObservationIgnored private let shortcuts: ToolShortcutCenter
    /// Settings to put back, saved before anything is muted, so a crash
    /// can't leave a mic off.
    @ObservationIgnored private var claims: [String: MicClaim] = [:]
    @ObservationIgnored private let work = LatestJob()
    @ObservationIgnored private var observation: (any AudioObservation)?
    @ObservationIgnored private var watched: Set<AudioTopic> = []
    /// Mutes undone by something else lately: after a few it's left alone.
    @ObservationIgnored private var fights: [String: [ContinuousClock.Instant]] = [:]
    @ObservationIgnored var fightWindow: Duration = .seconds(10)
    /// A driver busy reconnecting refuses a change for a moment.
    @ObservationIgnored var restoreDelay: Duration = .milliseconds(300)
    /// The Mac's own choice, before the preferred mic replaced it.
    /// Kept on disk too, so a crash doesn't lose it.
    @ObservationIgnored private var originalUID: String?
    @ObservationIgnored private var lastArrival: ContinuousClock.Instant?
    @ObservationIgnored private(set) var isRunning = false

    private var options: AudioOptions { AudioOptions(feature: id, defaults: context.defaults) }

    init(context: ToolContext, hub: AudioHub, shortcuts: ToolShortcutCenter = .shared) {
        self.context = context
        self.hub = hub
        self.shortcuts = shortcuts
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        preferredUID = options.value("preferred", nil as String?)
        preferredName = options.value("preferredName", nil as String?)
        showsInClosedNotch = options.value("closedNotch", true)
        // Left over from a crash while muted: put back as mics show up.
        claims = options.data("claims").flatMap { try? JSONDecoder().decode([String: MicClaim].self, from: $0) } ?? [:]
        originalUID = options.value("original", nil as String?)
        shortcut = ToolShortcutCenter.saved(id, Self.muteShortcut, in: context.defaults)
        registerShortcut()
        hub.attach(id) { [weak self] old, new in self?.devicesChanged(old, new) }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        shortcuts.removeAll(for: id)
        work.cancel()
        observation?.cancel()
        observation = nil
        watched = []
        fights = [:]
        let inputs = hub.state.inputs, claims = claims, preferred = preferredUID
        let original = originalUID == preferred ? nil : originalUID
        var isDone = true
        if isMuted || !claims.isEmpty || original != nil {
            let left = hub.performNow { hardware in
                // Asked for here, in turn: a switch to the preferred mic may
                // have run since `hub.state` was read.
                if let original {
                    let now = hardware.readState()
                    if now.inputUID == preferred, let device = now.inputs.first(where: { $0.uid == original }) {
                        _ = hardware.use(device, as: .input)
                    }
                }
                return Self.restore(claims, on: inputs, hardware)
            }
            if let left { keepClaims(left) }
            isDone = left != nil
        }
        // Not known to be back: the next start tries again.
        if isDone { setOriginal(nil) } else { originalUID = nil }
        lastArrival = nil
        isMuted = false
        outcomes = [:]
        hub.detach(id)
    }

    // MARK: Mute

    @discardableResult
    func toggleMute() -> Task<Void, Never> { setMuted(!isMuted) }

    @discardableResult
    func setMuted(_ muted: Bool) -> Task<Void, Never> {
        guard isRunning else { return Task {} }
        isMuted = muted
        fights = [:]
        if !muted { outcomes = [:] }
        return apply()
    }

    /// What "every microphone" means: a virtual input (another app's sound,
    /// a loopback) counts only while it's the one in use.
    private var microphones: [AudioDevice] {
        hub.state.inputs.filter { $0.transport != .virtual || $0.uid == hub.state.inputUID }
    }

    /// Makes every mic match `isMuted`. Runs again whenever a mic arrives or
    /// changes, so one that connects during a mute is muted too.
    @discardableResult
    private func apply(after delay: Duration = .zero) -> Task<Void, Never> {
        work.run(after: delay) { [weak self] in
            guard let self, isRunning else { return }
            if isMuted { await muteAll() } else { await restoreAll() }
            await watchMics()
        }
    }

    private func muteAll() async {
        let inputs = microphones
        // First what to put back, on disk; only then the mute.
        let read = await hub.perform { hardware in
            inputs.map { (uid: $0.uid, name: $0.name, claim: MicMuteLogic.claim(hardware.micControls(of: $0))) }
        }
        guard isRunning, isMuted else { return }
        var claims = claims
        for mic in read {
            guard let claim = mic.claim else { continue }
            // Something may be left from before that couldn't be put back.
            let kept = claims[mic.uid]?.controls ?? []
            claims[mic.uid] = MicClaim(name: mic.name, controls: kept + claim.filter { !MicMuteLogic.contains($0, in: kept) })
        }
        saveClaims(claims)

        let now = ContinuousClock.now
        var skipped = Set<String>()
        for mic in read where mic.claim != nil && outcomes[mic.uid] != nil {
            // It was muted a moment ago and isn't now.
            let recent = (fights[mic.uid] ?? []).filter { now - $0 < fightWindow }
            if recent.count >= 3 { skipped.insert(mic.uid) } else { fights[mic.uid] = recent + [now] }
        }
        let targets = inputs.filter { !skipped.contains($0.uid) }
        let results = await hub.perform { hardware in
            targets.map { (uid: $0.uid, outcome: MicMuteLogic.mute($0, on: hardware)) }
        }
        guard isRunning, isMuted else { return }
        var outcomes = Dictionary(uniqueKeysWithValues: skipped.map { ($0, MicMuteLogic.Outcome.unmuted) })
        for result in results { outcomes[result.uid] = result.outcome }
        if outcomes != self.outcomes { self.outcomes = outcomes }
    }

    private func restoreAll() async {
        guard !claims.isEmpty else { return }
        for attempt in 0..<3 where !claims.isEmpty {
            if attempt > 0 {
                try? await Task.sleep(for: restoreDelay)
                guard isRunning, !isMuted else { return }
            }
            let claims = claims, inputs = hub.state.inputs
            let left = await hub.perform { Self.restore(claims, on: inputs, $0) }
            guard isRunning else { return }
            keepClaims(left)
            if left.values.allSatisfy(\.isEmpty) { break }
        }
        hub.refresh()
    }

    /// What's left to put back, for each mic that is connected.
    private nonisolated static func restore(
        _ claims: [String: MicClaim], on inputs: [AudioDevice], _ hardware: any AudioHardware
    ) -> [String: [MicControl]] {
        var left: [String: [MicControl]] = [:]
        for device in inputs {
            guard let claim = claims[device.uid] else { continue }
            left[device.uid] = MicMuteLogic.restore(claim, to: device, on: hardware)
        }
        return left
    }

    /// Drops what is back. A mic that's away, or refused, gets its settings
    /// back later.
    private func keepClaims(_ left: [String: [MicControl]]) {
        var claims = claims
        for (uid, controls) in left {
            if controls.isEmpty { claims[uid] = nil } else { claims[uid]?.controls = controls }
        }
        saveClaims(claims)
    }

    /// The user set the mic in use by hand: nothing is to be put back on it.
    func takeOver() {
        guard !isMuted, let uid = hub.state.inputUID, claims[uid] != nil else { return }
        var claims = claims
        claims[uid] = nil
        saveClaims(claims)
    }

    private func saveClaims(_ claims: [String: MicClaim]) {
        guard claims != self.claims else { return }
        self.claims = claims
        options.save(claims.isEmpty ? nil : try? JSONEncoder().encode(claims), "claims")
    }

    private func watchMics() async {
        let wanted: Set<AudioTopic> = isMuted ? Set(microphones.map { .micControls($0.object) }) : []
        guard isRunning, wanted != watched else { return }
        watched = wanted
        let old = observation
        let changed: @Sendable () -> Void = { [weak self] in
            Task { @MainActor in
                guard let self, self.isMuted else { return }
                self.apply(after: .milliseconds(60))
            }
        }
        observation = await hub.perform { hardware in
            old?.cancel()
            return wanted.isEmpty ? nil : hardware.observe(wanted, changed)
        }
        if !isRunning {
            observation?.cancel()
            observation = nil
            watched = []
        }
    }

    /// Mics the mute couldn't reach, worst first.
    var unconfirmed: [(device: AudioDevice, outcome: MicMuteLogic.Outcome)] {
        guard isMuted else { return [] }
        return hub.state.inputs.compactMap { device in
            guard let outcome = outcomes[device.uid], outcome != .muted else { return nil }
            return (device, outcome)
        }.sorted { $0.outcome == .unmuted && $1.outcome != .unmuted }
    }

    /// For tests: waits until every mic matches.
    func settle() async {
        await hub.settle()
        await work.finish()
    }

    // MARK: Devices

    private func devicesChanged(_ old: AudioState?, _ new: AudioState) {
        let known = Set(old?.inputs.map(\.uid) ?? [])
        let arrived = new.inputs.filter { !known.contains($0.uid) }
        // Left over from a crash, but another mic was picked since.
        if old == nil, new.inputUID != preferredUID { setOriginal(nil) }
        if old?.inputs != new.inputs || old?.inputUID != new.inputUID, isMuted || !claims.isEmpty { apply() }
        if !arrived.isEmpty { lastArrival = .now }
        guard let preferredUID, new.inputUID != preferredUID, new.inputs.contains(where: { $0.uid == preferredUID }) else { return }
        // It just came back, or macOS moved to a mic that just connected.
        // Any other change is the user's, and stands.
        guard let lastArrival, .now - lastArrival < .seconds(3) else { return }
        usePreferred()
    }

    /// Picks an input for now; the preferred one takes over again when it
    /// reconnects.
    @discardableResult
    func use(_ device: AudioDevice) -> Task<Void, Never> {
        lastArrival = nil
        setOriginal(nil)
        return Task { await hub.use(device, as: .input) }
    }

    private func usePreferred() {
        guard let device = hub.state.inputs.first(where: { $0.uid == preferredUID }), hub.state.inputUID != device.uid else { return }
        if originalUID == nil { setOriginal(hub.state.inputUID) }
        Task {
            guard isRunning else { return }
            await hub.use(device, as: .input)
        }
    }

    private func setOriginal(_ uid: String?) {
        guard uid != originalUID else { return }
        originalUID = uid
        options.save(uid, "original")
    }

    func setPreferred(_ uid: String?) {
        let device = hub.state.inputs.first { $0.uid == uid }
        if let uid {
            preferredName = device?.name ?? (uid == preferredUID ? preferredName : nil)
            preferredUID = uid
        } else {
            preferredUID = nil
            preferredName = nil
            // The mic in use stays as it is: the user has seen it.
            setOriginal(nil)
        }
        options.save(preferredUID, "preferred")
        options.save(preferredName, "preferredName")
        if isRunning { usePreferred() }
    }

    // MARK: Options

    func setShowsInClosedNotch(_ on: Bool) {
        showsInClosedNotch = on
        options.save(on, "closedNotch")
    }

    static let muteShortcut = "mute"

    private(set) var shortcut: ToolShortcut?

    func setShortcut(_ shortcut: ToolShortcut?) {
        ToolShortcutCenter.save(shortcut, id, Self.muteShortcut, in: context.defaults)
        self.shortcut = shortcut
        registerShortcut()
    }

    private func registerShortcut() {
        guard isRunning else { return }
        shortcuts.set("\(id.rawValue).\(Self.muteShortcut)", shortcut) { [weak self] in
            guard let self else { return }
            let task = toggleMute()
            Task {
                await task.value
                self.announce()
            }
        }
    }

    /// Muting without looking must say so when it didn't work.
    private func announce() {
        guard isRunning else { return }
        if !isMuted {
            let stuck = hub.state.inputs.first { claims[$0.uid] != nil }
            context.notice(stuck.map { "Microphones on, except \($0.name)" } ?? "Microphones on")
        } else if let missed = unconfirmed.first {
            context.notice("Muted, except \(missed.device.name)")
        } else {
            context.notice("All microphones muted")
        }
    }

    // MARK: Views

    func notchSection(isLive: Bool) -> AnyView? { AnyView(MicToolsCard(module: self, isLive: isLive)) }

    var settingsView: AnyView? { AnyView(MicToolsSettings(module: self)) }

    var tiles: [ToolTile] {
        [ToolTile(
            id: "micTools.mute", feature: id, title: isMuted ? "Unmute Mics" : "Mute Mics", symbol: "mic.slash",
            isActive: isMuted, closesNotch: false
        ) { [weak self] in self?.toggleMute() }]
    }

    var closedActivity: ToolClosedActivity? {
        guard isMuted, showsInClosedNotch else { return nil }
        return ToolClosedActivity(feature: id, symbol: "mic.slash.fill", priority: .progress)
    }
}

/// "Microphone" on the Audio tab.
struct MicToolsCard: View {
    let module: MicToolsModule
    var isLive: Bool

    var body: some View {
        let hub = module.hub
        let state = hub.state
        ToolCard("Microphone", symbol: "mic") {
            AudioCapsuleButton(
                title: module.isMuted ? "All Muted" : "Mute All", symbol: module.isMuted ? "mic.slash.fill" : "mic.slash",
                isOn: module.isMuted, onTint: IslandDesignPalette.Status.waitingForApproval
            ) { module.toggleMute() }
                .help(module.isMuted ? "Turn every microphone back on" : "Mute every microphone")
                .accessibilityLabel(module.isMuted ? "Unmute all microphones" : "Mute all microphones")
        } content: {
            if let volume = state.inputLevel.volume {
                let isSilent = module.isMuted || state.inputLevel.isMuted == true
                HStack(spacing: 8) {
                    AudioIconButton(
                        symbol: isSilent ? "mic.slash.fill" : "mic.fill", label: isSilent ? "Unmute this mic" : "Mute this mic"
                    ) {
                        module.takeOver()
                        hub.setMuted(!isSilent, .input)
                    }
                    .disabled(module.isMuted || state.inputLevel.isMuted == nil)
                    AudioLevelSlider(label: "Input level", value: volume, isDimmed: isSilent) {
                        module.takeOver()
                        hub.setVolume($0, .input)
                    }
                    // A mic without a mute switch is muted by its level.
                    .disabled(module.isMuted)
                    AudioPercent(value: volume, isMuted: isSilent)
                }
            } else if let input = state.input {
                AudioNote(symbol: "dial.medium", text: "\(input.name) sets its own level.")
            }
            AudioDeviceChips(
                devices: state.inputs, current: state.inputUID, direction: .input,
                badge: { $0.uid == module.preferredUID ? "pin.fill" : nil },
                select: { module.use($0) },
                menu: { device in
                    if device.uid == module.preferredUID {
                        Button("Stop Preferring") { module.setPreferred(nil) }
                    } else {
                        Button("Always Use When Connected") { module.setPreferred(device.uid) }
                    }
                }
            )
            if hub.isLoaded, state.inputs.isEmpty {
                Text("No microphone is connected.")
                    .font(.system(size: 12))
                    .foregroundStyle(V6Palette.paper.opacity(0.5))
            }
            ForEach(module.unconfirmed, id: \.device.uid) { mic in
                AudioNote(
                    symbol: "exclamationmark.triangle.fill",
                    text: mic.outcome == .turnedDown
                        ? "\(mic.device.name) has no mute. Its level is at zero, but it may still pick up sound."
                        : "\(mic.device.name) can't be muted from here.",
                    tint: IslandDesignPalette.Status.waitingAggregate)
            }
        }
        .followsLevels(hub, for: module.id, isLive: isLive)
    }
}

struct MicToolsSettings: View {
    let module: MicToolsModule

    var body: some View {
        ToolShortcutRow(
            title: "Mute all microphones", subtitle: "Press again to turn them back on.", name: "micTools.mute",
            shortcut: module.shortcut, onChange: module.setShortcut)
        SettingsRowDivider()
        SettingsToggleRow(
            "Show in the closed notch", subtitle: "A crossed-out mic while everything is muted.",
            isOn: Binding { module.showsInClosedNotch } set: { module.setShowsInClosedNotch($0) })
        SettingsRowDivider()
        SettingsPickerRow(
            "Preferred microphone", subtitle: "Used again whenever it connects, or when another mic takes over by connecting.",
            selection: Binding { module.preferredUID } set: { module.setPreferred($0) }, segments: choices)
    }

    private var choices: [SettingsSegment<String?>] {
        let inputs = module.hub.state.inputs
        var choices = [SettingsSegment<String?>(nil, "None")] + inputs.map { SettingsSegment($0.uid, $0.name) }
        if let uid = module.preferredUID, !inputs.contains(where: { $0.uid == uid }) {
            choices.append(SettingsSegment(uid, "\(module.preferredName ?? "Your microphone") (not connected)"))
        }
        return choices
    }
}
