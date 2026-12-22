// Ported from Vorssaint (Sources/Vorssaint/Services/CleaningMode/CleaningModeManager.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import Carbon.HIToolbox
import Observation

enum CleaningScreen: String, Sendable { case black, note }

@MainActor
@Observable
final class CleaningOptions {
    nonisolated static let timeouts = [60, 120, 300, 600]

    @ObservationIgnored private let saved: EverydayDefaults
    var screen: CleaningScreen { didSet { saved.set("screen", screen.rawValue) } }
    /// Seconds. There is always one.
    var timeout: Int { didSet { saved.set("timeout", timeout) } }
    var locksGestures: Bool { didSet { saved.set("locksGestures", locksGestures) } }

    init(_ defaults: UserDefaults) {
        let saved = EverydayDefaults(defaults, .cleaningMode)
        self.saved = saved
        screen = saved.choice("screen", .black)
        let timeout = saved.int("timeout", 120, in: 1...3600)
        self.timeout = Self.timeouts.contains(timeout) ? timeout : 120
        locksGestures = saved.bool("locksGestures", true)
    }
}

/// What Cleaning Mode asks of the system, replaceable in tests.
@MainActor
struct CleaningSystem {
    var now: () -> Date
    /// Seconds that only go forward, whatever happens to the clock.
    var uptime: @Sendable () -> TimeInterval
    var heldModifiers: () -> UInt64
    /// While a password field has the keyboard, macOS hides the keys from
    /// everyone else: they can't be locked.
    var isSecureInputOn: () -> Bool
    /// Locks the keyboard behind the gate. Returns how to unlock it, or nil
    /// if macOS refused, in which case nothing is locked. `onLost` runs on
    /// any thread, once macOS has given the keys back by itself.
    var lock: (_ gate: CleaningGate, _ gestures: Bool, _ onLost: @escaping @Sendable () -> Void) -> EverydayCancel?
    /// Runs away from the main thread, so it fires even if that has hung.
    var afterOffMain: (TimeInterval, @escaping @Sendable () -> Void) -> EverydayCancel
    var schedule: @MainActor (Date, @escaping @MainActor () -> Void) -> EverydayCancel
    var showScreen: (CleaningController) -> Void
    var hideScreen: () -> Void
    /// Calls back when the user leaves: sleep, screen lock, another account.
    var observeLeaving: (@escaping @MainActor () -> Void) -> EverydayCancel
    /// Calls back shortly after another app comes forward.
    var observeFrontApp: (@escaping @MainActor () -> Void) -> EverydayCancel
    /// The last resort when the main thread is stuck under a covered screen.
    var abandon: @Sendable () -> Void

    static func live() -> CleaningSystem {
        let overlay = CleaningOverlay()
        return CleaningSystem(
            now: { Date() },
            uptime: { ProcessInfo.processInfo.systemUptime },
            heldModifiers: { CGEventSource.flagsState(.hidSystemState).rawValue },
            isSecureInputOn: { IsSecureEventInputEnabled() },
            lock: { gate, gestures, onLost in
                var events: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, CleaningInput.systemDefined]
                if gestures { events += [.scrollWheel, CleaningInput.gesture] }
                let tap = ToolEventTap(events: events, location: .cghidEventTap, onLost: onLost) { type, event in
                    guard let input = CleaningInput(type, event) else { return event }
                    return gate.swallows(input) ? nil : event
                }
                guard tap.start() else { return nil }
                // The display going to sleep would end it half way.
                let activity = ProcessInfo.processInfo.beginActivity(
                    options: [.userInitiated, .idleDisplaySleepDisabled], reason: "Cleaning Mode"
                )
                return {
                    tap.stop()
                    ProcessInfo.processInfo.endActivity(activity)
                }
            },
            afterOffMain: { delay, action in
                let work = DispatchWorkItem(block: action)
                DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + delay, execute: work)
                return { work.cancel() }
            },
            schedule: EverydayClock.at,
            showScreen: { overlay.show($0) },
            hideScreen: { overlay.hide() },
            observeLeaving: { left in
                let workspace = NSWorkspace.shared.notificationCenter
                let tokens = [
                    NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                    NSWorkspace.sessionDidResignActiveNotification,
                ].map { workspace.addObserver(forName: $0, object: nil, queue: .main) { _ in MainActor.assumeIsolated(left) } }
                let distributed = DistributedNotificationCenter.default()
                let locked = distributed.addObserver(
                    forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main
                ) { _ in MainActor.assumeIsolated(left) }
                return {
                    tokens.forEach(workspace.removeObserver)
                    distributed.removeObserver(locked)
                }
            },
            observeFrontApp: { changed in
                let workspace = NSWorkspace.shared.notificationCenter
                let token = workspace.addObserver(
                    forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
                ) { _ in
                    // The app puts the keyboard in its field only after this.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { MainActor.assumeIsolated(changed) }
                }
                return { workspace.removeObserver(token) }
            },
            abandon: { _exit(1) }
        )
    }
}

/// Locks the keyboard so it can be wiped. Nobody can be stranded: hold the
/// button on screen with the mouse, press Escape five times, or wait; and
/// the Mac going to sleep or locking ends it too. If the keyboard can't be
/// locked, nothing is shown.
@MainActor
@Observable
final class CleaningController {
    enum Phase: Equatable {
        case off, locked
        /// The keyboard is back; the screen stays until the mouse button is
        /// up, so letting go doesn't click what was underneath.
        case leaving
    }

    static let holdDuration: TimeInterval = 1.2
    static let releaseLimit: TimeInterval = 1.5
    /// How long a stuck main thread may keep the screen covered.
    static let hangLimit: TimeInterval = 10

    let options: CleaningOptions
    private(set) var phase = Phase.off
    private(set) var endsAt: Date?
    private(set) var escapes = 0
    private(set) var isHolding = false

    @ObservationIgnored private let system: CleaningSystem
    @ObservationIgnored private var gate: CleaningGate?
    @ObservationIgnored private var unlockKeyboard: EverydayCancel?
    @ObservationIgnored private var cancels: [EverydayCancel] = []
    @ObservationIgnored private var cancelHold: EverydayCancel?
    @ObservationIgnored private var cancelLeaving: EverydayCancel?

    init(defaults: UserDefaults, system: CleaningSystem) {
        options = CleaningOptions(defaults)
        self.system = system
    }

    var now: Date { system.now() }

    var isKeyboardHidden: Bool { system.isSecureInputOn() }

    /// False if macOS wouldn't let the keyboard be locked.
    @discardableResult
    func start() -> Bool {
        guard phase == .off else { return true }
        guard !isKeyboardHidden else { return false }
        let timeout = TimeInterval(options.timeout)
        let progress: @Sendable (Int) -> Void = { [weak self] count in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.escapes = count } }
        }
        let ended: @Sendable (CleaningGate.Ending) -> Void = { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.end() } }
        }
        let gate = CleaningGate(
            deadline: system.uptime() + timeout, heldModifiers: system.heldModifiers(),
            clock: system.uptime, onProgress: progress, onEnd: ended
        )
        // Typing reaches the Mac again: the screen mustn't say otherwise.
        let lost: @Sendable () -> Void = { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.end() } }
        }
        guard let unlock = system.lock(gate, options.locksGestures, lost) else { return false }
        self.gate = gate
        unlockKeyboard = unlock
        escapes = 0
        isHolding = false
        endsAt = system.now() + timeout
        phase = .locked
        let abandon = system.abandon
        cancels = [
            system.afterOffMain(timeout) { gate.expire() },
            system.afterOffMain(timeout + Self.hangLimit) { abandon() },
            system.observeLeaving { [weak self] in self?.end() },
            system.observeFrontApp { [weak self] in
                if let self, self.isKeyboardHidden { self.end() }
            },
        ]
        system.showScreen(self)
        return true
    }

    /// Over now, whatever the mouse is doing.
    func end() {
        guard phase != .off else { return }
        unlock()
        cancelLeaving?()
        cancelLeaving = nil
        system.hideScreen()
        cancels.forEach { $0() }
        cancels = []
        phase = .off
        endsAt = nil
        escapes = 0
    }

    private func unlock() {
        gate?.open()
        gate = nil
        unlockKeyboard?()
        unlockKeyboard = nil
        cancelHold?()
        cancelHold = nil
        isHolding = false
    }

    // MARK: Holding the button

    func press() {
        guard phase == .locked, !isHolding else { return }
        isHolding = true
        cancelHold = system.schedule(system.now() + Self.holdDuration) { [weak self] in self?.held() }
    }

    private func held() {
        guard phase == .locked, isHolding else { return }
        unlock()
        phase = .leaving
        cancelLeaving = system.schedule(system.now() + Self.releaseLimit) { [weak self] in self?.end() }
    }

    func release() {
        if phase == .leaving { return end() }
        cancelHold?()
        cancelHold = nil
        isHolding = false
    }
}
