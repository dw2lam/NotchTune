// Ported from Vorssaint (Services/SpacesOrder/SpacesOrderHold.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import SwiftUI

/// The Dock's "Automatically rearrange Spaces based on most recent use".
struct SpacesOrderSystem: Sendable {
    /// Nil when the user never set it (macOS then rearranges).
    var read: @Sendable () -> Bool?
    var write: @Sendable (Bool?) -> Void
    /// The Dock reads the setting only when it starts.
    var restartDock: @Sendable () -> Void

    private static var key: CFString { "mru-spaces" as CFString }
    private static var domain: CFString { "com.apple.dock" as CFString }

    static let live = SpacesOrderSystem(
        read: {
            CFPreferencesAppSynchronize(domain)
            return (CFPreferencesCopyAppValue(key, domain) as? NSNumber)?.boolValue
        },
        write: { value in
            CFPreferencesSetAppValue(key, value.map { $0 as CFBoolean }, domain)
            CFPreferencesAppSynchronize(domain)
        },
        restartDock: {
            for dock in NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock") {
                kill(dock.processIdentifier, SIGTERM)
            }
        }
    )
}

/// Keeps Spaces in the order the user put them, by holding one Dock setting
/// at "off" and giving the old value back when the feature is turned off.
///
/// Quitting NotchTune leaves it alone: putting it back means restarting the
/// Dock, which would blink on every quit and again on every launch.
@MainActor
final class SpacesOrderModule: ToolModule {
    let id = ToolFeatureID.spacesOrder
    private unowned let context: ToolContext
    private let system: SpacesOrderSystem

    init(context: ToolContext, system: SpacesOrderSystem = .live) {
        self.context = context
        self.system = system
    }

    /// The value to give back: "on", "off" or "unset". It is saved before
    /// the change, marked `pending` until the change is made, so a crash in
    /// between is told apart from the user undoing it later.
    private var savedKey: String { id.defaultsPrefix + "saved" }
    private var pendingKey: String { id.defaultsPrefix + "pending" }

    private var saved: String? {
        get { context.defaults.string(forKey: savedKey) }
        set { context.defaults.set(newValue, forKey: savedKey) }
    }

    func start() {
        let current = system.read()
        if saved != nil, !context.defaults.bool(forKey: pendingKey) {
            guard current != false else { return }
            // Turned back on in System Settings since: that's the newer wish.
            saved = nil
            context.store.setEnabled(id, false)
            return
        }
        // Already fixed by the user: nothing to change, nothing to give back.
        guard current != false else { return forget() }
        if saved == nil { saved = current == true ? "on" : "unset" }
        context.defaults.set(true, forKey: pendingKey)
        system.write(false)
        context.defaults.removeObject(forKey: pendingKey)
        system.restartDock()
    }

    func stop() {
        guard let saved else { return }
        if system.read() == false {
            system.write(saved == "on" ? true : nil)
            system.restartDock()
        }
        forget()
    }

    func prepareForQuit() {}

    private func forget() {
        saved = nil
        context.defaults.removeObject(forKey: pendingKey)
    }

    var settingsView: AnyView? {
        AnyView(
            Text("The Dock restarts for a moment when you turn this on or off. It stays in effect after you quit NotchTune.")
                .font(SettingsMetrics.rowSubtitleFont)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 6)
        )
    }
}
