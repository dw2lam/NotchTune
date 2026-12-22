import AppKit
import SwiftUI

/// Undoes something that was started: an observer, a scheduled call.
typealias EverydayCancel = @MainActor () -> Void

/// One feature's saved options. Anything missing, of the wrong type or out
/// of range reads as the default.
@MainActor
struct EverydayDefaults {
    let defaults: UserDefaults
    let prefix: String

    init(_ defaults: UserDefaults, _ feature: ToolFeatureID) {
        self.defaults = defaults
        prefix = feature.defaultsPrefix
    }

    func bool(_ key: String, _ fallback: Bool) -> Bool {
        defaults.object(forKey: prefix + key) as? Bool ?? fallback
    }

    func int(_ key: String, _ fallback: Int, in range: ClosedRange<Int>) -> Int {
        guard let value = defaults.object(forKey: prefix + key) as? Int, range.contains(value) else { return fallback }
        return value
    }

    func choice<Choice: RawRepresentable>(_ key: String, _ fallback: Choice) -> Choice where Choice.RawValue == String {
        defaults.string(forKey: prefix + key).flatMap { Choice(rawValue: $0) } ?? fallback
    }

    func strings(_ key: String) -> [String]? {
        defaults.stringArray(forKey: prefix + key)
    }

    func value<Value: Decodable>(_ key: String, _ type: Value.Type = Value.self) -> Value? {
        defaults.data(forKey: prefix + key).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    func set(_ key: String, _ value: Any?) {
        defaults.set(value, forKey: prefix + key)
    }

    func encode(_ key: String, _ value: (some Encodable)?) {
        defaults.set(value.flatMap { try? JSONEncoder().encode($0) }, forKey: prefix + key)
    }
}

/// Calls made at a set moment.
enum EverydayClock {
    /// Runs `action` once at `date` (at once if it has passed). What came
    /// due while the Mac slept runs on waking.
    @MainActor
    static func at(_ date: Date, _ action: @escaping @MainActor () -> Void) -> EverydayCancel {
        call(at: date, now: { Date() }, workspace: NSWorkspace.shared.notificationCenter, local: .default, action)
    }

    @MainActor
    static func call(
        at date: Date, now: @escaping @MainActor () -> Date, workspace: NotificationCenter, local: NotificationCenter,
        _ action: @escaping @MainActor () -> Void
    ) -> EverydayCancel {
        let call = Call(date, now, action)
        call.start(workspace, local)
        return { call.cancel() }
    }

    /// A run loop timer counts only the time the Mac is awake, and doesn't
    /// notice the clock being set, so it's aimed again after either.
    @MainActor
    private final class Call {
        private let date: Date
        private let now: @MainActor () -> Date
        private let action: @MainActor () -> Void
        private var timer: Timer?
        private var observers: [(NotificationCenter, NSObjectProtocol)] = []

        init(_ date: Date, _ now: @escaping @MainActor () -> Date, _ action: @escaping @MainActor () -> Void) {
            self.date = date
            self.now = now
            self.action = action
        }

        func start(_ workspace: NotificationCenter, _ local: NotificationCenter) {
            for (center, name) in [(workspace, NSWorkspace.didWakeNotification), (local, .NSSystemClockDidChange)] {
                observers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { _ in
                    MainActor.assumeIsolated { self.lookAgain() }
                }))
            }
            aim()
        }

        private func aim() {
            timer?.invalidate()
            let timer = Timer(timeInterval: max(0, date.timeIntervalSince(now())), repeats: false) { _ in
                MainActor.assumeIsolated { self.run() }
            }
            timer.tolerance = 0.05
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }

        private func lookAgain() {
            guard timer != nil else { return }
            if now() >= date { run() } else { aim() }
        }

        private func run() {
            guard timer != nil else { return }
            cancel()
            action()
        }

        /// Also lets go of itself: the timer and the observers hold it.
        func cancel() {
            timer?.invalidate()
            timer = nil
            for (center, token) in observers { center.removeObserver(token) }
            observers = []
        }
    }
}

/// An app chosen in Settings, by bundle identifier.
@MainActor
enum EverydayApps {
    static func isInstalled(_ bundleID: String) -> Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil
    }

    static func name(_ bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return bundleID }
        return name(of: url)
    }

    static func name(of url: URL) -> String {
        let name = FileManager.default.displayName(atPath: url.path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    static func icon(_ bundleID: String) -> NSImage {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return NSWorkspace.shared.icon(for: .application)
        }
        return NSWorkspace.shared.icon(forFile: url.path)
    }

    /// Trimmed, without blanks or repeats, in order.
    nonisolated static func sanitized(_ bundleIDs: [String]) -> [String] {
        var seen = Set<String>()
        return bundleIDs
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// Asks for apps in the system's open panel.
    static func choose(message: String) -> [String] {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.message = message
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return [] }
        return panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }
    }
}

/// Settings: a list of apps with a remove button each, and Add.
struct EverydayAppListRow: View {
    let title: String
    var subtitle: String?
    let apps: [String]
    /// Shown with a lock, never removable.
    var fixed: Set<String> = []
    let onAdd: () -> Void
    let onRemove: (String) -> Void

    var body: some View {
        SettingsStackedRow(title, subtitle: subtitle) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(apps, id: \.self) { bundleID in
                    HStack(spacing: 10) {
                        Image(nsImage: EverydayApps.icon(bundleID))
                            .resizable()
                            .frame(width: 20, height: 20)
                            .accessibilityHidden(true)
                        Text(EverydayApps.name(bundleID))
                            .font(.system(size: 13))
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        if fixed.contains(bundleID) {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                                .accessibilityLabel("Always protected")
                        } else {
                            SettingsIconButton(
                                systemName: "minus", help: "Remove \(EverydayApps.name(bundleID))"
                            ) { onRemove(bundleID) }
                        }
                    }
                }
                Button("Add App…", action: onAdd)
            }
        }
    }
}
