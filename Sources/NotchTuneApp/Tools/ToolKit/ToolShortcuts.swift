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

    fileprivate static let functionKeys: Set<Int> = [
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
        var isSystems: (ToolShortcut) -> Bool = { _ in false }
        /// Rests every app's shortcuts; what it returns brings them back.
        var rest: () -> () -> Void = { {} }
    }

    private struct Entry {
        let shortcut: ToolShortcut
        let number: UInt32
        /// Nil while a shortcut is being recorded.
        var reference: EventHotKeyRef?
        let action: @MainActor () -> Void
    }

    private struct Refusal {
        let name: String
        let shortcut: ToolShortcut
        let action: @MainActor () -> Void
    }

    private var entries: [String: Entry] = [:]
    /// Tried again, first come first, whenever a shortcut is given up.
    private var refused: [Refusal] = []
    /// Names whose shortcut another app or feature already has.
    var conflicts: Set<String> { Set(refused.map(\.name)) }
    /// Told when recording ends and a shortcut held before can't be had again.
    @ObservationIgnored var onLoss: (() -> Void)?
    /// The row that's recording. This app's own shortcuts rest meanwhile, so
    /// their keys reach it instead of running a feature.
    private(set) var recording: String?
    /// Pressed while recording, but macOS has it for something.
    private(set) var refusedForSystem: ToolShortcut?
    @ObservationIgnored private var takesAnyKey = false
    @ObservationIgnored private var endRest: (() -> Void)?
    @ObservationIgnored private var onRecord: ((ToolShortcut) -> Void)?
    @ObservationIgnored private var keyMonitor: Any?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var nextNumber: UInt32 = 1
    @ObservationIgnored private var handler: EventHandlerRef?
    @ObservationIgnored private let registrar: Registrar?

    init(registrar: Registrar? = nil) {
        self.registrar = registrar
    }

    /// Takes `shortcut` for `name` (nil: gives it up).
    func set(_ name: String, _ shortcut: ToolShortcut?, action: @escaping @MainActor () -> Void) {
        let gaveUpOne = giveUp(name)
        if let shortcut, shortcut.isUsable { take(shortcut, for: name, action) }
        // Last, so one set again unchanged isn't lost to another in between.
        if gaveUpOne { retryRefused() }
    }

    func remove(_ name: String) {
        if giveUp(name) { retryRefused() }
    }

    /// Gives up every shortcut of a feature that's being turned off.
    func removeAll(for feature: ToolFeatureID) {
        let prefix = "\(feature.rawValue)."
        let names = Set(entries.keys).union(conflicts).filter { $0.hasPrefix(prefix) }
        if names.map(giveUp).contains(true) { retryRefused() }
    }

    private func take(_ shortcut: ToolShortcut, for name: String, _ action: @escaping @MainActor () -> Void) {
        let isFree = !entries.values.contains { $0.shortcut == shortcut }
        let number = nextNumber
        let reference = isFree && recording == nil ? register(shortcut, number) : nil
        guard isFree, reference != nil || recording != nil else {
            refused.append(Refusal(name: name, shortcut: shortcut, action: action))
            return
        }
        nextNumber += 1
        entries[name] = Entry(shortcut: shortcut, number: number, reference: reference, action: action)
    }

    /// Whether there was a shortcut to give up.
    private func giveUp(_ name: String) -> Bool {
        if conflicts.contains(name) { refused.removeAll { $0.name == name } }
        guard let entry = entries.removeValue(forKey: name) else { return false }
        entry.reference.map(unregister)
        return true
    }

    private func retryRefused() {
        guard !refused.isEmpty else { return }
        let waiting = refused
        refused = []
        for refusal in waiting { take(refusal.shortcut, for: refusal.name, refusal.action) }
    }

    private func register(_ shortcut: ToolShortcut, _ number: UInt32) -> EventHotKeyRef? {
        if let registrar { registrar.register(shortcut, number) } else { registerWithCarbon(shortcut, number) }
    }

    private func unregister(_ reference: EventHotKeyRef) {
        if let registrar { registrar.unregister(reference) } else { UnregisterEventHotKey(reference) }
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

    // MARK: Recording

    /// Records the next combination for a settings row, instead of any row
    /// that was recording. Ends by itself when the window or the app stops
    /// being the one in front. `anyKey`: for keys that won't be a global
    /// shortcut, so whichever comes first will do, Esc included.
    func record(_ name: String, anyKey: Bool = false, onRecord: @escaping (ToolShortcut) -> Void) {
        stopRecording()
        for (name, entry) in entries {
            entry.reference.map(unregister)
            entries[name]?.reference = nil
        }
        recording = name
        takesAnyKey = anyKey
        self.onRecord = onRecord
        // Another app's shortcut would run there and never get here.
        endRest = registrar.map { $0.rest() } ?? Self.restEveryShortcut()
        observers = [NSWindow.didResignKeyNotification, NSApplication.didResignActiveNotification].map {
            NotificationCenter.default.addObserver(forName: $0, object: nil, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.stopRecording() }
            }
        }
        guard registrar == nil else { return }
        // Local only: keys pressed while Settings is in front.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.recordKey(ToolShortcut(keyCode: event.keyCode, modifiers: event.modifierFlags))
            return nil
        }
    }

    /// `name`: only if that's the row recording.
    func stopRecording(_ name: String? = nil) {
        guard let recording, name == nil || name == recording else { return }
        self.recording = nil
        refusedForSystem = nil
        onRecord = nil
        endRest?()
        endRest = nil
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        var hasLost = false
        for (name, entry) in entries.sorted(by: { $0.value.number < $1.value.number }) {
            if let reference = register(entry.shortcut, entry.number) {
                entries[name]?.reference = reference
            } else {
                entries[name] = nil
                refused.append(Refusal(name: name, shortcut: entry.shortcut, action: entry.action))
                hasLost = true
            }
        }
        if hasLost { onLoss?() }
    }

    func recordKey(_ shortcut: ToolShortcut) {
        guard let onRecord else { return }
        if takesAnyKey {
            stopRecording()
            onRecord(shortcut)
        } else if Int(shortcut.keyCode) == kVK_Escape, shortcut.modifiers == 0 {
            stopRecording()
        } else if !shortcut.isUsable {
            NSSound.beep()
        } else if registrar.map({ $0.isSystems(shortcut) }) ?? SystemShortcutList.current().contains(shortcut) {
            refusedForSystem = shortcut
        } else {
            stopRecording()
            onRecord(shortcut)
        }
    }

    /// macOS allows it only to apps with Accessibility, and only while they
    /// are in front; for others this does nothing.
    private static func restEveryShortcut() -> () -> Void {
        let token = PushSymbolicHotKeyMode(OptionBits(kHIHotKeyModeAllDisabled))
        return { PopSymbolicHotKeyMode(token) }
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

/// The shortcuts macOS has for itself (Settings › Keyboard) and that are on.
/// It accepts another app asking for one, but never tells that app.
struct SystemShortcutList {
    private var taken: Set<[Int]> = []

    init(_ list: [[String: Any]]) {
        let plain = cmdKey | shiftKey | optionKey | controlKey
        for one in list where (one[kHISymbolicHotKeyEnabled as String] as? NSNumber)?.boolValue == true {
            guard let key = (one[kHISymbolicHotKeyCode as String] as? NSNumber)?.intValue,
                  let modifiers = (one[kHISymbolicHotKeyModifiers as String] as? NSNumber)?.intValue
            else { continue }
            // With 🌐 it's another shortcut, except on the keys that always
            // count as pressed with it.
            guard modifiers & ~plain == 0 || Self.alwaysWithGlobe.contains(key) else { continue }
            taken.insert([key, modifiers & plain])
        }
    }

    static func current() -> SystemShortcutList {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr else { return SystemShortcutList([]) }
        return SystemShortcutList(list?.takeRetainedValue() as? [[String: Any]] ?? [])
    }

    func contains(_ shortcut: ToolShortcut) -> Bool {
        taken.contains([Int(shortcut.keyCode), Int(shortcut.carbonModifiers)])
    }

    private static let alwaysWithGlobe: Set<Int> = ToolShortcut.functionKeys.union([
        kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow, kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown,
        kVK_ForwardDelete, kVK_Help,
    ])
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

    private var center: ToolShortcutCenter { .shared }

    var body: some View {
        let isTaken = center.conflicts.contains(name)
        let isRecording = center.recording == name
        SettingsRow(title, subtitle: note(isRecording: isRecording, isTaken: isTaken) ?? subtitle) {
            HStack(spacing: 6) {
                Button(isRecording ? "Press keys…" : (shortcut?.label ?? "Record…")) {
                    if isRecording { center.stopRecording(name) } else { center.record(name, onRecord: onChange) }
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
        .onDisappear { center.stopRecording(name) }
    }

    private func note(isRecording: Bool, isTaken: Bool) -> String? {
        if isRecording, let refused = center.refusedForSystem { return "macOS uses \(refused.label). Pick another." }
        return isTaken ? "Already used by something else. Pick another." : nil
    }
}
