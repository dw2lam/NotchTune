import AppKit
import SwiftUI

@MainActor
final class AppUpdatesModule: AppWindowModule {
    let model: AppUpdatesModel
    /// At most one, and only with a daily or weekly schedule.
    private var timer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private let workspaceCenter: NotificationCenter
    var nextCheck: Date? { timer?.fireDate }
    var watchesWake: Bool { wakeObserver != nil }

    init(_ context: ToolContext, _ services: AppToolServices, workspaceCenter: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        model = AppUpdatesModel(services: services, options: AppToolOptions(defaults: context.defaults, feature: .appUpdates))
        self.workspaceCenter = workspaceCenter
        super.init(.appUpdates, context, services)
    }

    override var windowContent: AnyView { AnyView(AppUpdatesView(model: model)) }
    override var settingsView: AnyView? {
        AnyView(AppUpdatesSettings(model: model) { [weak self] in self?.context.permissions.request(.notifications) })
    }
    override var tileTitle: String { model.items.isEmpty ? id.title : "\(model.items.count) Update\(model.items.count == 1 ? "" : "s")" }

    override func start() {
        super.start()
        model.onScheduleChange = { [weak self] in self?.reschedule() }
        reschedule()
    }

    override func stop() {
        super.stop()
        model.onScheduleChange = {}
        reschedule()
        model.reset()
    }

    /// Opening the list looks for updates, unless it just did.
    override func windowWillOpen() {
        if let last = model.lastCheck, model.result != nil, services.now().timeIntervalSince(last) < 600 { return }
        model.check()
    }

    private func reschedule() {
        timer?.invalidate()
        timer = nil
        let next = isRunning ? model.schedule.next(after: model.lastCheck, now: services.now()) : nil
        if let next {
            let timer = Timer(fire: next, interval: 0, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.model.check(isScheduled: true) }
            }
            timer.tolerance = 900
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
        // A timer stands still while the Mac sleeps, so it's set again on wake.
        if next != nil, wakeObserver == nil {
            wakeObserver = workspaceCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reschedule() }
            }
        } else if next == nil, let observer = wakeObserver {
            workspaceCenter.removeObserver(observer)
            wakeObserver = nil
        }
    }
}

struct AppUpdatesSettings: View {
    @Bindable var model: AppUpdatesModel
    var askForNotifications: () -> Void = {}

    var body: some View {
        SettingsPickerRow("Check automatically", subtitle: "Posts a notification when something new turns up.", selection: Binding(
            get: { model.schedule },
            set: {
                model.schedule = $0
                if $0 != .manual { askForNotifications() }
            }
        ), style: .segmented, segments: [
            SettingsSegment(.manual, "Off"), SettingsSegment(.daily, "Daily"), SettingsSegment(.weekly, "Weekly"),
        ])
        SettingsRowDivider()
        SettingsToggleRow("Apps that update themselves", subtitle: "Reads each app's own update feed, from its developer.",
                          isOn: $model.usesFeeds)
        SettingsRowDivider()
        SettingsToggleRow("App Store apps", subtitle: "Asks Apple for the current version of the ones you have.",
                          isOn: $model.usesAppStore)
        SettingsRowDivider()
        SettingsToggleRow("Homebrew apps", subtitle: "Asks your own Homebrew, if it's installed.", isOn: $model.usesHomebrew)
        ForEach(model.rules) { rule in
            SettingsRowDivider()
            SettingsRow(rule.name, subtitle: rule.version.map { "Skipping \($0)" } ?? "Never checked") {
                SettingsIconButton(systemName: "xmark", help: "Stop ignoring \(rule.name)") { model.removeRule(rule) }
            }
        }
    }
}

struct AppUpdatesView: View {
    @Bindable var model: AppUpdatesModel

    var body: some View {
        AppToolPage(title: "App Updates", subtitle: subtitle, symbol: ToolFeatureID.appUpdates.info.symbol) {
            if model.isChecking {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    AppToolButton("Stop") { model.cancelCheck() }
                }
            } else {
                AppToolButton("Check Now", symbol: "arrow.clockwise") { model.check() }
            }
        } content: {
            let items = model.items
            if !items.isEmpty {
                AppToolRows {
                    ForEach(items) { item in
                        if item.id != items.first?.id { AppToolRowDivider(inset: 54) }
                        AppUpdateRow(model: model, item: item)
                    }
                }
            } else if model.isChecking {
                AppToolPlaceholder(symbol: "arrow.triangle.2.circlepath", title: "Checking your apps…",
                                   text: "Each app's own feed, the App Store and Homebrew.", isBusy: true) {}
            } else if model.result != nil {
                AppToolPlaceholder(symbol: "checkmark.circle", title: "No updates found", text: "Every app that could be checked is current.") {}
            } else {
                AppToolPlaceholder(symbol: "arrow.triangle.2.circlepath", title: "Look for updates",
                                   text: "Nothing is checked until you ask.") {
                    AppToolButton("Check Now", kind: .primary) { model.check() }
                }
            }
            if let result = model.result, !model.isChecking { notes(result) }
        } footer: {}
        .appToolSheet(isShown: model.pending != nil) {
            if let item = model.pending {
                AppToolConfirmation(
                    title: "Update \(item.name)?",
                    message: "Homebrew replaces version \(item.installed) with \(item.latest). It may quit the app first, so save your work.",
                    action: "Update", isDestructive: false,
                    cancel: { model.pending = nil }, confirm: { model.confirmUpgrade() }
                )
            }
        }
    }

    private var subtitle: String {
        guard let last = model.lastCheck else { return ToolFeatureID.appUpdates.info.summary }
        return "Last checked \(last.formatted(.relative(presentation: .named)))"
    }

    @ViewBuilder
    private func notes(_ result: AppUpdateCheck.Result) -> some View {
        if result.homebrewFailed {
            AppToolNote("Homebrew didn't answer, so its apps weren't checked.", symbol: "exclamationmark.triangle", isWarning: true)
        }
        if !result.unchecked.isEmpty {
            AppToolNote("Couldn't check \(ListFormatter.localizedString(byJoining: result.unchecked)).")
        }
        if result.withoutSource > 0 {
            AppToolNote("\(result.withoutSource) app\(result.withoutSource == 1 ? " has" : "s have") no update feed NotchTune can read. Look inside the app itself.")
        }
    }
}

private struct AppUpdateRow: View {
    var model: AppUpdatesModel
    let item: AppUpdateItem

    var body: some View {
        HStack(spacing: 12) {
            AppToolIcon(path: item.path)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                HStack(spacing: 5) {
                    Text(item.installed).foregroundStyle(V6Palette.paper.opacity(0.45))
                    Image(systemName: "arrow.right").font(.system(size: 8.5, weight: .semibold)).foregroundStyle(V6Palette.paper.opacity(0.35))
                        .accessibilityLabel("to")
                    Text(item.latest).foregroundStyle(IslandDesignPalette.Status.running)
                    Text("· \(source)").foregroundStyle(V6Palette.paper.opacity(0.4))
                }
                .font(.system(size: 11.5)).monospacedDigit().lineLimit(1)
                if case .failed(let reason) = model.upgrades[item.id] {
                    Text(reason).font(.system(size: 11)).foregroundStyle(IslandDesignPalette.Status.waitingAggregate)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            if let notes = item.notes {
                AppToolIconButton(symbol: "doc.text", label: "Release notes for \(item.name)") { model.services.open(notes) }
            }
            Menu {
                Button("Skip Version \(item.latest)") { model.ignore(item, onlyThisVersion: true) }
                Button("Never Check \(item.name)") { model.ignore(item, onlyThisVersion: false) }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 11, weight: .semibold))
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .frame(width: 24, height: 24)
            .background(Circle().fill(V6Palette.paper.opacity(0.07)))
            .accessibilityLabel("Ignore \(item.name)")
            if model.upgrades[item.id] == .running {
                ProgressView().controlSize(.small).frame(width: 74)
            } else if item.cask != nil {
                AppToolButton("Update…", label: "Update \(item.name)") { model.pending = item }
                    .disabled(model.upgrades.values.contains(.running))
            } else {
                AppToolButton(item.source == .appStore ? "App Store" : "Open App", label: "Open to update \(item.name)") { model.openToUpdate(item) }
                    .help(item.source == .appStore ? "Update it in the App Store" : "The app updates itself: open it and check for updates")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    private var source: String {
        switch item.source {
        case .homebrew: "Homebrew"
        case .appStore: "App Store"
        case .feed: "Developer"
        }
    }
}
