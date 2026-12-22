// Ported from Vorssaint (Sources/Vorssaint/Services/SessionActivity.swift,
// EventTapHealth.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import Carbon.HIToolbox

/// What goes on around the input features. Watched only while one is on.
@MainActor
protocol InputEnvironment: AnyObject {
    /// This user is at the screen, and it isn't locked.
    var isSessionActive: Bool { get }
    var frontApp: InputApp? { get }
    var runningApps: [InputApp] { get }
    func watch(_ onChange: @escaping @MainActor (InputEnvironmentChange) -> Void)
    func unwatch()
}

enum InputEnvironmentChange: CaseIterable, Sendable {
    /// Locked, unlocked, or another user switched in or out.
    case session
    case sleep, wake
    case frontApp, runningApps
    /// NotchTune came to the front, or permissions changed.
    case trust
    case displays
    case keyboardLayout
}

@MainActor
final class SystemInputEnvironment: InputEnvironment {
    private var observers: [(center: NotificationCenter, token: any NSObjectProtocol)] = []
    private var appsObserver: NSKeyValueObservation?

    var isSessionActive: Bool {
        // No session at all is a remote login: nothing here to act on.
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return session["kCGSSessionOnConsoleKey"] as? Bool == true && session["CGSSessionScreenIsLocked"] as? Bool != true
    }

    var frontApp: InputApp? { NSWorkspace.shared.frontmostApplication.map(InputApp.init) }
    var runningApps: [InputApp] { NSWorkspace.shared.runningApplications.map(InputApp.init) }

    func watch(_ onChange: @escaping @MainActor (InputEnvironmentChange) -> Void) {
        guard observers.isEmpty else { return }
        func observe(_ center: NotificationCenter, _ name: Notification.Name, _ change: InputEnvironmentChange) {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { onChange(change) }
            }
            observers.append((center, token))
        }
        let workspace = NSWorkspace.shared.notificationCenter
        observe(workspace, NSWorkspace.sessionDidResignActiveNotification, .session)
        observe(workspace, NSWorkspace.sessionDidBecomeActiveNotification, .session)
        observe(workspace, NSWorkspace.willSleepNotification, .sleep)
        observe(workspace, NSWorkspace.didWakeNotification, .wake)
        // A display can sleep and wake on its own, and glides follow its refresh.
        observe(workspace, NSWorkspace.screensDidWakeNotification, .displays)
        observe(workspace, NSWorkspace.didActivateApplicationNotification, .frontApp)
        observe(.default, NSApplication.didBecomeActiveNotification, .trust)
        observe(.default, NSApplication.didChangeScreenParametersNotification, .displays)
        let distributed = DistributedNotificationCenter.default()
        observe(distributed, Notification.Name("com.apple.screenIsLocked"), .session)
        observe(distributed, Notification.Name("com.apple.screenIsUnlocked"), .session)
        observe(distributed, Notification.Name("com.apple.accessibility.api"), .trust)
        observe(distributed, Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), .keyboardLayout)
        // Launch notifications leave out background helpers.
        appsObserver = NSWorkspace.shared.observe(\.runningApplications) { _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { onChange(.runningApps) } }
        }
    }

    func unwatch() {
        for (center, token) in observers { center.removeObserver(token) }
        observers = []
        appsObserver?.invalidate()
        appsObserver = nil
    }
}

/// Moves to the next keyboard input source, as the Input menu would.
@MainActor
enum InputSource {
    static func selectNext() {
        let filter = [
            kTISPropertyInputSourceCategory as String: kTISCategoryKeyboardInputSource as String,
            kTISPropertyInputSourceIsSelectCapable as String: true,
        ] as CFDictionary
        guard let sources = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource],
              let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let next = next(after: id(current), in: sources.map(id)) else { return }
        TISSelectInputSource(sources[next])
    }

    static func next(after current: String?, in sources: [String?]) -> Int? {
        guard sources.count > 1 else { return nil }
        guard let current, let index = sources.firstIndex(of: current) else { return 0 }
        return (index + 1) % sources.count
    }

    private static func id(_ source: TISInputSource) -> String? {
        guard let pointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
        return Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue() as String
    }
}
