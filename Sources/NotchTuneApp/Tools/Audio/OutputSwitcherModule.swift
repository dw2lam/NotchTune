// Ported from Vorssaint (Services/Audio/SoundOutputSwitcher.swift, AppVolumeMixer.swift and
// MixerRoutingSupport.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import CoreAudio
import Observation
import SwiftUI

enum AudioOutputLogic {
    /// What the hardware says about itself comes first; many headphones say
    /// nothing, and are known by name.
    static func looksLikeHeadphones(name: String, dataSource: String?, terminals: [UInt32]) -> Bool {
        if terminals.contains(kAudioStreamTerminalTypeHeadphones) { return true }
        let speakers = [kAudioStreamTerminalTypeSpeaker, kAudioStreamTerminalTypeLFESpeaker, kAudioStreamTerminalTypeReceiverSpeaker]
        if terminals.contains(where: speakers.contains) { return false }
        let text = [name, dataSource ?? ""].joined(separator: " ")
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
            .replacingOccurrences(of: "[^a-z0-9]+", with: " ", options: .regularExpression)
        return [
            "headphone", "headset", "earphone", "earbud", "airpod", "earpod", "galaxy buds", "pixel buds", "beats", "bose qc",
            "sony wh", "sony wf", "wh 1000xm", "wf 1000xm", "jabra", "soundcore",
        ].contains(where: text.contains)
    }

    /// The output after the one in use, skipping hidden ones; nil when
    /// there's nowhere else to go.
    static func next(after current: String?, in outputs: [AudioDevice], hidden: Set<String>) -> AudioDevice? {
        let choices = outputs.filter { !hidden.contains($0.uid) }
        guard let index = choices.firstIndex(where: { $0.uid == current }) else { return choices.first }
        return choices.count > 1 ? choices[(index + 1) % choices.count] : nil
    }
}

/// Notices headphones that were in use disconnecting. macOS may drop the
/// device first or move the sound first, a moment apart.
struct HeadphoneWatch {
    private var current: AudioDevice?
    private var leaving: (uid: String, at: ContinuousClock.Instant)?

    /// True once, when the sound has moved from headphones that are gone to
    /// a speaker.
    mutating func update(_ state: AudioState, now: ContinuousClock.Instant = .now) -> Bool {
        guard let output = state.output else { return false }
        if let current, current.isHeadphones, current.uid != output.uid || !output.isHeadphones {
            leaving = (current.uid, now)
        }
        current = output
        guard let leaving else { return false }
        if output.isHeadphones || now - leaving.at > .seconds(3) {
            self.leaving = nil
            return false
        }
        // On older Macs the jack is the same device, no longer headphones.
        guard !state.outputs.contains(where: { $0.uid == leaving.uid && $0.isHeadphones }) else { return false }
        self.leaving = nil
        return true
    }
}

/// A speaker turned down when headphones left, and what it was at.
struct LoweredOutput: Codable, Equatable, Sendable {
    let uid: String
    let volume: Double
    let lowered: Double
    let muted: Bool
}

/// Lists the Mac's outputs, switches between them, and turns the speakers
/// down when headphones disconnect.
@MainActor
@Observable
final class OutputSwitcherModule: ToolModule {
    let id = ToolFeatureID.outputSwitcher
    let hub: AudioHub

    /// Name by identifier: left out of the list and of "next output".
    private(set) var hidden: [String: String] = [:]
    /// Outputs with a shortcut of their own.
    private(set) var shortcutDevices: [String: String] = [:]
    /// The saved shortcuts by action, for the settings rows.
    private var savedShortcuts: [String: ToolShortcut] = [:]
    private(set) var announces = true
    private(set) var turnsDown = false
    /// Percent
    private(set) var turnDownLevel = 25
    static let turnDownLevels = [0, 10, 25, 50]

    @ObservationIgnored private let context: ToolContext
    @ObservationIgnored private let shortcuts: ToolShortcutCenter
    /// The output being switched to, until `hub.state` says so too.
    @ObservationIgnored private var requestedUID: String?
    @ObservationIgnored private var lowered: LoweredOutput?
    @ObservationIgnored private var headphones = HeadphoneWatch()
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
        hidden = options.value("hidden", [String: String]())
        shortcutDevices = options.value("shortcutDevices", [String: String]())
        savedShortcuts = [:]
        for action in [Self.nextShortcut] + shortcutDevices.keys.map(Self.deviceShortcut) {
            savedShortcuts[action] = ToolShortcutCenter.saved(id, action, in: context.defaults)
        }
        announces = options.value("announces", true)
        turnsDown = options.value("turnsDown", false)
        let level = options.value("turnDownLevel", 25)
        turnDownLevel = Self.turnDownLevels.contains(level) ? level : 25
        lowered = options.data("lowered").flatMap { try? JSONDecoder().decode(LoweredOutput.self, from: $0) }
        registerShortcuts()
        headphones = HeadphoneWatch()
        hub.attach(id) { [weak self] _, new in self?.devicesChanged(new) }
    }

    /// A speaker that was turned down stays down: turning the feature off, or
    /// quitting, must not make a quiet room loud. Its earlier level comes
    /// back with the headphones, even after a relaunch.
    func stop() {
        guard isRunning else { return }
        isRunning = false
        shortcuts.removeAll(for: id)
        hub.detach(id)
    }

    // MARK: Switching

    var outputs: [AudioDevice] {
        hub.state.outputs.filter { hidden[$0.uid] == nil || $0.uid == hub.state.outputUID }
    }

    @discardableResult
    func use(_ device: AudioDevice, announcing: Bool = false) -> Task<Void, Never> {
        requestedUID = device.uid
        return Task {
            let worked = await hub.use(device, as: .output)
            if requestedUID == device.uid { requestedUID = nil }
            guard announcing, announces, isRunning else { return }
            context.notice(worked ? "Sound plays on \(device.name)" : "\(device.name) isn't available")
        }
    }

    @discardableResult
    func useNext() -> Task<Void, Never>? {
        let current = requestedUID ?? hub.state.outputUID
        guard let next = AudioOutputLogic.next(after: current, in: hub.state.outputs, hidden: Set(hidden.keys)) else { return nil }
        return use(next, announcing: true)
    }

    private func useShortcutDevice(_ uid: String) {
        if let device = hub.state.outputs.first(where: { $0.uid == uid }) {
            use(device, announcing: true)
        } else if announces {
            context.notice("\(shortcutDevices[uid] ?? "That output") isn't connected")
        }
    }

    func setHidden(_ device: AudioDevice, _ isHidden: Bool) { setHidden(device.uid, name: device.name, isHidden) }

    func setHidden(_ uid: String, name: String, _ isHidden: Bool) {
        hidden[uid] = isHidden ? name : nil
        options.save(hidden.isEmpty ? nil : hidden, "hidden")
    }

    // MARK: Headphones

    private func devicesChanged(_ state: AudioState) {
        let haveLeft = headphones.update(state)
        guard let output = state.output else { return }
        if output.isHeadphones {
            restoreLowered(state)
        } else if haveLeft, turnsDown {
            turnDown(output, state.outputLevel)
        }
    }

    private func turnDown(_ device: AudioDevice, _ level: AudioLevel) {
        let target = Double(turnDownLevel) / 100
        guard let volume = level.volume, level.isMuted != true, volume > target + 0.005 else { return }
        // Some speakers still play at 0%.
        let mutes = target == 0 && level.isMuted == false
        setLowered(LoweredOutput(uid: device.uid, volume: volume, lowered: target, muted: mutes))
        Task {
            _ = await hub.perform { hardware in
                if mutes { _ = hardware.setMuted(true, of: device, .output) }
                return hardware.setVolume(target, of: device, .output)
            }
            hub.refresh()
        }
    }

    /// The speakers aren't playing now, so their own level can come back
    /// unheard, unless it was changed since.
    private func restoreLowered(_ state: AudioState) {
        guard let lowered, let device = state.outputs.first(where: { $0.uid == lowered.uid }) else { return }
        setLowered(nil)
        Task {
            await hub.perform { hardware in
                let now = hardware.level(of: device, .output)
                guard let volume = now.volume, abs(volume - lowered.lowered) < 0.02 else { return }
                _ = hardware.setVolume(lowered.volume, of: device, .output)
                if lowered.muted, now.isMuted == true { _ = hardware.setMuted(false, of: device, .output) }
            }
        }
    }

    private func setLowered(_ value: LoweredOutput?) {
        lowered = value
        options.save(value.flatMap { try? JSONEncoder().encode($0) }, "lowered")
    }

    // MARK: Options

    func setAnnounces(_ on: Bool) {
        announces = on
        options.save(on, "announces")
    }

    func setTurnsDown(_ on: Bool) {
        turnsDown = on
        options.save(on, "turnsDown")
    }

    func setTurnDownLevel(_ percent: Int) {
        turnDownLevel = percent
        options.save(percent, "turnDownLevel")
    }

    static let nextShortcut = "next"
    static func deviceShortcut(_ uid: String) -> String { "device.\(uid)" }

    func shortcut(_ action: String) -> ToolShortcut? { savedShortcuts[action] }

    private func saveShortcut(_ shortcut: ToolShortcut?, _ action: String) {
        ToolShortcutCenter.save(shortcut, id, action, in: context.defaults)
        savedShortcuts[action] = shortcut
    }

    func setNextShortcut(_ shortcut: ToolShortcut?) {
        saveShortcut(shortcut, Self.nextShortcut)
        registerShortcuts()
    }

    func setShortcut(_ shortcut: ToolShortcut?, for uid: String, name: String) {
        saveShortcut(shortcut, Self.deviceShortcut(uid))
        shortcutDevices[uid] = shortcut == nil ? nil : name
        options.save(shortcutDevices.isEmpty ? nil : shortcutDevices, "shortcutDevices")
        registerShortcuts()
    }

    private func registerShortcuts() {
        shortcuts.removeAll(for: id)
        guard isRunning else { return }
        shortcuts.set("\(id.rawValue).\(Self.nextShortcut)", shortcut(Self.nextShortcut)) { [weak self] in self?.useNext() }
        for uid in shortcutDevices.keys.sorted() {
            let action = Self.deviceShortcut(uid)
            shortcuts.set("\(id.rawValue).\(action)", shortcut(action)) { [weak self] in self?.useShortcutDevice(uid) }
        }
    }

    /// Connected outputs, then ones that are away but have a setting here.
    var configurable: [(uid: String, name: String, isConnected: Bool)] {
        let connected = hub.state.outputs.map { (uid: $0.uid, name: $0.name, isConnected: true) }
        let known = Set(connected.map(\.uid))
        let away = hidden.merging(shortcutDevices) { name, _ in name }.filter { !known.contains($0.key) }
            .sorted { $0.value.localizedStandardCompare($1.value) == .orderedAscending }
            .map { (uid: $0.key, name: $0.value, isConnected: false) }
        return connected + away
    }

    // MARK: Views

    func notchSection(isLive: Bool) -> AnyView? { AnyView(OutputSwitcherCard(module: self, isLive: isLive)) }

    var settingsView: AnyView? { AnyView(OutputSwitcherSettings(module: self)) }

    var tiles: [ToolTile] {
        [ToolTile(id: "outputSwitcher.next", feature: id, title: "Next Output", symbol: "hifispeaker.2", closesNotch: false) {
            [weak self] in self?.useNext()
        }]
    }
}

/// "Sound Output" on the Audio tab.
struct OutputSwitcherCard: View {
    let module: OutputSwitcherModule
    var isLive: Bool

    var body: some View {
        let hub = module.hub
        let state = hub.state
        ToolCard("Sound Output", symbol: "hifispeaker") {
            if let volume = state.outputLevel.volume {
                let isMuted = state.outputLevel.isMuted == true
                HStack(spacing: 8) {
                    AudioIconButton(
                        symbol: Self.symbol(volume, isMuted: isMuted), label: isMuted ? "Unmute" : "Mute"
                    ) { hub.setMuted(!isMuted, .output) }
                        .disabled(state.outputLevel.isMuted == nil)
                    AudioLevelSlider(label: "Volume", value: volume, isDimmed: isMuted) { hub.setVolume($0, .output) }
                    AudioPercent(value: volume, isMuted: isMuted)
                }
            } else if let output = state.output {
                AudioNote(symbol: "dial.medium", text: "\(output.name) has its own volume control.")
            }
            AudioDeviceChips(
                devices: module.outputs, current: state.outputUID, direction: .output,
                select: { module.use($0) },
                menu: { device in
                    Button(module.hidden[device.uid] == nil ? "Hide" : "Show Always") {
                        module.setHidden(device, module.hidden[device.uid] == nil)
                    }
                }
            )
            if hub.isLoaded, state.outputs.isEmpty {
                Text("No sound output is connected.")
                    .font(.system(size: 12))
                    .foregroundStyle(V6Palette.paper.opacity(0.5))
            }
        }
        .followsLevels(hub, for: module.id, isLive: isLive)
    }

    static func symbol(_ volume: Double, isMuted: Bool) -> String {
        if isMuted { return "speaker.slash.fill" }
        return volume < 0.34 ? "speaker.wave.1.fill" : volume < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }
}

/// Devices as capsules, the one in use filled in.
struct AudioDeviceChips<MenuItems: View>: View {
    let devices: [AudioDevice]
    let current: String?
    let direction: AudioDirection
    var badge: (AudioDevice) -> String? = { _ in nil }
    let select: (AudioDevice) -> Void
    @ViewBuilder let menu: (AudioDevice) -> MenuItems

    var body: some View {
        ChipFlowLayout(spacing: 6) {
            ForEach(devices) { device in
                AudioDeviceChip(
                    device: device, symbol: device.symbol(direction), badge: badge(device), isCurrent: device.uid == current
                ) { select(device) }
                    .contextMenu { menu(device) }
            }
        }
    }
}

private struct AudioDeviceChip: View {
    let device: AudioDevice
    let symbol: String
    let badge: String?
    let isCurrent: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 11, weight: .medium))
                Text(device.name)
                    .font(.system(size: 11.5, weight: isCurrent ? .semibold : .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 200)
                    .fixedSize()
                if let badge { Image(systemName: badge).font(.system(size: 8)).opacity(0.6) }
            }
            .foregroundStyle(isCurrent ? V6Palette.ink : V6Palette.paper.opacity(isHovered ? 1 : 0.75))
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(Capsule().fill(V6Palette.paper.opacity(isCurrent ? 0.9 : (isHovered ? 0.15 : 0.08))))
            .contentShape(Capsule())
        }
        .buttonStyle(NotchPlainButtonStyle())
        .onHover { isHovered = $0 }
        .accessibilityLabel(device.name)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}

struct OutputSwitcherSettings: View {
    let module: OutputSwitcherModule

    var body: some View {
        ToolShortcutRow(
            title: "Next output", subtitle: "Goes through your outputs one by one.", name: "outputSwitcher.next",
            shortcut: module.shortcut(OutputSwitcherModule.nextShortcut), onChange: module.setNextShortcut)
        SettingsRowDivider()
        SettingsToggleRow(
            "Say where sound plays", subtitle: "A line in the notch after a shortcut switches it.",
            isOn: Binding { module.announces } set: { module.setAnnounces($0) })
        SettingsRowDivider()
        SettingsToggleRow(
            "Turn down when headphones disconnect", subtitle: "The speakers go back to their level once headphones return.",
            isOn: Binding { module.turnsDown } set: { module.setTurnsDown($0) })
        if module.turnsDown {
            SettingsRowDivider()
            SettingsPickerRow(
                "Turn down to", selection: Binding { module.turnDownLevel } set: { module.setTurnDownLevel($0) },
                segments: OutputSwitcherModule.turnDownLevels.map { SettingsSegment($0, $0 == 0 ? "Silent" : "\($0)%") })
        }
        ForEach(module.configurable, id: \.uid) { device in
            let isHidden = module.hidden[device.uid] != nil
            SettingsRowDivider()
            HStack(spacing: 10) {
                ToolShortcutRow(
                    title: device.name,
                    subtitle: isHidden ? "Hidden, and skipped by Next output" : device.isConnected ? nil : "Not connected",
                    name: "outputSwitcher.\(OutputSwitcherModule.deviceShortcut(device.uid))",
                    shortcut: module.shortcut(OutputSwitcherModule.deviceShortcut(device.uid))
                ) { module.setShortcut($0, for: device.uid, name: device.name) }
                Button { module.setHidden(device.uid, name: device.name, !isHidden) } label: {
                    Image(systemName: isHidden ? "eye.slash" : "eye")
                        .foregroundStyle(isHidden ? .tertiary : .secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isHidden ? "Show in the list" : "Hide from the list")
                .accessibilityLabel(isHidden ? "Show \(device.name)" : "Hide \(device.name)")
            }
        }
    }
}
