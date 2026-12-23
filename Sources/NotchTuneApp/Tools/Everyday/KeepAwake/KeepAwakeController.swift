// Ported from Vorssaint (Sources/Vorssaint/Services/KeepAwakeManager.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import IOKit.ps
import IOKit.pwr_mgt
import NotchTuneCore
import Observation

enum KeepAwakeClosedNotch: String, CaseIterable, Sendable {
    case always, mine, never
}

/// Keep Awake's options, saved as they change.
@MainActor
@Observable
final class KeepAwakeOptions {
    static let floors = [0, 5, 10, 15, 20, 30, 50]
    static let graces = [0, 10, 30, 60, 300]

    @ObservationIgnored private let saved: EverydayDefaults
    /// Something the running session depends on changed.
    @ObservationIgnored var onChange: (_ rulesChanged: Bool) -> Void = { _ in }

    /// The last length picked, for the shortcut and at launch; 0 is no end.
    var lastMinutes: Int { didSet { saved.set("lastMinutes", lastMinutes) } }
    var keepsDisplayOn: Bool { didSet { save("keepsDisplayOn", keepsDisplayOn) } }
    /// Every session goes on with the lid closed, once that's allowed.
    var worksLidClosed: Bool { didSet { save("worksLidClosed", worksLidClosed) } }
    var rulesKeepDisplayOn: Bool { didSet { save("rulesKeepDisplayOn", rulesKeepDisplayOn) } }
    var rules: Set<KeepAwakeRule> { didSet { save("rules", rules.map(\.rawValue).sorted(), rules: true) } }
    var requiresAll: Bool { didSet { save("requiresAll", requiresAll, rules: true) } }
    var countsWaitingAgents: Bool { didSet { save("countsWaitingAgents", countsWaitingAgents, rules: true) } }
    var apps: [String] { didSet { save("apps", apps, rules: true) } }
    var batteryFloor: Int { didSet { save("batteryFloor", batteryFloor) } }
    var endsWhenUnplugged: Bool { didSet { save("endsWhenUnplugged", endsWhenUnplugged) } }
    var unplugGrace: Int { didSet { save("unplugGrace", unplugGrace) } }
    var pausesWhenLocked: Bool { didSet { save("pausesWhenLocked", pausesWhenLocked) } }
    var startsAtLaunch: Bool { didSet { saved.set("startsAtLaunch", startsAtLaunch) } }
    var closedNotch: KeepAwakeClosedNotch { didSet { saved.set("closedNotch", closedNotch.rawValue) } }

    init(_ defaults: UserDefaults) {
        let saved = EverydayDefaults(defaults, .keepAwake)
        self.saved = saved
        lastMinutes = saved.int("lastMinutes", 0, in: 0...KeepAwakeMath.maxMinutes)
        keepsDisplayOn = saved.bool("keepsDisplayOn", true)
        worksLidClosed = saved.bool("worksLidClosed", false)
        rulesKeepDisplayOn = saved.bool("rulesKeepDisplayOn", false)
        rules = Set((saved.strings("rules") ?? []).compactMap(KeepAwakeRule.init(rawValue:)))
        requiresAll = saved.bool("requiresAll", false)
        countsWaitingAgents = saved.bool("countsWaitingAgents", true)
        apps = EverydayApps.sanitized(saved.strings("apps") ?? [])
        let floor = saved.int("batteryFloor", 10, in: 0...100)
        batteryFloor = Self.floors.contains(floor) ? floor : 10
        endsWhenUnplugged = saved.bool("endsWhenUnplugged", false)
        let grace = saved.int("unplugGrace", 10, in: 0...300)
        unplugGrace = Self.graces.contains(grace) ? grace : 10
        pausesWhenLocked = saved.bool("pausesWhenLocked", false)
        startsAtLaunch = saved.bool("startsAtLaunch", false)
        closedNotch = saved.choice("closedNotch", .mine)
    }

    private func save(_ key: String, _ value: Any, rules: Bool = false) {
        saved.set(key, value)
        onChange(rules)
    }

    /// The rules that can hold. The apps rule without an app can't, and with
    /// "all" it would silently block the others.
    var usableRules: Set<KeepAwakeRule> { apps.isEmpty ? rules.subtracting([.apps]) : rules }
}

/// What Keep Awake asks of the system, replaceable in tests.
@MainActor
struct KeepAwakeSystem {
    enum Assertion { case system, display }
    enum Source: CaseIterable { case agents, apps, power, display, lock, lid }

    var now: () -> Date
    var schedule: @MainActor (Date, @escaping @MainActor () -> Void) -> EverydayCancel
    var hold: (Assertion) -> UInt32?
    var release: (UInt32) -> Void
    var power: () -> KeepAwakePower?
    var hasExternalDisplay: () -> Bool?
    var runningApps: () -> Set<String>
    var isLocked: () -> Bool
    var agents: () -> KeepAwakeAgents
    /// Calls back when the source may have changed.
    var observe: (Source, @escaping @MainActor () -> Void) -> EverydayCancel
    var notice: (String) -> Void
    var lid: LidSystem

    static func live(_ context: ToolContext) -> KeepAwakeSystem {
        live(context, now: { Date() }, schedule: EverydayClock.at)
    }

    static func live(
        _ context: ToolContext, now: @escaping () -> Date,
        schedule: @escaping @MainActor (Date, @escaping @MainActor () -> Void) -> EverydayCancel
    ) -> KeepAwakeSystem {
        KeepAwakeSystem(
            now: now,
            schedule: schedule,
            hold: { kind in
                var id = IOPMAssertionID(0)
                let status = IOPMAssertionCreateWithName(
                    (kind == .system ? kIOPMAssertPreventUserIdleSystemSleep : kIOPMAssertPreventUserIdleDisplaySleep)
                        as CFString,
                    IOPMAssertionLevel(kIOPMAssertionLevelOn),
                    (kind == .system ? "NotchTune: keep the Mac awake" : "NotchTune: keep the display on") as CFString,
                    &id
                )
                return status == kIOReturnSuccess ? id : nil
            },
            release: { IOPMAssertionRelease($0) },
            power: readPower,
            hasExternalDisplay: {
                var count: UInt32 = 0
                guard CGGetOnlineDisplayList(0, nil, &count) == .success else { return nil }
                guard count > 0 else { return false }
                var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
                guard CGGetOnlineDisplayList(count, &displays, &count) == .success else { return nil }
                return KeepAwakeMath.hasExternalDisplay(
                    builtInFlags: displays.prefix(Int(count)).map { CGDisplayIsBuiltin($0) != 0 }
                )
            },
            runningApps: { Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)) },
            isLocked: {
                KeepAwakeMath.isScreenLocked(sessionDictionary: CGSessionCopyCurrentDictionary() as? [String: Any])
            },
            agents: { [weak context] in readAgents(context, now()) },
            observe: { [weak context] source, changed in observe(source, context, now, schedule, changed) },
            notice: { [weak context] in context?.notice($0) },
            lid: .live
        )
    }

    /// A remote session counts for this long after its last word: when the
    /// connection drops, nothing says that it ended.
    static let remotePatience: TimeInterval = 30 * 60

    private static func silentAt(_ session: AgentSession) -> Date? {
        session.isRemote ? session.updatedAt + remotePatience : nil
    }

    private static func readAgents(_ context: ToolContext?, _ now: Date) -> KeepAwakeAgents {
        let sessions = (context?.model?.surfacedSessions ?? []).filter { session in
            session.origin != .demo && silentAt(session).map { $0 > now } ?? true
        }
        return KeepAwakeAgents(
            isWorking: sessions.contains { $0.phase == .running },
            isWaiting: sessions.contains { $0.phase.requiresAttention }
        )
    }

    private static func readPower() -> KeepAwakePower? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?,
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        let percent = list.lazy.compactMap { item -> Int? in
            guard let battery = IOPSGetPowerSourceDescription(info, item)?.takeUnretainedValue() as? [String: Any],
                  battery[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = battery[kIOPSCurrentCapacityKey] as? Int,
                  let full = battery[kIOPSMaxCapacityKey] as? Int, full > 0 else { return nil }
            return Int((Double(current) / Double(full) * 100).rounded())
        }.first
        return KeepAwakePower(percent: percent, isPluggedIn: source == kIOPMACPowerKey)
    }

    private static func observe(
        _ source: Source, _ context: ToolContext?, _ now: @escaping () -> Date,
        _ schedule: @escaping @MainActor (Date, @escaping @MainActor () -> Void) -> EverydayCancel,
        _ changed: @escaping @MainActor () -> Void
    ) -> EverydayCancel {
        switch source {
        case .display:
            let token = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
            ) { _ in MainActor.assumeIsolated(changed) }
            return { NotificationCenter.default.removeObserver(token) }
        case .lock:
            let center = DistributedNotificationCenter.default()
            let tokens = ["com.apple.screenIsLocked", "com.apple.screenIsUnlocked"].map {
                center.addObserver(forName: Notification.Name($0), object: nil, queue: .main) { _ in
                    MainActor.assumeIsolated(changed)
                }
            }
            return { tokens.forEach(center.removeObserver) }
        case .lid:
            return LidSystem.watchLid(changed)
        case .apps:
            // The list itself, not launch and quit notifications: macOS posts
            // neither for some helper apps nested in another app's bundle.
            let observation = NSWorkspace.shared.observe(\.runningApplications) { _, _ in
                DispatchQueue.main.async { MainActor.assumeIsolated(changed) }
            }
            return { observation.invalidate() }
        case .power:
            let box = CallbackBox(changed)
            let pointer = Unmanaged.passRetained(box)
            guard let loop = IOPSNotificationCreateRunLoopSource({ context in
                guard let context else { return }
                let box = Unmanaged<CallbackBox>.fromOpaque(context).takeUnretainedValue()
                MainActor.assumeIsolated { box.call() }
            }, pointer.toOpaque())?.takeRetainedValue() else {
                pointer.release()
                return {}
            }
            CFRunLoopAddSource(CFRunLoopGetMain(), loop, .commonModes)
            return {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), loop, .commonModes)
                pointer.release()
            }
        case .agents:
            let watcher = AgentWatcher(context, now, schedule, changed)
            watcher.watch()
            return { watcher.stop() }
        }
    }

    @MainActor
    private final class CallbackBox {
        let call: @MainActor () -> Void
        init(_ call: @escaping @MainActor () -> Void) { self.call = call }
    }

    /// Follows the session list. Agents report many times a second while
    /// they work, so it looks again at most every two seconds, and says so
    /// only when what matters here is different.
    @MainActor
    private final class AgentWatcher {
        private weak var context: ToolContext?
        private let now: () -> Date
        private let schedule: @MainActor (Date, @escaping @MainActor () -> Void) -> EverydayCancel
        private let changed: @MainActor () -> Void
        private var last: KeepAwakeAgents
        private var isStopped = false
        private var cancelSilence: EverydayCancel?

        init(
            _ context: ToolContext?, _ now: @escaping () -> Date,
            _ schedule: @escaping @MainActor (Date, @escaping @MainActor () -> Void) -> EverydayCancel,
            _ changed: @escaping @MainActor () -> Void
        ) {
            self.context = context
            self.now = now
            self.schedule = schedule
            self.changed = changed
            last = readAgents(context, now())
        }

        func watch() {
            guard !isStopped, let model = context?.model else { return }
            withObservationTracking { _ = model.surfacedSessions } onChange: { [weak self] in
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(2))
                    guard let self, !self.isStopped else { return }
                    let agents = readAgents(self.context, self.now())
                    // Watching again first, so nothing between is missed.
                    self.watch()
                    self.note(agents)
                }
            }
            waitForSilence(of: model.surfacedSessions)
        }

        private func note(_ agents: KeepAwakeAgents) {
            guard agents != last else { return }
            last = agents
            changed()
        }

        /// One look at the moment the next remote session stops counting.
        private func waitForSilence(of sessions: [AgentSession]) {
            cancelSilence?()
            let now = now()
            cancelSilence = sessions.filter { $0.phase == .running || $0.phase.requiresAttention }
                .compactMap(silentAt).filter { $0 > now }.min().map { date in
                    schedule(date) { [weak self] in
                        guard let self, !isStopped else { return }
                        cancelSilence = nil
                        waitForSilence(of: context?.model?.surfacedSessions ?? [])
                        note(readAgents(context, self.now()))
                    }
                }
        }

        func stop() {
            isStopped = true
            cancelSilence?()
            cancelSilence = nil
        }
    }
}

/// Keeps the Mac awake while a session runs: one the user started, or one
/// their rules did. Built on power assertions, which macOS drops by itself
/// if NotchTune ever dies.
@MainActor
@Observable
final class KeepAwakeController {
    struct Session: Equatable {
        /// Nil: the user (or launch) started it. Otherwise the rules that hold.
        var rules: Set<KeepAwakeRule>?
        var end: Date?
        /// Held back while the screen is locked.
        var isPaused = false

        var isAutomatic: Bool { rules != nil }
    }

    private struct SavedSession: Codable { var end: Date? }

    let options: KeepAwakeOptions
    let lid: LidGuard
    private(set) var session: Session?
    /// One line about why a session ended or wouldn't start.
    private(set) var message: String?

    @ObservationIgnored private let saved: EverydayDefaults
    @ObservationIgnored private let system: KeepAwakeSystem
    @ObservationIgnored private var isStarted = false
    @ObservationIgnored private var systemHold: UInt32?
    @ObservationIgnored private var displayHold: UInt32?
    @ObservationIgnored private var observers: [KeepAwakeSystem.Source: EverydayCancel] = [:]
    @ObservationIgnored private var cancelEnd: EverydayCancel?
    @ObservationIgnored private var cancelGrace: EverydayCancel?
    @ObservationIgnored private var grace = KeepAwakePowerGrace()
    @ObservationIgnored private var lastPower: KeepAwakePower?
    @ObservationIgnored private var lastPluggedIn = false
    /// Plugged in, or unplugged only for a moment.
    @ObservationIgnored private var countsAsPluggedIn = false
    @ObservationIgnored private var lastExternalDisplay: Bool?
    /// The user ended a session the rules still want. They start again only
    /// once the rules have let go.
    @ObservationIgnored private var isSuppressed = false
    /// The lid is down and there's no other display: the built-in one would
    /// stay lit under it.
    @ObservationIgnored private var isLidShut = false

    init(defaults: UserDefaults, system: KeepAwakeSystem) {
        saved = EverydayDefaults(defaults, .keepAwake)
        self.system = system
        options = KeepAwakeOptions(defaults)
        lid = LidGuard(defaults: defaults, system: system.lid)
        lid.onNeedsRepair = { [weak self] in self?.sayLidSleepIsOff() }
        lid.onSettled = { [weak self] in self?.evaluate() }
    }

    /// With Keep Awake turned off its card isn't there to say it, and a Mac
    /// that can't sleep runs hot in a bag.
    private func sayLidSleepIsOff() {
        system.notice(
            "Sleep with the lid closed is still off. " + (isStarted ? "Fix it in Keep Awake." : "Turn Keep Awake back on to fix it.")
        )
    }

    var now: Date { system.now() }
    var isAwake: Bool { session.map { !$0.isPaused } ?? false }

    // MARK: Turning on and off

    func start() {
        guard !isStarted else { return }
        isStarted = true
        options.onChange = { [weak self] rulesChanged in
            guard let self else { return }
            if rulesChanged { isSuppressed = false }
            lid.forgetProblem()
            evaluate()
        }
        lid.recover()
        restore()
        evaluate()
    }

    /// The session that was running when NotchTune last quit or crashed,
    /// with the time it has left. One that ended meanwhile stays ended.
    private func restore() {
        if let last = saved.value("session", SavedSession.self) {
            saved.set("session", nil)
            let isOver = last.end.map { $0 <= system.now() || $0 > system.now() + 2 * 86_400 } ?? false
            if !isOver { return begin(end: last.end) }
        }
        if options.startsAtLaunch { start(minutes: options.lastMinutes) }
    }

    func stop() {
        guard isStarted else { return }
        isStarted = false
        options.onChange = { _ in }
        finish()
        saved.set("session", nil)
        message = nil
        isSuppressed = false
        lid.turnOff(sleepsNow: false)
        if lid.state == .needsRepair { sayLidSleepIsOff() }
        observers.values.forEach { $0() }
        observers = [:]
    }

    /// Keeps the session's record, so the next launch carries on.
    func prepareForQuit() {
        guard isStarted else { return }
        isStarted = false
        options.onChange = { _ in }
        lid.prepareForQuit(sleepsNow: isShutAlone)
        finish()
        observers.values.forEach { $0() }
        observers = [:]
    }

    // MARK: Sessions

    /// `minutes` 0 has no end.
    func start(minutes: Int) {
        let minutes = min(KeepAwakeMath.maxMinutes, max(0, minutes))
        begin(end: minutes > 0 ? system.now() + TimeInterval(minutes) * 60 : nil)
        guard session != nil else { return }
        options.lastMinutes = minutes
    }

    /// Until the clock next reads this time.
    func start(untilMinutesOfDay minutes: Int) {
        guard let end = KeepAwakeMath.next(minutesOfDay: minutes, after: system.now()) else { return }
        begin(end: end)
    }

    func extend(minutes: Int) {
        guard let end = session?.end else { return }
        let limit = system.now() + TimeInterval(KeepAwakeMath.maxMinutes) * 60
        session?.end = min(limit, max(end, system.now()) + TimeInterval(minutes) * 60)
        save()
        evaluate()
    }

    func toggle() {
        session == nil ? start(minutes: options.lastMinutes) : end()
    }

    /// The user's own stop.
    func end() {
        guard session != nil else { return }
        isSuppressed = rulesHold()
        close(message: nil)
    }

    private func begin(end: Date?) {
        guard isStarted else { return }
        isSuppressed = false
        message = nil
        lid.forgetProblem()
        lastPower = system.power() ?? lastPower
        if let refusal = floorMessage(starting: true) {
            message = refusal
            return
        }
        lastPluggedIn = lastPower?.isPluggedIn ?? false
        countsAsPluggedIn = lastPluggedIn
        session = Session(rules: nil, end: end)
        save()
        evaluate()
    }

    /// Ends the session for good and lets the lid sleep again.
    private func close(message: String?) {
        finish()
        saved.set("session", nil)
        self.message = message
        letLidSleep()
        syncObservers()
    }

    // MARK: The lid

    /// Every session is to go on with the lid closed, and may.
    var worksLidClosed: Bool { options.worksLidClosed && lid.isAllowed && lid.isAvailable }

    /// Asks for the password if that was never done.
    func allowLidClosed() async {
        let isAllowed = lid.isAllowed ? true : await lid.setUp()
        if isAllowed { options.worksLidClosed = true }
    }

    func removeLidPermission() async {
        await lid.removePermission()
        guard !lid.isAllowed else { return }
        options.worksLidClosed = false
    }

    /// Brings the guard and the display in line with the session.
    private func syncLid() {
        let isWanted = worksLidClosed && isAwake
        if isWanted, lid.problem == nil { lid.turnOn() } else if !isWanted, lid.isOn { letLidSleep() }
        let isShut = isWanted && isShutAlone
        guard isShut != isLidShut else { return }
        isLidShut = isShut
        takeHolds()
        if isShut { system.lid.sleepDisplay() } else if !system.lid.isLidClosed() { system.lid.wakeDisplay() }
    }

    private func letLidSleep() {
        lid.turnOff(sleepsNow: isShutAlone)
    }

    /// Closed with no other display: nobody is at it, so it sleeps once
    /// nothing keeps it awake.
    private var isShutAlone: Bool { system.lid.isLidClosed() && system.hasExternalDisplay() == false }

    /// Lets go of everything the session holds.
    private func finish() {
        cancelEnd?()
        cancelEnd = nil
        cancelGrace?()
        cancelGrace = nil
        grace = KeepAwakePowerGrace()
        releaseHolds()
        isLidShut = false
        session = nil
    }

    private func save() {
        guard let session, !session.isAutomatic else { return saved.set("session", nil) }
        saved.encode("session", SavedSession(end: session.end))
    }

    // MARK: Deciding

    /// Looks at everything that matters again and does what it calls for.
    /// Runs when something changes, never on a clock of its own.
    func evaluate() {
        guard isStarted else { return }
        lastPower = system.power() ?? lastPower
        syncObservers()
        let now = system.now()

        if session != nil, let reason = floorMessage(starting: false) {
            close(message: reason)
            system.notice(reason)
            return
        }

        let isPluggedIn = lastPower?.isPluggedIn ?? true
        let graceEnd = grace.deadline(
            wasPluggedIn: lastPluggedIn, isPluggedIn: isPluggedIn,
            delay: session == nil ? 0 : TimeInterval(options.unplugGrace), now: now
        )
        lastPluggedIn = isPluggedIn
        let hadPower = countsAsPluggedIn
        countsAsPluggedIn = isPluggedIn || graceEnd != nil
        let lostPower = hadPower && !countsAsPluggedIn
        cancelGrace?()
        cancelGrace = graceEnd.map { system.schedule($0) { [weak self] in self?.evaluate() } }

        if lostPower, options.endsWhenUnplugged, session != nil {
            let reason = "Keep Awake ended: your Mac is on battery."
            isSuppressed = rulesHold()
            close(message: reason)
            system.notice(reason)
            return
        }

        let matching = matchingRules()
        let isSatisfied = KeepAwakeMath.isSatisfied(
            matching: matching, enabled: options.usableRules, requiresAll: options.requiresAll
        )
        if !isSatisfied { isSuppressed = false }

        if let end = session?.end, end <= now {
            // Its time is up, but the rules may still want the Mac awake.
            guard isSatisfied, !isSuppressed else { return close(message: nil) }
            session = Session(rules: matching)
            save()
        }
        if session?.isAutomatic == true {
            guard isSatisfied else { return close(message: nil) }
            if session?.rules != matching { session?.rules = matching }
        } else if session == nil, isSatisfied, !isSuppressed, floorMessage(starting: true) == nil {
            message = nil
            session = Session(rules: matching)
            syncObservers()
        }
        guard session != nil else { return }

        // Closing the lid locks the screen, so a session meant for a closed
        // lid carries on.
        let isPaused = options.pausesWhenLocked && !worksLidClosed && system.isLocked()
        if session?.isPaused != isPaused { session?.isPaused = isPaused }
        isPaused ? releaseHolds() : takeHolds()
        syncLid()

        cancelEnd?()
        cancelEnd = session?.end.map { system.schedule($0) { [weak self] in self?.evaluate() } }
    }

    private func rulesHold() -> Bool {
        KeepAwakeMath.isSatisfied(
            matching: matchingRules(), enabled: options.usableRules, requiresAll: options.requiresAll
        )
    }

    private func matchingRules() -> Set<KeepAwakeRule> {
        options.usableRules.filter { rule in
            switch rule {
            case .agents:
                let agents = system.agents()
                return agents.isWorking || (options.countsWaitingAgents && agents.isWaiting)
            case .apps:
                return !system.runningApps().isDisjoint(with: options.apps)
            case .power:
                return countsAsPluggedIn
            case .display:
                // Unreadable for a moment while displays change: keep the last.
                if let connected = system.hasExternalDisplay() { lastExternalDisplay = connected }
                return lastExternalDisplay ?? false
            }
        }
    }

    private func floorMessage(starting: Bool) -> String? {
        guard KeepAwakeMath.isBelowFloor(lastPower, floor: options.batteryFloor), let percent = lastPower?.percent
        else { return nil }
        return starting
            ? "Battery is at \(percent)%. Plug in, or lower the limit in Settings."
            : "Keep Awake ended: battery is at \(percent)%."
    }

    // MARK: Holding

    private func takeHolds() {
        if systemHold == nil { systemHold = system.hold(.system) }
        guard systemHold != nil else {
            isSuppressed = rulesHold()
            return close(message: "macOS wouldn't keep the Mac awake.")
        }
        let wantsDisplay = !isLidShut && (session?.isAutomatic == true ? options.rulesKeepDisplayOn : options.keepsDisplayOn)
        if wantsDisplay, displayHold == nil {
            displayHold = system.hold(.display)
        } else if !wantsDisplay, let hold = displayHold {
            system.release(hold)
            displayHold = nil
        }
    }

    private func releaseHolds() {
        for hold in [systemHold, displayHold].compactMap({ $0 }) { system.release(hold) }
        systemHold = nil
        displayHold = nil
    }

    /// Watches only what the rules and the running session depend on.
    private func syncObservers() {
        var wanted = Set<KeepAwakeSystem.Source>()
        let rules = options.usableRules
        if rules.contains(.agents) { wanted.insert(.agents) }
        if rules.contains(.apps) { wanted.insert(.apps) }
        if rules.contains(.display) { wanted.insert(.display) }
        if rules.contains(.power) || (session != nil && (options.batteryFloor > 0 || options.endsWhenUnplugged)) {
            wanted.insert(.power)
        }
        // Too low to start: the charger is what they wait for.
        if session == nil, !rules.isEmpty, KeepAwakeMath.isBelowFloor(lastPower, floor: options.batteryFloor) {
            wanted.insert(.power)
        }
        if session != nil, options.pausesWhenLocked, !worksLidClosed { wanted.insert(.lock) }
        if session != nil, worksLidClosed { wanted.formUnion([.lid, .display]) }
        for (source, cancel) in observers where !wanted.contains(source) {
            cancel()
            observers[source] = nil
        }
        for source in wanted where observers[source] == nil {
            observers[source] = system.observe(source) { [weak self] in self?.evaluate() }
        }
    }

    /// Whether this Mac runs on a battery at all, for the options about it.
    var hasBattery: Bool { system.power()?.percent != nil }

    // MARK: Closed notch

    var closedActivity: ToolClosedActivity? {
        guard let session, !session.isPaused else { return nil }
        switch options.closedNotch {
        case .never: return nil
        case .mine where session.isAutomatic: return nil
        default: break
        }
        return ToolClosedActivity(
            feature: .keepAwake, symbol: "cup.and.saucer.fill",
            text: session.end == nil ? "On" : nil, priority: .ambient, endsAt: session.end
        )
    }
}
