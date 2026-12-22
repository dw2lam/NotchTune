import AppKit
import SwiftUI

struct KeyDebounceOptions: View {
    @Bindable var hub: InputHub

    private static let recorder = "keyDebounce.key"
    private var center: ToolShortcutCenter { .shared }

    var body: some View {
        let isRecording = center.recording == Self.recorder
        InputSliderRow(title: "Ignore repeats within",
                       subtitle: "Holding a key to repeat it still works.",
                       value: $hub.settings.keyDebounce.window, range: KeyDebounce.windowRange, step: 5,
                       readout: Self.readout)
        SettingsRowDivider()
        SettingsRow("Keys with their own time", subtitle: isRecording
            ? "Press the key now. Esc cancels." : "For one bad key, or one to leave alone.") {
            Button(isRecording ? "Cancel" : "Add Key…") { isRecording ? center.stopRecording(Self.recorder) : record() }
                .accessibilityLabel(isRecording ? "Cancel adding a key" : "Add a key with its own time")
        }
        .onDisappear { center.stopRecording(Self.recorder) }
        ForEach(hub.settings.keyDebounce.keyWindows.keys.sorted(), id: \.self) { key in
            let name = ToolShortcut.keyName(key)
            HStack(spacing: 12) {
                Text(name)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(SettingsTheme.paper.opacity(0.9))
                    .frame(minWidth: 26, minHeight: 24)
                    .padding(.horizontal, 6)
                    .background(SettingsTheme.surfaceFill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(SettingsTheme.hairline))
                    .accessibilityHidden(true)
                Spacer()
                InputSlider(title: "Time for \(name)", value: Binding(
                    get: { hub.settings.keyDebounce.keyWindows[key] ?? hub.settings.keyDebounce.window },
                    set: { hub.settings.keyDebounce.keyWindows[key] = $0 }
                ), range: KeyDebounce.windowRange, step: 5, readout: Self.readout)
                Button { hub.settings.keyDebounce.keyWindows[key] = nil } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Remove \(name)")
            }
            .padding(.bottom, 10)
        }
    }

    private static func readout(_ window: Int) -> String { window == 0 ? "Off" : "\(window) ms" }

    private func record() {
        center.record(Self.recorder, anyKey: true) { [hub] key in
            guard key.keyCode != UInt16(KeyPress.escape), hub.settings.keyDebounce.keyWindows[key.keyCode] == nil else { return }
            hub.settings.keyDebounce.keyWindows[key.keyCode] = hub.settings.keyDebounce.window
        }
    }
}

struct SuperKeyOptions: View {
    @Bindable var hub: InputHub

    var body: some View {
        if let problem {
            InputNote(problem)
            SettingsRowDivider()
        }
        SettingsPickerRow("Key", subtitle: "On every keyboard, while this is on.", selection: $hub.settings.superKey.source,
                          segments: SuperKey.Source.allCases.map { SettingsSegment($0, $0.title) })
        SettingsRowDivider()
        SettingsRow("Hold for", subtitle: "⇧ needs one of the others with it.") {
            HStack(spacing: 6) {
                ForEach([HoldKey.control, .option, .shift, .command], id: \.self) { ModifierChip(key: $0, modifiers: $hub.settings.superKey.modifiers) }
            }
        }
        SettingsRowDivider()
        SettingsPickerRow("Tap for", subtitle: "A quick press, with no other key.",
                          selection: $hub.settings.superKey.tapAction,
                          segments: SuperKey.TapAction.allCases.map { SettingsSegment($0, $0.title) })
        SettingsRowDivider()
        AppListRow(title: "Apps to leave alone",
                   subtitle: "While one of these is in front, the key is itself again.",
                   apps: $hub.settings.superKeyLeavesAlone, running: { hub.runningApps })
        SettingsRowDivider()
        InputNote("Password fields hide the keyboard from every app, so the super key does nothing in them.", isWarning: false)
    }

    private var problem: String? {
        let key = hub.settings.superKey.source.title
        return switch hub.superKeyResult {
        case .conflict: "Something else has already remapped \(key) or F18. Remove that first, or choose another key."
        case .refused: "macOS wouldn't let this keyboard's \(key) be changed."
        case .noKeyboard: "No keyboard is connected."
        case .mapped, nil: nil
        }
    }
}

private struct ModifierChip: View {
    let key: HoldKey
    @Binding var modifiers: CGEventFlags

    var body: some View {
        let isOn = modifiers.contains(key.flag)
        var changed: CGEventFlags { isOn ? modifiers.subtracting(key.flag) : modifiers.union(key.flag) }
        Button { modifiers = changed } label: {
            Text(key.symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(isOn ? SettingsTheme.accent : SettingsTheme.paper.opacity(0.45))
                .frame(width: 32, height: 28)
                .background(isOn ? SettingsTheme.accent.opacity(0.16) : SettingsTheme.surfaceFill,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isOn ? SettingsTheme.accent.opacity(0.45) : SettingsTheme.hairline))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!SuperKey.isUsable(changed))
        .help(key.title)
        .accessibilityLabel(key.title)
        .accessibilityAddTraits(isOn ? [.isSelected] : [])
    }
}
