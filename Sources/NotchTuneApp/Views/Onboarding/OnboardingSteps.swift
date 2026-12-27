import AppKit
import ApplicationServices
import SwiftUI
import UserNotifications

// MARK: - Welcome

/// "Welcome to …" feature sheet: big app icon, title, one-line subtitle, and a
/// short list of what the app does.
struct OnboardingWelcomeStep: View {
    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 104, height: 104)
                .shadow(color: SettingsTint.sky.bottom.opacity(0.45), radius: 22, y: 8)
                .accessibilityHidden(true)

            Text("Welcome to NotchTune")
                .font(.system(size: 30, weight: .bold))
                .foregroundStyle(.primary)
                .padding(.top, 14)

            Text("A calm home for your work, right in the notch.")
                .font(.system(size: 15))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.top, 6)

            VStack(alignment: .leading, spacing: 18) {
                OnboardingFeatureRow(
                    symbol: "terminal.fill",
                    tint: .grass,
                    title: "Live AI Agents",
                    detail: "Follow Claude Code, Codex, and more. Approve requests and jump back to the right terminal."
                )
                OnboardingFeatureRow(
                    symbol: "music.note",
                    tint: .ember,
                    title: "Music at a Glance",
                    detail: "Artwork, progress, and playback controls for Apple Music or Spotify."
                )
                OnboardingFeatureRow(
                    symbol: "waveform.path.ecg",
                    tint: .teal,
                    title: "Vitals",
                    detail: "CPU, GPU, memory, battery and temperatures at a glance, with fan control."
                )
                OnboardingFeatureRow(
                    symbol: "airpodspro",
                    tint: .sky,
                    title: "Audio",
                    detail: "AirPods battery, noise control and better mic audio, plus your other headphones and speakers."
                )
                OnboardingFeatureRow(
                    symbol: "tray.full.fill",
                    tint: .violet,
                    title: "Shelf",
                    detail: "Drop files, jot down notes and set reminders, always one hover away."
                )
            }
            .frame(maxWidth: 440, alignment: .leading)
            .padding(.top, 28)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
    }
}

// MARK: - Agents

struct OnboardingAgentsStep: View {
    var model: AppModel
    @State private var showsMoreAgents = false

    /// "Install All" covers what's on this Mac, not every tool we know of.
    private var allReady: Bool { model.hooks.installAllAgents.allSatisfy(model.hooks.isHookInstalled) }

    var body: some View {
        VStack(spacing: 20) {
            OnboardingStepHeader(
                symbol: "terminal.fill",
                tint: .grass,
                title: "Connect Your AI Tools",
                detail: "Install the integrations for the agents you use."
            )

            VStack(alignment: .leading, spacing: 8) {
                OnboardingSectionHeader(title: "Coding Agents") {
                    Button("Install All") {
                        model.hooks.installAllDetectedHooks()
                    }
                    .disabled(model.hooksBinaryURL == nil || allReady)
                }

                OnboardingGroup {
                    agentRow("Claude Code", installed: model.claudeHooksInstalled, busy: model.isClaudeHookSetupBusy, action: model.installClaudeHooks)
                    OnboardingRowDivider()
                    // Apart from the hooks: the limits come from its status line.
                    if model.claudeHooksInstalled || model.hooks.installAllAgents.contains(.claudeUsageBridge) {
                        agentRow(
                            "Claude Usage", detail: "Your 5-hour and 7-day limits in the notch.",
                            installed: model.claudeUsageInstalled, busy: model.hooks.isClaudeUsageSetupBusy, action: model.installClaudeUsageBridge
                        )
                        OnboardingRowDivider()
                    }
                    agentRow("Codex", installed: model.codexHooksInstalled, busy: model.isCodexSetupBusy, action: model.installCodexHooks)
                    OnboardingRowDivider()
                    agentRow("Cursor", installed: model.cursorHooksInstalled, busy: model.isCursorHookSetupBusy, action: model.installCursorHooks)
                    OnboardingRowDivider()
                    agentRow("OpenCode", installed: model.openCodePluginInstalled, busy: model.isOpenCodeSetupBusy, action: model.installOpenCodePlugin)
                    OnboardingRowDivider()
                    agentRow("Gemini CLI", installed: model.geminiHooksInstalled, busy: model.isGeminiHookSetupBusy, action: model.installGeminiHooks)
                    OnboardingRowDivider()
                    agentRow("Kimi CLI", installed: model.kimiHooksInstalled, busy: model.isKimiHookSetupBusy, action: model.installKimiHooks)
                    OnboardingRowDivider()
                    agentRow("Antigravity", installed: model.antigravityHooksInstalled, busy: model.isAntigravityHookSetupBusy, action: model.installAntigravityHooks)
                }

                DisclosureGroup(isExpanded: $showsMoreAgents) {
                    OnboardingGroup {
                        agentRow("Qoder", installed: model.qoderHooksInstalled, busy: model.isQoderHookSetupBusy, action: model.installQoderHooks)
                        OnboardingRowDivider()
                        agentRow("Qwen Code", installed: model.qwenCodeHooksInstalled, busy: model.isQwenCodeHookSetupBusy, action: model.installQwenCodeHooks)
                        OnboardingRowDivider()
                        agentRow("Factory", installed: model.factoryHooksInstalled, busy: model.isFactoryHookSetupBusy, action: model.installFactoryHooks)
                        OnboardingRowDivider()
                        agentRow("CodeBuddy", installed: model.codebuddyHooksInstalled, busy: model.isCodebuddyHookSetupBusy, action: model.installCodebuddyHooks)
                    }
                    .padding(.top, 6)
                } label: {
                    Text("More Claude-Compatible Agents")
                        .font(SettingsMetrics.rowSubtitleFont.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 4)
                .padding(.leading, 4)

                if model.hooksBinaryURL == nil {
                    Label {
                        Text("The hooks helper is missing. Build the package first, then come back.")
                            .foregroundStyle(.secondary)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(SettingsTheme.caution)
                    }
                    .font(.callout)
                    .padding(.top, 4)
                    .padding(.leading, 4)
                }
            }
        }
    }

    private func agentRow(
        _ name: String,
        detail: String? = nil,
        installed: Bool,
        busy: Bool,
        action: @escaping () -> Void
    ) -> some View {
        OnboardingRow(
            icon: "terminal.fill",
            tint: installed ? .grass : .graphite,
            title: name,
            detail: detail
        ) {
            if installed {
                OnboardingStatusLabel(text: "Installed")
            } else if busy {
                ProgressView().controlSize(.small)
            } else {
                Button("Install", action: action)
                    .disabled(model.hooksBinaryURL == nil)
            }
        }
    }
}

// MARK: - Permissions

struct OnboardingPermissionsStep: View {
    /// Control of other apps is named and granted differently on macOS 26
    /// and earlier, 27.0–27.2, and 27.3 on; `permissions` knows which.
    var permissions: PermissionCenter
    @Binding var notificationAuthorization: String
    var requestNotifications: () -> Void

    var body: some View {
        VStack(spacing: 24) {
            OnboardingStepHeader(
                symbol: "hand.raised.fill",
                tint: .indigo,
                title: "Privacy & Permissions",
                detail: "NotchTune asks only for what it uses. Optional features ask when you turn them on; see them all in Settings › Permissions."
            )

            OnboardingGroup {
                let control = permissions.status(.accessibility)
                OnboardingRow(
                    icon: permissions.era == .accessibility ? "accessibility" : "macwindow.badge.plus",
                    tint: .sky,
                    title: PermissionKind.accessibility.title(era: permissions.era),
                    detail: "Focus the right terminal window and pane when you jump back to a session."
                ) {
                    switch control {
                    case .allowed:
                        OnboardingStatusLabel(text: "Allowed")
                    case .limited:
                        // Enough for jumping back to the terminals chosen.
                        OnboardingStatusLabel(text: "Chosen apps")
                    case .denied, .notAsked, .whenUsed:
                        Button("Allow…") {
                            withAnimation(.smooth(duration: 0.22)) { permissions.request(.accessibility) }
                        }
                        .accessibilityLabel("Allow \(PermissionKind.accessibility.title(era: permissions.era))")
                    }
                }
                if permissions.guideShown == .accessibility, !permissions.isUsable(.accessibility) {
                    PermissionGuideView(permissions: permissions, kind: .accessibility, isCompact: true)
                        .padding(.leading, 40)
                        .padding(.bottom, 10)
                        .transition(.opacity)
                }

                OnboardingRowDivider()

                OnboardingRow(
                    icon: "bell.badge.fill",
                    tint: .rose,
                    title: "Notifications",
                    detail: "Deliver your timed reminders. Agents show up in the notch, not here."
                ) {
                    notificationAccessory
                }

                OnboardingRowDivider()

                OnboardingRow(
                    icon: "gearshape.2.fill",
                    tint: .graphite,
                    title: "Automation",
                    detail: "Jump back to supported terminals and control your music player. macOS asks the first time it's needed."
                ) {
                    Button("Open Settings…") {
                        openPrivacyPane("Privacy_Automation")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var notificationAccessory: some View {
        switch notificationAuthorization {
        case "Allowed":
            OnboardingStatusLabel(text: "Allowed")
        case "Denied":
            HStack(spacing: 10) {
                Text("Off").font(SettingsMetrics.rowSubtitleFont).foregroundStyle(.secondary)
                Button("Open Settings…") {
                    openNotificationSettings()
                }
            }
        case "Allow":
            Button("Allow", action: requestNotifications)
        default:
            // Checking… / Unavailable (no bundle, e.g. `swift run`) / Unknown.
            HStack(spacing: 10) {
                Text(notificationAuthorization).font(SettingsMetrics.rowSubtitleFont).foregroundStyle(.secondary)
                Button("Allow", action: requestNotifications)
                    .disabled(true)
            }
        }
    }

    private func openPrivacyPane(_ anchor: String) {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)"
        ) else { return }
        NSWorkspace.shared.open(url)
    }

    private func openNotificationSettings() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
        ) else { return }
        NSWorkspace.shared.open(url)
    }
}

// MARK: - Music

struct OnboardingMusicStep: View {
    var model: AppModel
    @State private var selection: String = UserDefaults.standard.string(forKey: musicConnectedAppDefaultsKey) ?? "none"

    var body: some View {
        VStack(spacing: 28) {
            OnboardingStepHeader(
                symbol: "music.note",
                tint: .ember,
                title: "Choose Your Music Player",
                detail: "Control playback and see what's playing, with artwork and progress, right from the notch."
            )

            HStack(alignment: .top, spacing: 16) {
                playerTile(
                    title: "Apple Music",
                    detail: "Built into macOS",
                    tag: "appleMusic",
                    icon: Self.appIcon(path: "/System/Applications/Music.app")
                ) {
                    model.playerManager.switchToAppleMusic()
                }

                if model.playerManager.isSpotifyAvailable {
                    playerTile(
                        title: "Spotify",
                        detail: "Uses the installed app",
                        tag: "spotify",
                        icon: Self.appIcon(bundleIdentifier: "com.spotify.client")
                    ) {
                        model.playerManager.switchToSpotify()
                    }
                }

                playerTile(
                    title: "None",
                    detail: "Turn it on later in Settings",
                    tag: "none",
                    icon: nil
                ) {
                    model.playerManager.switchToNone()
                }
            }
            .frame(maxWidth: 460)

            Text("macOS asks once for Automation permission the first time NotchTune talks to your player.")
                .font(SettingsMetrics.footerFont)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
        }
    }

    private func playerTile(
        title: String,
        detail: String,
        tag: String,
        icon: NSImage?,
        action: @escaping () -> Void
    ) -> some View {
        SettingsTile(
            title: title,
            subtitle: detail,
            isSelected: selection == tag,
            thumbnailHeight: 86,
            background: .neutral,
            action: {
                selection = tag
                action()
            }
        ) {
            if let icon {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 60, height: 60)
            } else {
                Image(systemName: "speaker.slash.fill")
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(SettingsTheme.paper.opacity(0.5))
            }
        }
    }

    private static func appIcon(path: String) -> NSImage? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        return NSWorkspace.shared.icon(forFile: path)
    }

    private static func appIcon(bundleIdentifier: String) -> NSImage? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) else {
            return nil
        }
        return NSWorkspace.shared.icon(forFile: url.path)
    }
}

// MARK: - Tabs

/// Which tabs the open notch shows, in the user's order. The same switches
/// as each tab's Show in Notch in Settings; Agents stays on, since approval
/// cards open there.
struct OnboardingTabsStep: View {
    var model: AppModel

    var body: some View {
        VStack(spacing: 16) {
            OnboardingStepHeader(
                symbol: "rectangle.topthird.inset.filled",
                tint: .sky,
                title: "Choose Your Tabs",
                detail: "Pick what the notch shows when you open it. Later, click the pencil at the top of the notch to rearrange it."
            )

            OnboardingGroup {
                ForEach(Array(model.islandListedTabs.enumerated()), id: \.element) { index, tab in
                    if index > 0 { OnboardingRowDivider() }
                    OnboardingRow(
                        icon: tab.systemImage,
                        tint: SettingsTab(islandTab: tab).tint,
                        title: tab.title,
                        detail: Self.detail(for: tab),
                        isCompact: true
                    ) {
                        if tab.canBeTurnedOff {
                            Toggle(tab.title, isOn: NotchTabSettings.showInNotch(tab, model: model))
                                .labelsHidden()
                        } else {
                            OnboardingStatusLabel(text: "Always On")
                        }
                    }
                }
            }
        }
    }

    static func detail(for tab: IslandTab) -> String {
        switch tab {
        case .agents: "Sessions, approvals and questions from your AI tools."
        case .music: "What's playing, with artwork and playback controls."
        case .mirror: "A quick look before a call. The camera turns on only when you open it."
        case .system: "CPU, GPU, memory, network and battery, plus fan control."
        case .gadgets: "AirPods battery, noise control and better mic audio."
        case .tools: "Timers, Keep Awake, quick toggles and more."
        case .shelf: "Notes, reminders and files, with clipboard history if you like."
        case .dotStudio: "DotStudio's screensavers, wallpaper and lyrics, without its menu bar icon."
        }
    }
}

// MARK: - Personalize

struct OnboardingPersonalizeStep: View {
    var model: AppModel

    @Environment(\.settingsWindowIsOnScreen) private var isOnScreen

    var body: some View {
        VStack(spacing: 24) {
            // The preview IS the real notch: the island is pinned open while
            // this step is visible (`beginAppearanceLivePreview`).
            OnboardingStepHeader(
                title: "Make It Yours",
                detail: "Your island is open at the top of the screen. Changes here apply to it instantly."
            ) {
                // The character's own tile, as on Settings' Personalization.
                OnboardingHeaderTile(tint: .violet) {
                    PixelCharacterView(
                        character: model.islandCharacter,
                        mode: .idle,
                        paused: !isOnScreen,
                        tint: SettingsTint.violet.glyph
                    )
                    .frame(width: 38, height: 38)
                    .id(model.islandCharacter)
                    .transition(.opacity)
                }
                .animation(.smooth(duration: 0.3), value: model.islandCharacter)
            }

            VStack(alignment: .leading, spacing: 8) {
                OnboardingSectionHeader(title: "Character", caption: "Shown on the closed notch")
                // Twenty characters: four rows of five (the step scrolls).
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: 5),
                    alignment: .leading,
                    spacing: 10
                ) {
                    ForEach(IslandCharacter.allCases) { option in
                        let isSelected = model.islandCharacter == option
                        SettingsTile(
                            title: option.title,
                            isSelected: isSelected,
                            thumbnailHeight: 58,
                            action: { model.islandCharacter = option }
                        ) {
                            OnboardingCharacterSprite(character: option, isSelected: isSelected)
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                OnboardingSectionHeader(title: "Material")
                HStack(alignment: .top, spacing: 12) {
                    materialTile(
                        title: "Clear Glass",
                        style: .clear,
                        isSelected: model.glassSettings.isEnabled && model.glassSettings.style == .clear
                    ) {
                        model.updateGlassOnEveryDisplay { ($0.isEnabled, $0.style) = (true, .clear) }
                    }
                    materialTile(
                        title: "Frosted Glass",
                        style: .frosted,
                        isSelected: model.glassSettings.isEnabled && model.glassSettings.style == .regular
                    ) {
                        model.updateGlassOnEveryDisplay { ($0.isEnabled, $0.style) = (true, .regular) }
                    }
                    materialTile(
                        title: "Solid",
                        style: .solid,
                        isSelected: !model.glassSettings.isEnabled
                    ) {
                        model.updateGlassOnEveryDisplay { $0.isEnabled = false }
                    }
                }

                OnboardingGroup {
                    HStack(spacing: 12) {
                        Text("Tint Strength")
                            .font(SettingsMetrics.rowTitleFont)
                        Slider(
                            value: Binding(
                                get: { model.glassSettings.tintStrength },
                                set: { strength in model.updateGlassOnEveryDisplay { $0.tintStrength = strength } }
                            ),
                            in: 0...0.65
                        )
                        Text("\(Int((model.glassSettings.tintStrength * 100).rounded()))%")
                            .font(SettingsMetrics.rowSubtitleFont)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 38, alignment: .trailing)
                    }
                    .frame(minHeight: 46)
                    .disabled(!model.glassSettings.isEnabled)
                    .opacity(model.glassSettings.isEnabled ? 1 : 0.5)
                }
                .padding(.top, 6)
            }
        }
    }

    private enum MaterialPreview { case clear, frosted, solid }

    /// A tiny desktop with the island drawn in each finish.
    private func materialTile(
        title: String,
        style: MaterialPreview,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        SettingsTile(
            title: title,
            isSelected: isSelected,
            thumbnailHeight: 72,
            background: .wallpaper,
            action: action
        ) {
            islandSwatch(style)
                .frame(width: 92, height: 30)
                .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    @ViewBuilder
    private func islandSwatch(_ style: MaterialPreview) -> some View {
        let shape = UnevenRoundedRectangle(
            bottomLeadingRadius: 11,
            bottomTrailingRadius: 11,
            style: .continuous
        )
        switch style {
        case .clear:
            shape.fill(Color.black.opacity(0.22))
                .overlay { shape.strokeBorder(.white.opacity(0.55), lineWidth: 0.75) }
        case .frosted:
            shape.fill(Color.white.opacity(0.42))
                .overlay { shape.strokeBorder(.white.opacity(0.7), lineWidth: 0.75) }
        case .solid:
            shape.fill(Color.black)
        }
    }
}

// MARK: - Keep running

struct OnboardingKeepRunningStep: View {
    var model: AppModel

    var body: some View {
        VStack(spacing: 24) {
            OnboardingStepHeader(
                symbol: "power",
                tint: .teal,
                title: "Keep NotchTune Running",
                detail: "NotchTune is most useful when it's always there, quietly waiting in the notch."
            )

            OnboardingGroup {
                OnboardingRow(
                    icon: "power",
                    tint: .graphite,
                    title: "Launch at Login",
                    detail: "Start NotchTune automatically when you log in."
                ) {
                    Toggle("Launch at Login", isOn: Binding(
                        get: { model.launchAtLoginEnabled },
                        set: { model.launchAtLoginEnabled = $0 }
                    ))
                    .labelsHidden()
                }

                OnboardingRowDivider()

                OnboardingRow(
                    icon: "arrow.down.circle.fill",
                    tint: .indigo,
                    title: "Automatic Updates",
                    detail: "Signed releases install in place. There's nothing to do."
                ) {
                    OnboardingStatusLabel(text: "On")
                }
            }
        }
    }
}

// MARK: - Try it live

struct OnboardingTryLiveStep: View {
    var body: some View {
        VStack(spacing: 24) {
            OnboardingStepHeader(
                title: "Try It Live",
                detail: "Take a 60-second, hands-on tour in your real notch. Nothing from the demo sticks around afterward."
            ) {
                notchIllustration
            }

            VStack(alignment: .leading, spacing: 14) {
                OnboardingFeatureRow(
                    symbol: "cursorarrow.motionlines",
                    tint: .sky,
                    title: "Open the Island",
                    detail: "Hover over the notch to reveal your sessions."
                )
                OnboardingFeatureRow(
                    symbol: "checkmark.bubble.fill",
                    tint: .grass,
                    title: "Resolve an Approval",
                    detail: "Answer a demo agent's request without leaving your work."
                )
                OnboardingFeatureRow(
                    symbol: "music.note",
                    tint: .ember,
                    title: "Peek at Music",
                    detail: "Switch to the Music tab for playback controls."
                )
                OnboardingFeatureRow(
                    symbol: "arrow.down.doc.fill",
                    tint: .violet,
                    title: "Drop a File",
                    detail: "Drag something onto the notch to park it on the Shelf."
                )
            }
            .frame(maxWidth: 420, alignment: .leading)
        }
    }

    /// The top of a Mac display: wallpaper, the black notch, a pointer.
    private var notchIllustration: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(OnboardingTheme.wallpaper)
            .frame(width: 200, height: 64)
            .overlay(alignment: .top) {
                V6ClosedPillShape()
                    .fill(Color.black)
                    .frame(width: 70, height: 16)
            }
            .overlay(alignment: .top) {
                Image(systemName: "cursorarrow")
                    .font(.system(size: 18, weight: .regular))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.35), radius: 1.5, y: 1)
                    .offset(x: 30, y: 22)
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(SettingsTheme.paper.opacity(0.14), lineWidth: 0.75)
            }
            .shadow(color: SettingsTint.rose.bottom.opacity(0.4), radius: 18, y: 7)
    }
}
