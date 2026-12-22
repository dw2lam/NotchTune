import SwiftUI
import Testing
@testable import NotchTuneApp

@MainActor
struct ToolClosedActivityTests {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func activity(_ priority: ToolClosedActivity.Priority, text: String? = nil) -> ToolClosedActivity {
        ToolClosedActivity(feature: .timers, symbol: "timer", text: text, priority: priority)
    }

    @Test
    func countdownsReadLikeAClock() {
        func text(_ seconds: TimeInterval) -> String {
            ToolClosedActivity.countdownText(until: now.addingTimeInterval(seconds), now: now)
        }
        #expect(text(249) == "4:09")
        #expect(text(3849) == "1:04:09")
        #expect(text(0.4) == "0:01")
        #expect(text(-20) == "0:00")
    }

    @Test
    func aStopwatchCountsUp() {
        func text(_ seconds: TimeInterval) -> String {
            ToolClosedActivity.elapsedText(since: now, now: now.addingTimeInterval(seconds))
        }
        #expect(text(0.9) == "0:00")
        #expect(text(69.9) == "1:09")
        #expect(text(3849) == "1:04:09")
        #expect(text(-5) == "0:00")

        var stopwatch = activity(.ambient)
        stopwatch.startedAt = now
        #expect(stopwatch.clockText(now: now.addingTimeInterval(75)) == "1:15")
        #expect(stopwatch.intrinsicWidth(now: now.addingTimeInterval(11)) == stopwatch.intrinsicWidth(now: now.addingTimeInterval(48)))
        #expect(stopwatch.intrinsicWidth(now: now) > ToolClosedActivity.symbolWidth)
        // A countdown wins when a feature sets both.
        stopwatch.endsAt = now.addingTimeInterval(100)
        #expect(stopwatch.clockText(now: now.addingTimeInterval(75)) == "0:25")
        #expect(activity(.ambient, text: "Awake").clockText(now: now) == nil)
    }

    /// The room it asks for grows with its text, no sooner.
    @Test
    func aStopwatchAsksForMoreRoomAsItGainsADigit() throws {
        var stopwatch = activity(.ambient)
        stopwatch.startedAt = now
        var last = stopwatch.intrinsicWidth(now: now)
        var date = now
        for seconds in [600, 3600, 36_000] as [TimeInterval] {
            let next = try #require(ToolClosedActivity.nextWidthChange(since: now, after: date))
            #expect(next == now.addingTimeInterval(seconds))
            #expect(stopwatch.intrinsicWidth(now: next.addingTimeInterval(-1)) == last)
            #expect(stopwatch.intrinsicWidth(now: next) > last)
            (last, date) = (stopwatch.intrinsicWidth(now: next), next)
        }
        #expect(ToolClosedActivity.nextWidthChange(since: now, after: date) == nil)
    }

    /// Nothing else redraws the pill while a stopwatch runs.
    @Test(arguments: [V6ClosedLayout.external, .macbook])
    func thePillWidensWhenAStopwatchReachesTenMinutes(layout: V6ClosedLayout) async throws {
        func pill(secondsIn: TimeInterval) -> V6ClosedPill {
            var stopwatch = activity(.ambient)
            stopwatch.startedAt = Date(timeIntervalSinceNow: -secondsIn)
            return V6ClosedPill(
                mode: .idle, label: "Idle for now", rightSlot: .tool(stopwatch), layout: layout, height: 32,
                physicalNotchWidth: 185
            )
        }
        let short = NSHostingView(rootView: pill(secondsIn: 60)).fittingSize.width
        let long = NSHostingView(rootView: pill(secondsIn: 700)).fittingSize.width
        #expect(long > short)

        let hosting = NSHostingView(rootView: pill(secondsIn: 598.5))
        let window = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: 480, height: 40),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.orderFrontRegardless()
        defer { window.close() }
        for _ in 0..<100 where hosting.fittingSize.width < long { await settle(seconds: 0.1) }
        #expect(hosting.fittingSize.width == long)
    }

    @Test
    func aCountdownKeepsItsWidthAsDigitsChange() {
        var countdown = activity(.countdown)
        countdown.endsAt = now.addingTimeInterval(11 * 60 + 11)
        let ones = countdown.intrinsicWidth(now: now)
        #expect(ones == countdown.intrinsicWidth(now: now.addingTimeInterval(31)))
        #expect(ones > ToolClosedActivity.symbolWidth)
        // Long words are capped.
        let long = activity(.progress, text: String(repeating: "wide ", count: 40))
        #expect(long.intrinsicWidth() <= ToolClosedActivity.symbolWidth + 4 + ToolClosedActivity.maxTextWidth)
    }

    @Test
    func onlyWhatYouStartedTakesOverThePill() {
        #expect(!activity(.ambient).keepsNotchVisible && !activity(.ambient).joinsLiveActivity)
        #expect(activity(.progress).keepsNotchVisible && !activity(.progress).outranksMusic)
        #expect(activity(.countdown).outranksMusic && activity(.alert).outranksMusic)
    }

    /// The pill of an idle Mac: a timer brings it out, Keep Awake alone
    /// doesn't, and both go when the feature is turned off.
    @Test
    func aTimerBringsTheIdleNotchOut() {
        withScratchDefaults { defaults in
            let timers = FakeToolModule(.timers), awake = FakeToolModule(.keepAwake)
            let model = AppModel()
            model.tools = ToolHost(defaults: defaults, permissions: nil) { _ in [timers, awake] }
            let profile = model.activeAppearanceProfile
            let original = model.appearancePreferences(for: profile).keepVisibleWhenIdle
            defer { model.updateAppearancePreferences(for: profile) { $0.keepVisibleWhenIdle = original } }
            model.updateAppearancePreferences(for: profile) { $0.keepVisibleWhenIdle = false }
            model.notchStatus = .closed
            model.tools.activate(model: model)
            #expect(model.shouldHideClosedNotch)

            awake.closedActivity = ToolClosedActivity(feature: .keepAwake, symbol: "cup.and.saucer.fill", priority: .ambient)
            #expect(model.shouldHideClosedNotch)
            #expect(model.islandClosedRightSlotContent() == .tool(awake.closedActivity!))

            timers.closedActivity = activity(.countdown)
            #expect(!model.shouldHideClosedNotch)
            #expect(!model.isIslandInactive)
            #expect(model.islandClosedRightSlotContent() == .tool(activity(.countdown)))

            model.tools.store.setEnabled(.timers, false)
            #expect(model.shouldHideClosedNotch)
        }
    }

    @Test
    func theActivityFitsTheRoomItAsksFor() throws {
        var countdown = activity(.countdown)
        countdown.endsAt = Date(timeIntervalSinceNow: 1499)
        var download = ToolClosedActivity(feature: .downloads, symbol: "arrow.down.circle", text: "62%", priority: .progress)
        download.progress = 0.62
        let muted = ToolClosedActivity(feature: .micTools, symbol: "mic.slash.fill", text: "Muted", priority: .alert)
        var stopwatch = ToolClosedActivity(feature: .timers, symbol: "stopwatch", priority: .ambient)
        stopwatch.startedAt = Date(timeIntervalSinceNow: -754)
        for (name, item) in [("countdown", countdown), ("download", download), ("muted", muted), ("stopwatch", stopwatch)] {
            let fitting = NSHostingView(rootView: ToolClosedActivityView(activity: item)).fittingSize.width
            #expect(fitting <= item.intrinsicWidth() + 0.5, "\(name): \(fitting)")
            try renderToolView(
                V6ClosedPill(mode: .idle, rightSlot: .tool(item), layout: .macbook, height: 32, physicalNotchWidth: 185),
                name: "closed-\(name)", width: 420
            )
        }
        var working = IslandLiveActivity(
            kind: .working, sessionID: "a", tool: .codex, title: "Codex · demo", subtitle: "Editing Demo.swift",
            since: now, otherCount: 1
        )
        working.toolActivity = countdown
        try renderToolView(
            V6ClosedPill(
                mode: .running, layout: .macbook, height: 32, physicalNotchWidth: 185, liveActivity: working,
                liveLeftWingWidth: 180, liveRightWingWidth: working.trailingWidth + 24
            ),
            name: "closed-working-countdown", width: 520
        )
    }
}
