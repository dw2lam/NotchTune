import Foundation
import Testing
@testable import NotchTuneApp
import NotchTuneCore

private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func event(
    _ id: String,
    startsIn minutes: Double,
    length: Double = 30,
    allDay: Bool = false,
    declined: Bool = false,
    busy: Bool = true,
    join: String? = nil
) -> CalendarEventSnapshot {
    let start = now.addingTimeInterval(minutes * 60)
    return CalendarEventSnapshot(
        id: id,
        title: id,
        start: start,
        end: start.addingTimeInterval(length * 60),
        isAllDay: allDay,
        isDeclined: declined,
        isBusy: busy,
        calendarID: "work",
        joinURL: join.flatMap(URL.init(string:))
    )
}

struct CalendarHeadsUpResolverTests {
    private let lead = CalendarLeadTime.five.seconds

    @Test
    func warnsOnlyInsideTheLeadWindow() {
        #expect(CalendarHeadsUpResolver.headsUp(events: [event("a", startsIn: 6)], now: now, leadTime: lead) == nil)
        #expect(CalendarHeadsUpResolver.headsUp(events: [event("a", startsIn: 5)], now: now, leadTime: lead)?.id == "a")
        #expect(CalendarHeadsUpResolver.headsUp(events: [event("a", startsIn: 1)], now: now, leadTime: lead)?.id == "a")
    }

    @Test
    func keepsAStartedMeetingForTheGraceThenLetsGo() {
        #expect(CalendarHeadsUpResolver.headsUp(events: [event("a", startsIn: -4)], now: now, leadTime: lead)?.id == "a")
        #expect(CalendarHeadsUpResolver.headsUp(events: [event("a", startsIn: -6)], now: now, leadTime: lead) == nil)
        // A meeting that ended inside the grace is over.
        #expect(CalendarHeadsUpResolver.headsUp(events: [event("a", startsIn: -3, length: 2)], now: now, leadTime: lead) == nil)
    }

    @Test
    func skipsAllDayDeclinedPastAndDismissedEvents() {
        let events = [
            event("allDay", startsIn: 2, allDay: true),
            event("declined", startsIn: 2, declined: true),
            event("past", startsIn: -90),
            event("dismissed", startsIn: 3),
        ]
        #expect(CalendarHeadsUpResolver.headsUp(events: events, now: now, leadTime: lead, dismissedIDs: ["dismissed"]) == nil)
    }

    @Test
    func overlappingMeetingsWarnAboutTheEarliest() {
        let events = [event("later", startsIn: 4), event("sooner", startsIn: 2), event("same", startsIn: 2)]
        // Equal starts break ties by id, so the pick is stable.
        #expect(CalendarHeadsUpResolver.headsUp(events: events, now: now, leadTime: lead)?.id == "same")
    }

    @Test
    func inAMeetingOnlyWhileABusyAcceptedTimedEventRuns() {
        #expect(CalendarHeadsUpResolver.isInMeeting(events: [event("a", startsIn: -10)], now: now))
        #expect(!CalendarHeadsUpResolver.isInMeeting(events: [event("a", startsIn: 2)], now: now))
        #expect(!CalendarHeadsUpResolver.isInMeeting(events: [event("a", startsIn: -10, busy: false)], now: now))
        #expect(!CalendarHeadsUpResolver.isInMeeting(events: [event("a", startsIn: -10, allDay: true)], now: now))
        #expect(!CalendarHeadsUpResolver.isInMeeting(events: [event("a", startsIn: -10, declined: true)], now: now))
        #expect(!CalendarHeadsUpResolver.isInMeeting(events: [event("a", startsIn: -40)], now: now))
    }

    @Test
    func wakesAtTheNextTransition() {
        let next = CalendarHeadsUpResolver.nextChange(events: [event("a", startsIn: 20)], now: now, leadTime: lead)
        #expect(next == now.addingTimeInterval(15 * 60))
        let inside = CalendarHeadsUpResolver.nextChange(events: [event("a", startsIn: 3)], now: now, leadTime: lead)
        #expect(inside == now.addingTimeInterval(3 * 60))
        #expect(CalendarHeadsUpResolver.nextChange(events: [event("a", startsIn: 2, allDay: true)], now: now, leadTime: lead) == nil)
    }

    @Test
    func countsDownInWholeMinutes() {
        #expect(CalendarHeadsUpResolver.minutesUntil(now.addingTimeInterval(4 * 60 + 1), now: now) == 5)
        #expect(CalendarHeadsUpResolver.minutesUntil(now.addingTimeInterval(60), now: now) == 1)
        #expect(CalendarHeadsUpResolver.minutesUntil(now.addingTimeInterval(-30), now: now) == 0)
        #expect(IslandLiveActivity.meetingCountdownText(start: now.addingTimeInterval(300), now: now) == "5 min")
        #expect(IslandLiveActivity.meetingCountdownText(start: now, now: now) == "now")
    }
}

struct MeetingLinkExtractorTests {
    @Test
    func findsCallLinksInTheUrlLocationOrNotes() {
        let zoom = MeetingLinkExtractor.joinURL(url: URL(string: "https://us02web.zoom.us/j/8123456789?pwd=x"), location: nil, notes: nil)
        #expect(zoom?.host == "us02web.zoom.us")

        let meet = MeetingLinkExtractor.joinURL(
            url: nil,
            location: "Room 4",
            notes: "Agenda attached.\nJoin: https://meet.google.com/abc-defg-hij thanks"
        )
        #expect(meet?.absoluteString == "https://meet.google.com/abc-defg-hij")

        let teams = MeetingLinkExtractor.joinURL(
            url: nil,
            location: "Microsoft Teams Meeting https://teams.microsoft.com/l/meetup-join/19%3ameeting",
            notes: nil
        )
        #expect(teams?.host == "teams.microsoft.com")

        let facetime = MeetingLinkExtractor.joinURL(url: nil, location: nil, notes: "https://facetime.apple.com/join#v=1&p=abc")
        #expect(facetime?.host == "facetime.apple.com")
    }

    @Test
    func ignoresOrdinaryLinksAndBareHomepages() {
        #expect(MeetingLinkExtractor.joinURL(url: URL(string: "https://example.com/meeting"), location: nil, notes: nil) == nil)
        #expect(MeetingLinkExtractor.joinURL(url: URL(string: "https://zoom.us"), location: nil, notes: nil) == nil)
        #expect(MeetingLinkExtractor.joinURL(url: URL(string: "https://notzoom.us.evil.com/j/1"), location: nil, notes: nil) == nil)
        #expect(MeetingLinkExtractor.joinURL(url: nil, location: "Cafe on 5th", notes: "bring slides") == nil)
    }

    @Test
    func theEventUrlWinsOverTheNotes() {
        let url = MeetingLinkExtractor.joinURL(
            url: URL(string: "https://acme.webex.com/meet/jane"),
            location: nil,
            notes: "https://meet.google.com/zzz-zzzz-zzz"
        )
        #expect(url?.host == "acme.webex.com")
    }

    /// A page on a call service's site isn't the call: the invitation further
    /// down is what Join opens.
    @Test
    func aCallLinkWinsOverAnotherPageOnACallSite() {
        let invitation = "Get the app: https://zoom.us/download\nJoin: https://meet.google.com/abc-defg-hij"
        for page in ["https://zoom.us/download", "https://support.zoom.us/hc/en-us/articles/201362193", "https://www.webex.com/downloads.html",
                     "https://teams.microsoft.com/l/channel/19%3aabc/General", "https://meet.google.com/landing"] {
            let link = MeetingLinkExtractor.joinURL(url: URL(string: page), location: nil, notes: invitation)
            #expect(link?.absoluteString == "https://meet.google.com/abc-defg-hij", "\(page)")
        }
        // The first call link still wins, in the order the fields are read.
        #expect(MeetingLinkExtractor.joinURL(
            url: nil, location: "https://zoom.us/j/1", notes: invitation
        )?.host == "zoom.us")
    }

    @Test(arguments: [
        "https://us02web.zoom.us/j/8123456789?pwd=x", "https://acme.zoom.us/my/jane", "https://zoom.us/s/8123456789",
        "https://zoom.us/w/8123456789?tk=x", "https://app.zoom.us/wc/8123456789/join", "https://acme.zoomgov.com/j/16123",
        "https://meet.google.com/xyz-abcd-efg?authuser=1", "https://meet.google.com/lookup/abcdefg",
        "https://teams.microsoft.com/l/meetup-join/19%3ameeting_x%40thread.v2/0?context=y",
        "https://teams.microsoft.com/_#/l/meetup-join/19:meeting_x@thread.v2/0",
        "https://teams.microsoft.com/meet/2345678901?p=x", "https://teams.live.com/meet/9876543210",
        "https://acme.webex.com/acme/j.php?MTID=m123", "https://acme.webex.com/meet/jane", "https://acme.webex.com/join/jane",
        "https://acme.webex.com/wbxmjs/joinservice/sites/acme/meeting/download/123",
        "https://facetime.apple.com/join#v=1&p=abc",
    ])
    func everyKindOfCallLinkInTheEventUrlIsKept(link: String) {
        let found = MeetingLinkExtractor.joinURL(
            url: URL(string: link), location: nil, notes: "Old room: https://meet.google.com/abc-defg-hij"
        )
        #expect(found?.absoluteString == link)
    }

    /// A shape of link that isn't known is better offered than lost.
    @Test
    func anUnfamiliarLinkOnACallSiteIsStillOfferedOnItsOwn() {
        let link = "https://acme.webex.com/webappng/sites/acme/meeting/info/123"
        #expect(MeetingLinkExtractor.joinURL(url: nil, location: link, notes: "Bring slides")?.absoluteString == link)
    }
}

@MainActor
private final class StubCalendarSource: CalendarEventSource {
    var onChange: (() -> Void)?
    var authorization: CalendarAuthorization
    var grantOnRequest: Bool
    var stubEvents: [CalendarEventSnapshot]
    var stubCalendars = [
        CalendarSourceInfo(id: "work", title: "Work", color: nil),
        CalendarSourceInfo(id: "home", title: "Home", color: nil),
    ]
    private(set) var requestCount = 0
    private(set) var fetchCount = 0
    private(set) var lastCalendarIDs: Set<String>??

    init(authorization: CalendarAuthorization, grantOnRequest: Bool = true, events: [CalendarEventSnapshot] = []) {
        self.authorization = authorization
        self.grantOnRequest = grantOnRequest
        self.stubEvents = events
    }

    func requestAccess() async -> CalendarAuthorization {
        requestCount += 1
        authorization = grantOnRequest ? .granted : .denied
        return authorization
    }

    func calendars() -> [CalendarSourceInfo] { stubCalendars }

    func events(from start: Date, to end: Date, calendarIDs: Set<String>?) -> [CalendarEventSnapshot] {
        fetchCount += 1
        lastCalendarIDs = .some(calendarIDs)
        return stubEvents.filter { calendarIDs?.contains($0.calendarID) ?? true }
    }
}

@MainActor
struct CalendarHeadsUpServiceTests {
    private func makeDefaults() -> UserDefaults {
        let suite = "CalendarHeadsUpServiceTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: scratchSuite(suite))!
        defaults.removePersistentDomain(forName: scratchSuite(suite))
        return defaults
    }

    @Test
    func staysOffAndNeverAsksUntilTurnedOn() async {
        let source = StubCalendarSource(authorization: .notDetermined, events: [event("a", startsIn: 2)])
        let service = CalendarHeadsUpService(source: source, defaults: makeDefaults(), clock: { now })
        service.start()
        #expect(!service.isEnabled)
        #expect(source.requestCount == 0)
        #expect(service.headsUp == nil)

        await service.setEnabled(true)
        #expect(source.requestCount == 1)
        #expect(service.authorization == .granted)
        #expect(service.headsUp?.id == "a")
    }

    @Test
    func aDeniedRequestLeavesNothingShowing() async {
        let source = StubCalendarSource(authorization: .notDetermined, grantOnRequest: false, events: [event("a", startsIn: 2)])
        let service = CalendarHeadsUpService(source: source, defaults: makeDefaults(), clock: { now })
        await service.setEnabled(true)
        #expect(service.authorization == .denied)
        #expect(service.headsUp == nil)
        #expect(!service.isInMeeting)
    }

    @Test
    func quietsOnlyWhenAskedAndInAMeeting() async {
        let source = StubCalendarSource(authorization: .granted, events: [event("call", startsIn: -10)])
        let service = CalendarHeadsUpService(source: source, defaults: makeDefaults(), clock: { now })
        await service.setEnabled(true)
        #expect(service.isInMeeting)
        #expect(!service.isQuietingNow)

        service.quietDuringMeetings = true
        #expect(service.isQuietingNow)

        source.stubEvents = [event("call", startsIn: -10, busy: false)]
        await service.refreshNow()
        #expect(!service.isQuietingNow)

        await service.setEnabled(false)
        #expect(!service.isQuietingNow)
        #expect(service.headsUp == nil)
    }

    @Test
    func dismissingHidesThatMeetingOnly() async {
        let source = StubCalendarSource(authorization: .granted, events: [event("a", startsIn: 1), event("b", startsIn: 4)])
        let service = CalendarHeadsUpService(source: source, defaults: makeDefaults(), clock: { now })
        await service.setEnabled(true)
        #expect(service.headsUp?.id == "a")
        service.dismissHeadsUp()
        #expect(service.headsUp?.id == "b")
    }

    @Test
    func theNextMeetingIsNeverTheOneUnderWay() async {
        let source = StubCalendarSource(authorization: .granted, events: [event("now", startsIn: -30, length: 60), event("later", startsIn: 30)])
        let service = CalendarHeadsUpService(source: source, defaults: makeDefaults(), clock: { now })
        await service.setEnabled(true)
        #expect(service.nextEvent?.id == "later")
        #expect(service.isInMeeting)

        source.stubEvents = [event("now", startsIn: -30, length: 60)]
        await service.refreshNow()
        #expect(service.nextEvent == nil)
        #expect(service.isInMeeting)
    }

    @Test
    func settingsPersistAndCalendarChoiceNarrowsTheFetch() async {
        let defaults = makeDefaults()
        let source = StubCalendarSource(authorization: .granted, events: [event("a", startsIn: 2)])
        let service = CalendarHeadsUpService(source: source, defaults: defaults, clock: { now })
        await service.setEnabled(true)
        service.leadTime = .ten
        service.quietDuringMeetings = true
        service.setCalendar("home", selected: false)
        await service.settle()
        #expect(service.selectedCalendarIDs == ["work"])
        #expect(source.lastCalendarIDs == .some(["work"]))

        // Ticking everything again means "all", so new calendars follow.
        service.setCalendar("home", selected: true)
        #expect(service.selectedCalendarIDs == nil)

        let reloaded = CalendarHeadsUpService(source: source, defaults: defaults, clock: { now })
        #expect(reloaded.isEnabled)
        #expect(reloaded.leadTime == .ten)
        #expect(reloaded.quietDuringMeetings)
    }

    /// Only "work" was ticked, and it was removed from macOS: the one left
    /// can still be ticked, or no meeting would ever show again.
    @Test
    func theOnlyCalendarLeftCanBeTickedAgain() async {
        let source = StubCalendarSource(authorization: .granted, events: [event("a", startsIn: 2)])
        let service = CalendarHeadsUpService(source: source, defaults: makeDefaults(), clock: { now })
        await service.setEnabled(true)
        #expect(service.offersCalendarChoice)
        service.setCalendar("home", selected: false)
        await service.settle()

        source.stubCalendars.removeAll { $0.id == "work" }
        await service.refreshNow()
        #expect(!service.isCalendarSelected("home"))
        #expect(service.offersCalendarChoice)

        service.setCalendar("home", selected: true)
        #expect(service.selectedCalendarIDs == nil)
        // One calendar, and it's read: nothing to choose.
        #expect(!service.offersCalendarChoice)
        await service.settle()
        #expect(source.lastCalendarIDs == .some(nil))
    }

    @Test
    func resetCalendarAccessWaitsForExplicitRequest() async {
        let defaults = makeDefaults()
        defaults.set(true, forKey: CalendarHeadsUpService.enabledDefaultsKey)
        let source = StubCalendarSource(authorization: .notDetermined, events: [event("a", startsIn: 2)])
        let service = CalendarHeadsUpService(source: source, defaults: defaults, clock: { now })
        service.start()
        await service.settle()
        #expect(source.requestCount == 0)
        #expect(service.authorization == .notDetermined)
        #expect(service.headsUp == nil)
        await service.requestAccess()
        #expect(source.requestCount == 1)
        #expect(service.authorization == .granted)
        #expect(service.headsUp?.id == "a")
    }

    @Test
    func aDeniedLaunchNeverAsks() async {
        let defaults = makeDefaults()
        defaults.set(true, forKey: CalendarHeadsUpService.enabledDefaultsKey)
        let source = StubCalendarSource(authorization: .denied, events: [event("a", startsIn: 2)])
        let service = CalendarHeadsUpService(source: source, defaults: defaults, clock: { now })
        service.start()
        await service.settle()
        #expect(source.requestCount == 0)
        #expect(service.headsUp == nil)
    }

    @Test
    func accessGrantedInSystemSettingsIsNoticed() async {
        let defaults = makeDefaults()
        defaults.set(true, forKey: CalendarHeadsUpService.enabledDefaultsKey)
        let source = StubCalendarSource(authorization: .denied, events: [event("a", startsIn: 2)])
        let service = CalendarHeadsUpService(source: source, defaults: defaults, clock: { now })
        service.start()
        await service.settle()
        #expect(service.authorization == .denied)

        // The user flips the switch in Privacy & Security, then comes back.
        source.authorization = .granted
        service.accessMayHaveChanged()
        await service.settle()
        #expect(service.authorization == .granted)
        #expect(service.headsUp?.id == "a")
    }

    @Test
    func aBurstOfCalendarChangesRefetchesOnce() async {
        let source = StubCalendarSource(authorization: .granted, events: [event("a", startsIn: 2)])
        let service = CalendarHeadsUpService(
            source: source, defaults: makeDefaults(), changeDebounce: .milliseconds(30), clock: { now }
        )
        await service.setEnabled(true)
        let fetchesBefore = source.fetchCount
        for _ in 0..<5 { source.onChange?() }
        await service.settle()
        #expect(source.fetchCount == fetchesBefore + 1)
    }

    @Test
    func plainHTTPCallLinksOpenOverHTTPS() {
        let url = MeetingLinkExtractor.joinURL(url: URL(string: "http://acme.zoom.us/j/123?pwd=x"), location: nil, notes: nil)
        #expect(url?.absoluteString == "https://acme.zoom.us/j/123?pwd=x")
        let fromNotes = MeetingLinkExtractor.joinURL(url: nil, location: nil, notes: "Join: http://meet.google.com/abc-defg-hij")
        #expect(fromNotes?.scheme == "https")
        #expect(MeetingLinkExtractor.joinURL(url: URL(string: "ftp://zoom.us/j/123"), location: nil, notes: nil) == nil)
    }

    @Test
    func theHarnessFixtureIsAJoinableMeetingMinutesAway() {
        let fixture = CalendarFixtureSource(
            environment: ["NOTCHTUNE_HARNESS_CALENDAR_EVENT": "Design review|5|https://meet.google.com/abc-defg-hij"],
            now: now
        )
        let events = fixture?.events(from: now.addingTimeInterval(-3600), to: now.addingTimeInterval(3600), calendarIDs: nil)
        #expect(events?.first?.title == "Design review")
        #expect(events?.first?.start == now.addingTimeInterval(300))
        #expect(events?.first?.joinURL?.host == "meet.google.com")
        #expect(CalendarFixtureSource(environment: [:]) == nil)
    }
}

struct MeetingLiveActivityTests {
    private func session(_ id: String, phase: SessionPhase) -> AgentSession {
        AgentSession(
            id: id, title: "Codex · \(id)", tool: .codex, origin: .live,
            attachmentState: .attached, phase: phase, summary: phase.displayName, updatedAt: now
        )
    }

    private let meeting = event("Standup", startsIn: 3, join: "https://meet.google.com/abc-defg-hij")

    @Test
    func needsYouOutranksTheMeeting() {
        let waiting = [session("w", phase: .waitingForApproval)]
        for mode in IslandLiveActivityMode.allCases {
            let activity = IslandLiveActivity.resolve(
                mode: mode, sessions: waiting, finishedPeekSessionID: nil,
                runningSince: [:], attentionSince: [:], meeting: meeting
            )
            #expect(activity?.kind != .meeting, "\(mode)")
        }
    }

    @Test
    func theMeetingOutranksWorkAndShowsEvenWithLiveActivitiesOff() {
        let working = [session("r", phase: .running)]
        let active = IslandLiveActivity.resolve(
            mode: .active, sessions: working, finishedPeekSessionID: nil,
            runningSince: [:], attentionSince: [:], meeting: meeting
        )
        #expect(active?.kind == .meeting)
        #expect(active?.title == "Standup")
        #expect(active?.otherCount == 1)
        #expect(active?.tool == nil)

        let off = IslandLiveActivity.resolve(
            mode: .off, sessions: [], finishedPeekSessionID: nil,
            runningSince: [:], attentionSince: [:], meeting: meeting
        )
        #expect(off?.kind == .meeting)
    }

    @Test
    func aFreshFinishStillGetsItsPeek() {
        let finished = [session("f", phase: .completed)]
        let activity = IslandLiveActivity.resolve(
            mode: .events, sessions: finished, finishedPeekSessionID: "f",
            runningSince: [:], attentionSince: [:], meeting: meeting
        )
        #expect(activity?.kind == .finished)
    }

    @Test
    func theJoinMarkWidensTheRightWing() {
        let joinable = IslandLiveActivity.meetingActivity(meeting, otherCount: 0)
        var plain = meeting
        plain.joinURL = nil
        #expect(joinable.trailingWidth > IslandLiveActivity.meetingActivity(plain, otherCount: 0).trailingWidth)
    }
}
