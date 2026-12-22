import AppKit
import SwiftUI

/// Recent notifications in the Shelf. Read when the Shelf opens and when
/// macOS writes a new one while it's open; nothing runs otherwise.
@MainActor
@Observable
final class NotificationFeedModule: ToolModule {
    @MainActor
    struct System {
        var path: String? = NotificationDatabase.location()
        /// Watches the database's files; tells when one changes.
        var watch: @MainActor (String, @escaping @MainActor () -> Void) -> SystemSignalToken = NotificationFeedModule.watch
        var appName: @MainActor (String) -> String = { NotificationFeedModule.appName($0) }
        var openApp: @MainActor (String) -> Void = { identifier in
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) else { return }
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    static let limits = [5, 10, 20]

    let id = ToolFeatureID.notificationFeed
    private(set) var result: NotificationDatabase.Result?
    private(set) var hiddenApps: [String] { didSet { options.set(hiddenApps, "hidden") } }
    var limit: Int { didSet { options.set(limit, "limit"); if isLive { read() } } }

    @ObservationIgnored let context: ToolContext
    @ObservationIgnored private let system: System
    @ObservationIgnored private let options: SystemOptions
    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private var isLive = false
    @ObservationIgnored private var watcher: SystemSignalToken?
    @ObservationIgnored private var reading: Task<Void, Never>?

    init(_ context: ToolContext, system: System? = nil) {
        self.context = context
        self.system = system ?? System()
        let options = SystemOptions(.notificationFeed, in: context.defaults)
        self.options = options
        hiddenApps = options.strings("hidden") ?? []
        limit = options.int("limit", oneOf: Self.limits, default: 5)
    }

    var unavailableReason: String? {
        system.path == nil ? "macOS 26.3 and later keep notifications out of every app's reach." : nil
    }

    var items: [FeedNotification] {
        guard case let .items(all)? = result else { return [] }
        return Array(all.lazy.filter { !self.hiddenApps.contains($0.bundleIdentifier) }.prefix(limit))
    }

    func start() { isRunning = true }

    func stop() {
        isRunning = false
        setLive(false)
        result = nil
    }

    func setLive(_ live: Bool) {
        isLive = live && isRunning && system.path != nil
        if isLive {
            read()
        } else {
            watcher?.cancel()
            watcher = nil
            reading?.cancel()
            reading = nil
        }
    }

    /// Changes come in bursts; one read half a second later covers them.
    private func changed() {
        guard isLive else { return }
        read(after: .milliseconds(500))
    }

    private func read(after delay: Duration = .zero) {
        guard let path = system.path else { return }
        reading?.cancel()
        // Hidden apps are taken out afterwards, so read past them.
        let count = hiddenApps.isEmpty ? limit : limit * 6
        reading = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            let found = await systemOffMain { NotificationDatabase(path: path).newest(count) }
            guard !Task.isCancelled, let self, self.isLive else { return }
            if found != self.result { self.result = found }
            if case .items = found, self.watcher == nil {
                self.watcher = self.system.watch(path) { [weak self] in self?.changed() }
            }
        }
    }

    // MARK: Actions

    func name(of item: FeedNotification) -> String { system.appName(item.bundleIdentifier) }

    func open(_ item: FeedNotification) {
        context.closeNotch()
        system.openApp(item.bundleIdentifier)
    }

    func hideApp(of item: FeedNotification) {
        if !hiddenApps.contains(item.bundleIdentifier) { hiddenApps.append(item.bundleIdentifier) }
        if isLive { read() }
    }

    func showAllApps() {
        hiddenApps = []
        if isLive { read() }
    }

    // MARK: macOS

    private static func watch(_ path: String, _ fire: @escaping @MainActor () -> Void) -> SystemSignalToken {
        // New records land in the write-ahead log first.
        let sources = [path + "-wal", path].compactMap { path -> (any DispatchSourceFileSystemObject)? in
            let file = Darwin.open(path, O_EVTONLY)
            guard file >= 0 else { return nil }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: file, eventMask: [.write, .extend], queue: .main)
            source.setEventHandler { MainActor.assumeIsolated { fire() } }
            source.setCancelHandler { Darwin.close(file) }
            source.activate()
            return source
        }
        return SystemSignalToken { sources.forEach { $0.cancel() } }
    }

    private static func appName(_ identifier: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) else {
            return identifier.split(separator: ".").last.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? identifier
        }
        let name = FileManager.default.displayName(atPath: url.path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    // MARK: Views

    func notchSection(isLive: Bool) -> AnyView? {
        system.path == nil ? nil : AnyView(NotificationFeedCard(module: self, isLive: isLive))
    }

    var settingsView: AnyView? { AnyView(NotificationFeedSettings(module: self)) }
}

struct NotificationFeedCard: View {
    var module: NotificationFeedModule
    var isLive: Bool

    var body: some View {
        ToolCard("Notifications", symbol: "bell.badge") {
            switch module.result {
            case nil: message("Loading…")
            case .unreadable: message("Not available on this macOS.")
            case .needsAccess:
                HStack(spacing: 10) {
                    message("Needs \(PermissionKind.fullDiskAccess.title) to read what macOS showed you.")
                    Spacer(minLength: 8)
                    Button("Allow…") { _ = module.context.ensurePermissions(for: module.id) }
                        .buttonStyle(NotchPlainButtonStyle())
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(V6Palette.paper)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(V6Palette.paper.opacity(0.14)))
                }
            case .items:
                let items = module.items
                if items.isEmpty {
                    message("Nothing new.")
                } else {
                    VStack(spacing: 2) {
                        ForEach(items) { NotificationFeedRow(module: module, item: $0) }
                    }
                    .padding(.horizontal, -6)
                }
            }
        }
        .onChange(of: isLive, initial: true) { _, live in module.setLive(live) }
        .onDisappear { module.setLive(false) }
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(V6Palette.paper.opacity(0.5))
    }
}

private struct NotificationFeedRow: View {
    var module: NotificationFeedModule
    let item: FeedNotification
    @State private var isHovered = false

    var body: some View {
        let app = module.name(of: item)
        Button { module.open(item) } label: {
            HStack(spacing: 8) {
                Text(app)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(V6Palette.paper.opacity(0.85))
                    .lineLimit(1)
                    .frame(width: 104, alignment: .leading)
                Text(item.title.isEmpty ? "Notification" : item.title)
                    .font(.system(size: 11.5))
                    .foregroundStyle(V6Palette.paper.opacity(0.62))
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(NotificationFeedRowTime.text(item.date))
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(V6Palette.paper.opacity(0.42))
            }
            .padding(.horizontal, 6)
            .frame(minHeight: 24)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(V6Palette.paper.opacity(isHovered ? 0.09 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(NotchPlainButtonStyle())
        .onHover { isHovered = $0 }
        .help("Open \(app)")
        .contextMenu { Button("Hide \(app)") { module.hideApp(of: item) } }
        .accessibilityLabel("\(app), \(item.title), \(NotificationFeedRowTime.text(item.date))")
        .accessibilityAction(named: "Hide \(app)") { module.hideApp(of: item) }
    }
}

/// A clock time today, a date before that: nothing that needs a tick.
enum NotificationFeedRowTime {
    static func text(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        calendar.isDate(date, inSameDayAs: now)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.month(.abbreviated).day())
    }
}

private struct NotificationFeedSettings: View {
    @Bindable var module: NotificationFeedModule

    var body: some View {
        SettingsPickerRow(
            "Show", subtitle: "Titles only. The text of a message is never shown or kept.", selection: $module.limit, style: .segmented,
            segments: NotificationFeedModule.limits.map { .init($0, "\($0)") }
        )
        if !module.hiddenApps.isEmpty {
            SettingsRowDivider()
            SettingsRow("Hidden apps", subtitle: module.hiddenApps.count == 1 ? "1 app is left out." : "\(module.hiddenApps.count) apps are left out.") {
                Button("Show All") { module.showAllApps() }
            }
        }
    }
}
