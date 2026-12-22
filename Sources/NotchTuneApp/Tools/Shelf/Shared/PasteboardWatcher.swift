// Ported from Vorssaint (Sources/Vorssaint/Services/Clipboard/ClipboardHistoryService.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit

/// Something new on the clipboard. Only the names of its types were read.
struct PasteboardChange: Sendable, Equatable {
    var changeCount: Int
    var types: [String]
    /// Apps that were in front since the last look, newest last: the copy
    /// came from one of them.
    var sources: [String]
    /// The likeliest of them.
    var source: String?
    /// Set when NotchTune wrote it.
    var ownWrite: PasteboardOwnWrite?
}

/// Tells the features that need it when the clipboard changes. macOS has no
/// notification for that, so one timer compares the change count: once a
/// second just after a copy, less and less often while nothing changes, and
/// not at all while the Mac sleeps, is locked, or nobody is listening.
/// Switching apps looks at once, since that's what follows most copies.
@MainActor
final class PasteboardWatcher {
    /// Handles a change and returns the one now on the clipboard: the same,
    /// or its own rewrite, which later listeners then see instead.
    typealias Handler = @MainActor (PasteboardChange) async -> PasteboardChange

    /// Who hears first. Links are cleaned before the history records them.
    enum Order: Int { case clean, record, expire }

    /// How often to look, by how long ago the last change was.
    static let pace: [(after: TimeInterval, interval: TimeInterval)] = [(0, 1), (60, 2), (600, 4)]

    /// An app's copy can land a moment after it was left.
    static let afterglow: TimeInterval = 3

    static func interval(quietFor seconds: TimeInterval) -> TimeInterval {
        pace.last { seconds >= $0.after }?.interval ?? pace[0].interval
    }

    private struct Listener {
        let order: Order
        let handler: Handler
        /// The count when it began: that copy came before it.
        let since: Int
    }

    private let board: ShelfPasteboard
    private let frontmost: @MainActor () -> String?
    private let now: @MainActor () -> Date
    private var listeners: [ToolFeatureID: Listener] = [:]
    private var timer: DispatchSourceTimer?
    private var interval: TimeInterval = 0
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var pauses: Set<String> = []
    private var lastCount = 0
    private var lastChange = Date.distantPast
    /// The apps in front since the last look, and when each was left.
    private var sources: [(app: String, left: Date?)] = []
    private var delivery: Task<Void, Never>?

    init(
        board: ShelfPasteboard,
        frontmost: @escaping @MainActor () -> String? = { NSWorkspace.shared.frontmostApplication?.bundleIdentifier },
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.board = board
        self.frontmost = frontmost
        self.now = now
    }

    var isWatching: Bool { timer != nil }
    var isPaused: Bool { !pauses.isEmpty }
    var currentInterval: TimeInterval { interval }

    /// What's already on the clipboard isn't reported: only new copies are.
    func listen(_ feature: ToolFeatureID, order: Order, _ handler: @escaping Handler) {
        let wasIdle = listeners.isEmpty
        listeners[feature] = Listener(order: order, handler: handler, since: board.changeCount)
        if wasIdle { begin() }
    }

    func stopListening(_ feature: ToolFeatureID) {
        guard listeners.removeValue(forKey: feature) != nil, listeners.isEmpty else { return }
        timer?.cancel()
        timer = nil
        interval = 0
        delivery?.cancel()
        delivery = nil
        pauses = []
        for (center, token) in observers { center.removeObserver(token) }
        observers = []
        sources = []
    }

    /// Looks now, for a copy made just before the notch opened.
    func check() { check(justSwitchedApps: false) }

    private func check(justSwitchedApps: Bool) {
        guard !listeners.isEmpty, pauses.isEmpty else { return }
        // Found while switching apps, a copy was made in the one just left.
        let left = justSwitchedApps ? sources.last?.app : nil
        noteFrontmost()
        guard delivery == nil else { return }
        guard board.changeCount != lastCount else {
            // Nothing was copied in the apps left before this.
            let oldest = now().addingTimeInterval(-Self.afterglow)
            sources.removeAll { $0.left.map { $0 < oldest } ?? false }
            schedule(Self.interval(quietFor: now().timeIntervalSince(lastChange)))
            return
        }
        let source = left ?? sources.last?.app
        delivery = Task { [weak self] in
            await self?.deliver(from: source)
            if !Task.isCancelled { self?.delivery = nil }
        }
    }

    /// `check`, then waits until everyone has heard.
    func checkAndWait() async {
        check()
        await delivery?.value
    }

    private func begin() {
        lastCount = board.changeCount
        lastChange = now()
        noteFrontmost()
        schedule(Self.pace[0].interval)

        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        observe(workspace, NSWorkspace.didActivateApplicationNotification) { $0.check(justSwitchedApps: true) }
        observe(workspace, NSWorkspace.willSleepNotification) { $0.pause("sleep") }
        observe(workspace, NSWorkspace.didWakeNotification) { $0.resume("sleep") }
        observe(workspace, NSWorkspace.screensDidSleepNotification) { $0.pause("display") }
        observe(workspace, NSWorkspace.screensDidWakeNotification) { $0.resume("display") }
        observe(workspace, NSWorkspace.sessionDidResignActiveNotification) { $0.pause("session") }
        observe(workspace, NSWorkspace.sessionDidBecomeActiveNotification) { $0.resume("session") }
        observe(distributed, Notification.Name("com.apple.screenIsLocked")) { $0.pause("lock") }
        observe(distributed, Notification.Name("com.apple.screenIsUnlocked")) { $0.resume("lock") }
    }

    private func observe(
        _ center: NotificationCenter, _ name: Notification.Name, _ action: @escaping @MainActor (PasteboardWatcher) -> Void
    ) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { action(self) } }
        }
        observers.append((center, token))
    }

    func pause(_ reason: String) {
        guard !listeners.isEmpty else { return }
        pauses.insert(reason)
        timer?.cancel()
        timer = nil
        interval = 0
    }

    func resume(_ reason: String) {
        guard pauses.remove(reason) != nil, pauses.isEmpty, !listeners.isEmpty else { return }
        lastChange = now()
        schedule(Self.pace[0].interval)
        check()
    }

    private func schedule(_ seconds: TimeInterval) {
        // It may have been paused while a copy was being read.
        guard pauses.isEmpty, interval != seconds else { return }
        timer?.cancel()
        interval = seconds
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(
            deadline: .now() + seconds, repeating: seconds, leeway: .milliseconds(Int(seconds * 300))
        )
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.check() }
        }
        timer.resume()
        self.timer = timer
    }

    private func noteFrontmost() {
        guard let app = frontmost(), sources.last?.app != app else { return }
        if !sources.isEmpty { sources[sources.count - 1].left = now() }
        sources.append((app, nil))
        if sources.count > 8 { sources.removeFirst(sources.count - 8) }
    }

    private func deliver(from source: String?) async {
        let (count, types) = await board.read { ($0.changeCount, $0.allTypeNames) }
        guard !Task.isCancelled else { return }
        lastCount = count
        lastChange = now()
        schedule(Self.pace[0].interval)
        var change = PasteboardChange(
            changeCount: count, types: types, sources: sources.map(\.app), source: source,
            ownWrite: board.ownWrite(at: count)
        )
        sources = sources.suffix(1)
        noteFrontmost()
        for feature in listeners.sorted(by: { $0.value.order.rawValue < $1.value.order.rawValue }).map(\.key) {
            guard !Task.isCancelled, let listener = listeners[feature], listener.since != count else { continue }
            change = await listener.handler(change)
        }
        guard !Task.isCancelled else { return }
        lastCount = change.changeCount
    }
}
