// Ported from Vorssaint (Sources/Vorssaint/Services/Clipboard/ClipboardAutoClearService.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import Observation
import SwiftUI

/// When the copy on the clipboard runs out.
struct ClipboardExpiry: Equatable {
    private(set) var changeCount: Int?
    private(set) var copiedAt = Date.distantPast

    /// Whatever is there when this starts gets the full delay: turning the
    /// feature on never wipes something copied a moment ago.
    init(startingAt count: Int, now: Date) {
        changeCount = count
        copiedAt = now
    }

    mutating func note(_ count: Int, _ ownWrite: PasteboardOwnWrite?, now: Date) {
        switch ownWrite {
        case .transient: break
        // The same copy as before under a new number: its clock keeps going.
        case .restored: if changeCount != nil { changeCount = count }
        case .cleared: changeCount = nil
        case .copied, nil:
            changeCount = count
            copiedAt = now
        }
    }

    func remaining(delay: TimeInterval, now: Date) -> TimeInterval? {
        guard changeCount != nil else { return nil }
        return max(0, copiedAt.addingTimeInterval(delay).timeIntervalSince(now))
    }
}

/// Empties the clipboard after a while, or when the Mac locks or sleeps.
@MainActor
@Observable
final class ClipboardAutoClearModule: ToolModule {
    static let delays = [10, 20, 30, 60, 120, 300, 600, 1800, 3600]

    let id = ToolFeatureID.clipboardAutoClear

    var clearsAfterDelay = true { didSet { if clearsAfterDelay != oldValue { changed(clearsAfterDelay, "afterDelay") } } }
    var delay = 60 { didSet { if delay != oldValue { changed(delay, "delay") } } }
    var clearsOnLock = false { didSet { if clearsOnLock != oldValue { changed(clearsOnLock, "onLock") } } }
    var clearsOnSleep = false { didSet { if clearsOnSleep != oldValue { changed(clearsOnSleep, "onSleep") } } }
    var clearsOnDisplaySleep = false {
        didSet { if clearsOnDisplaySleep != oldValue { changed(clearsOnDisplaySleep, "onDisplaySleep") } }
    }

    @ObservationIgnored private let services: ShelfServices
    @ObservationIgnored private let options: ShelfOptions
    @ObservationIgnored private var expiry: ClipboardExpiry?
    @ObservationIgnored private(set) var timer: Timer?
    @ObservationIgnored private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    init(context: ToolContext, services: ShelfServices) {
        self.services = services
        options = ShelfOptions(context.defaults, .clipboardAutoClear)
    }

    var isRunning: Bool { expiry != nil }

    func start() {
        guard !isRunning else { return }
        clearsAfterDelay = options.bool("afterDelay", true)
        delay = options.choice("delay", of: Self.delays, 60)
        clearsOnLock = options.bool("onLock", false)
        clearsOnSleep = options.bool("onSleep", false)
        clearsOnDisplaySleep = options.bool("onDisplaySleep", false)
        expiry = ClipboardExpiry(startingAt: services.board.changeCount, now: Date())
        services.watcher.listen(id, order: .expire) { [weak self] change in
            self?.note(change)
            return change
        }
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.willSleepNotification) { $0.clearsOnSleep }
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.screensDidSleepNotification) { $0.clearsOnDisplaySleep }
        observe(DistributedNotificationCenter.default(), .init("com.apple.screenIsLocked")) { $0.clearsOnLock }
        schedule()
    }

    func stop() {
        guard isRunning else { return }
        expiry = nil
        services.watcher.stopListening(id)
        for (center, token) in observers { center.removeObserver(token) }
        observers = []
        timer?.invalidate()
        timer = nil
    }

    private func observe(
        _ center: NotificationCenter, _ name: Notification.Name, when isOn: @escaping @MainActor (ClipboardAutoClearModule) -> Bool
    ) {
        observers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, isOn(self) else { return }
                Task { await self.clear(ifStill: nil) }
            }
        }))
    }

    private func changed(_ value: Any, _ name: String) {
        guard isRunning else { return }
        options.set(value, name)
        // A shorter delay counts from now, not from a copy made long ago.
        if name == "delay" || name == "afterDelay", let count = expiry?.changeCount {
            expiry = ClipboardExpiry(startingAt: count, now: Date())
        }
        schedule()
    }

    private func note(_ change: PasteboardChange) {
        expiry?.note(change.changeCount, change.ownWrite, now: Date())
        schedule()
    }

    private func schedule() {
        timer?.invalidate()
        timer = nil
        guard clearsAfterDelay, let left = expiry?.remaining(delay: TimeInterval(delay), now: Date()) else { return }
        let timer = Timer(timeInterval: max(left, 0.05), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let count = self.expiry?.changeCount else { return }
                Task { await self.clear(ifStill: count) }
            }
        }
        timer.tolerance = min(5, TimeInterval(delay) * 0.05)
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Something copied in the meantime is left alone.
    func clear(ifStill count: Int?) async {
        let isEmpty = await services.board.read { $0.pasteboardItems?.isEmpty ?? true }
        guard isRunning, !isEmpty, let cleared = await services.board.write(as: .cleared, ifStill: count, { _ in })
        else { return }
        expiry?.note(cleared, .cleared, now: Date())
        schedule()
    }

    var settingsView: AnyView? { AnyView(ClipboardAutoClearSettings(module: self)) }
}

private struct ClipboardAutoClearSettings: View {
    @Bindable var module: ClipboardAutoClearModule

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsToggleRow("After a delay", subtitle: "Counts from the last copy. Clipboard History keeps its items.", isOn: $module.clearsAfterDelay)
            if module.clearsAfterDelay {
                SettingsRowDivider()
                SettingsPickerRow(
                    "Delay", selection: $module.delay,
                    segments: ClipboardAutoClearModule.delays.map { .init($0, Self.name($0)) }
                )
            }
            SettingsRowDivider()
            SettingsToggleRow("When the Mac locks", isOn: $module.clearsOnLock)
            SettingsRowDivider()
            SettingsToggleRow("When the Mac sleeps", isOn: $module.clearsOnSleep)
            SettingsRowDivider()
            SettingsToggleRow(
                "When the display turns off",
                isOn: $module.clearsOnDisplaySleep
            )
        }
    }

    private static func name(_ seconds: Int) -> String {
        switch seconds {
        case ..<60: "\(seconds) seconds"
        case 60: "1 minute"
        case ..<3600: "\(seconds / 60) minutes"
        default: "1 hour"
        }
    }
}
