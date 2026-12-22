// Ported from Vorssaint (Services/QuitProtection/QuitProtectionService.swift, UI/QuitProtection/QuitProtectionHUD.swift),
// GPL-3.0-or-later. Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import SwiftUI

struct QuitPrompt: Equatable, Sendable {
    let key: QuitGuardKey
    let rule: QuitGuardRule
    let appName: String
    let startedAt: Date

    var title: String {
        let action = key == .quit ? "quit \(appName)" : "close the window"
        return switch rule.method {
        case .hold: "Hold \(key.label) to \(action)"
        case .doublePress: "Press \(key.label) again to \(action)"
        case .extraModifier: "Press \(rule.modifier.symbol)\(key.label) to \(action)"
        }
    }

    /// How long it stays up.
    var duration: TimeInterval {
        switch rule.method {
        case .hold: rule.holdTime / 1000
        case .doublePress: rule.pressTime / 1000
        case .extraModifier: 1.4
        }
    }
}

@MainActor
protocol QuitPromptPresenting: AnyObject {
    func show(_ prompt: QuitPrompt)
    func hide()
}

/// Asks for a hold, a second press or an extra modifier before ⌘Q (and ⌘W)
/// reaches the app.
@MainActor
final class QuitProtectionModule: ToolModule {
    let id = ToolFeatureID.quitProtection
    private let hub: WindowHub
    private let presenter: any QuitPromptPresenting
    let options: OptionBox<QuitProtectionOptions>
    private let shared = Locked(Shared())
    private var token: NSObjectProtocol?
    private var hideTask: Task<Void, Never>?

    private struct Shared: Sendable {
        var machine = QuitGuardMachine()
        var options = QuitProtectionOptions()
        var front: RunningApp?
    }

    init(context: ToolContext, hub: WindowHub, presenter: (any QuitPromptPresenting)? = nil) {
        self.hub = hub
        self.presenter = presenter ?? QuitPromptPanel()
        options = OptionBox(.quitProtection) { context.defaults }
        options.onChange = { [weak self] options in
            self?.shared.withLock { $0.options = options }
            self?.updateTap()
        }
    }

    func start() {
        guard token == nil else { return }
        options.load()
        shared.withLock {
            $0 = Shared(options: options.value, front: hub.system.frontApp())
        }
        token = hub.system.workspace.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.frontChanged() }
        }
        updateTap()
    }

    func stop() {
        hub.taps.remove(.quitProtection)
        if let token { hub.system.workspace.removeObserver(token) }
        token = nil
        hidePrompt()
        shared.withLock { $0 = Shared() }
    }

    private func frontChanged() {
        let front = hub.system.frontApp()
        shared.withLock { $0.front = front }
    }

    private func updateTap() {
        guard token != nil, options.value.quit.isOn || options.value.close.isOn else {
            hub.taps.remove(.quitProtection)
            return
        }
        let shared = shared, system = hub.system
        hub.taps.add(.quitProtection, to: .keys, events: [.keyDown, .keyUp, .flagsChanged], onLost: { [weak self] in
            // Nobody would see the key let go: a hold must not run out.
            shared.withLock { $0.machine = QuitGuardMachine() }
            self?.hidePrompt()
        }) { [weak self] type, event in
            guard let input = Self.input(type, event) else { return event }
            let (result, app) = shared.withLock { state in
                (state.machine.handle(input, at: ProcessInfo.processInfo.systemUptime) { key in
                    guard let front = state.front, front.pid != system.ownPID, state.options.protects(front.bundleID)
                    else { return nil }
                    return state.options.rule(for: key)
                }, state.front)
            }
            if result.effect != .none { Task { @MainActor in self?.perform(result.effect, app: app) } }
            return result.swallow ? nil : event
        }
    }

    private nonisolated static func input(_ type: CGEventType, _ event: CGEvent) -> QuitGuardMachine.Input? {
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        switch type {
        case .keyDown:
            // Reading the character is only worth it with ⌘ down.
            let key = event.flags.contains(.maskCommand)
                ? QuitGuardKey(keyCode: keyCode, characters: event.typedText) : nil
            return .down(
                key: key, keyCode: keyCode, flags: event.flags,
                isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            )
        case .keyUp: return .up(keyCode: keyCode)
        case .flagsChanged: return .flags(event.flags)
        default: return nil
        }
    }

    private func perform(_ effect: QuitGuardMachine.Effect, app: RunningApp?) {
        switch effect {
        case .none: break
        case .hide: hidePrompt()
        case .send(let key):
            hidePrompt()
            // Only to the app it was asked about.
            guard let app, hub.system.frontApp()?.pid == app.pid else { return }
            send(key)
        case .ask(let key, let rule, let ticket):
            guard let app else { return }
            let prompt = QuitPrompt(key: key, rule: rule, appName: app.name, startedAt: Date())
            if options.value.showsPrompt { presenter.show(prompt) }
            hideTask?.cancel()
            hideTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(prompt.duration))
                guard !Task.isCancelled, let self else { return }
                guard rule.method == .hold else { return self.hidePrompt() }
                let result = self.shared.withLock {
                    $0.machine.handle(.holdElapsed(ticket: ticket), at: 0) { _ in nil }
                }
                self.perform(result.effect, app: app)
            }
        }
    }

    /// The real key, so the app does exactly what it always does with it.
    private func send(_ key: QuitGuardKey) {
        let keyCode = Self.keyCode(for: key)
        for isDown in [true, false] {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: isDown) else { continue }
            event.flags = .maskCommand
            hub.system.post(event)
        }
    }

    /// The key that types the letter on this layout.
    private static func keyCode(for key: QuitGuardKey) -> CGKeyCode {
        let usual = CGKeyCode(key == .quit ? 12 : 13)
        if ToolShortcut.keyName(usual).lowercased() == key.letter { return usual }
        return (0..<50).first { ToolShortcut.keyName(UInt16($0)).lowercased() == key.letter }.map { CGKeyCode($0) } ?? usual
    }

    private func hidePrompt() {
        hideTask?.cancel()
        hideTask = nil
        presenter.hide()
    }

    var settingsView: AnyView? {
        options.load()
        return AnyView(QuitProtectionSettings(options: options))
    }
}

extension CGEvent {
    /// What this key types on the current layout.
    var typedText: String {
        var length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &length, unicodeString: &characters)
        return String(utf16CodeUnits: characters, count: min(length, 4))
    }
}

// MARK: - Prompt

@MainActor
final class QuitPromptPanel: QuitPromptPresenting {
    private var panel: WindowPanel?

    func show(_ prompt: QuitPrompt) {
        let panel = panel ?? WindowPanel(ignoresMouse: true)
        self.panel = panel
        let size = panel.setView(QuitPromptView(prompt: prompt))
        let screen = NSScreen.main ?? NSScreen.screens.first
        guard let area = screen?.visibleFrame else { return }
        panel.setFrame(
            CGRect(x: (area.midX - size.width / 2).rounded(), y: area.minY + 64, width: size.width, height: size.height),
            display: true
        )
        panel.orderFrontRegardless()
        NSAccessibility.post(element: panel, notification: .announcementRequested, userInfo: [
            .announcement: prompt.title, .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }

    func hide() {
        panel?.orderOut(nil)
        panel?.contentView = nil
    }
}

struct QuitPromptView: View {
    let prompt: QuitPrompt
    /// Fixes the progress, for still renders.
    var progress: Double?
    @State private var elapsed: Double?

    var body: some View {
        Text(prompt.title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(V6Palette.paper)
            .lineLimit(1)
            .fixedSize()
            .frame(minWidth: 180)
            .padding(.bottom, prompt.rule.method == .extraModifier ? 0 : 12)
            // As an overlay, so the bar is as wide as the text.
            .overlay(alignment: .bottom) {
                if prompt.rule.method != .extraModifier {
                    bar(progress ?? elapsed ?? 0)
                        // One animation to the end, not a redraw per frame.
                        .onAppear {
                            let passed = Date.now.timeIntervalSince(prompt.startedAt)
                            elapsed = min(max(passed / prompt.duration, 0), 1)
                            withAnimation(.linear(duration: max(prompt.duration - passed, 0))) { elapsed = 1 }
                        }
                }
            }
        .padding(.horizontal, 20)
        .padding(.vertical, 13)
        .background(WindowPanelSurface(radius: 16))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(prompt.title)
    }

    /// Fills for a hold; empties for a second press, whose time runs out.
    private func bar(_ elapsed: Double) -> some View {
        let clamped = min(max(elapsed, 0), 1)
        let amount = prompt.rule.method == .hold ? clamped : 1 - clamped
        return Capsule()
            .fill(V6Palette.paper.opacity(0.16))
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(V6Palette.paper.opacity(0.9))
                    .scaleEffect(x: amount, anchor: .leading)
            }
            .frame(height: 3)
            .clipShape(Capsule())
    }
}

// MARK: - Settings

struct QuitProtectionSettings: View {
    @Bindable var options: OptionBox<QuitProtectionOptions>

    var body: some View {
        QuitGuardRuleRows(title: "Protect ⌘Q", rule: $options.value.quit)
        SettingsRowDivider()
        QuitGuardRuleRows(title: "Protect ⌘W", rule: $options.value.close)
        SettingsRowDivider()
        SettingsPickerRow("Applies to", selection: $options.value.scope, segments: [
            SettingsSegment(.all, "Every app"), SettingsSegment(.only, "Only these apps"),
            SettingsSegment(.except, "Every app except these"),
        ])
        if options.value.scope != .all {
            WindowAppListRow(
                title: "Apps",
                subtitle: options.value.scope == .only ? "Protected apps." : "The shortcuts work as usual in these.",
                apps: $options.value.apps
            )
        }
        SettingsRowDivider()
        SettingsToggleRow("Show a prompt", subtitle: "What to do next, near the bottom of the screen.", isOn: $options.value.showsPrompt)
    }
}

private struct QuitGuardRuleRows: View {
    let title: String
    @Binding var rule: QuitGuardRule

    var body: some View {
        SettingsToggleRow(title, isOn: $rule.isOn)
        if rule.isOn {
            SettingsPickerRow("Needs", selection: $rule.method, style: .segmented, segments: [
                SettingsSegment(.hold, "Hold"), SettingsSegment(.doublePress, "Double press"),
                SettingsSegment(.extraModifier, "Extra key"),
            ])
            switch rule.method {
            case .hold:
                WindowSliderRow(
                    title: "Hold for", value: $rule.holdTime, range: QuitProtectionOptions.holdTimes,
                    label: WindowSliderRow.seconds
                )
            case .doublePress:
                WindowSliderRow(
                    title: "Press again within", value: $rule.pressTime, range: QuitProtectionOptions.pressTimes,
                    label: WindowSliderRow.seconds
                )
            case .extraModifier:
                SettingsPickerRow("Extra key", selection: $rule.modifier, style: .segmented, segments: [
                    SettingsSegment(.shift, "⇧ Shift"), SettingsSegment(.option, "⌥ Option"),
                ])
            }
        }
    }
}
