import Foundation

/// Names and numbers the app and its helper agree on.
public enum FanHelperConstants {
    /// Bump whenever the helper's behaviour or protocol changes: the app
    /// asks the installed helper for its version and offers to update it
    /// when it's older (or different).
    public static let version = 2

    /// The helper's file name inside the app (`Contents/Library/LaunchServices/`).
    public static let executableName = "NotchTuneFanHelper"

    /// Back to automatic when the app hasn't been heard from for this long
    /// while a fan is manual. The app speaks every 2 s while in control.
    public static let watchdogInterval: TimeInterval = 15

    /// Time that only runs forward, sleep included. By the date, setting the
    /// Mac's clock back would hold the watchdog off for as long.
    public static func steadyNow() -> Date {
        Date(timeIntervalSinceReferenceDate: Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9)
    }

    /// The launchd label and mach service of the helper that serves the app
    /// with `bundleID`, so the dev and release apps each have their own.
    public static func label(forAppBundleID bundleID: String) -> String {
        "\(bundleID).FanHelper"
    }

    /// Reverse-DNS characters only, so an identifier can go into a
    /// code-signing requirement, a launchd plist and a shell command
    /// without quoting tricks.
    public static func isValidIdentifier(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 200, !value.hasPrefix("."), !value.hasPrefix("-") else { return false }
        return value.unicodeScalars.allSatisfy {
            ($0.value >= 0x30 && $0.value <= 0x39)
                || ($0.value >= 0x41 && $0.value <= 0x5A)
                || ($0.value >= 0x61 && $0.value <= 0x7A)
                || $0 == "." || $0 == "-" || $0 == "_"
        }
    }
}

/// The helper's whole API, deliberately narrow: read the fans, switch one
/// between automatic and manual, set one's speed (clamped by the helper to
/// the fan's own range), or put everything back. No raw SMC access.
///
/// Every call from the client holding manual control feeds the watchdog;
/// the app reads the fans every 2 s while in control, which doubles as its
/// heartbeat. Replies carry a JSON-encoded `FanHelperResponse`.
@objc(NotchTuneFanHelperProtocol)
public protocol FanHelperXPCProtocol {
    func helperVersion(withReply reply: @escaping @Sendable (Int) -> Void)
    func readFans(withReply reply: @escaping @Sendable (Data) -> Void)
    func setFanMode(_ fan: Int, manual: Bool, withReply reply: @escaping @Sendable (Data) -> Void)
    func setFanTarget(_ fan: Int, rpm: Double, withReply reply: @escaping @Sendable (Data) -> Void)
    func resetAllFans(withReply reply: @escaping @Sendable (Data) -> Void)
}

public extension NSXPCInterface {
    static func fanHelper() -> NSXPCInterface {
        NSXPCInterface(with: FanHelperXPCProtocol.self)
    }
}

/// One reply: the fans as read after the command, and what went wrong.
public struct FanHelperResponse: Codable, Sendable, Equatable {
    public var snapshot: FanSnapshot?
    public var error: String?
    /// The command failed because the helper isn't root.
    public var notPrivileged: Bool

    public init(snapshot: FanSnapshot?, error: String? = nil, notPrivileged: Bool = false) {
        self.snapshot = snapshot
        self.error = error
        self.notPrivileged = notPrivileged
    }

    public func encoded() -> Data {
        (try? JSONEncoder().encode(self)) ?? Data()
    }

    public static func decode(_ data: Data) -> FanHelperResponse {
        (try? JSONDecoder().decode(FanHelperResponse.self, from: data))
            ?? FanHelperResponse(snapshot: nil, error: "Unreadable reply from the fan helper")
    }
}
