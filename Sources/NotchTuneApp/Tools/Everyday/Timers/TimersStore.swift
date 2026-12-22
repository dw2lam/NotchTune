// Ported from Vorssaint (Sources/Vorssaint/Services/Notch/NotchTimerService.swift, NotchTimerAlert.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import Observation
import UserNotifications

enum TimerSoundMode: String, CaseIterable, Sendable {
    case off, once, untilDismissed
}

enum TimerEndStyle: String, CaseIterable, Sendable {
    case openNotch, closedNotch
}

/// Timers' options, saved as they change.
@MainActor
@Observable
final class TimerOptions {
    static let defaultPresets = [300, 600, 900, 1500, 2700, 3600]
    nonisolated static let presetLimit = 7

    @ObservationIgnored private let saved: EverydayDefaults

    /// The setter's last choice, in seconds.
    var lastSeconds: Int { didSet { saved.set("lastSeconds", lastSeconds) } }
    var lastKind: TimerKind { didSet { saved.set("lastKind", lastKind.rawValue) } }
    var presets: [Int] { didSet { saved.set("presets", presets) } }
    var soundMode: TimerSoundMode { didSet { saved.set("sound", soundMode.rawValue) } }
    var soundName: String { didSet { saved.set("soundName", soundName) } }
    var notifies: Bool { didSet { saved.set("notifies", notifies) } }
    var endStyle: TimerEndStyle { didSet { saved.set("endStyle", endStyle.rawValue) } }
    var showsInClosedNotch: Bool { didSet { saved.set("closedNotch", showsInClosedNotch) } }
    var plan: FocusPlan { didSet { saved.encode("focusPlan", plan) } }
    var startsNextRound: Bool { didSet { saved.set("startsNextRound", startsNextRound) } }

    init(_ defaults: UserDefaults) {
        let saved = EverydayDefaults(defaults, .timers)
        self.saved = saved
        lastSeconds = saved.int("lastSeconds", 300, in: 1...Int(TimerItem.range.upperBound))
        lastKind = saved.choice("lastKind", .timer)
        presets = Self.sanitized(saved.defaults.array(forKey: saved.prefix + "presets") as? [Int]) ?? Self.defaultPresets
        soundMode = saved.choice("sound", .untilDismissed)
        soundName = saved.defaults.string(forKey: saved.prefix + "soundName") ?? "Glass"
        notifies = saved.bool("notifies", true)
        endStyle = saved.choice("endStyle", .openNotch)
        showsInClosedNotch = saved.bool("closedNotch", true)
        plan = (saved.value("focusPlan", FocusPlan.self) ?? FocusPlan()).clamped
        startsNextRound = saved.bool("startsNextRound", false)
    }

    /// In order, without repeats, inside a day; nil when nothing is left.
    nonisolated static func sanitized(_ presets: [Int]?) -> [Int]? {
        guard let presets else { return nil }
        let good = Set(presets.filter { TimerItem.range.contains(Double($0)) }).sorted().prefix(presetLimit)
        return good.isEmpty ? nil : Array(good)
    }

    /// "5, 10, 1h30" as typed in Settings; nil if any of it isn't a time.
    nonisolated static func presets(from text: String) -> [Int]? {
        let fields = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let seconds = fields.compactMap { TimerDurationParser.seconds(from: $0).map { Int($0) } }
        return seconds.count == fields.count ? sanitized(seconds) : nil
    }

    var presetsText: String { presets.map(TimerText.short).joined(separator: ", ") }
}

/// What Timers asks of the system, replaceable in tests.
@MainActor
struct TimersSystem {
    var now: () -> Date
    var schedule: @MainActor (Date, @escaping @MainActor () -> Void) -> EverydayCancel
    var playSound: (String) -> Void
    var isMuted: () -> Bool
    /// Opens the notch on Tools if it's closed. False if it didn't.
    var openNotch: () -> Bool
    /// Closes the notch `openNotch` opened, if it's still as it left it;
    /// with `onlyIfAway`, only while the pointer isn't on it.
    var closeNotch: (_ onlyIfAway: Bool) -> Void
    var askForNotifications: () -> Void
    var addNotification: (TimerNotification) -> Void
    var removeNotifications: ([UUID]) -> Void
    /// Calls back when macOS starts letting NotchTune notify.
    var whenNotificationsAllowed: (@escaping @MainActor () -> Void) -> EverydayCancel = { _ in {} }

    static func live(_ context: ToolContext) -> TimersSystem {
        TimersSystem(
            now: { Date() },
            schedule: EverydayClock.at,
            playSound: { NotificationSoundService.play($0) },
            isMuted: { [weak context] in context?.model?.isSoundMuted ?? false },
            openNotch: { [weak context] in
                guard let model = context?.model, model.notchStatus != .opened,
                      model.isTabVisible(.tools) else { return false }
                model.overlay.refreshFullscreenState()
                guard !model.isOverlayDisplayFullscreen else { return false }
                model.islandActiveTab = .tools
                // As a notification, so it never takes the keyboard from
                // whatever the user is typing in.
                model.notchOpen(reason: .notification)
                return true
            },
            closeNotch: { [weak context] onlyIfAway in
                guard let model = context?.model, model.notchStatus == .opened,
                      model.notchOpenReason == .notification, model.islandActiveTab == .tools else { return }
                let pointer = NSEvent.mouseLocation
                if onlyIfAway, NSApp.windows.contains(where: {
                    $0 is NSPanel && $0.isVisible && $0.frame.contains(pointer)
                }) { return }
                model.notchClose()
            },
            askForNotifications: { [weak context] in
                // Once: a no stays a no, and Settings › Permissions shows it.
                guard let context, context.permissions.status(.notifications) == .notAsked,
                      Bundle.main.bundleURL.pathExtension == "app" else { return }
                context.permissions.request(.notifications)
            },
            addNotification: TimerNotification.post,
            removeNotifications: TimerNotification.remove,
            whenNotificationsAllowed: { [weak context] allowed in
                guard let context else { return {} }
                let watch = NotificationsWatch(context.permissions, allowed: allowed)
                return { watch.stop() }
            }
        )
    }
}

/// The macOS notification for a countdown's end. Handed over when the timer
/// starts, so it arrives even if NotchTune isn't running by then.
struct TimerNotification: Equatable, Sendable {
    static let prefix = ToolFeatureID.timers.notificationPrefix

    let id: UUID
    let title: String
    let body: String
    let date: Date

    /// `UNUserNotificationCenter` raises in a process with no app bundle.
    private static var isAvailable: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    @MainActor
    static func post(_ notification: TimerNotification) {
        guard isAvailable, notification.date > Date() else { return }
        let content = UNMutableNotificationContent()
        content.title = notification.title
        content.body = notification.body
        // Silent: the timer rings by itself, and two sounds would clash.
        content.interruptionLevel = .timeSensitive
        UNUserNotificationCenter.current().add(UNNotificationRequest(
            identifier: prefix + notification.id.uuidString, content: content,
            trigger: UNCalendarNotificationTrigger(
                dateMatching: NoteAlerts.components(for: notification.date), repeats: false
            )
        ))
    }

    @MainActor
    static func remove(_ ids: [UUID]) {
        guard isAvailable, !ids.isEmpty else { return }
        let names = ids.map { prefix + $0.uuidString }
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: names)
        center.removeDeliveredNotifications(withIdentifiers: names)
    }
}

/// Every timer, saved as end dates so they carry on across a relaunch. One
/// scheduled call waits for the next one to end; nothing ticks.
@MainActor
@Observable
final class TimersStore {
    static let limit = 12
    /// Rings this often, and for no longer than this.
    static let ringInterval: TimeInterval = 2.5
    static let ringLimit: TimeInterval = 5 * 60
    /// A timer that ended longer ago than this shows as ended: it rings
    /// just once if the Mac was asleep, and not at all if NotchTune wasn't
    /// running.
    static let lateLimit: TimeInterval = 60
    /// How long the notch stays open by itself for a timer nobody attends to.
    static let openLimit: TimeInterval = 30
    /// Ended ones older than this are gone after a relaunch.
    static let staleLimit: TimeInterval = 12 * 3600

    let options: TimerOptions
    private(set) var items: [TimerItem] = []
    private(set) var isRinging = false

    @ObservationIgnored private let saved: EverydayDefaults
    @ObservationIgnored private let system: TimersSystem
    @ObservationIgnored private var isStarted = false
    @ObservationIgnored private var cancelWake: EverydayCancel?
    @ObservationIgnored private var cancelRing: EverydayCancel?
    @ObservationIgnored private var cancelAllowed: EverydayCancel?
    @ObservationIgnored private var ringUntil: Date?
    @ObservationIgnored private var cancelClose: EverydayCancel?
    @ObservationIgnored private var didOpenNotch = false

    init(defaults: UserDefaults, system: TimersSystem) {
        saved = EverydayDefaults(defaults, .timers)
        options = TimerOptions(defaults)
        self.system = system
    }

    var now: Date { system.now() }

    func start() {
        guard !isStarted else { return }
        isStarted = true
        let now = system.now()
        items = (saved.value("items", [TimerItem].self) ?? [])
            .filter { item in
                item.isValid && now.timeIntervalSince(item.finishedAt ?? item.endsAt ?? now) < Self.staleLimit
            }
            .prefix(Self.limit).map { $0 }
        settle(isLaunching: true)
        cancelAllowed = system.whenNotificationsAllowed { [weak self] in self?.notifyAll() }
    }

    /// Turned off: every timer goes, with its notification.
    func stop() {
        guard isStarted else { return }
        isStarted = false
        halt()
        system.removeNotifications(items.map(\.id))
        items = []
        saved.set("items", nil)
    }

    /// Quitting keeps the timers, and their notifications, for next time.
    func suspend() {
        guard isStarted else { return }
        isStarted = false
        halt()
    }

    private func halt() {
        cancelWake?()
        cancelWake = nil
        cancelClose?()
        cancelClose = nil
        cancelAllowed?()
        cancelAllowed = nil
        didOpenNotch = false
        stopRinging()
    }

    // MARK: Actions

    var canAdd: Bool { items.count < Self.limit }

    func startCountdown(_ seconds: TimeInterval, label: String = "") {
        let label = String(label.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        add(.countdown(seconds, label: label, now: system.now()))
    }

    func startFocus() { add(.focus(options.plan, now: system.now())) }

    func startStopwatch() { add(.stopwatch(now: system.now())) }

    /// The setter's last choice again, for the shortcut.
    func startLast() {
        switch options.lastKind {
        case .timer: startCountdown(TimeInterval(options.lastSeconds))
        case .focus: startFocus()
        case .stopwatch: startStopwatch()
        }
    }

    private func add(_ item: TimerItem) {
        guard isStarted, canAdd else { return }
        if options.notifies, !item.countsUp { system.askForNotifications() }
        items.append(item)
        settle()
        notify(item.id)
    }

    func togglePause(_ id: UUID) {
        change(id) { item, now in
            item.isPaused ? item.resume(at: now) : item.pause(at: now)
        }
    }

    /// Pauses everything that's running, or resumes everything that isn't.
    func togglePauseAll() {
        let pausing = items.contains(where: \.isRunning)
        for item in items where pausing ? item.isRunning : item.isPaused { togglePause(item.id) }
    }

    func add(_ seconds: TimeInterval, to id: UUID) { change(id) { $0.add(seconds, at: $1) } }

    func restart(_ id: UUID) { change(id) { $0.restart(at: $1) } }

    func startNext(_ id: UUID) { change(id) { $0.startNext(at: $1) } }

    func remove(_ id: UUID) {
        items.removeAll { $0.id == id }
        system.removeNotifications([id])
        settle()
    }

    private func change(_ id: UUID, _ body: (inout TimerItem, Date) -> Void) {
        settle()
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        body(&items[index], system.now())
        settle()
        notify(id)
    }

    // MARK: Ending

    /// Ends what's due, saves, and waits for the next one.
    private func settle(isLaunching: Bool = false) {
        guard isStarted else { return }
        let now = system.now()
        var ended: [TimerItem] = []
        for index in items.indices {
            guard items[index].finishIfDue(at: now) else { continue }
            ended.append(items[index])
            // Only when it just ended: coming back from a long sleep never
            // runs through rounds nobody took.
            if options.startsNextRound, items[index].canStartNext, !isLate(items[index], now) {
                items[index].startNext(at: now)
                notify(items[index].id)
            }
        }
        saved.encode("items", items.isEmpty ? nil : items)
        let fresh = ended.filter { !isLate($0, now) }
        if !fresh.isEmpty {
            ring(now)
        } else if !ended.isEmpty, !isLaunching {
            ring(now, once: true)
        }
        // With nothing left to dismiss (the next round started by itself),
        // it rings just the once.
        if !items.contains(where: \.isFinished) {
            stopRinging()
            if didOpenNotch, ended.isEmpty {
                didOpenNotch = false
                system.closeNotch(false)
            }
        }

        cancelWake?()
        cancelWake = nil
        if let next = items.compactMap(\.endsAt).min() {
            cancelWake = system.schedule(next) { [weak self] in self?.settle() }
        }
        if !fresh.isEmpty, options.endStyle == .openNotch, system.openNotch() {
            didOpenNotch = true
            cancelClose?()
            cancelClose = system.schedule(now + Self.openLimit) { [weak self] in
                guard let self, didOpenNotch else { return }
                didOpenNotch = false
                system.closeNotch(true)
            }
        }
    }

    private func isLate(_ item: TimerItem, _ now: Date) -> Bool {
        now.timeIntervalSince(item.finishedAt ?? now) > Self.lateLimit
    }

    private func notify(_ id: UUID) {
        guard isStarted, let item = items.first(where: { $0.id == id }), !item.countsUp else { return }
        guard options.notifies, let end = item.endsAt else {
            if !item.isFinished { system.removeNotifications([id]) }
            return
        }
        system.addNotification(TimerNotification(
            id: id, title: Self.doneTitle(item),
            body: Self.doneDetail(item, startsNext: options.startsNextRound), date: end
        ))
    }

    /// Notifications for what's running follow the switch at once.
    func notificationsChanged() {
        if options.notifies { system.askForNotifications() }
        notifyAll()
    }

    /// They say whether the next round waits.
    func startsNextRoundChanged() { notifyAll() }

    private func notifyAll() {
        for item in items { notify(item.id) }
    }

    static func doneTitle(_ item: TimerItem) -> String {
        switch item.kind {
        case .focus: item.phase == .focus ? "Focus round done" : "Break's over"
        default: item.label.isEmpty ? "Time's up" : item.label
        }
    }

    /// What the end means: for a round about to end or one that has.
    static func doneDetail(_ item: TimerItem, startsNext: Bool) -> String {
        guard item.kind == .focus else {
            let length = TimerText.spoken(Int(item.duration.rounded()))
            return item.label.isEmpty ? "Your \(length) timer ended." : "\(length) are up."
        }
        var ended = item
        if let end = item.endsAt { ended.finishIfDue(at: end) }
        if ended.isSessionDone { return "That was the last round. Well done." }
        let next = ended.nextPhase
        let minutes = item.plan?.minutes(next) ?? 0
        let what = next == .focus ? "Focus for \(minutes) min" : "\(next.title) for \(minutes) min"
        return startsNext ? "\(what), starting now." : "Next: \(what.prefix(1).lowercased() + what.dropFirst())."
    }

    // MARK: Ringing

    private func ring(_ now: Date, once: Bool = false) {
        guard options.soundMode != .off, !system.isMuted() else { return }
        ringUntil = once || options.soundMode == .once ? now : now + Self.ringLimit
        ringNow()
    }

    private func ringNow() {
        cancelRing?()
        cancelRing = nil
        guard isStarted, !system.isMuted() else { return stopRinging() }
        system.playSound(options.soundName)
        let next = system.now() + Self.ringInterval
        guard let ringUntil, next < ringUntil else { return stopRinging() }
        isRinging = true
        cancelRing = system.schedule(next) { [weak self] in self?.ringNow() }
    }

    /// Set to Never or Once, it doesn't go on ringing.
    func soundModeChanged() {
        if options.soundMode != .untilDismissed { stopRinging() }
    }

    func stopRinging() {
        cancelRing?()
        cancelRing = nil
        ringUntil = nil
        if isRinging { isRinging = false }
    }

    /// Hears the chosen sound once, from Settings.
    func previewSound() { system.playSound(options.soundName) }

    // MARK: Closed notch

    var closedActivity: ToolClosedActivity? {
        if let done = items.last(where: \.isFinished) {
            return ToolClosedActivity(
                feature: .timers, symbol: "timer",
                text: done.canStartNext ? (done.phase == .focus ? "Break" : "Focus") : "Done",
                progress: 1, priority: .alert
            )
        }
        guard options.showsInClosedNotch else { return nil }
        let next = items.filter { $0.endsAt != nil }.min { $0.endsAt! < $1.endsAt! }
        if let next {
            return ToolClosedActivity(feature: .timers, symbol: "timer", priority: .countdown, endsAt: next.endsAt)
        }
        if let paused = items.first(where: { $0.isPaused }) {
            return ToolClosedActivity(
                feature: .timers, symbol: "pause.fill",
                text: TimerText.reading(paused, at: .distantPast), priority: .ambient
            )
        }
        if let stopwatch = items.first(where: { $0.countsUp && $0.isRunning }) {
            return ToolClosedActivity(
                feature: .timers, symbol: "stopwatch", priority: .ambient, startedAt: stopwatch.anchor
            )
        }
        return nil
    }
}
