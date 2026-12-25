// Ported from Vorssaint (Sources/Vorssaint/Services/QuickTools/QuickTogglesSupport.swift, QuickTogglesService.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit

enum QuickToggle: String, CaseIterable, Identifiable, Sendable {
    case darkMode, desktopIcons, hiddenFiles, ejectDisks, emptyTrash, lockScreen, screenOff, screenSaver

    var id: String { rawValue }

    var title: String {
        switch self {
        case .darkMode: "Dark Mode"
        case .desktopIcons: "Desktop Icons"
        case .hiddenFiles: "Hidden Files"
        case .ejectDisks: "Eject Disks"
        case .emptyTrash: "Empty Trash"
        case .lockScreen: "Lock Screen"
        case .screenOff: "Screen Off"
        case .screenSaver: "Screen Saver"
        }
    }

    /// Under a small round button.
    var shortTitle: String {
        switch self {
        case .darkMode: "Dark Mode"
        case .desktopIcons: "Desktop"
        case .hiddenFiles: "Hidden Files"
        case .ejectDisks: "Eject"
        case .emptyTrash: "Trash"
        case .lockScreen: "Lock"
        case .screenOff: "Screen Off"
        case .screenSaver: "Screen Saver"
        }
    }

    var symbol: String {
        switch self {
        case .darkMode: "circle.lefthalf.filled"
        case .desktopIcons: "menubar.dock.rectangle"
        case .hiddenFiles: "eye"
        case .ejectDisks: "eject.fill"
        case .emptyTrash: "trash.fill"
        case .lockScreen: "lock.fill"
        case .screenOff: "moon.zzz.fill"
        case .screenSaver: "sparkles.tv"
        }
    }

    /// Nothing is left to see in the notch.
    var takesScreen: Bool { [.lockScreen, .screenOff, .screenSaver].contains(self) }

    /// Settings' line about it, where the name isn't enough.
    var detail: String? {
        switch self {
        case .desktopIcons: "Show or hide them. Finder restarts."
        case .hiddenFiles: "Show or hide them in Finder, which restarts."
        case .ejectDisks: "Every external disk and card at once."
        case .emptyTrash: "Asks first."
        case .screenOff: "Turns the display off; your Mac stays on."
        default: nil
        }
    }
}

/// How an action went.
enum QuickToggleOutcome: Equatable, Sendable {
    case done
    /// macOS needs the user's permission to control this app.
    case needsPermission(app: String)
    /// One line to show.
    case failed(String)
}

struct QuickVolume: Equatable, Identifiable, Sendable {
    /// The disk's own identifier, or its name if it has none.
    let id: String
    let name: String
    let url: URL
}

/// A disk "Eject Disks" leaves alone.
struct KeptVolume: Codable, Equatable, Identifiable {
    var id: String
    var name: String
}

enum QuickTogglesMath {
    static let finderDomain = "com.apple.finder"
    static let showAllFilesKey = "AppleShowAllFiles"
    static let createDesktopKey = "CreateDesktop"

    /// Finder's settings come as real booleans, numbers, or old "YES"/"1"
    /// strings; anything else means the default.
    static func flag(_ value: Any?, default fallback: Bool) -> Bool {
        switch value {
        case let flag as Bool: return flag
        case let number as NSNumber: return number.boolValue
        case let string as String:
            switch string.lowercased() {
            case "yes", "true", "1": return true
            case "no", "false", "0": return false
            default: return fallback
            }
        default: return fallback
        }
    }

    /// Whether "Eject Disks" offers a volume. The bus tells whether a drive
    /// is external; removable and ejectable describe media that leaves the
    /// drive, like a card. Most desk drives answer no to both, so the bus
    /// decides, and media from an internal reader still counts. Network
    /// shares, the startup volume and internal drives never do.
    static func shouldOfferEject(
        isInternal: Bool, isRemovable: Bool, isEjectable: Bool, isLocal: Bool, isRootFileSystem: Bool
    ) -> Bool {
        isLocal && !isRootFileSystem && (!isInternal || isRemovable || isEjectable)
    }

    /// The saved order, with toggles it doesn't know (new in an update) at
    /// the end and anything repeated or unknown dropped.
    static func order(_ saved: [String]?) -> [QuickToggle] {
        var seen = Set<QuickToggle>()
        let known = (saved ?? []).compactMap(QuickToggle.init(rawValue:)).filter { seen.insert($0).inserted }
        return known + QuickToggle.allCases.filter { !seen.contains($0) }
    }

    /// Reads osascript's exit: consent refused (-1743) or its prompt
    /// dismissed (-1744) is a missing permission, not a failure.
    static func outcome(status: Int32, error: String, app: String, failure: String) -> QuickToggleOutcome {
        // -128: Finder asked too, and the user said no there.
        if status == 0 || error.contains("(-128)") { return .done }
        if error.contains("-1743") || error.contains("-1744") { return .needsPermission(app: app) }
        return .failed(failure)
    }

    static func ejectFailure(_ names: [String]) -> QuickToggleOutcome {
        names.isEmpty ? .done : .failed("\(names.formatted(.list(type: .and))) is in use, so it wasn't ejected.")
    }
}

/// What the toggles do to the Mac, replaceable in tests.
@MainActor
struct QuickTogglesSystem {
    var isDark: () -> Bool
    var finderFlag: (_ key: String, _ fallback: Bool) -> Bool
    var volumes: () async -> [QuickVolume]
    var setDark: (Bool) async -> QuickToggleOutcome
    var setFinderFlag: (_ key: String, _ value: Bool) async -> QuickToggleOutcome
    var eject: ([QuickVolume]) async -> QuickToggleOutcome
    var emptyTrash: () async -> QuickToggleOutcome
    var lockScreen: () -> Void
    var screenOff: () async -> QuickToggleOutcome
    var screenSaver: () -> Void
    /// Calls back when the appearance or the mounted disks change.
    var observe: (@escaping @MainActor () -> Void) -> EverydayCancel

    static let live = QuickTogglesSystem(
        isDark: {
            CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
            let style = CFPreferencesCopyAppValue("AppleInterfaceStyle" as CFString, kCFPreferencesAnyApplication)
            return (style as? String)?.lowercased() == "dark"
        },
        finderFlag: { key, fallback in
            let domain = QuickTogglesMath.finderDomain as CFString
            CFPreferencesAppSynchronize(domain)
            return QuickTogglesMath.flag(CFPreferencesCopyAppValue(key as CFString, domain), default: fallback)
        },
        volumes: { await Task.detached(priority: .userInitiated) { ejectable() }.value },
        setDark: { dark in
            await script(
                "tell application \"System Events\" to tell appearance preferences to set dark mode to \(dark)",
                app: "System Events", failure: "macOS didn't change the appearance."
            )
        },
        setFinderFlag: { key, value in
            let domain = QuickTogglesMath.finderDomain as CFString
            let previous = CFPreferencesCopyAppValue(key as CFString, domain)
            CFPreferencesSetAppValue(key as CFString, value as CFBoolean, domain)
            CFPreferencesAppSynchronize(domain)
            if await FinderRestart.run() { return .done }
            CFPreferencesSetAppValue(key as CFString, previous, domain)
            CFPreferencesAppSynchronize(domain)
            return .failed("Finder is busy. Try again when it's done.")
        },
        eject: { volumes in
            await Task.detached(priority: .userInitiated) {
                var stuck: [String] = []
                for volume in volumes {
                    do {
                        try NSWorkspace.shared.unmountAndEjectDevice(at: volume.url)
                    } catch {
                        // A drive with several volumes leaves whole on the
                        // first, so the others fail having already gone. Only
                        // one that is still mounted really failed.
                        if isMounted(volume.url) { stuck.append(volume.name) }
                    }
                }
                return QuickTogglesMath.ejectFailure(stuck)
            }.value
        },
        emptyTrash: {
            await script(
                emptyTrashSource,
                app: "Finder", failure: "Finder couldn't empty the Trash.", timeout: 610
            )
        },
        lockScreen: {
            // The call behind Control-Command-Q. Without it the screen saver
            // locks too, once the password is due.
            if let lock = immediateLock { _ = lock() } else { openScreenSaver() }
        },
        screenOff: {
            await Task.detached(priority: .userInitiated) {
                let output = try? TimedProcess.run("/usr/bin/pmset", arguments: ["displaysleepnow"], timeout: 10)
                return output?.status == 0 ? .done : .failed("macOS didn't turn the display off.")
            }.value
        },
        screenSaver: { openScreenSaver() },
        observe: { changed in
            let distributed = DistributedNotificationCenter.default()
            let theme = distributed.addObserver(
                forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main
            ) { _ in MainActor.assumeIsolated(changed) }
            let workspace = NSWorkspace.shared.notificationCenter
            let disks = [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification].map {
                workspace.addObserver(forName: $0, object: nil, queue: .main) { _ in MainActor.assumeIsolated(changed) }
            }
            return {
                distributed.removeObserver(theme)
                disks.forEach(workspace.removeObserver)
            }
        }
    )

    /// Emptying an empty Trash is an error to some versions of Finder.
    nonisolated static let emptyTrashSource = """
    with timeout of 600 seconds
        tell application "Finder"
            if (count of items of trash) > 0 then empty trash
        end tell
    end timeout
    """

    private static func openScreenSaver() {
        NSWorkspace.shared.openApplication(
            at: URL(fileURLWithPath: "/System/Library/CoreServices/ScreenSaverEngine.app"),
            configuration: NSWorkspace.OpenConfiguration()
        )
    }

    private static let immediateLock: (@convention(c) () -> Int32)? = {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/login.framework/login", RTLD_LAZY),
              let symbol = dlsym(handle, "SACLockScreenImmediate") else { return nil }
        return unsafeBitCast(symbol, to: (@convention(c) () -> Int32).self)
    }()

    /// Runs apart from the app, so waiting on macOS's permission prompt or a
    /// long delete never holds the notch up.
    private nonisolated static func script(
        _ source: String, app: String, failure: String, timeout: TimeInterval = 120
    ) async -> QuickToggleOutcome {
        await Task.detached(priority: .userInitiated) {
            guard let output = try? TimedProcess.run("/usr/bin/osascript", arguments: ["-e", source], timeout: timeout)
            else { return .failed(failure) }
            return QuickTogglesMath.outcome(
                status: output.status, error: String(decoding: output.standardError, as: UTF8.self),
                app: app, failure: failure
            )
        }.value
    }

    private nonisolated static func ejectable() -> [QuickVolume] {
        let keys: Set<URLResourceKey> = [
            .volumeIsInternalKey, .volumeIsRemovableKey, .volumeIsEjectableKey, .volumeIsLocalKey,
            .volumeIsRootFileSystemKey, .volumeNameKey, .volumeLocalizedNameKey, .volumeUUIDStringKey,
        ]
        let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: Array(keys), options: [.skipHiddenVolumes]
        ) ?? []
        return urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: keys),
                  QuickTogglesMath.shouldOfferEject(
                      // A mounted image states no bus at all; only a stated
                      // internal one counts. One that won't say it's local
                      // is left alone.
                      isInternal: values.volumeIsInternal ?? false,
                      isRemovable: values.volumeIsRemovable ?? false,
                      isEjectable: values.volumeIsEjectable ?? false,
                      isLocal: values.volumeIsLocal ?? false,
                      isRootFileSystem: values.volumeIsRootFileSystem ?? (url.path == "/")
                  ) else { return nil }
            let name = values.volumeLocalizedName ?? values.volumeName ?? url.lastPathComponent
            return QuickVolume(id: values.volumeUUIDString ?? name, name: name, url: url)
        }
    }

    private nonisolated static func isMounted(_ url: URL) -> Bool {
        guard let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [])
        else { return true }
        return urls.contains { $0.path == url.path }
    }
}

/// Finder reads these settings only as it opens, so it has to restart. It is
/// asked to quit rather than killed: one that is copying files gets to say no.
@MainActor
enum FinderRestart {
    static func run() async -> Bool {
        guard let finder = finder else { return open() }
        guard finder.terminate() else {
            return await Task.detached {
                (try? TimedProcess.run("/usr/bin/killall", arguments: ["Finder"], timeout: 10))?.status == 0
            }.value
        }
        if await quits(finder, within: 5) { return open() }
        // Busy, perhaps asking the user. If they let it quit after all,
        // nothing but this brings it back.
        Task {
            if await quits(finder, within: 300) { _ = open() }
        }
        return false
    }

    private static var finder: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: QuickTogglesMath.finderDomain).first
    }

    private static func quits(_ app: NSRunningApplication, within seconds: Int) async -> Bool {
        for _ in 0..<(seconds * 10) {
            if app.isTerminated { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return app.isTerminated
    }

    private static func open() -> Bool {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        NSWorkspace.shared.openApplication(
            at: URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"), configuration: configuration
        )
        return true
    }
}
