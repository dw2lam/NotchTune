import SwiftUI

@MainActor
final class KeepAwakeModule: ToolModule {
    let id = ToolFeatureID.keepAwake
    private let context: ToolContext
    private let makeSystem: @MainActor (ToolContext) -> KeepAwakeSystem
    private let shortcuts: ToolShortcutCenter?
    private(set) lazy var controller = KeepAwakeController(defaults: context.defaults, system: makeSystem(context))

    static let toggleAction = "toggle"

    init(
        _ context: ToolContext,
        shortcuts: ToolShortcutCenter? = nil,
        system: @escaping @MainActor (ToolContext) -> KeepAwakeSystem = KeepAwakeSystem.live
    ) {
        self.context = context
        self.shortcuts = shortcuts
        makeSystem = system
    }

    private var center: ToolShortcutCenter { shortcuts ?? .shared }

    func start() {
        controller.start()
        registerShortcut()
    }

    func stop() {
        center.removeAll(for: id)
        controller.stop()
    }

    func prepareForQuit() {
        center.removeAll(for: id)
        controller.prepareForQuit()
    }

    func registerShortcut() {
        center.set("keepAwake.toggle", ToolShortcutCenter.saved(id, Self.toggleAction, in: context.defaults)) { [weak self] in
            self?.toggleFromShortcut()
        }
    }

    /// Says what it did: the shortcut works with nothing on screen.
    private func toggleFromShortcut() {
        controller.toggle()
        if let message = controller.message {
            context.notice(message)
        } else {
            context.notice(controller.session == nil ? "Keep Awake is off" : "Keeping your Mac awake")
        }
    }

    func notchSection(isLive: Bool) -> AnyView? {
        AnyView(KeepAwakeCard(controller: controller, isLive: isLive) { [weak self] in
            self?.context.openSettings(.keepAwake)
        })
    }

    var closedActivity: ToolClosedActivity? { controller.closedActivity }

    var searchActions: [ToolTile] {
        let isOn = controller.session != nil
        return [ToolTile(
            id: "keepAwake.toggle", feature: id, title: isOn ? "Let Your Mac Sleep" : "Keep Your Mac Awake",
            symbol: id.info.symbol, isActive: isOn, closesNotch: false
        ) { [weak self] in
            guard let self else { return }
            // Its card shows it; without the tab, it says so.
            if context.model?.isTabVisible(.tools) == true { controller.toggle() } else { toggleFromShortcut() }
        }]
    }

    var settingsView: AnyView? {
        AnyView(KeepAwakeSettings(controller: controller, defaults: context.defaults) { [weak self] in
            self?.registerShortcut()
        })
    }
}

struct KeepAwakeSettings: View {
    var controller: KeepAwakeController
    let defaults: UserDefaults
    var onShortcutChange: () -> Void

    @State private var shortcutChanges = 0

    private var options: KeepAwakeOptions { controller.options }

    private func rule(_ rule: KeepAwakeRule) -> Binding<Bool> {
        Binding(
            get: { options.rules.contains(rule) },
            set: { if $0 { options.rules.insert(rule) } else { options.rules.remove(rule) } }
        )
    }

    var body: some View {
        @Bindable var options = controller.options
        let hasBattery = controller.hasBattery
        VStack(alignment: .leading, spacing: 0) {
            if controller.lid.isAvailable {
                KeepAwakeLidRows(controller: controller)
                SettingsRowDivider()
            }
            SettingsToggleRow(
                "Keep awake while agents work", subtitle: "Starts when an agent in the notch is busy, ends when they're all done.",
                isOn: rule(.agents)
            )
            if options.rules.contains(.agents) {
                SettingsRowDivider()
                SettingsToggleRow(
                    "Also while one waits for you", subtitle: "For an approval or an answer.",
                    isOn: $options.countsWaitingAgents
                )
            }
            SettingsRowDivider()
            SettingsToggleRow("Keep awake while an app is open", isOn: rule(.apps))
            if options.rules.contains(.apps) {
                EverydayAppListRow(
                    title: "Apps", subtitle: options.apps.isEmpty ? "Add at least one." : "Any one of these.",
                    apps: options.apps,
                    onAdd: {
                        options.apps = EverydayApps.sanitized(
                            options.apps + EverydayApps.choose(message: "Keep your Mac awake while these are open.")
                        )
                    },
                    onRemove: { app in options.apps.removeAll { $0 == app } }
                )
            }
            if hasBattery {
                SettingsRowDivider()
                SettingsToggleRow("Keep awake while plugged in", isOn: rule(.power))
            }
            SettingsRowDivider()
            SettingsToggleRow("Keep awake with an external display", isOn: rule(.display))
            if options.rules.count > 1 {
                SettingsRowDivider()
                SettingsPickerRow("Start by itself when", selection: $options.requiresAll, segments: [
                    SettingsSegment(false, "Any is true"), SettingsSegment(true, "All are true"),
                ])
            }
            if !options.rules.isEmpty {
                SettingsRowDivider()
                SettingsToggleRow(
                    "Keep the display on too", subtitle: "For sessions that start by themselves.",
                    isOn: $options.rulesKeepDisplayOn
                )
            }
            Group {
                SettingsRowDivider()
                SettingsToggleRow(
                    "Keep the display on", subtitle: "For sessions you start. The sun in the notch does the same.",
                    isOn: $options.keepsDisplayOn
                )
                if hasBattery {
                    SettingsRowDivider()
                    SettingsPickerRow(
                        "End on low battery", selection: $options.batteryFloor,
                        segments: KeepAwakeOptions.floors.map { SettingsSegment($0, $0 == 0 ? "Never" : "At \($0)%") }
                    )
                    SettingsRowDivider()
                    SettingsToggleRow("End when unplugged", isOn: $options.endsWhenUnplugged)
                    if options.endsWhenUnplugged || options.rules.contains(.power) {
                        SettingsRowDivider()
                        SettingsPickerRow(
                            "Wait after unplugging", subtitle: "So a cable knocked loose doesn't count.",
                            selection: $options.unplugGrace,
                            segments: KeepAwakeOptions.graces.map {
                                SettingsSegment($0, $0 == 0 ? "Don't wait" : TimerText.spoken($0))
                            }
                        )
                    }
                }
                // Closing the lid locks the screen.
                if !controller.worksLidClosed {
                    SettingsRowDivider()
                    SettingsToggleRow("Pause while the screen is locked", isOn: $options.pausesWhenLocked)
                }
                SettingsRowDivider()
                SettingsToggleRow(
                    "Start when NotchTune opens",
                    subtitle: "For \(options.lastMinutes == 0 ? "no set time" : TimerText.spoken(options.lastMinutes * 60)), as you last picked.",
                    isOn: $options.startsAtLaunch
                )
            }
            Group {
                SettingsRowDivider()
                SettingsPickerRow("Show in the closed notch", selection: $options.closedNotch, segments: [
                    SettingsSegment(.always, "Every session"),
                    SettingsSegment(.mine, "Sessions I start"),
                    SettingsSegment(.never, "Never"),
                ])
                SettingsRowDivider()
                ToolShortcutRow(
                    title: "Start or end a session", name: "keepAwake.toggle",
                    shortcut: ToolShortcutCenter.saved(.keepAwake, KeepAwakeModule.toggleAction, in: defaults)
                ) { shortcut in
                    ToolShortcutCenter.save(shortcut, .keepAwake, KeepAwakeModule.toggleAction, in: defaults)
                    onShortcutChange()
                    shortcutChanges += 1
                }
                .id(shortcutChanges)
            }
        }
    }
}

/// Going on with the lid closed: the switch, and the permission behind it.
private struct KeepAwakeLidRows: View {
    var controller: KeepAwakeController

    var body: some View {
        let lid = controller.lid
        SettingsToggleRow(
            "Keep going with the lid closed",
            subtitle: lid.isAllowed
                ? "In every session. The Mac sleeps as usual once it ends."
                : "macOS asks for your password once, to let NotchTune turn that sleep off and on and nothing else.",
            isOn: Binding(
                get: { controller.worksLidClosed || lid.isAsking },
                set: { isOn in
                    if isOn { Task { await controller.allowLidClosed() } } else { controller.options.worksLidClosed = false }
                }
            )
        )
        .disabled(lid.isAsking)
        if let problem = lid.problem {
            Label(problem, systemImage: "exclamationmark.circle.fill")
                .font(SettingsMetrics.rowSubtitleFont)
                .foregroundStyle(IslandDesignPalette.Status.waitingAggregate)
                .padding(.bottom, 12)
        }
        if lid.isAllowed, !controller.worksLidClosed {
            HStack(spacing: 8) {
                Text("NotchTune may still turn lid sleep off and on.")
                    .font(SettingsMetrics.rowSubtitleFont)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button("Remove Permission…") { Task { await controller.removeLidPermission() } }
                    .disabled(lid.isAsking)
            }
            .padding(.bottom, 12)
        }
    }
}
