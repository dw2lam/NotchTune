import AppKit
import ApplicationServices
import os

/// How this macOS names the permission to control other apps, and how the
/// user grants it. Apple changed both twice in macOS 27.
enum ControlPermissionEra: Equatable, Sendable {
    /// macOS 26 and earlier: "Accessibility", one switch per app.
    case accessibility
    /// macOS 27.0–27.2: the same switch under a new name.
    case deviceControl
    /// macOS 27.3 and later: the user allows every app, or chooses which
    /// (each Always, or Ask First for temporary access). The list called
    /// Accessibility is now only for assistive apps Apple has designated.
    case protectionOverride

    static func era(for version: OperatingSystemVersion) -> ControlPermissionEra {
        switch (version.majorVersion, version.minorVersion) {
        case (..<27, _): .accessibility
        case (27, ..<3): .deviceControl
        default: .protectionOverride
        }
    }

    static let current = era(for: ProcessInfo.processInfo.operatingSystemVersion)

    /// The list's name in System Settings › Privacy & Security.
    var permissionName: String {
        switch self {
        case .accessibility: "Accessibility"
        case .deviceControl: "Device Control and Data Access"
        case .protectionOverride: "System & App Protection Override"
        }
    }

    /// Whether the user can allow some apps and not others.
    var grantsPerApp: Bool { self == .protectionOverride }
}

/// What macOS lets NotchTune control right now.
enum ControlAccess: Equatable, Sendable {
    /// Every app.
    case all
    /// Only the apps the user chose (macOS 27.3 and later). Requests to
    /// any other app fail with `kAXErrorAPIDisabled`.
    case chosenApps
    case none

    /// Reads it without ever prompting.
    static func current(era: ControlPermissionEra = .current) -> ControlAccess {
        guard AXIsProcessTrusted() else { return .none }
        guard era.grantsPerApp, let all = isTrusted(for: [allApplications].compactMap { $0 }, prompt: false) else {
            return .all
        }
        return all ? .all : .chosenApps
    }

    /// Whether NotchTune may control each of these apps; nil where macOS has
    /// no per-app grants. Advisory: macOS can change it at any time.
    static func canControl(bundleIdentifiers: [String]) -> Bool? {
        guard !bundleIdentifiers.isEmpty else { return nil }
        return isTrusted(for: bundleIdentifiers as [CFString], prompt: false)
    }

    /// Asks macOS to let NotchTune control other apps, which also lists it
    /// in System Settings. Only ever from a click. Before 27.3 macOS shows
    /// its own dialog; from 27.3 it may show one for temporary access, so
    /// the caller still shows the steps for lasting access.
    static func request(allApps: Bool, bundleIdentifiers: [String] = [], era: ControlPermissionEra = .current) {
        if era.grantsPerApp {
            let targets: [CFString] = allApps ? [allApplications].compactMap { $0 } : bundleIdentifiers as [CFString]
            if !targets.isEmpty, isTrusted(for: targets, prompt: true) != nil { return }
        }
        _ = AXIsProcessTrustedWithOptions([promptKey: true] as CFDictionary)
    }

    /// The terminals and editors a jump may need to control, of those installed.
    @MainActor
    static var installedJumpTargets: [String] {
        jumpTargets.filter { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }
    }

    static let jumpTargets = [
        "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable",
        "net.kovidgoyal.kitty", "com.github.wez.wezterm", "com.microsoft.VSCode",
        "com.todesktop.230313mzl4w4u92", "dev.zed.Zed", "com.apple.systemevents",
    ]

    static let log = Logger(subsystem: "app.notchtune", category: "permissions")

    // MARK: The 27.3 options
    //
    // Looked up at run time, not linked: they exist only from macOS 27.3,
    // and builds made with an older SDK (CI) must still compile.

    nonisolated(unsafe) private static let promptKey = "AXTrustedCheckOptionPrompt" as CFString
    nonisolated(unsafe) private static let targetKey = symbol("kAXTrustedCheckOptionTargetBundleIdentifier")
    nonisolated(unsafe) private static let allApplications = symbol("kAXTrustedCheckTargetAllApplications")

    private static func symbol(_ name: String) -> CFString? {
        // RTLD_DEFAULT
        guard let pointer = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { return nil }
        return pointer.assumingMemoryBound(to: CFString?.self).pointee
    }

    private static func isTrusted(for targets: [CFString], prompt: Bool) -> Bool? {
        guard let targetKey, !targets.isEmpty else { return nil }
        var options: [CFString: Any] = [targetKey: targets.count == 1 ? targets[0] : targets as CFArray]
        if prompt { options[promptKey] = true }
        return AXIsProcessTrustedWithOptions(options as CFDictionary)
    }
}

/// The steps to allow a permission in System Settings on this macOS, in the
/// words System Settings itself uses.
struct PermissionGuide: Equatable, Sendable {
    var steps: [String]
    /// Said under the steps: what macOS will warn about, or a lighter choice.
    var note: String?
    /// For someone who finds it switched on already, from an older version or
    /// an older macOS: the list can say yes while macOS says no.
    var ifListed: String?

    /// How to make macOS act on a permission it only has on record.
    static func allowAgain(era: ControlPermissionEra, appName: String = "NotchTune") -> String {
        era.grantsPerApp ? "Remove \(appName) with −, then add it again." : "Switch \(appName) off and on again."
    }

    static func guide(
        for kind: PermissionKind,
        era: ControlPermissionEra = .current,
        needsAllApps: Bool = true,
        appName: String = "NotchTune"
    ) -> PermissionGuide? {
        let pane = "Open System Settings › Privacy & Security › \(kind.systemName(era: era))."
        let confirm = "Confirm with Touch ID or your password."
        switch kind {
        case .accessibility where era.grantsPerApp:
            return PermissionGuide(
                steps: [
                    pane,
                    "Click +, then pick \(appName) under Recently Requested, or with Choose App…",
                    needsAllApps
                        ? "Choose Override System Protections, read the warnings, then click Allow System & App Protection Override."
                        : "Click Choose Apps, add your terminal apps, and set each one to Always.",
                    confirm,
                ],
                note: needsAllApps
                    ? "macOS warns that this lets an app control your Mac. \(appName) uses it only for the features listed here, and nothing leaves your Mac. For jumping to terminals alone, Choose Apps with your terminals is enough."
                    : "Features that work in every app, such as window snapping, shortcuts and snippets, need Override System Protections instead.",
                ifListed: "Already in the list? " + allowAgain(era: era)
            )
        case .accessibility, .inputMonitoring, .screenRecording, .audioCapture:
            return PermissionGuide(
                steps: [
                    pane,
                    "Turn on \(appName). If it isn't listed, click + and choose it from Applications.",
                    confirm,
                ],
                note: kind == .accessibility ? nil : "If macOS asks, quit and reopen \(appName) so the change takes effect.",
                ifListed: "Already on? " + allowAgain(era: .accessibility)
            )
        case .fullDiskAccess:
            return PermissionGuide(
                steps: [pane, "Turn on \(appName). If it isn't listed, click + and choose it from Applications.", confirm],
                note: era.grantsPerApp
                    ? "macOS offers Choose Folders instead. That works too, for the folders you pick; features say when they can't read something."
                    : nil
            )
        case .microphone, .camera, .automation, .notifications, .calendars, .bluetooth:
            return nil
        }
    }
}
