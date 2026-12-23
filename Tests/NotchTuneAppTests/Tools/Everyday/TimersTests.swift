import AppKit
import SwiftUI
import Testing
@testable import NotchTuneApp

@MainActor
struct TimersTests {
    @MainActor
    final class Rig {
        let clock = EverydayTestClock()
        var sounds = 0, opens = 0, closes: [Bool] = [], asks = 0
        var isMuted = false, canOpen = true
        var notifications: [UUID: TimerNotification] = [:]
        var allowed: (@MainActor () -> Void)?
        var store: TimersStore

        init(_ defaults: UserDefaults) {
            store = TimersStore(defaults: defaults, system: .init(
                now: { Date() }, schedule: { _, _ in {} }, playSound: { _ in }, isMuted: { false },
                openNotch: { false }, closeNotch: { _ in }, askForNotifications: {},
                addNotification: { _ in }, removeNotifications: { _ in }
            ))
            relaunch(defaults)
        }

        var system: TimersSystem {
            TimersSystem(
                now: { [clock] in clock.now }, schedule: { [clock] in clock.schedule($0, $1) },
                playSound: { [weak self] _ in self?.sounds += 1 },
                isMuted: { [weak self] in self?.isMuted ?? true },
                openNotch: { [weak self] in
                    guard let self, canOpen else { return false }
                    opens += 1
                    return true
                },
                closeNotch: { [weak self] in self?.closes.append($0) },
                askForNotifications: { [weak self] in self?.asks += 1 },
                addNotification: { [weak self] in self?.notifications[$0.id] = $0 },
                removeNotifications: { [weak self] in $0.forEach { self?.notifications[$0] = nil } },
                whenNotificationsAllowed: { [weak self] in
                    self?.allowed = $0
                    return { self?.allowed = nil }
                }
            )
        }

        func relaunch(_ defaults: UserDefaults) {
            store = TimersStore(defaults: defaults, system: system)
            store.start()
        }
    }

    // MARK: Models

    @Test(arguments: [
        ("25", 1500), ("7:30", 450), ("1:15:00", 4500), ("90s", 90), ("1h30", 5400), ("1.5 h", 5400),
        ("1,5h", 5400), ("2 hours 5 min", 7500), ("2m15", 135), (" 10 M ", 600), ("0.5", 30),
    ])
    func typedDurations(_ text: String, _ seconds: Double) {
        #expect(TimerDurationParser.seconds(from: text) == seconds)
    }

    @Test(arguments: ["", "abc", "0", "-5", "7:60", "1:2:3:4", "25h", "5m2h", "1h30m20", "5 parsecs", "::", "٣:٣٠x"])
    func notDurations(_ text: String) {
        if text == "1h30m20" {
            // Seconds may follow minutes without their letter.
            #expect(TimerDurationParser.seconds(from: text) == 5420)
        } else {
            #expect(TimerDurationParser.seconds(from: text) == nil)
        }
    }

    @Test
    func textRoundsTheRightWay() {
        #expect(TimerText.countdown(299.2) == "5:00")
        #expect(TimerText.countdown(0) == "0:00")
        #expect(TimerText.countdown(3899) == "1:04:59")
        #expect(TimerText.stopwatch(59.9) == "0:59")
        #expect(TimerText.countdown(.infinity) == "0:00")
        #expect(TimerText.short(5400) == "1h 30m")
        #expect(TimerText.spoken(3660) == "1 hour, 1 minute")
    }

    @Test
    func pausingAddingAndResumingKeepsTheTime() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        var item = TimerItem.countdown(300, now: start)
        item.pause(at: start + 60)
        #expect(item.reading(at: start + 5000) == 240)
        item.add(60, at: start + 5000)
        item.resume(at: start + 5000)
        #expect(item.endsAt == start + 5300)
        #expect(item.duration == 360)
        item.add(90 * 3600, at: start + 5000)
        #expect(item.reading(at: start + 5000) == 24 * 3600)
    }

    @Test
    func aFocusSessionRunsItsRounds() {
        var now = Date(timeIntervalSince1970: 1_000_000)
        let plan = FocusPlan(focusMinutes: 10, shortBreakMinutes: 2, longBreakMinutes: 5, longBreakEvery: 2, rounds: 3)
        #expect(plan.totalMinutes == 37)
        var item = TimerItem.focus(plan, now: now)
        var phases: [FocusPhase] = []
        while !item.isSessionDone, phases.count < 20 {
            phases.append(item.phase)
            now = item.endsAt!
            item.finishIfDue(at: now)
            item.startNext(at: now)
        }
        #expect(phases == [.focus, .shortBreak, .focus, .longBreak, .focus])
        #expect(item.focusesDone == 3)
    }

    @Test
    func snoozingARoundDoesNotCountItTwice() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        var item = TimerItem.focus(FocusPlan(), now: start)
        item.finishIfDue(at: start + 1500)
        item.add(60, at: start + 1500)
        item.finishIfDue(at: start + 1560)
        #expect(item.focusesDone == 1)
    }

    @Test
    func theWheelTurnsWithTheHand() {
        let wheel = TimerWheel(width: 400, spacing: 9)
        // True to size under the needle, closer together at the sides.
        #expect(abs(wheel.x(9) - 9) < 0.1)
        #expect(wheel.x(209) - wheel.x(200) < 8)
        #expect(abs(wheel.x(wheel.reach) - 200) < 0.01)
        for x in [-199.0, -40, 0, 3, 150] { #expect(abs(wheel.x(wheel.along(x)) - x) < 0.01) }
        // Off the side it keeps turning, no faster.
        #expect(abs((wheel.along(203) - wheel.along(200)) - (wheel.along(200) - wheel.along(197))) < 1)
        #expect(wheel.along(260) - wheel.along(250) > 9 && wheel.along(-260) == -wheel.along(260))
        #expect(TimerRulerScale.moving(10, by: -18) == 12)
        #expect(TimerRulerScale.moving(1, by: 900) == 1)
        #expect(TimerRulerScale.moving(.nan, by: 1) == 1)
        #expect(TimerRulerScale.label(75) == "1h15")
    }

    /// The hand gets all of the wheel, not only a strip as high as a knob.
    @Test
    func theWheelIsTakenAnywhereAndLetsGo() throws {
        var minutes = 25
        let host = NSHostingView(rootView: TimerRuler(
            minutes: Binding(get: { minutes }, set: { minutes = $0 }), label: "Minutes"
        ).frame(width: 300))
        host.frame = CGRect(x: 0, y: 0, width: 300, height: TimerRuler.height)
        host.layoutSubtreeIfNeeded()
        func find(_ view: NSView) -> TimerRulerControl? {
            view as? TimerRulerControl ?? view.subviews.lazy.compactMap(find).first
        }
        let control = try #require(find(host))
        #expect(control.frame.size == CGSize(width: 300, height: TimerRuler.height))

        var turns: [Double?] = []
        control.onTurn = { position, _ in turns.append(position) }
        func scroll(_ x: Int64, phase: Int64 = 0, momentum: Int64 = 0) throws {
            let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: 0, wheel3: 0))
            event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: x)
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
            control.scrollWheel(with: try #require(NSEvent(cgEvent: event)))
        }
        try scroll(-4, phase: 1)
        try scroll(-6, phase: 2)
        #expect(turns.count == 2 && turns.allSatisfy { $0 != nil })
        // The hand lifts, going nowhere; what it was given carries on.
        try scroll(0, phase: 4)
        #expect(turns.last == .some(nil))
        let left = turns.compactMap(\.self).last ?? 0
        try scroll(-9, momentum: 1)
        #expect(abs((turns.compactMap(\.self).last ?? 0) - left - 1) < 0.01, "from where it was, not from the minute")
        try scroll(0, momentum: 3)
        #expect(turns.last == .some(nil))
        try scroll(-6, phase: 2)
        _ = control.accessibilityPerformIncrement()
        #expect(turns.last == .some(nil), "a step shows the minute it's on")
    }

    @Test
    func theDialHasANumberInSightForAnyLength() {
        #expect(TimerDialScale.minutes.number(at: 75) == "1h15")
        #expect(TimerDialScale.counting(down: 90).number(at: 6) == "0:30")
        #expect(TimerDialScale.counting(down: 90).number(at: 12) == "1")
        for duration in [1.0, 60, 90, 180, 181, 1200, 1500, 7200, 86_400] {
            let scale = TimerDialScale.counting(down: duration)
            // On the narrowest dial there is, half of it holds one.
            #expect(CGFloat(scale.major) * 7 <= TimerWheel(width: 84, spacing: 7).reach, "\(duration)")
            #expect(Double(scale.last ?? 0) * scale.unit >= duration)
        }
    }

    @Test
    func playStartsWhatIsTyped() {
        #expect(TimerSetter.length(typed: "7:30", last: 300) == 450)
        #expect(TimerSetter.length(typed: "5:00", last: 300) == 300)
        #expect(TimerSetter.length(typed: "soon", last: 300) == 300)
        #expect(TimerSetter.length(typed: "", last: 300) == 300)
        // Untouched, the field reads back as what it shows.
        for seconds in [5, 45, 300, 4500, 86_400] {
            #expect(TimerSetter.length(typed: TimerText.countdown(Double(seconds)), last: seconds) == seconds)
        }
    }

    // MARK: Store

    @Test
    func aTimerEndsRingsAndOpensTheNotch() {
        withScratchDefaults { defaults in
            let rig = Rig(defaults)
            rig.store.startCountdown(300, label: "  Tea ")
            #expect(rig.asks == 1)
            let id = rig.store.items[0].id
            #expect(rig.notifications[id]?.title == "Tea")
            #expect(rig.notifications[id]?.date == rig.clock.now + 300)
            #expect(rig.store.closedActivity?.endsAt == rig.clock.now + 300)
            #expect(rig.clock.pending == 1, "one wait, no ticking")
            rig.clock.advance(299)
            #expect(rig.sounds == 0)
            rig.clock.advance(1)
            #expect(rig.store.items[0].isFinished)
            #expect(rig.sounds == 1 && rig.opens == 1 && rig.store.isRinging)
            #expect(rig.store.closedActivity?.priority == .alert)
            rig.clock.advance(5)
            #expect(rig.sounds == 3)
            rig.store.remove(id)
            #expect(!rig.store.isRinging)
            #expect(rig.closes == [false], "the notch it opened closes with it")
            #expect(rig.notifications.isEmpty)
            rig.clock.advance(60)
            #expect(rig.sounds == 3)
        }
    }

    @Test
    func turningTheRingOffSilencesOneThatRings() {
        withScratchDefaults { defaults in
            let rig = Rig(defaults)
            for mode in [TimerSoundMode.off, .once] {
                rig.store.options.soundMode = .untilDismissed
                rig.store.startCountdown(60)
                rig.clock.advance(60)
                #expect(rig.store.isRinging)
                let sounds = rig.sounds
                rig.store.options.soundMode = mode
                rig.store.soundModeChanged()
                #expect(!rig.store.isRinging)
                rig.clock.advance(60)
                #expect(rig.sounds == sounds)
                rig.store.items.forEach { rig.store.remove($0.id) }
            }
        }
    }

    @Test
    func anIgnoredTimerStopsRingingAndLetsTheNotchClose() {
        withScratchDefaults { defaults in
            let rig = Rig(defaults)
            rig.store.startCountdown(60)
            rig.clock.advance(60 + TimersStore.openLimit)
            #expect(rig.closes == [true])
            rig.clock.advance(3600)
            #expect(!rig.store.isRinging)
            #expect(Double(rig.sounds) <= TimersStore.ringLimit / TimersStore.ringInterval + 1)
            #expect(rig.clock.pending == 0)
        }
    }

    @Test
    func aTimerThatEndedDuringSleepRingsOnceOnWaking() {
        withScratchDefaults { defaults in
            let rig = Rig(defaults)
            rig.store.options.startsNextRound = true
            rig.store.startCountdown(60)
            rig.store.startFocus()
            rig.clock.sleep(2 * 3600)
            #expect(rig.store.items.map(\.isFinished) == [true, true], "no round runs by itself after a long sleep")
            #expect(rig.sounds == 1 && rig.opens == 0 && !rig.store.isRinging)
            rig.clock.advance(60)
            #expect(rig.sounds == 1)
            // Back within a minute, it rings as usual.
            rig.store.items.forEach { rig.store.remove($0.id) }
            rig.store.startCountdown(60)
            rig.clock.sleep(90)
            #expect(rig.sounds == 2 && rig.opens == 1 && rig.store.isRinging)
        }
    }

    /// macOS turns notifications down until its question is answered, which
    /// the first timer asks.
    @Test
    func theFirstTimersNotificationIsSetOnceAllowed() {
        withScratchDefaults { defaults in
            let rig = Rig(defaults)
            rig.store.startCountdown(300)
            rig.store.startStopwatch()
            rig.notifications = [:]
            rig.allowed?()
            #expect(Array(rig.notifications.keys) == [rig.store.items[0].id])
            rig.store.options.notifies = false
            rig.notifications = [:]
            rig.allowed?()
            #expect(rig.notifications.isEmpty)
            rig.store.stop()
            #expect(rig.allowed == nil, "off is off")
        }
    }

    @Test
    func soundOptionsHold() {
        withScratchDefaults { defaults in
            let rig = Rig(defaults)
            rig.store.options.soundMode = .off
            rig.store.options.endStyle = .closedNotch
            rig.store.startCountdown(10)
            rig.clock.advance(10)
            #expect(rig.sounds == 0 && rig.opens == 0)
            rig.store.options.soundMode = .once
            rig.store.restart(rig.store.items[0].id)
            rig.clock.advance(60)
            #expect(rig.sounds == 1)
            rig.isMuted = true
            rig.store.restart(rig.store.items[0].id)
            rig.clock.advance(60)
            #expect(rig.sounds == 1, "muting NotchTune mutes timers")
        }
    }

    @Test
    func timersSurviveARelaunch() {
        withScratchDefaults { defaults in
            let rig = Rig(defaults)
            rig.store.startCountdown(600, label: "Long")
            rig.store.startCountdown(60)
            rig.store.startCountdown(300)
            rig.store.togglePause(rig.store.items[2].id)
            rig.store.suspend()
            #expect(rig.clock.pending == 0)
            #expect(rig.notifications.count == 2, "macOS still tells you while NotchTune is closed")
            rig.clock.advance(200)
            rig.relaunch(defaults)
            #expect(rig.store.items.count == 3)
            #expect(rig.store.items[0].reading(at: rig.clock.now) == 400)
            #expect(rig.store.items[1].isFinished)
            #expect(rig.sounds == 0 && rig.opens == 0, "ended over a minute ago: shown, not rung")
            #expect(rig.store.items[2].reading(at: rig.clock.now) == 300)
            rig.clock.advance(400)
            #expect(rig.opens == 1)
            rig.store.suspend()
            rig.clock.advance(13 * 3600)
            rig.relaunch(defaults)
            #expect(rig.store.items.map(\.isPaused) == [true], "old ended ones are gone")
        }
    }

    /// A running stopwatch hands the notch its start, so the pill counts up
    /// without the store ticking; a countdown beside it takes the pill.
    @Test
    func aStopwatchShowsItsTimeInTheClosedNotch() {
        withScratchDefaults { defaults in
            let rig = Rig(defaults)
            rig.store.startStopwatch()
            let activity = rig.store.closedActivity
            #expect(activity?.symbol == "stopwatch" && activity?.priority == .ambient)
            #expect(activity?.startedAt == rig.clock.now && activity?.endsAt == nil)
            rig.store.startCountdown(300)
            #expect(rig.store.closedActivity?.endsAt == rig.clock.now + 300)
            #expect(rig.store.closedActivity?.startedAt == nil)
        }
    }

    @Test
    func turningOffLeavesNothing() {
        withScratchDefaults { defaults in
            let rig = Rig(defaults)
            rig.store.startCountdown(60)
            rig.store.startStopwatch()
            rig.store.stop()
            #expect(rig.store.items.isEmpty && rig.notifications.isEmpty && rig.clock.pending == 0)
            #expect(rig.store.closedActivity == nil)
            #expect(defaults.object(forKey: "tools.timers.items") == nil)
            rig.store.startCountdown(60)
            #expect(rig.store.items.isEmpty, "off is off")
        }
    }

    @Test
    func aRoundsNotificationSaysWhetherTheNextOneWaits() {
        withScratchDefaults { defaults in
            let rig = Rig(defaults)
            rig.store.startFocus()
            let id = rig.store.items[0].id
            #expect(rig.notifications[id]?.body == "Next: break for 5 min.")
            rig.store.options.startsNextRound = true
            rig.store.startsNextRoundChanged()
            #expect(rig.notifications[id]?.body == "Break for 5 min, starting now.")
        }
    }

    @Test
    func focusRoundsWaitOrCarryOn() {
        withScratchDefaults { defaults in
            let rig = Rig(defaults)
            rig.store.options.plan = FocusPlan(focusMinutes: 10, shortBreakMinutes: 2, rounds: 2)
            rig.store.startFocus()
            rig.clock.advance(600)
            #expect(rig.store.items[0].canStartNext)
            #expect(rig.store.closedActivity?.text == "Break")
            rig.store.startNext(rig.store.items[0].id)
            #expect(rig.store.items[0].phase == .shortBreak)
            #expect(!rig.store.isRinging)
            rig.store.options.startsNextRound = true
            rig.clock.advance(120)
            #expect(rig.store.items[0].phase == .focus && rig.store.items[0].isRunning)
            rig.clock.advance(600)
            #expect(rig.store.items[0].isSessionDone)
            #expect(rig.store.closedActivity?.text == "Done", "no break follows the last round")
        }
    }

    @Test
    func muchAtOnce() {
        withScratchDefaults { defaults in
            let rig = Rig(defaults)
            for _ in 0..<20 { rig.store.startCountdown(60) }
            #expect(rig.store.items.count == TimersStore.limit && !rig.store.canAdd)
            rig.store.togglePauseAll()
            #expect(!rig.store.items.contains { !$0.isPaused })
            #expect(rig.notifications.isEmpty, "a paused timer has no end to announce")
            rig.store.togglePauseAll()
            #expect(!rig.store.items.contains { !$0.isRunning })
            #expect(rig.notifications.count == TimersStore.limit)
        }
    }

    @Test
    func damagedOptionsFallBack() {
        withScratchDefaults { defaults in
            for (key, value) in [
                "lastSeconds": -5, "lastKind": "nope", "presets": [0, -1], "sound": 7, "endStyle": "x",
                "focusPlan": Data([1, 2]), "items": Data([3]), "notifies": "maybe",
            ] as [String: Any] { defaults.set(value, forKey: "tools.timers." + key) }
            let rig = Rig(defaults)
            #expect(rig.store.items.isEmpty)
            let options = rig.store.options
            #expect(options.lastSeconds == 300 && options.lastKind == .timer)
            #expect(options.presets == TimerOptions.defaultPresets)
            #expect(options.soundMode == .untilDismissed && options.endStyle == .openNotch && options.plan == FocusPlan())
            #expect(options.notifies)
        }
    }

    @Test
    func presetsParse() {
        #expect(TimerOptions.presets(from: "25, 5, 5, 1h30, 90s") == [90, 300, 1500, 5400])
        #expect(TimerOptions.presets(from: "5, soon") == nil)
        #expect(TimerOptions.presets(from: " , ") == nil)
    }

    @Test
    func moduleTakesAndGivesUpItsShortcuts() {
        withScratchDefaults { defaults in
            let taken = EverydayBox(0)
            let rig = Rig(defaults)
            let context = everydayContext(defaults)
            let module = TimersModule(context, shortcuts: quietShortcuts(taken: taken)) { _ in rig.system }
            module.start()
            #expect(taken.value == 0, "no shortcut unless one is set")
            ToolShortcutCenter.save(ToolShortcut(keyCode: 17, modifiers: [.command, .option]), .timers, "start", in: defaults)
            module.registerShortcuts()
            #expect(taken.value == 1)
            module.stop()
            #expect(taken.value == 0)
        }
    }

    // MARK: Looks

    @Test
    func rendersEveryState() throws {
        try withScratchDefaults { defaults in
            let rig = Rig(defaults)
            @MainActor func render(_ name: String) throws -> CGSize {
                try renderToolView(TimersCard(store: rig.store, isLive: false), name: "timers-\(name)")
            }
            rig.store.options.lastSeconds = 1500
            let empty = try render("empty")
            rig.store.options.lastSeconds = 9000
            if isReviewingRenders { _ = try render("long") }
            rig.store.options.lastKind = .focus
            let focus = try render("focus")
            rig.store.options.lastKind = .stopwatch
            let stopwatch = try render("stopwatch")
            #expect(empty.height == focus.height && focus.height == stopwatch.height, "switching kind moves nothing")
            rig.store.options.lastKind = .timer
            rig.store.startCountdown(420, label: "Tea")
            let one = try render("one")
            #expect(one.height < empty.height)
            rig.store.startFocus()
            rig.store.startStopwatch()
            rig.clock.advance(192)
            rig.store.togglePause(rig.store.items[2].id)
            if isReviewingRenders { _ = try render("running") }
            rig.store.items.forEach { rig.store.remove($0.id) }
            rig.store.options.plan = FocusPlan(focusMinutes: 4, rounds: 2)
            rig.store.startCountdown(120, label: "Pasta")
            rig.store.startFocus()
            rig.clock.advance(240)
            if isReviewingRenders { _ = try render("ended") }
        }
    }

    @Test
    func rendersSettings() throws {
        try withScratchDefaults { defaults in
            let rig = Rig(defaults)
            let view = VStack(spacing: 0) { TimersSettings(store: rig.store, defaults: defaults) {} }
            let size = try renderToolView(view, name: "timers-settings", width: 560)
            #expect(size.height > 300)
        }
    }
}

@MainActor
struct EverydayClockTests {
    @MainActor
    private final class Bench {
        var now = Date()
        var calls = 0
        let workspace = NotificationCenter(), local = NotificationCenter()

        func wait(_ seconds: TimeInterval) -> EverydayCancel {
            EverydayClock.call(at: now + seconds, now: { self.now }, workspace: workspace, local: local) { self.calls += 1 }
        }
        func wake() { workspace.post(name: NSWorkspace.didWakeNotification, object: nil) }
        func clockChanged() { local.post(name: .NSSystemClockDidChange, object: nil) }
    }

    /// A run loop timer doesn't count the time spent asleep.
    @Test
    func whatCameDueAsleepRunsOnceOnWaking() {
        let bench = Bench()
        let cancel = bench.wait(3600)
        bench.now += 600
        bench.wake()
        #expect(bench.calls == 0)
        bench.now += 3600
        bench.wake()
        #expect(bench.calls == 1)
        bench.wake()
        bench.clockChanged()
        #expect(bench.calls == 1)
        cancel()
    }

    @Test
    func aChangedClockMovesIt() async {
        let bench = Bench()
        _ = bench.wait(3600)
        bench.now += 7200
        bench.clockChanged()
        #expect(bench.calls == 1)
        // Now only a moment away: the wait is aimed again.
        _ = bench.wait(3600)
        bench.now += 3599.95
        bench.clockChanged()
        #expect(bench.calls == 1)
        await settleTasks { bench.calls == 2 }
        #expect(bench.calls == 2)
    }

    @Test
    func aCancelledCallNeverRuns() {
        let bench = Bench()
        bench.wait(60)()
        bench.now += 120
        bench.wake()
        bench.clockChanged()
        #expect(bench.calls == 0)
    }
}
