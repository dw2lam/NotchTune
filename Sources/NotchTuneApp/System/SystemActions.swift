import AppKit

/// What the System tab puts on the clipboard.
enum SystemCopyFormat {
    /// One "Label: value" line per field that has a value, for "Copy All".
    static func summary(_ fields: [(label: String, value: String?)]) -> String {
        fields.compactMap { field in
            guard let value = field.value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
                return nil
            }
            return "\(field.label): \(value)"
        }
        .joined(separator: "\n")
    }

    /// Every DNS server (the grid shows two), comma separated; nil if none.
    static func dnsServers(_ servers: [String]) -> String? {
        servers.isEmpty ? nil : servers.joined(separator: ", ")
    }

    /// "Wi-Fi (en0)": the kind as shown, plus the BSD name for scripts.
    static func interface(kind: String, name: String?) -> String? {
        name.map { "\(kind) (\($0))" }
    }
}

/// Opening the full tools behind each section, and the actions on volumes.
@MainActor
enum SystemActions {
    enum Tool {
        case activityMonitor
        case diskUtility
        case storageSettings
        case networkSettings
        case batterySettings
    }

    static func open(_ tool: Tool) {
        switch tool {
        case .activityMonitor:
            openApp(bundleIdentifier: "com.apple.ActivityMonitor")
        case .diskUtility:
            openApp(bundleIdentifier: "com.apple.DiskUtility")
        case .storageSettings:
            openSettings("com.apple.settings.Storage")
        case .networkSettings:
            openSettings("com.apple.Network-Settings.extension")
        case .batterySettings:
            openSettings("com.apple.Battery-Settings.extension")
        }
    }

    private static func openApp(bundleIdentifier: String) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    private static func openSettings(_ pane: String) {
        guard let url = URL(string: "x-apple.systempreferences:\(pane)") else { return }
        NSWorkspace.shared.open(url)
    }

    static func copy(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    /// Opens the volume in a Finder window.
    static func reveal(_ volume: VolumeReading) {
        NSWorkspace.shared.open(URL(fileURLWithPath: volume.path, isDirectory: true))
    }

    /// Unmounts and ejects off the main thread (a busy disk can take a few
    /// seconds to refuse). Throws when macOS won't let it go.
    static func eject(_ volume: VolumeReading) async throws {
        let url = URL(fileURLWithPath: volume.path, isDirectory: true)
        try await Task.detached(priority: .userInitiated) {
            try NSWorkspace.shared.unmountAndEjectDevice(at: url)
        }.value
    }
}

extension VolumeReading {
    /// Whether to offer Eject: only a mounted, non-startup volume under
    /// /Volumes that is external or ejectable media (disk images, SD cards,
    /// USB drives). Internal fixed volumes and the system are never offered.
    var canEject: Bool {
        guard !isStartupDisk, path != "/", path.hasPrefix("/Volumes/") else { return false }
        return isEjectable || !isInternal
    }
}
