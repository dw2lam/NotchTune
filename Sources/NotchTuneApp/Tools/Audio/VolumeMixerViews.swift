import AppKit
import SwiftUI

/// "App Volume" on the Audio tab.
struct VolumeMixerCard: View {
    let module: VolumeMixerModule
    var isLive: Bool

    @State private var showsQuiet = false

    var body: some View {
        ToolCard("App Volume", symbol: "slider.vertical.3") {
            if module.hasAdjustments {
                AudioCapsuleButton(title: "Reset All") { module.resetAll() }
                    .help("Every app back to its own volume and the Mac's output")
            }
        } content: {
            content
        }
        .onChange(of: isLive, initial: true) { _, live in
            module.setLive(live)
            if !live { showsQuiet = false }
        }
        .onDisappear { module.setLive(false) }
    }

    @ViewBuilder private var content: some View {
        if let reason = module.unavailableReason {
            AudioNote(symbol: "info.circle", text: reason)
        } else {
            let list = module.list
            if module.access == .denied {
                AudioNote(
                    symbol: "lock.fill",
                    text: "Allow NotchTune under \(PermissionKind.audioCapture.title) to change app volumes. Nothing is recorded.",
                    tint: IslandDesignPalette.Status.waitingAggregate, button: "Open Settings"
                ) { module.openPermission() }
            }
            if list.shown.isEmpty {
                Text(module.hasLoaded ? "Nothing is playing." : " ")
                    .font(.system(size: 12))
                    .foregroundStyle(V6Palette.paper.opacity(0.5))
            }
            if !list.shown.isEmpty || showsQuiet {
                VStack(spacing: 2) {
                    ForEach(list.shown) { MixerRow(module: module, app: $0) }
                    if showsQuiet { ForEach(list.quiet) { MixerRow(module: module, app: $0) } }
                }
                .disabled(module.access == .denied)
            }
            if !list.quiet.isEmpty {
                Button { showsQuiet.toggle() } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 8, weight: .bold))
                            .rotationEffect(.degrees(showsQuiet ? 90 : 0))
                        Text(list.quiet.count == 1 ? "1 quiet app" : "\(list.quiet.count) quiet apps")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(V6Palette.paper.opacity(0.5))
                    .contentShape(Rectangle())
                }
                .buttonStyle(NotchPlainButtonStyle())
                .accessibilityHint(showsQuiet ? "Hides them" : "Shows them")
            }
        }
    }
}

private struct MixerRow: View {
    let module: VolumeMixerModule
    let app: MixerApp

    @State private var isHovered = false

    private var volume: Double { module.volume(app.id) }
    private var isMuted: Bool { module.isMuted(app.id) }

    var body: some View {
        HStack(spacing: 8) {
            Button { module.toggleMute(app) } label: {
                MixerAppIcon(app: app)
                    .saturation(isMuted ? 0 : 1)
                    .opacity(isMuted ? 0.45 : 1)
                    .overlay(alignment: .bottomTrailing) {
                        if isMuted || isHovered, protection == nil {
                            Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                .font(.system(size: 7, weight: .bold))
                                .foregroundStyle(V6Palette.ink)
                                .frame(width: 13, height: 13)
                                .background(Circle().fill(V6Palette.paper))
                                .offset(x: 3, y: 2)
                        }
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(NotchPlainButtonStyle())
            .disabled(protection != nil)
            .help(isMuted ? "Unmute \(app.name)" : "Mute \(app.name)")
            .accessibilityLabel(isMuted ? "Unmute \(app.name)" : "Mute \(app.name)")

            HStack(spacing: 4) {
                Text(app.name)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(V6Palette.paper.opacity(app.isPlaying ? 0.9 : 0.6))
                    .lineLimit(1)
                    .truncationMode(.tail)
                if module.arrangement.isPinned(app.id) {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 7.5))
                        .foregroundStyle(V6Palette.paper.opacity(0.4))
                        .accessibilityLabel("Pinned")
                }
                if module.engines.failed.contains(app.id) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(IslandDesignPalette.Status.waitingAggregate)
                        .help("macOS wouldn't let NotchTune change this app's sound. It plays as usual.")
                        .accessibilityLabel("Couldn't be changed")
                }
            }
            .frame(width: 132, alignment: .leading)

            if let protection {
                Text(protection.explanation)
                    .font(.system(size: 11))
                    .foregroundStyle(V6Palette.paper.opacity(0.42))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                AudioLevelSlider(
                    label: "\(app.name) volume", value: volume, maximum: module.maximumVolume, isDimmed: isMuted
                ) { module.setVolume($0, for: app) }
                AudioPercent(value: volume, isMuted: isMuted)
            }
            MixerRowMenu(module: module, app: app, isHovered: isHovered)
        }
        .frame(height: 28)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .contextMenu { MixerRowMenuItems(module: module, app: app) }
    }

    private var protection: MixerProtection? { module.protection(app) }
}

extension MixerProtection {
    var explanation: String {
        switch self {
        case .call: "Left alone so calls don't echo"
        case .appleCalls: "Enable in mixer settings"
        case .zoom: "Zoom manages its own sound"
        case .proAudio: "Manages its own sound"
        }
    }
}

/// Where the app plays, and the row's place in the list.
private struct MixerRowMenu: View {
    let module: VolumeMixerModule
    let app: MixerApp
    var isHovered: Bool

    var body: some View {
        let chosen = module.outputs[app.id]
        let device = module.hub.state.outputs.first { $0.uid == chosen }
        Menu {
            MixerRowMenuItems(module: module, app: app)
        } label: {
            Image(systemName: chosen == nil ? "ellipsis" : device?.symbol(.output) ?? "questionmark.circle")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(chosen != nil && device == nil
                    ? IslandDesignPalette.Status.waitingAggregate
                    : V6Palette.paper.opacity(chosen == nil ? (isHovered ? 0.8 : 0.35) : 0.9))
                .frame(width: 24, height: 24)
                .background(Circle().fill(V6Palette.paper.opacity(chosen == nil ? (isHovered ? 0.1 : 0) : 0.12)))
                .contentShape(Circle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Output and options")
        .accessibilityLabel("\(app.name) output and options")
        .accessibilityValue(device?.name ?? "The Mac's output")
    }
}

private struct MixerRowMenuItems: View {
    let module: VolumeMixerModule
    let app: MixerApp

    var body: some View {
        if module.protection(app) == nil {
            let chosen = module.outputs[app.id]
            Section("Play On") {
                choice("The Mac's Output", isOn: chosen == nil) { module.setOutput(nil, for: app) }
                ForEach(module.hub.state.outputs) { device in
                    choice(device.name, isOn: chosen == device.uid) { module.setOutput(device.uid, for: app) }
                }
                if let chosen, !module.hub.state.outputs.contains(where: { $0.uid == chosen }) {
                    choice("\(module.outputNames[chosen] ?? "Its output") (not connected)", isOn: true) {}
                }
            }
            if module.isAdjusted(app.id) { Button("Reset") { module.reset(app) } }
            Divider()
        }
        Button(module.arrangement.isPinned(app.id) ? "Unpin" : "Pin to Top") { module.togglePin(app.id) }
        if module.canMove(app.id, by: -1) { Button("Move Up") { module.move(app.id, by: -1) } }
        if module.canMove(app.id, by: 1) { Button("Move Down") { module.move(app.id, by: 1) } }
        Button("Hide") { module.hide(app) }
    }

    private func choice(_ title: String, isOn: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if isOn { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
    }
}

private struct MixerAppIcon: View {
    let app: MixerApp

    @MainActor private static let cache = NSCache<NSString, NSImage>()

    var body: some View {
        Image(nsImage: Self.icon(app))
            .resizable()
            .interpolation(.high)
            .frame(width: 22, height: 22)
    }

    @MainActor
    private static func icon(_ app: MixerApp) -> NSImage {
        if let cached = cache.object(forKey: app.id as NSString) { return cached }
        let icon = NSRunningApplication(processIdentifier: app.pid)?.icon
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.id == MixerLogic.appleCallsID ? "com.apple.FaceTime" : app.id)
            .map { NSWorkspace.shared.icon(forFile: $0.path) }
            ?? NSWorkspace.shared.icon(for: .applicationBundle)
        cache.setObject(icon, forKey: app.id as NSString)
        return icon
    }
}

struct VolumeMixerSettings: View {
    let module: VolumeMixerModule

    var body: some View {
        SettingsToggleRow(
            "Louder than 100%", subtitle: "Up to 200%. Peaks are held back so nothing crackles.",
            isOn: Binding { module.allowsBoost } set: { module.setAllowsBoost($0) })
        SettingsRowDivider()
        SettingsToggleRow(
            "List quiet apps", subtitle: "Show every app that could play, not only the ones that are.",
            isOn: Binding { module.showsQuietApps } set: { module.setShowsQuietApps($0) })
        SettingsRowDivider()
        SettingsToggleRow(
            "Adjust Discord and Teams",
            subtitle: "Others may hear their own voices back when you share your screen with sound.",
            isOn: Binding { module.adjustsCallApps } set: { module.setAdjustsCallApps($0) })
        SettingsRowDivider()
        SettingsToggleRow(
            "Adjust FaceTime and Calls",
            subtitle: "Includes relayed iPhone calls. Sharing screen audio may cause echo.",
            isOn: Binding { module.adjustsAppleCalls } set: { module.setAdjustsAppleCalls($0) })
        if module.hasAdjustments {
            SettingsRowDivider()
            SettingsRow("Adjusted apps", subtitle: "Every app back to its own volume and the Mac's output.") {
                Button("Reset All") { module.resetAll() }
            }
        }
        ForEach(module.hidden.sorted { $0.value.localizedStandardCompare($1.value) == .orderedAscending }, id: \.key) { app in
            SettingsRowDivider()
            SettingsRow(app.value, subtitle: "Hidden from the mixer") {
                Button("Show") { module.unhide(app.key) }
                    .accessibilityLabel("Show \(app.value) in the mixer")
            }
        }
    }
}
