import SwiftUI

@MainActor
final class TimersModule: ToolModule {
    let id = ToolFeatureID.timers
    private let context: ToolContext
    private let makeSystem: @MainActor (ToolContext) -> TimersSystem
    private let shortcuts: ToolShortcutCenter?
    private(set) lazy var store = TimersStore(defaults: context.defaults, system: makeSystem(context))

    static let startAction = "start", pauseAction = "pause"

    init(
        _ context: ToolContext,
        shortcuts: ToolShortcutCenter? = nil,
        system: @escaping @MainActor (ToolContext) -> TimersSystem = TimersSystem.live
    ) {
        self.context = context
        self.shortcuts = shortcuts
        makeSystem = system
    }

    private var center: ToolShortcutCenter { shortcuts ?? .shared }

    func start() {
        store.start()
        registerShortcuts()
    }

    func stop() {
        center.removeAll(for: id)
        store.stop()
    }

    func prepareForQuit() {
        center.removeAll(for: id)
        store.suspend()
    }

    func registerShortcuts() {
        center.set("timers.start", ToolShortcutCenter.saved(id, Self.startAction, in: context.defaults)) { [weak self] in
            self?.store.startLast()
        }
        center.set("timers.pause", ToolShortcutCenter.saved(id, Self.pauseAction, in: context.defaults)) { [weak self] in
            self?.store.togglePauseAll()
        }
    }

    func notchSection(isLive: Bool) -> AnyView? {
        AnyView(TimersCard(store: store, isLive: isLive))
    }

    var closedActivity: ToolClosedActivity? { store.closedActivity }

    var searchActions: [ToolTile] {
        func start(_ name: String, _ title: String, _ symbol: String, _ action: @escaping (TimersStore) -> Void) -> ToolTile {
            ToolTile(id: "timers.\(name)", feature: id, title: title, symbol: symbol, closesNotch: false) { [weak self] in
                if let self { action(store) }
            }
        }
        guard store.canAdd else { return [] }
        return store.options.presets.map { seconds in
            start("preset.\(seconds)", "Start \(TimerText.short(seconds)) Timer", "timer") { $0.startCountdown(TimeInterval(seconds)) }
        } + [
            start("focus", "Start Focus Session", "brain.head.profile") { $0.startFocus() },
            start("stopwatch", "Start Stopwatch", "stopwatch") { $0.startStopwatch() },
        ]
    }

    var settingsView: AnyView? {
        AnyView(TimersSettings(store: store, defaults: context.defaults, onShortcutChange: { [weak self] in
            self?.registerShortcuts()
        }))
    }
}

struct TimersSettings: View {
    var store: TimersStore
    let defaults: UserDefaults
    var onShortcutChange: () -> Void

    @State private var presetsDraft = ""
    @State private var presetsAreWrong = false
    /// Redraws the shortcut rows once a new one is saved.
    @State private var shortcutChanges = 0

    /// macOS's own short sounds, then the user's and NotchTune's.
    private var sounds: [SettingsSegment<String>] {
        var names = NotificationSoundService.availableSounds().map { SettingsSegment($0, $0) }
        names += NotificationSoundService.bundledSounds.map { SettingsSegment($0.id, $0.title) }
        let current = store.options.soundName
        if !names.contains(where: { $0.value == current }) { names.insert(SettingsSegment(current, current), at: 0) }
        return names
    }

    var body: some View {
        @Bindable var options = store.options
        SettingsPickerRow("When time's up", selection: $options.endStyle, segments: [
            SettingsSegment(.openNotch, "Open the notch"),
            SettingsSegment(.closedNotch, "Show in the closed notch"),
        ])
        SettingsRowDivider()
        SettingsPickerRow("Ring", selection: $options.soundMode, segments: [
            SettingsSegment(.off, "Never"),
            SettingsSegment(.once, "Once"),
            SettingsSegment(.untilDismissed, "Until dismissed"),
        ])
        .onChange(of: options.soundMode) { store.soundModeChanged() }
        if options.soundMode != .off {
            SettingsRowDivider()
            SettingsRow("Sound", subtitle: "Muting NotchTune's sounds mutes timers too.") {
                HStack(spacing: 8) {
                    SettingsIconButton(systemName: "play.fill", help: "Play the sound") { store.previewSound() }
                    SettingsMenuPicker("Sound", selection: $options.soundName, segments: sounds)
                }
            }
        }
        SettingsRowDivider()
        SettingsToggleRow(
            "Send a notification", subtitle: "It arrives even if NotchTune isn't running.", isOn: $options.notifies
        )
        .onChange(of: options.notifies) { store.notificationsChanged() }
        SettingsRowDivider()
        SettingsToggleRow(
            "Count down in the closed notch", subtitle: "A finished timer shows there either way.",
            isOn: $options.showsInClosedNotch
        )
        SettingsRowDivider()
        SettingsStackedRow(
            "Quick times",
            subtitle: presetsAreWrong
                ? "Use times like 5, 90s, 7:30 or 1h30, with commas between."
                : "Up to \(TimerOptions.presetLimit), with commas between. A plain number is minutes."
        ) {
            TextField("5, 10, 25, 1h", text: $presetsDraft)
                .textFieldStyle(.roundedBorder)
                .onSubmit(savePresets)
                .onAppear { presetsDraft = options.presetsText }
                .accessibilityLabel("Quick times")
        }
        SettingsRowDivider()
        SettingsToggleRow(
            "Start the next focus round by itself", subtitle: "Otherwise each break and round waits for you.",
            isOn: $options.startsNextRound
        )
        .onChange(of: options.startsNextRound) { store.startsNextRoundChanged() }
        SettingsRowDivider()
        SettingsPickerRow("Long break after", selection: Binding(
            get: { options.plan.longBreakEvery }, set: { options.plan.longBreakEvery = $0 }
        ), segments: Array(Set([2, 3, 4, 5, 6, options.plan.longBreakEvery])).sorted().map {
            SettingsSegment($0, "\($0) rounds")
        })
        Group {
            SettingsRowDivider()
            ToolShortcutRow(
                title: "Start a timer", subtitle: "The kind and length you used last.", name: "timers.start",
                shortcut: ToolShortcutCenter.saved(.timers, TimersModule.startAction, in: defaults)
            ) { save($0, TimersModule.startAction) }
            SettingsRowDivider()
            ToolShortcutRow(
                title: "Pause or resume timers", name: "timers.pause",
                shortcut: ToolShortcutCenter.saved(.timers, TimersModule.pauseAction, in: defaults)
            ) { save($0, TimersModule.pauseAction) }
        }
        .id(shortcutChanges)
    }

    private func save(_ shortcut: ToolShortcut?, _ action: String) {
        ToolShortcutCenter.save(shortcut, .timers, action, in: defaults)
        onShortcutChange()
        shortcutChanges += 1
    }

    private func savePresets() {
        guard let presets = TimerOptions.presets(from: presetsDraft) else {
            presetsAreWrong = true
            return
        }
        presetsAreWrong = false
        store.options.presets = presets
        presetsDraft = store.options.presetsText
    }
}
