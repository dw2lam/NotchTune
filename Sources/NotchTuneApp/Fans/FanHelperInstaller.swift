import AppKit
import Foundation
import NotchTuneFanKit

enum FanHelperInstallError: Error, Equatable, LocalizedError {
    case cancelled
    case notBundled
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .cancelled: "Cancelled"
        case .notBundled: "This build of NotchTune doesn't include the fan helper"
        case .failed(let detail): detail
        }
    }
}

/// Installs, updates and removes the helper. Tests swap in a fake.
@MainActor
protocol FanHelperInstalling: AnyObject {
    /// The app carries a helper to install.
    var isBundled: Bool { get }
    /// A helper is installed (its launchd plist exists).
    var isInstalled: Bool { get }
    func install() async throws
    func uninstall() async throws
}

/// Where the helper lives, for the app with `appBundleID`.
struct FanHelperLocation: Equatable {
    var appBundleID: String

    var label: String { FanHelperConstants.label(forAppBundleID: appBundleID) }
    var installedHelperPath: String { "/Library/PrivilegedHelperTools/\(label)" }
    var launchDaemonPlistPath: String { "/Library/LaunchDaemons/\(label).plist" }
    var supportDirectoryPath: String { "/Library/Application Support/\(label)" }

    /// Inside the app: `Contents/Library/LaunchServices/NotchTuneFanHelper`.
    static func bundledHelperURL(in bundle: Bundle) -> URL {
        bundle.bundleURL
            .appendingPathComponent("Contents/Library/LaunchServices", isDirectory: true)
            .appendingPathComponent(FanHelperConstants.executableName)
    }
}

/// The install and uninstall commands, built as plain strings so they can
/// be checked by tests. They run once, as root, through one administrator
/// prompt (`do shell script … with administrator privileges`): no
/// SMJobBless/SMAppService, which need a Developer ID team that the
/// self-signed release identity doesn't have.
enum FanHelperInstallScript {
    /// The launch daemon: started at boot and restarted after a crash (the
    /// restart puts the fans back to automatic; a refusal to run, say an
    /// unsigned build, exits cleanly and stays down), with
    /// the mach service the app connects to. The client identifier rides
    /// along as an argument from this root-owned file, never from the client.
    static func launchdPlist(location: FanHelperLocation) -> Data {
        let plist: [String: Any] = [
            "Label": location.label,
            "ProgramArguments": [
                location.installedHelperPath,
                "--label", location.label,
                "--client-id", location.appBundleID,
            ],
            "MachServices": [location.label: true],
            "RunAtLoad": true,
            "KeepAlive": ["Crashed": true],
            // Login Items shows NotchTune's name for it, not the label.
            "AssociatedBundleIdentifiers": [location.appBundleID],
        ]
        return (try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)) ?? Data()
    }

    static func install(location: FanHelperLocation, bundledHelperPath: String, stagedPlistPath: String) -> String {
        let label = location.label
        let helper = shellQuote(location.installedHelperPath)
        let plist = shellQuote(location.launchDaemonPlistPath)
        return [
            "set -e",
            // An older helper first goes back to automatic and exits.
            "/bin/launchctl bootout system/\(label) 2>/dev/null || true",
            "/bin/mkdir -p /Library/PrivilegedHelperTools",
            "/usr/bin/install -o root -g wheel -m 755 \(shellQuote(bundledHelperPath)) \(helper)",
            "/usr/bin/xattr -c \(helper) 2>/dev/null || true",
            "/usr/bin/install -o root -g wheel -m 644 \(shellQuote(stagedPlistPath)) \(plist)",
            // launchd can still be tearing the old one down: try a few times.
            "for attempt in 1 2 3 4 5; do /bin/launchctl bootstrap system \(plist) 2>/dev/null && break; sleep 1; done",
            "/bin/launchctl print system/\(label) >/dev/null",
        ].joined(separator: "\n")
    }

    static func uninstall(location: FanHelperLocation) -> String {
        [
            // SIGTERM: the helper puts every fan back to automatic first.
            "/bin/launchctl bootout system/\(location.label) 2>/dev/null || true",
            "/bin/rm -f \(shellQuote(location.launchDaemonPlistPath)) \(shellQuote(location.installedHelperPath))",
            "/bin/rm -rf \(shellQuote(location.supportDirectoryPath))",
        ].joined(separator: "\n")
    }

    /// AppleScript that runs `shell` as root after the system's
    /// administrator prompt.
    static func appleScript(running shell: String, prompt: String) -> String {
        "do shell script \"\(appleScriptQuote(shell))\" with prompt \"\(appleScriptQuote(prompt))\" with administrator privileges"
    }

    /// Single quotes for the shell, any `'` inside closed and reopened.
    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func appleScriptQuote(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }
}

/// Runs an AppleScript that asks for an administrator's password. The
/// prompt can stay up for minutes, so it waits on a thread of its own
/// instead of freezing the notch.
@MainActor
enum AdministratorPrompt {
    struct Failure: Error, Equatable {
        var number: Int?
        var message: String?
        var isCancelled: Bool { number == -128 }
    }

    private static var latest: Task<Failure?, Never>?

    /// One at a time: AppleScript keeps the last error for the whole app, so
    /// a No to one prompt could reach whoever asked with another.
    static func run(_ source: String) async throws(Failure) {
        let earlier = latest
        let turn = Task { () -> Failure? in
            _ = await earlier?.value
            return await execute(source)
        }
        latest = turn
        if let failure = await turn.value { throw failure }
    }

    private static func execute(_ source: String) async -> Failure? {
        // AppleScript sets itself up at its first use, which fails if two
        // threads get there together. This does it here, on the main one.
        NSAppleScript(source: "return")?.compileAndReturnError(nil)
        return await withCheckedContinuation { continuation in
            Thread.detachNewThread {
                continuation.resume(returning: autoreleasepool {
                    guard let script = NSAppleScript(source: source) else { return Failure() }
                    var error: NSDictionary?
                    script.executeAndReturnError(&error)
                    return error.map {
                        Failure(number: $0[NSAppleScript.errorNumber] as? Int, message: $0[NSAppleScript.errorMessage] as? String)
                    }
                })
            }
        }
    }
}

/// The real installer: stages the plist in a temporary folder, then runs
/// the script through NSAppleScript, which shows macOS's own password
/// prompt in NotchTune's name.
@MainActor
final class FanHelperInstaller: FanHelperInstalling {
    let location: FanHelperLocation
    private let bundle: Bundle
    private let prompt: String
    private var isAsking = false

    init(location: FanHelperLocation, bundle: Bundle = .main, prompt: String) {
        self.location = location
        self.bundle = bundle
        self.prompt = prompt
    }

    var bundledHelperURL: URL { FanHelperLocation.bundledHelperURL(in: bundle) }

    var isBundled: Bool {
        FileManager.default.isExecutableFile(atPath: bundledHelperURL.path)
    }

    var isInstalled: Bool {
        FileManager.default.fileExists(atPath: location.launchDaemonPlistPath)
    }

    func install() async throws {
        guard isBundled else { throw FanHelperInstallError.notBundled }
        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("NotchTuneFanHelper-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        let plistURL = staging.appendingPathComponent("\(location.label).plist")
        try FanHelperInstallScript.launchdPlist(location: location).write(to: plistURL)
        let script = FanHelperInstallScript.install(
            location: location,
            bundledHelperPath: bundledHelperURL.path,
            stagedPlistPath: plistURL.path
        )
        try await runAsAdministrator(script)
    }

    func uninstall() async throws {
        try await runAsAdministrator(FanHelperInstallScript.uninstall(location: location))
    }

    private func runAsAdministrator(_ shell: String) async throws {
        // The buttons still work while macOS asks: one prompt at a time.
        guard !isAsking else { throw FanHelperInstallError.cancelled }
        isAsking = true
        defer { isAsking = false }
        do throws(AdministratorPrompt.Failure) {
            try await AdministratorPrompt.run(FanHelperInstallScript.appleScript(running: shell, prompt: prompt))
        } catch {
            throw error.isCancelled ? FanHelperInstallError.cancelled : .failed(error.message ?? "The installer failed")
        }
    }
}
