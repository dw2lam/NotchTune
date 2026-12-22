import AppKit
import SwiftUI
import NotchTuneCore
import Testing
@testable import NotchTuneApp

@MainActor
struct KeepAwakeTests {
    @MainActor
    final class Rig {
        let clock = EverydayTestClock()
        var held: [UInt32: KeepAwakeSystem.Assertion] = [:]
        var refusesHolds = false
        var power: KeepAwakePower? = KeepAwakePower(percent: 80, isPluggedIn: true)
        var hasDisplay: Bool? = false
        var apps: Set<String> = []
        var isLocked = false
        var agents = KeepAwakeAgents()
        var observers: [KeepAwakeSystem.Source: @MainActor () -> Void] = [:]
        var notices: [String] = []
        // The lid.
        var hasLid = true, isSleepDisabled = false, isLidClosed = false
        var scripts: [String] = []
        var adminAnswer: LidGuardError?
        /// What the script would do once allowed.
        var adminWorks = true
        /// The password prompt stays up until it's answered.
        var holdsPrompt = false
        private var prompt: CheckedContinuation<Void, Never>?
        func answerPrompt() {
            prompt?.resume()
            prompt = nil
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lid-\(UUID().uuidString)")
        private var nextHold: UInt32 = 0
        private(set) var controller: KeepAwakeController!

        init(_ defaults: UserDefaults, starts: Bool = true) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            relaunch(defaults, starts: starts)
        }

        deinit { try? FileManager.default.removeItem(at: folder) }

        /// A new process: what the last one held and watched went with it.
        func relaunch(_ defaults: UserDefaults, starts: Bool = true) {
            held = [:]
            observers = [:]
            controller = KeepAwakeController(defaults: defaults, system: system)
            if starts { controller.start() }
        }

        func changed(_ source: KeepAwakeSystem.Source) { observers[source]?() }

        var stopFiles: [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).map {
                (try? String(contentsOf: folder.appendingPathComponent($0), encoding: .utf8)) ?? "?"
            }
        }

        var system: KeepAwakeSystem {
            KeepAwakeSystem(
                now: { [clock] in clock.now },
                schedule: { [clock] in clock.schedule($0, $1) },
                hold: { [unowned self] kind in
                    guard !refusesHolds else { return nil }
                    nextHold += 1
                    held[nextHold] = kind
                    return nextHold
                },
                release: { [unowned self] in
                    #expect(held[$0] != nil, "released twice")
                    held[$0] = nil
                },
                power: { [unowned self] in power },
                hasExternalDisplay: { [unowned self] in hasDisplay },
                runningApps: { [unowned self] in apps },
                isLocked: { [unowned self] in isLocked },
                agents: { [unowned self] in agents },
                observe: { [unowned self] source, changed in
                    #expect(observers[source] == nil, "watched twice")
                    observers[source] = changed
                    return { [weak self] in self?.observers[source] = nil }
                },
                notice: { [unowned self] in notices.append($0) },
                lid: LidSystem(
                    hasLid: { [unowned self] in hasLid },
                    isSleepDisabled: { [unowned self] in isSleepDisabled },
                    isLidClosed: { [unowned self] in isLidClosed },
                    runAsAdministrator: { [unowned self] script, _ in
                        scripts.append(script)
                        if holdsPrompt { await withCheckedContinuation { self.prompt = $0 } }
                        if let adminAnswer { throw adminAnswer }
                        if adminWorks { isSleepDisabled = script.contains("disablesleep 1") }
                    },
                    stopFileFolder: { [folder] in folder },
                    now: { [clock] in clock.now },
                    schedule: { [clock] in clock.schedule($0, $1) }
                )
            )
        }

        var isHoldingNothing: Bool { held.isEmpty && observers.isEmpty && clock.pending == 0 }
    }

    // MARK: Rules, pure

    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    @Test
    func typedTimesOfDay() {
        // 15:00 UTC.
        let now = utc.date(from: DateComponents(year: 2026, month: 3, day: 4, hour: 15))!
        func read(_ text: String) -> Int? { KeepAwakeMath.minutesOfDay(from: text, now: now, calendar: utc) }
        #expect(read("5pm") == 17 * 60)
        #expect(read("5:30 PM") == 17 * 60 + 30)
        #expect(read("5:30 p.m.") == 17 * 60 + 30)
        #expect(read("12am") == 0 && read("12pm") == 720)
        #expect(read("17:30") == 17 * 60 + 30 && read("1730") == 17 * 60 + 30)
        #expect(read("5") == 17 * 60, "whichever 5 is next")
        #expect(read("2") == 2 * 60)
        #expect(read("05:00") == 5 * 60 && read("0:15") == 15)
        for bad in ["", "25", "13pm", "5:7", "5:75", "0am", "noon", "5:30:10", "-5"] { #expect(read(bad) == nil, "\(bad)") }
        #expect(KeepAwakeMath.suggestedEnd(after: now, calendar: utc) == 16 * 60)
        #expect(KeepAwakeMath.next(minutesOfDay: 900, after: now, calendar: utc) == now + 86_400, "now is tomorrow's")
    }

    @Test
    func timeLeftReadsRight() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(KeepAwakeMath.left(until: now + 3600, now: now) == "1h")
        #expect(KeepAwakeMath.left(until: now + 3601, now: now) == "1h 1m")
        #expect(KeepAwakeMath.left(until: now + 5, now: now) == "1m")
        #expect(KeepAwakeMath.left(until: now - 5, now: now) == "1m")
        #expect(KeepAwakeMath.tickStart(until: now + 90, now: now) == now - 30)
    }

    @Test
    func agentsPowerAndDisplaysAreJudgedRight() {
        #expect(KeepAwakeMath.hasExternalDisplay(builtInFlags: [true, false]))
        #expect(!KeepAwakeMath.hasExternalDisplay(builtInFlags: [true]))
        #expect(KeepAwakeMath.isBelowFloor(KeepAwakePower(percent: 10, isPluggedIn: false), floor: 10))
        #expect(!KeepAwakeMath.isBelowFloor(KeepAwakePower(percent: 5, isPluggedIn: true), floor: 10))
        #expect(!KeepAwakeMath.isBelowFloor(KeepAwakePower(percent: nil, isPluggedIn: false), floor: 10))
        #expect(!KeepAwakeMath.isBelowFloor(KeepAwakePower(percent: 5, isPluggedIn: false), floor: 0))
        #expect(!KeepAwakeMath.isSatisfied(matching: [], enabled: [], requiresAll: true))
    }

    // MARK: Sessions

    @Test
    func aTimedSessionHoldsThenLetsGo() {
        withScratchDefaults { defaults in
            let rig = Rig(defaults)
            #expect(rig.isHoldingNothing, "idle costs nothing")
            rig.controller.start(minutes: 30)
            #expect(Set(rig.held.values) == [.system, .display])
            #expect(rig.controller.closedActivity?.endsAt == rig.clock.now + 1800)
            rig.controller.extend(minutes: 15)
            rig.controller.options.keepsDisplayOn = false
            #expect(Array(rig.held.values) == [.system])
            rig.clock.advance(44 * 60)
            #expect(rig.controller.isAwake)
            rig.clock.advance(60)
            #expect(rig.controller.session == nil && rig.isHoldingNothing)
            #expect(rig.controller.closedActivity == nil)
        }
    }

    @Test
    func theShortcutRepeatsTheLastLength() {
        withScratchDefaults { defaults in
            let rig = Rig(defaults)
            rig.controller.toggle()
            #expect(rig.controller.session?.end == nil && rig.controller.isAwake)
            rig.controller.toggle()
            #expect(rig.controller.session == nil)
            rig.controller.start(minutes: 120)
            rig.controller.end()
            rig.controller.toggle()
            #expect(rig.controller.session?.end == rig.clock.now + 7200)
        }
    }

    @Test
    func aSessionCarriesOnAfterARelaunch() {
        withScratchDefaults { defaults in
            let rig = Rig(defaults)
            rig.controller.start(minutes: 60)
            let end = rig.controller.session?.end
            rig.controller.prepareForQuit()
            #expect(rig.isHoldingNothing)
            rig.clock.advance(600)
            rig.relaunch(defaults)
            #expect(rig.controller.session?.end == end && !rig.held.isEmpty)
            rig.controller.prepareForQuit()
            rig.clock.advance(3600)
            rig.relaunch(defaults)
            #expect(rig.controller.session == nil, "it ended meanwhile")
            rig.controller.start(minutes: 0)
            rig.controller.end()
            rig.relaunch(defaults)
            #expect(rig.controller.session == nil, "ended by hand stays ended")
        }
    }

    @Test
    func turningOffLetsGoOfEverything() {
        withScratchDefaults { defaults in
            let rig = Rig(defaults)
            rig.controller.options.rules = [.agents, .apps, .display, .power]
            rig.controller.options.apps = ["com.example.render"]
            rig.controller.options.pausesWhenLocked = true
            rig.controller.start(minutes: 60)
            #expect(rig.observers.count == 5)
            rig.controller.stop()
            #expect(rig.isHoldingNothing)
            rig.controller.options.rules = [.power]
            rig.controller.start(minutes: 5)
            #expect(rig.held.isEmpty, "off is off")
            rig.relaunch(defaults, starts: false)
            #expect(rig.isHoldingNothing, "making it does nothing")
        }
    }

    @Test
    func macOSRefusingIsSaid() {
        withScratchDefaults { defaults in
            let rig = Rig(defaults)
            rig.refusesHolds = true
            rig.controller.start(minutes: 60)
            #expect(rig.controller.session == nil && rig.controller.message != nil && rig.isHoldingNothing)
        }
    }

    @Test
    func theBatteryFloorEndsAndRefuses() {
        withScratchDefaults { defaults in
            let rig = Rig(defaults)
            rig.controller.start(minutes: 0)
            rig.power = KeepAwakePower(percent: 11, isPluggedIn: false)
            rig.changed(.power)
            #expect(rig.controller.isAwake)
            rig.power = KeepAwakePower(percent: 10, isPluggedIn: false)
            rig.changed(.power)
            #expect(rig.controller.session == nil && rig.notices.count == 1 && rig.isHoldingNothing)
            rig.controller.start(minutes: 30)
            #expect(rig.controller.session == nil && rig.controller.message?.contains("10%") == true)
            rig.power = nil
            rig.controller.options.batteryFloor = 0
            rig.controller.start(minutes: 30)
            #expect(rig.controller.isAwake, "no limit, no refusal")
        }
    }

    /// Below the limit with no session, the rules wait for the charger.
    @Test
    func rulesStartOncePluggedInAgain() {
        withScratchDefaults { defaults in
            let rig = Rig(defaults)
            rig.controller.options.rules = [.agents]
            rig.power = KeepAwakePower(percent: 5, isPluggedIn: false)
            rig.agents.isWorking = true
            rig.changed(.agents)
            #expect(rig.controller.session == nil)
            rig.power = KeepAwakePower(percent: 5, isPluggedIn: true)
            rig.changed(.power)
            #expect(rig.controller.session?.rules == [.agents])
            rig.power = KeepAwakePower(percent: 5, isPluggedIn: false)
            rig.changed(.power)
            #expect(rig.controller.session == nil && rig.notices.count == 1)
            rig.power = KeepAwakePower(percent: 50, isPluggedIn: true)
            rig.changed(.power)
            #expect(rig.controller.isAwake)
            rig.agents.isWorking = false
            rig.changed(.agents)
            #expect(Set(rig.observers.keys) == [.agents], "nothing to wait for, nothing watched")
        }
    }

    @Test
    func unpluggingWaitsThenEnds() {
        withScratchDefaults { defaults in
            let rig = Rig(defaults)
            rig.controller.options.endsWhenUnplugged = true
            rig.controller.options.unplugGrace = 30
            rig.controller.start(minutes: 0)
            rig.power?.isPluggedIn = false
            rig.changed(.power)
            rig.clock.advance(20)
            #expect(rig.controller.isAwake)
            rig.power?.isPluggedIn = true
            rig.changed(.power)
            rig.clock.advance(60)
            #expect(rig.controller.isAwake, "back in time")
            rig.power?.isPluggedIn = false
            rig.changed(.power)
            rig.clock.advance(29)
            rig.changed(.power)
            #expect(rig.controller.isAwake)
            rig.clock.advance(1)
            #expect(rig.controller.session == nil && rig.notices.count == 1)
            rig.controller.start(minutes: 0)
            #expect(rig.controller.isAwake, "started on battery on purpose")
            rig.changed(.power)
            #expect(rig.controller.isAwake)
        }
    }

    // MARK: Rules, live

    @Test
    func agentsKeepItAwakeWhileTheyWork() {
        withScratchDefaults { defaults in
            let rig = Rig(defaults)
            rig.controller.options.rules = [.agents]
            #expect(rig.controller.session == nil && Set(rig.observers.keys) == [.agents])
            rig.agents.isWorking = true
            rig.changed(.agents)
            #expect(rig.controller.session?.rules == [.agents])
            #expect(Array(rig.held.values) == [.system], "the display may sleep by default")
            #expect(rig.controller.closedActivity == nil, "only sessions the user started, by default")
            rig.controller.options.closedNotch = .always
            #expect(rig.controller.closedActivity?.priority == .ambient)
            rig.agents = KeepAwakeAgents(isWorking: false, isWaiting: true)
            rig.changed(.agents)
            #expect(rig.controller.isAwake)
            rig.controller.options.countsWaitingAgents = false
            #expect(rig.controller.session == nil && rig.held.isEmpty)
        }
    }

    /// The real reading of the real session list; nothing is held.
    @Test
    func theSessionListIsFollowed() async throws {
        let name = "notchtune.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: scratchSuite(name))!
        defer { defaults.removePersistentDomain(forName: scratchSuite(name)) }
        let context = everydayContext(defaults)
        let model = AppModel()
        context.model = model
        func session(_ phase: SessionPhase, _ origin: SessionOrigin = .live) -> AgentSession {
            var session = AgentSession(
                id: "s", title: "s", tool: .codex, origin: origin,
                attachmentState: .attached, phase: phase, summary: "", updatedAt: .now
            )
            session.isProcessAlive = true
            return session
        }
        let system = KeepAwakeSystem.live(context)
        #expect(system.agents() == KeepAwakeAgents())
        model.state = SessionState(sessions: [session(.running, .demo)])
        #expect(!system.agents().isWorking, "the demo doesn't keep a Mac awake")
        let changes = EverydayBox(0)
        let cancel = system.observe(.agents) { changes.value += 1 }
        model.state = SessionState(sessions: [session(.running)])
        #expect(system.agents() == KeepAwakeAgents(isWorking: true))
        for _ in 0..<40 where changes.value == 0 { try await Task.sleep(for: .milliseconds(200)) }
        #expect(changes.value == 1)
        cancel()
    }

    /// A closed SSH connection never says its session ended.
    @Test
    func aSilentRemoteSessionStopsCounting() {
        withScratchDefaults { defaults in
            let context = everydayContext(defaults), clock = EverydayTestClock(), model = AppModel()
            context.model = model
            func session(_ id: String, isRemote: Bool, at date: Date) -> AgentSession {
                var session = AgentSession(
                    id: id, title: id, tool: .codex, origin: .live,
                    attachmentState: .attached, phase: .running, summary: "", updatedAt: date
                )
                session.isProcessAlive = true
                session.isRemote = isRemote
                return session
            }
            let system = KeepAwakeSystem.live(context, now: { clock.now }, schedule: { clock.schedule($0, $1) })
            model.state = SessionState(sessions: [session("far", isRemote: true, at: clock.now)])
            #expect(system.agents().isWorking)
            let changes = EverydayBox(0)
            let cancel = system.observe(.agents) { changes.value += 1 }
            #expect(clock.pending == 1, "one look when it runs out, no ticking")
            clock.advance(29 * 60)
            #expect(system.agents().isWorking && changes.value == 0)
            clock.advance(2 * 60)
            #expect(!system.agents().isWorking && changes.value == 1 && clock.pending == 0)
            cancel()
            // One on this Mac is seen by its process, however quiet it is.
            model.state = SessionState(sessions: [session("near", isRemote: false, at: clock.now - 7200)])
            #expect(system.agents().isWorking)
        }
    }

    @Test
    func endingByHandHoldsUntilTheRuleLetsGo() {
        withScratchDefaults { defaults in
            let rig = Rig(defaults)
            rig.controller.options.apps = ["com.example.render"]
            rig.controller.options.rules = [.apps]
            rig.apps = ["com.example.render", "com.apple.finder"]
            rig.changed(.apps)
            #expect(rig.controller.isAwake)
            rig.controller.end()
            rig.changed(.apps)
            #expect(rig.controller.session == nil, "it doesn't fight the user")
            rig.apps = []
            rig.changed(.apps)
            rig.apps = ["com.example.render"]
            rig.changed(.apps)
            #expect(rig.controller.isAwake, "the next time counts again")
        }
    }

    @Test
    func allRulesTogether() {
        withScratchDefaults { defaults in
            let rig = Rig(defaults)
            rig.controller.options.requiresAll = true
            rig.controller.options.rules = [.power, .display, .apps]
            #expect(rig.controller.session == nil)
            rig.hasDisplay = true
            rig.changed(.display)
            #expect(rig.controller.isAwake, "the apps rule with no app chosen is left out")
            rig.hasDisplay = nil
            rig.changed(.display)
            #expect(rig.controller.isAwake, "unreadable for a moment isn't unplugged")
            rig.hasDisplay = false
            rig.changed(.display)
            #expect(rig.controller.session == nil && rig.held.isEmpty)
        }
    }

    @Test
    func aTimedSessionHandsOverToTheRules() {
        withScratchDefaults { defaults in
            let rig = Rig(defaults)
            rig.hasDisplay = true
            rig.controller.start(minutes: 15)
            rig.controller.options.rules = [.display]
            #expect(rig.controller.session?.isAutomatic == false)
            rig.clock.advance(900)
            #expect(rig.controller.session?.rules == [.display])
            #expect(Array(rig.held.values) == [.system])
        }
    }

    /// The password was for the 15 minutes, not for as long as a rule holds.
    @Test
    func theLidSleepsAgainWhenTheRulesTakeOver() async {
        await withScratchDefaults { defaults in
            let rig = Rig(defaults)
            rig.apps = ["com.example.app"]
            rig.controller.options.apps = ["com.example.app"]
            rig.controller.options.pausesWhenLocked = true
            rig.controller.start(minutes: 15)
            rig.controller.options.rules = [.apps]
            await rig.controller.lid.turnOn()
            rig.clock.advance(2)
            #expect(rig.controller.lid.state == .on)
            // Closing it locks the screen, which this session ignores.
            rig.isLidClosed = true
            rig.isLocked = true
            rig.changed(.lock)
            #expect(rig.controller.isAwake)
            rig.clock.advance(898)
            #expect(rig.controller.session?.rules == [.apps])
            #expect(rig.controller.lid.state == .restoring && rig.stopFiles == [LidGuardScript.sleepWord])
            #expect(rig.controller.session?.isPaused == true && rig.held.isEmpty)
            rig.isSleepDisabled = false
            rig.clock.advance(2)
            #expect(rig.controller.lid.state == .off)
            // Opened and unlocked, the rule carries on.
            rig.isLidClosed = false
            rig.isLocked = false
            rig.changed(.lock)
            #expect(rig.controller.isAwake && !rig.held.isEmpty)
        }
    }

    @Test
    func aLockedScreenPausesIt() {
        withScratchDefaults { defaults in
            let rig = Rig(defaults)
            rig.controller.options.pausesWhenLocked = true
            rig.controller.start(minutes: 60)
            rig.isLocked = true
            rig.changed(.lock)
            #expect(rig.held.isEmpty && rig.controller.session?.isPaused == true && rig.controller.closedActivity == nil)
            rig.isLocked = false
            rig.changed(.lock)
            #expect(rig.held.count == 2 && rig.controller.isAwake)
        }
    }

    @Test
    func damagedOptionsFallBack() {
        withScratchDefaults { defaults in
            for (key, value) in [
                "lastMinutes": 99_999, "batteryFloor": 13, "unplugGrace": -1, "closedNotch": "x", "rules": ["power", "x"],
                "session": Data([1]), "apps": [" a ", "a", ""],
            ] as [String: Any] { defaults.set(value, forKey: "tools.keepAwake." + key) }
            let options = KeepAwakeOptions(defaults)
            #expect(options.lastMinutes == 0 && options.batteryFloor == 10 && options.unplugGrace == 10)
            #expect(options.closedNotch == .mine && options.rules == [.power] && options.apps == ["a"])
            #expect(Rig(defaults).controller.session?.rules == [.power])
        }
    }

    // MARK: Lid

    @Test
    func theLidGuardStartsAndStopsWithTheSession() async {
        await withScratchDefaults { defaults in
            let rig = Rig(defaults)
            rig.controller.start(minutes: 60)
            #expect(rig.scripts.isEmpty, "never without being asked")
            await rig.controller.lid.turnOn()
            #expect(rig.scripts.count == 1 && rig.controller.lid.state == .starting)
            #expect(defaults.bool(forKey: "tools.keepAwake.lidGuardIsOn"))
            rig.clock.advance(1)
            #expect(rig.controller.lid.state == .on)
            rig.controller.end()
            #expect(rig.controller.lid.state == .restoring && rig.stopFiles == [""])
            rig.isSleepDisabled = false
            rig.clock.advance(1)
            #expect(rig.controller.lid.state == .off)
            #expect(defaults.object(forKey: "tools.keepAwake.lidGuardIsOn") == nil)
            #expect(rig.isHoldingNothing)
        }
    }

    @Test
    func aClosedLidWithNoDisplaySleepsAtTheEnd() async {
        await withScratchDefaults { defaults in
            let rig = Rig(defaults)
            rig.controller.start(minutes: 1)
            await rig.controller.lid.turnOn()
            rig.clock.advance(1)
            rig.isLidClosed = true
            rig.clock.advance(60)
            #expect(rig.stopFiles == [LidGuardScript.sleepWord])
        }
    }

    @Test
    func sayingNoChangesNothing() async {
        await withScratchDefaults { defaults in
            let rig = Rig(defaults)
            rig.adminAnswer = .cancelled
            rig.controller.start(minutes: 60)
            await rig.controller.lid.turnOn()
            #expect(rig.controller.lid.state == .off && rig.controller.lid.problem == nil && rig.controller.isAwake)
            rig.adminAnswer = .failed
            await rig.controller.lid.turnOn()
            #expect(rig.controller.lid.problem != nil)
            #expect(defaults.object(forKey: "tools.keepAwake.lidGuardIsOn") == nil)
        }
    }

    @Test
    func anotherAppsSettingIsLeftAlone() async {
        await withScratchDefaults { defaults in
            let rig = Rig(defaults)
            rig.isSleepDisabled = true
            rig.controller.start(minutes: 60)
            await rig.controller.lid.turnOn()
            #expect(rig.controller.lid.state == .alreadyOff && rig.scripts.isEmpty)
            rig.controller.end()
            #expect(rig.controller.lid.state == .off && rig.stopFiles.isEmpty && rig.isSleepDisabled)
        }
    }

    @Test
    func aScriptThatNeverWorksIsNoticed() async {
        await withScratchDefaults { defaults in
            let rig = Rig(defaults)
            rig.adminWorks = false
            rig.controller.start(minutes: 60)
            await rig.controller.lid.turnOn()
            rig.clock.advance(30)
            #expect(rig.controller.lid.state == .off && rig.controller.lid.problem != nil)
        }
    }

    @Test
    func aCrashIsPutRightAtTheNextLaunch() async {
        await withScratchDefaults { defaults in
            let rig = Rig(defaults)
            rig.controller.start(minutes: 600)
            await rig.controller.lid.turnOn()
            rig.clock.advance(1)
            // Gone without a word; the root script usually has it by now.
            rig.isSleepDisabled = false
            rig.relaunch(defaults)
            #expect(rig.controller.lid.state == .off)
            #expect(defaults.object(forKey: "tools.keepAwake.lidGuardIsOn") == nil)

            // This time a power cut took the script too.
            defaults.set(true, forKey: "tools.keepAwake.lidGuardIsOn")
            rig.isSleepDisabled = true
            rig.relaunch(defaults)
            #expect(rig.controller.lid.state == .restoring)
            rig.controller.end()
            #expect(rig.controller.lid.state == .restoring, "still being watched")
            rig.clock.advance(20)
            #expect(rig.controller.lid.state == .needsRepair)
            let asked = rig.scripts.count
            await rig.controller.lid.repair()
            #expect(rig.scripts.count == asked + 1 && rig.scripts.last?.hasSuffix("-a disablesleep 0") == true)
            rig.clock.advance(1)
            #expect(rig.controller.lid.state == .off)
        }
    }

    @Test
    func quittingAndTurningOffStopTheGuard() async {
        await withScratchDefaults { defaults in
            for quits in [true, false] {
                let rig = Rig(defaults)
                rig.controller.start(minutes: 60)
                await rig.controller.lid.turnOn()
                rig.clock.advance(1)
                if quits { rig.controller.prepareForQuit() } else { rig.controller.stop() }
                #expect(rig.stopFiles.count == 1)
            }
        }
    }

    /// The password prompt can stay up for minutes, and the session can end
    /// meanwhile.
    @Test
    func aSessionThatEndsBeforeTheAnswerTakesTheLidGuardWithIt() async {
        await withScratchDefaults { defaults in
            let rig = Rig(defaults)
            rig.holdsPrompt = true
            rig.controller.start(minutes: 60)
            let asking = Task { await rig.controller.lid.turnOn() }
            await settleTasks { rig.scripts.count == 1 }
            #expect(rig.controller.lid.state == .starting)
            await rig.controller.lid.turnOn()
            #expect(rig.scripts.count == 1, "one prompt at a time")
            rig.controller.end()
            #expect(rig.stopFiles == [""])
            rig.answerPrompt()
            await asking.value
            #expect(rig.controller.lid.state == .restoring)
            #expect(defaults.bool(forKey: "tools.keepAwake.lidGuardIsOn"))
            rig.isSleepDisabled = false
            rig.clock.advance(1)
            #expect(rig.controller.lid.state == .off && rig.isHoldingNothing)
            #expect(defaults.object(forKey: "tools.keepAwake.lidGuardIsOn") == nil)
        }
    }

    @Test
    func sayingNoAfterTheSessionEndedLeavesNothing() async {
        await withScratchDefaults { defaults in
            let rig = Rig(defaults)
            rig.holdsPrompt = true
            rig.adminAnswer = .cancelled
            rig.controller.start(minutes: 60)
            let asking = Task { await rig.controller.lid.turnOn() }
            await settleTasks { rig.scripts.count == 1 }
            rig.controller.end()
            rig.answerPrompt()
            await asking.value
            #expect(rig.controller.lid.state == .off && rig.stopFiles.isEmpty)
            #expect(defaults.object(forKey: "tools.keepAwake.lidGuardIsOn") == nil)
        }
    }

    @Test
    func quittingWhileMacOSAsksStopsTheScriptToo() async {
        await withScratchDefaults { defaults in
            let rig = Rig(defaults)
            rig.holdsPrompt = true
            rig.controller.start(minutes: 60)
            let asking = Task { await rig.controller.lid.turnOn() }
            await settleTasks { rig.scripts.count == 1 }
            rig.controller.prepareForQuit()
            #expect(rig.stopFiles.count == 1)
            rig.answerPrompt()
            await asking.value
        }
    }

    @Test
    func ignoringARepairWhileMacOSAsksHolds() async {
        await withScratchDefaults { defaults in
            defaults.set(true, forKey: "tools.keepAwake.lidGuardIsOn")
            let rig = Rig(defaults, starts: false)
            rig.isSleepDisabled = true
            rig.controller.start()
            rig.clock.advance(20)
            rig.holdsPrompt = true
            rig.adminAnswer = .failed
            let asking = Task { await rig.controller.lid.repair() }
            await settleTasks { rig.scripts.count == 1 }
            rig.controller.lid.dismissRepair()
            rig.answerPrompt()
            await asking.value
            #expect(rig.controller.lid.state == .off && rig.controller.lid.problem == nil)
        }
    }

    /// With Keep Awake off, its card isn't there to say it.
    @Test
    func sleepLeftOffIsSaid() async {
        await withScratchDefaults { defaults in
            let rig = Rig(defaults)
            rig.controller.start(minutes: 60)
            await rig.controller.lid.turnOn()
            rig.clock.advance(1)
            rig.controller.stop()
            rig.clock.advance(20)
            #expect(rig.controller.lid.state == .needsRepair)
            #expect(rig.notices.count == 1 && rig.notices[0].contains("Keep Awake"))
            rig.controller.start()
            #expect(rig.controller.lid.state == .needsRepair)
            rig.controller.stop()
            #expect(rig.notices.count == 2)
        }
    }

    // MARK: Looks

    @Test
    func rendersEveryState() async throws {
        try await withScratchDefaults { defaults in
            let rig = Rig(defaults)
            @MainActor func render(_ name: String, until: Bool = false, lid: Bool = false) throws -> CGSize {
                try renderToolView(
                    KeepAwakeCard(controller: rig.controller, isLive: false, asksUntil: until, asksLid: lid),
                    name: "awake-\(name)"
                )
            }
            let off = try render("off")
            let until = try render("until", until: true)
            #expect(until.height == off.height, "asking moves nothing")
            rig.controller.start(minutes: 60)
            let on = try render("on")
            #expect(on.height == off.height)
            await rig.controller.lid.turnOn()
            rig.clock.advance(1)
            if isReviewingRenders { _ = try render("lid-on") }
            if isReviewingRenders { _ = try render("lid-asks", lid: true) }
            rig.controller.end()
            rig.controller.options.rules = [.agents, .power]
            if isReviewingRenders { _ = try render("rules-on") }
            rig.controller.end()
            if isReviewingRenders { _ = try render("rules-off") }
        }
    }

    @Test
    func rendersSettings() throws {
        try withScratchDefaults { defaults in
            let rig = Rig(defaults)
            rig.controller.options.rules = [.agents, .apps, .power]
            rig.controller.options.apps = ["com.apple.finder"]
            rig.controller.options.endsWhenUnplugged = true
            let size = try renderToolView(
                KeepAwakeSettings(controller: rig.controller, defaults: defaults) {}, name: "awake-settings", width: 560
            )
            #expect(size.height > 400)
        }
    }
}

/// What runs behind the password prompt, with scripts that need none.
@MainActor
struct AdministratorPromptTests {
    /// The script waits for a file only the main thread makes.
    @Test
    func theAppCarriesOnWhileItWaits() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("prompt-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        let script = "for n in $(/usr/bin/seq 500); do [ -e '\(file.path)' ] && exit 0; /bin/sleep 0.02; done; exit 1"
        let waiting = Task { try await AdministratorPrompt.run("do shell script \"\(script)\"") }
        try await Task.sleep(for: .milliseconds(50))
        FileManager.default.createFile(atPath: file.path, contents: nil)
        try await waiting.value
    }

    /// Side by side, one script's error could replace the other's.
    @Test
    func promptsTakeTurnsAndKeepTheirOwnErrors() async {
        let prompts = (1...12).map { number in
            Task { () -> AdministratorPrompt.Failure? in
                do {
                    try await AdministratorPrompt.run("error \"no \(number)\" number \(number)")
                    return nil
                } catch { return error as? AdministratorPrompt.Failure }
            }
        }
        for (index, prompt) in prompts.enumerated() {
            #expect(await prompt.value == .init(number: index + 1, message: "no \(index + 1)"))
        }
    }

    @Test
    func aNoIsToldFromAFailure() async {
        await #expect(throws: AdministratorPrompt.Failure(number: 7, message: "no luck")) {
            try await AdministratorPrompt.run("error \"no luck\" number 7")
        }
        do {
            try await AdministratorPrompt.run("error number -128")
            Issue.record("It said yes")
        } catch { #expect(error.isCancelled) }
    }
}

/// The root script itself, run as an ordinary user against stand-ins for
/// `pmset` and `ioreg` that only write down what they were asked.
struct LidGuardScriptTests {
    private struct Bench {
        let folder: URL
        let app: Process
        var log: URL { folder.appendingPathComponent("log") }
        var stop: URL { folder.appendingPathComponent("it's a stop file") }

        init(onBattery: Bool = false, lidClosed: Bool = false) throws {
            folder = FileManager.default.temporaryDirectory.appendingPathComponent("lid guard \(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let log = folder.appendingPathComponent("log").path
            try Self.tool(folder.appendingPathComponent("pmset"), """
            echo "$*" >> '\(log)'
            [ "$1" = -g ] && echo "Now drawing from '\(onBattery ? "Battery Power" : "AC Power")'"
            exit 0
            """)
            try Self.tool(folder.appendingPathComponent("ioreg"), """
            echo '  "AppleClamshellState" = \(lidClosed ? "Yes" : "No")'
            """)
            app = Process()
            app.executableURL = URL(fileURLWithPath: "/bin/sleep")
            app.arguments = ["60"]
            try app.run()
        }

        private static func tool(_ url: URL, _ body: String) throws {
            try "#!/bin/sh\n\(body)\n".write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }

        func start() throws -> Int32 {
            let script = LidGuardScript.guarding(pid: app.processIdentifier, stopFile: stop.path, tools: .init(
                pmset: folder.appendingPathComponent("pmset").path,
                ioreg: folder.appendingPathComponent("ioreg").path, interval: "0.05"
            ))
            return try TimedProcess.run("/bin/sh", arguments: ["-c", script], timeout: 10).status
        }

        var calls: [String] {
            ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        }

        func wait(for call: String) async {
            for _ in 0..<200 where !calls.contains(call) { try? await Task.sleep(for: .milliseconds(25)) }
        }

        func clean() {
            if app.isRunning { app.terminate() }
            try? FileManager.default.removeItem(at: folder)
        }
    }

    @Test
    func theStopFileRestoresSleep() async throws {
        let bench = try Bench(lidClosed: true)
        defer { bench.clean() }
        #expect(try bench.start() == 0)
        await bench.wait(for: "-a disablesleep 1")
        #expect(bench.calls == ["-a disablesleep 1"])
        try Data().write(to: bench.stop)
        await bench.wait(for: "-a disablesleep 0")
        try await Task.sleep(for: .seconds(1.3))
        #expect(bench.calls == ["-a disablesleep 1", "-a disablesleep 0"], "not asked to sleep, so it doesn't")
        #expect(!FileManager.default.fileExists(atPath: bench.stop.path))
    }

    @Test
    func theStopFileCanAskForSleep() async throws {
        let bench = try Bench(lidClosed: true)
        defer { bench.clean() }
        #expect(try bench.start() == 0)
        await bench.wait(for: "-a disablesleep 1")
        try Data(LidGuardScript.sleepWord.utf8).write(to: bench.stop)
        await bench.wait(for: "sleepnow")
        #expect(bench.calls == ["-a disablesleep 1", "-a disablesleep 0", "sleepnow"])
    }

    @Test
    func theAppDyingRestoresSleep() async throws {
        let bench = try Bench(onBattery: true, lidClosed: true)
        defer { bench.clean() }
        #expect(try bench.start() == 0)
        await bench.wait(for: "-a disablesleep 1")
        kill(bench.app.processIdentifier, SIGKILL)
        await bench.wait(for: "sleepnow")
        #expect(bench.calls == ["-a disablesleep 1", "-g ps", "-a disablesleep 0", "sleepnow"])
    }

    @Test
    func theAppDyingPluggedInStaysAwake() async throws {
        let bench = try Bench(lidClosed: true)
        defer { bench.clean() }
        #expect(try bench.start() == 0)
        await bench.wait(for: "-a disablesleep 1")
        kill(bench.app.processIdentifier, SIGKILL)
        await bench.wait(for: "-a disablesleep 0")
        try await Task.sleep(for: .seconds(1.3))
        #expect(bench.calls == ["-a disablesleep 1", "-g ps", "-a disablesleep 0"])
    }

    /// As macOS gets it, quotes and all: compiled, never run.
    @Test @MainActor
    func thePasswordPromptScriptCompiles() {
        for script in [LidGuardScript.guarding(pid: 1, stopFile: "/tmp/it's \"here\""), LidGuardScript.repair()] {
            var error: NSDictionary?
            let source = FanHelperInstallScript.appleScript(running: script, prompt: "NotchTune wants to \"test\".")
            #expect(NSAppleScript(source: source)?.compileAndReturnError(&error) == true, "\(String(describing: error))")
        }
    }

    @Test
    func anAppThatIsAlreadyGoneChangesNothing() async throws {
        let bench = try Bench()
        defer { bench.clean() }
        kill(bench.app.processIdentifier, SIGKILL)
        bench.app.waitUntilExit()
        #expect(try bench.start() != 0)
        try await Task.sleep(for: .milliseconds(200))
        #expect(bench.calls.isEmpty)
    }
}
