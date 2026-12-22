import AppKit
import Carbon.HIToolbox
import SwiftUI

/// A key combination: a virtual key code plus ⌃⌥⇧⌘.
struct ToolShortcut: Codable, Hashable, Sendable {
    var keyCode: UInt16
    /// `NSEvent.ModifierFlags` raw value, device-independent bits only.
    var modifiers: UInt

    init(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) {
        self.keyCode = keyCode
        self.modifiers = modifiers.intersection([.command, .option, .control, .shift]).rawValue
    }

    var flags: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: modifiers) }

    var carbonModifiers: UInt32 {
        var result = 0
        if flags.contains(.command) { result |= cmdKey }
        if flags.contains(.option) { result |= optionKey }
        if flags.contains(.control) { result |= controlKey }
        if flags.contains(.shift) { result |= shiftKey }
        return UInt32(result)
    }

    /// Whether it can be global: a letter alone would swallow typing.
    var isUsable: Bool {
        flags.contains(.command) || flags.contains(.control) || flags.contains(.option)
            || Self.functionKeys.contains(Int(keyCode))
    }

    private static let functionKeys: Set<Int> = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12,
        kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20,
    ]

    /// "⌃⌥⌘K"
    @MainActor
    var label: String {
        var text = ""
        if flags.contains(.control) { text += "⌃" }
        if flags.contains(.option) { text += "⌥" }
        if flags.contains(.shift) { text += "⇧" }
        if flags.contains(.command) { text += "⌘" }
        return text + Self.keyName(keyCode)
    }

    private static let names: [Int: String] = [
        kVK_Return: "↩", kVK_Tab: "⇥", kVK_Space: "Space", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
        kVK_Escape: "⎋", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7",
        kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13",
        kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19",
        kVK_F20: "F20",
    ]

    /// The key's name on the current keyboard layout.
    @MainActor
    static func keyName(_ keyCode: UInt16) -> String {
        if let name = names[Int(keyCode)] { return name }
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return "Key \(keyCode)" }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        var dead: UInt32 = 0, length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        let status = data.withUnsafeBytes { raw in
            UCKeyTranslate(
                raw.bindMemory(to: UCKeyboardLayout.self).baseAddress, keyCode, UInt16(kUCKeyActionDisplay), 0,
                UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, 4, &length, &characters
            )
        }
        guard status == noErr, length > 0 else { return "Key \(keyCode)" }
        return String(utf16CodeUnits: characters, count: length).uppercased()
    }
}

/// The app's global shortcuts. Each has a stable name,
/// `<feature>.<action>`; the user's choice is saved under
/// `tools.<feature>.shortcut.<action>`. Needs no permission.
@MainActor
@Observable
final class ToolShortcutCenter {
    static let shared = ToolShortcutCenter()

    /// The Carbon calls, replaceable in tests so nothing is really taken.
    struct Registrar {
        var register: (ToolShortcut, UInt32) -> EventHotKeyRef?
        var unregister: (EventHotKeyRef) -> Void
    }

    private struct Entry {
        let shortcut: ToolShortcut
        let number: UInt32
        let reference: EventHotKeyRef?
        let action: @MainActor () -> Void
    }

    private var entries: [String: Entry] = [:]
    /// Names whose shortcut another app or feature already has.
    private(set) var conflicts: Set<String> = []
    @ObservationIgnored private var nextNumber: UInt32 = 1
    @ObservationIgnored private var handler: EventHandlerRef?
    @ObservationIgnored private let registrar: Registrar?

    init(registrar: Registrar? = nil) {
        self.registrar = registrar
    }

    /// Takes `shortcut` for `name` (nil: gives it up).
    func set(_ name: String, _ shortcut: ToolShortcut?, action: @escaping @MainActor () -> Void) {
        remove(name)
        guard let shortcut, shortcut.isUsable else { return }
        guard !entries.values.contains(where: { $0.shortcut == shortcut }) else {
            conflicts.insert(name)
            return
        }
        let number = nextNumber
        nextNumber += 1
        let reference = registrar.map { $0.register(shortcut, number) } ?? registerWithCarbon(shortcut, number)
        guard let reference else {
            conflicts.insert(name)
            return
        }
        entries[name] = Entry(shortcut: shortcut, number: number, reference: reference, action: action)
    }

    func remove(_ name: String) {
        conflicts.remove(name)
        guard let reference = entries.removeValue(forKey: name)?.reference else { return }
        if let registrar { registrar.unregister(reference) } else { UnregisterEventHotKey(reference) }
    }

    /// Gives up every shortcut of a feature that's being turned off.
    func removeAll(for feature: ToolFeatureID) {
        let prefix = "\(feature.rawValue)."
        for name in Set(entries.keys).union(conflicts) where name.hasPrefix(prefix) { remove(name) }
    }

    func shortcut(_ name: String) -> ToolShortcut? { entries[name]?.shortcut }

    func fire(number: UInt32) {
        entries.values.first { $0.number == number }?.action()
    }

    private func registerWithCarbon(_ shortcut: ToolShortcut, _ number: UInt32) -> EventHotKeyRef? {
        installHandler()
        var reference: EventHotKeyRef?
        let id = EventHotKeyID(signature: 0x4E54_544C /* NTTL */, id: number)
        let status = RegisterEventHotKey(
            UInt32(shortcut.keyCode), shortcut.carbonModifiers, id, GetEventDispatcherTarget(), 0, &reference
        )
        return status == noErr ? reference : nil
    }

    private func installHandler() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetEventDispatcherTarget(), { _, event, _ in
            var id = EventHotKeyID()
            let status = GetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                MemoryLayout<EventHotKeyID>.size, nil, &id
            )
            guard status == noErr, id.signature == 0x4E54_544C else { return OSStatus(eventNotHandledErr) }
            let number = id.id
            MainActor.assumeIsolated { ToolShortcutCenter.shared.fire(number: number) }
            return noErr
        }, 1, &spec, nil, &handler)
    }

    // MARK: Saved choices

    nonisolated static func key(_ feature: ToolFeatureID, _ action: String) -> String {
        "\(feature.defaultsPrefix)shortcut.\(action)"
    }

    /// The user's choice; `fallback` if they never made one; nil if cleared.
    static func saved(
        _ feature: ToolFeatureID, _ action: String, default fallback: ToolShortcut? = nil, in defaults: UserDefaults
    ) -> ToolShortcut? {
        guard let data = defaults.data(forKey: key(feature, action)) else { return fallback }
        return try? JSONDecoder().decode(ToolShortcut.self, from: data)
    }

    static func save(_ shortcut: ToolShortcut?, _ feature: ToolFeatureID, _ action: String, in defaults: UserDefaults) {
        // Empty data is "cleared", so a default doesn't come back.
        defaults.set(shortcut.flatMap { try? JSONEncoder().encode($0) } ?? Data(), forKey: key(feature, action))
    }
}

/// A settings row that shows a shortcut and records a new one. `onChange`
/// saves it and registers it again.
struct ToolShortcutRow: View {
    let title: String
    var subtitle: String?
    /// `<feature>.<action>`, to show when the shortcut is taken.
    let name: String
    let shortcut: ToolShortcut?
    let onChange: (ToolShortcut?) -> Void

    @State private var isRecording = false
    @State private var monitor: Any?

    var body: some View {
        let isTaken = ToolShortcutCenter.shared.conflicts.contains(name)
        SettingsRow(title, subtitle: isTaken ? "Already used by something else. Pick another." : subtitle) {
            HStack(spacing: 6) {
                Button(isRecording ? "Press keys…" : (shortcut?.label ?? "Record…")) {
                    isRecording ? stop() : record()
                }
                .accessibilityLabel("\(title) shortcut")
                .accessibilityValue(shortcut?.label ?? "None")
                if shortcut != nil, !isRecording {
                    Button { onChange(nil) } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Clear \(title) shortcut")
                }
            }
        }
        .onDisappear(perform: stop)
    }

    private func record() {
        isRecording = true
        // Local only: keys pressed while Settings is in front.
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let recorded = ToolShortcut(keyCode: event.keyCode, modifiers: event.modifierFlags)
            if Int(event.keyCode) == kVK_Escape, recorded.modifiers == 0 {
                stop()
            } else if recorded.isUsable {
                stop()
                onChange(recorded)
            } else {
                NSSound.beep()
            }
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        isRecording = false
    }
}
