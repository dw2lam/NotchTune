import AppKit
import Foundation
import SwiftUI
import Testing
@testable import NotchTuneApp
import NotchTuneCore

/// What's New: which launch shows it, what the registry holds, and how the
/// notch takes and gives back the walkthrough.
@MainActor
@Suite(.serialized)
struct WhatsNewTests {
    init() {
        UserDefaults.standard.set(true, forKey: "overlay.sound.muted")
    }

    // MARK: - Versions

    @Test
    func versionsCompareNumericallyDotByDot() {
        #expect(WhatsNew.compare("2.4.0", "2.3.4") == .orderedDescending)
        #expect(WhatsNew.compare("2.10.0", "2.9.9") == .orderedDescending)
        #expect(WhatsNew.compare("2.4", "2.4.0") == .orderedSame)
        #expect(WhatsNew.compare("v2.4.0", "2.4.0") == .orderedSame)
        #expect(WhatsNew.compare("2.4.0-beta", "2.4.0") == .orderedSame)
        #expect(WhatsNew.compare("2.3.4", "2.4.0") == .orderedAscending)
    }

    // MARK: - When it shows

    private let entries = [
        WhatsNewEntry(version: "2.4.0", pages: [WhatsNewPage(id: "a", visual: .vitals, title: "A", body: "a")]),
        WhatsNewEntry(version: "2.2.0", pages: [WhatsNewPage(id: "b", visual: .fans, title: "B", body: "b")]),
    ]

    private func decide(_ current: String?, seen: String?, fresh: Bool = false) -> WhatsNew.LaunchDecision {
        WhatsNew.launchDecision(currentVersion: current, lastSeenVersion: seen, isFreshInstall: fresh, entries: entries)
    }

    @Test
    func anUpgradeShowsTheNewReleaseOnce() {
        #expect(decide("2.4.0", seen: "2.3.4") == .init(show: "2.4.0"))
        // Seen: the next launch of the same version shows nothing.
        #expect(decide("2.4.0", seen: "2.4.0") == .init())
    }

    @Test
    func aFreshInstallOnlyRecordsTheVersion() {
        // Onboarding's tour runs instead.
        #expect(decide("2.4.0", seen: nil, fresh: true) == .init(recordNow: "2.4.0"))
    }

    @Test
    func anUpgradeFromBeforeWhatsNewExistedStillShowsIt() {
        // Nothing stored, but onboarding was done long ago.
        #expect(decide("2.4.0", seen: nil, fresh: false) == .init(show: "2.4.0"))
    }

    @Test
    func aDowngradeOrTheSameVersionShowsNothing() {
        #expect(decide("2.3.4", seen: "2.4.0") == .init())
        #expect(decide("2.4.0", seen: "2.4.0") == .init())
    }

    @Test
    func aPatchReleaseWithoutNotesShowsItsMinorReleaseUnlessSeen() {
        // 2.3.4 → 2.4.1: 2.4.0's notes are new to this user.
        #expect(decide("2.4.1", seen: "2.3.4") == .init(show: "2.4.0"))
        // 2.4.0 → 2.4.1: nothing new to show, just remember the version.
        #expect(decide("2.4.1", seen: "2.4.0") == .init(recordNow: "2.4.1"))
    }

    /// The same version, shipped again with cards of its own.
    @Test
    func aVersionThatWentOutAgainShowsItsNewCardsOnce() {
        let entries = [WhatsNewEntry(version: "2.4.0", revision: 1, pages: self.entries[0].pages), self.entries[1]]
        func decide(_ current: String, seen: String?, fresh: Bool = false) -> WhatsNew.LaunchDecision {
            WhatsNew.launchDecision(currentVersion: current, lastSeenVersion: seen, isFreshInstall: fresh, entries: entries)
        }
        // From its first build, and from the release before.
        #expect(decide("2.4.0", seen: "2.4.0") == .init(show: "2.4.0"))
        #expect(decide("2.4.0", seen: "2.3.4") == .init(show: "2.4.0"))
        #expect(entries[0].seenVersion == "2.4.0.1")
        // Seen, on this version and on the next.
        #expect(decide("2.4.0", seen: "2.4.0.1") == .init())
        #expect(decide("2.4.1", seen: "2.4.0.1") == .init(recordNow: "2.4.1"))
        // A fresh install has nothing left to show.
        #expect(decide("2.4.0", seen: nil, fresh: true) == .init(recordNow: "2.4.0.1"))
    }

    /// Everyone on the first 2.6.5 has its one card behind them.
    @Test
    func theSecondBuildOf265ShowsItsCards() {
        #expect(
            WhatsNew.launchDecision(currentVersion: "2.6.5", lastSeenVersion: "2.6.5", isFreshInstall: false) == .init(show: "2.6.5")
        )
        #expect(WhatsNew.launchDecision(currentVersion: "2.6.5", lastSeenVersion: "2.6.5.1", isFreshInstall: false) == .init())
    }

    @Test
    func anUnknownVersionDoesNothing() {
        // A bare debug binary has no Info.plist.
        #expect(decide(nil, seen: "2.3.4") == .init())
        #expect(decide("", seen: nil) == .init())
    }

    @Test
    func theStoreNeverGoesBackAVersion() {
        let defaults = UserDefaults(suiteName: scratchSuite("whats-new-\(UUID().uuidString)"))!
        let store = WhatsNewStore(defaults: defaults)
        #expect(store.lastSeenVersion == nil)
        store.markSeen("2.4.0")
        store.markSeen("2.3.4")
        #expect(store.lastSeenVersion == "2.4.0")
        store.markSeen("2.4.1")
        #expect(store.lastSeenVersion == "2.4.1")
    }

    // MARK: - Registry

    @Test
    func everyPageHasATitleABodyAndAUniqueID() {
        #expect(!WhatsNew.entries.isEmpty)
        for entry in WhatsNew.entries {
            #expect(!entry.pages.isEmpty, "\(entry.version) has no pages")
            #expect(Set(entry.pages.map(\.id)).count == entry.pages.count, "\(entry.version) repeats a page id")
            for page in entry.pages {
                #expect(!page.title.trimmingCharacters(in: .whitespaces).isEmpty)
                #expect(!page.body.trimmingCharacters(in: .whitespaces).isEmpty)
                #expect(page.title.count <= 28, "\(page.id): title too long for the card")
                #expect(page.body.count <= 130, "\(page.id): body too long for the card")
                if let button = page.button {
                    #expect(!button.title.isEmpty)
                }
            }
        }
    }

    @Test
    func releasesAreUniqueAndNewestFirst() {
        let versions = WhatsNew.entries.map(\.version)
        #expect(Set(versions).count == versions.count)
        for (newer, older) in zip(versions, versions.dropFirst()) {
            #expect(WhatsNew.compare(newer, older) == .orderedDescending)
        }
    }

    @Test
    func theNextReleaseHasNotesAndNoneIsBehindTheLastPublishedOne() throws {
        #expect(WhatsNew.entry(for: "2.4.0") != nil)
        #expect(WhatsNew.latest(atOrBelow: "2.4.0")?.version == "2.4.0")
        // The newest notes are for a release at or past the appcast's newest.
        let appcast = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("appcast.xml")
        let text = try String(contentsOf: appcast, encoding: .utf8)
        let published = text.components(separatedBy: "<sparkle:shortVersionString>").dropFirst()
            .compactMap { $0.components(separatedBy: "<").first }
        let newestPublished = try #require(published.max { WhatsNew.compare($0, $1) == .orderedAscending })
        let newestNotes = try #require(WhatsNew.entries.first?.version)
        #expect(WhatsNew.compare(newestNotes, newestPublished) != .orderedAscending)
    }

    @Test
    func theWalkthroughSaysVitalsAndHowToRearrangeTabs() throws {
        let entry = try #require(WhatsNew.entry(for: "2.4.0"))
        let text = entry.pages.map { "\($0.title) \($0.body) \($0.button?.title ?? "")" }.joined(separator: " ")
        #expect(text.contains("Vitals"))
        #expect(!text.contains("System tab"))
        #expect(text.contains("Click the pencil to rearrange or hide tabs"))
        #expect(entry.pages.first?.button?.action == .openIslandTab(.system))
    }

    /// The one of the app here, or the picture that comes with NotchTune.
    @Test
    func dotStudiosCardHasItsOwnIcon() throws {
        let entry = try #require(WhatsNew.entry(for: "2.6.2"))
        #expect(entry.pages.first?.visual == .dotStudio)
        let picture = try #require(Bundle.appResources.url(forResource: "dotstudio-icon", withExtension: "png"))
        #expect(NSImage(contentsOf: picture)?.isValid == true)
        try renderToolView(HStack(spacing: 20) {
            DotStudioIcon(url: DotStudioIcon.app).frame(width: 84, height: 84)
            DotStudioIcon(url: nil).frame(width: 84, height: 84)
        }.padding(14), name: "dotstudio-icons")
    }

    // MARK: - Delivery

    private func canPresent(
        _ status: NotchStatus,
        surface: IslandSurface = .sessionList(),
        closing: Bool = false,
        fullscreen: Bool = false,
        notice: Bool = false,
        attention: Int = 0,
        tour: Bool = false,
        replay: Bool = false
    ) -> Bool {
        WhatsNewDelivery.canPresent(
            status: status, surface: surface, isClosing: closing, isFullscreen: fullscreen,
            hasNotice: notice, attentionCount: attention, isTourActive: tour, isReplay: replay
        )
    }

    @Test
    func itOnlyTakesAFreeNotch() {
        #expect(canPresent(.closed))
        #expect(!canPresent(.closed, attention: 1))
        #expect(!canPresent(.closed, notice: true))
        #expect(!canPresent(.closed, closing: true))
        #expect(!canPresent(.closed, fullscreen: true))
        #expect(!canPresent(.closed, tour: true))
        // After an update it never takes an open notch…
        #expect(!canPresent(.opened))
        // …a replay may, unless an agent's card or a notice is on it.
        #expect(canPresent(.opened, replay: true))
        #expect(!canPresent(.opened, surface: .sessionList(actionableSessionID: "s"), replay: true))
        #expect(!canPresent(.opened, surface: .notice, replay: true))
        #expect(!canPresent(.closed, attention: 2, replay: true))
    }

    private func makeModel() -> AppModel {
        let model = AppModel(
            isNotificationSessionAlreadyFrontmost: { _ in false },
            frontmostBundleIdentifierProvider: { nil }
        )
        model.disablesOverlayEventMonitoringDuringHarness = true
        model.isSoundMuted = true
        model.notchStatus = .closed
        model.notchOpenReason = nil
        model.whatsNewStore = WhatsNewStore(defaults: UserDefaults(suiteName: scratchSuite("whats-new-\(UUID().uuidString)"))!)
        return model
    }

    @Test
    func aQueuedWalkthroughOpensTheClosedNotchPassivelyAndIsMarkedSeen() throws {
        let model = makeModel()
        let entry = try #require(WhatsNew.entry(for: "2.4.0"))
        model.whatsNew.queue(entry, fromLaunch: true)

        model.overlay.deliverWhatsNew()

        #expect(model.notchStatus == .opened)
        #expect(model.islandSurface == .whatsNew)
        #expect(model.notchOpenReason == .notification)
        #expect(!model.whatsNew.isPending)
        #expect(model.whatsNewStore.lastSeenVersion == "2.4.0")
        // The user's app keeps the keyboard.
        #expect(OverlayPanelController.shouldActivatePanel(for: model.notchOpenReason) == false)
        #expect(OverlayPanelController.takesKeyOnOpen(for: model.notchOpenReason) == false)
        // It waits for the user: no pointer-exit collapse.
        #expect(model.overlay.shouldAutoCollapseOnMouseLeave == false)
    }

    @Test
    func theNotchOpensForTheNewYear() throws {
        let model = makeModel()
        let name = "new-year-\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        model.overlay.defaults = defaults
        let midnight = NewYear.start()
        #expect(model.greetNewYear(at: midnight.addingTimeInterval(-1)) == nil && model.notchStatus == .closed)
        // Not over a message being written; it waits.
        model.overlay.hasChatDraft = true
        #expect(model.greetNewYear(at: midnight) == false)
        model.overlay.hasChatDraft = false
        #expect(model.greetNewYear(at: midnight) == true)
        #expect(model.notchStatus == .opened && model.islandSurface == .newYear(2027) && !model.shouldAutoCollapseOnMouseLeave)
        model.overlay.closeNewYear()
        #expect(model.notchStatus == .closed)
        #expect(model.greetNewYear(at: midnight.addingTimeInterval(60)) == nil, "once")
    }

    @Test
    func itWaitsForANoticeAndFollowsItsClose() async throws {
        let model = makeModel()
        model.overlay.noticeDisplayDuration = 60
        model.post(AppNotice(message: "Couldn't jump."))
        #expect(model.islandSurface == .notice)

        model.whatsNew.queue(try #require(WhatsNew.entry(for: "2.4.0")), fromLaunch: true)
        model.overlay.deliverWhatsNew()
        #expect(model.islandSurface == .notice)
        #expect(model.whatsNew.isPending)
        #expect(model.whatsNewStore.lastSeenVersion == nil)

        model.dismissNotice()
        try await Task.sleep(for: .seconds(CloseMorph.settled + 0.15))
        #expect(model.islandSurface == .whatsNew)
        #expect(model.whatsNewStore.lastSeenVersion == "2.4.0")
    }

    @Test
    func anAgentsCardTakesOverAndTheWalkthroughComesBackOnTheSameCard() async throws {
        let model = makeModel()
        model.whatsNew.queue(try #require(WhatsNew.entry(for: "2.4.0")), page: 2)
        model.overlay.deliverWhatsNew()
        #expect(model.islandSurface == .whatsNew)

        model.notchOpen(reason: .notification, surface: .sessionList(actionableSessionID: "session"))
        #expect(model.islandSurface == .sessionList(actionableSessionID: "session"))
        #expect(model.whatsNew.isPending)

        model.notchClose()
        try await Task.sleep(for: .seconds(CloseMorph.settled + 0.15))
        #expect(model.islandSurface == .whatsNew)
        #expect(model.whatsNew.pageIndex == 2)
    }

    @Test
    func nextBackDoneAndClose() throws {
        let model = makeModel()
        let entry = try #require(WhatsNew.entry(for: "2.4.0"))
        model.replayWhatsNew(entry)
        #expect(model.islandSurface == .whatsNew)
        #expect(model.whatsNew.isFirstPage)

        model.whatsNew.back()
        #expect(model.whatsNew.pageIndex == 0)
        model.advanceWhatsNew()
        #expect(model.whatsNew.pageIndex == 1)
        model.whatsNew.go(to: entry.pages.count - 1)
        #expect(model.whatsNew.isLastPage)
        model.whatsNew.next()
        #expect(model.whatsNew.pageIndex == entry.pages.count - 1)

        // Done on the last card closes the notch.
        model.advanceWhatsNew()
        #expect(model.notchStatus == .closed)
    }

    @Test
    func openVitalsSwitchesTheNotchToTheTabTurningItOnIfNeeded() throws {
        let model = makeModel()
        let hidden = model.islandHiddenTabs
        defer { model.islandHiddenTabs = hidden }
        model.islandHiddenTabs.insert(.system)
        model.replayWhatsNew(try #require(WhatsNew.entry(for: "2.4.0")))

        model.performWhatsNewAction(.openIslandTab(.system))

        #expect(model.notchStatus == .opened)
        #expect(model.islandSurface == .sessionList())
        #expect(model.islandActiveTab == .system)
        #expect(model.isTabVisible(.system))
    }

    @Test
    func theWalkthroughKeys() {
        #expect(WhatsNewKey(keyCode: 123) == .back)
        #expect(WhatsNewKey(keyCode: 124) == .next)
        #expect(WhatsNewKey(keyCode: 36) == .advance)
        #expect(WhatsNewKey(keyCode: 53) == .close)
        #expect(WhatsNewKey(keyCode: 0) == nil)
    }
}

/// Renders every card of the newest walkthrough at the notch's toast width,
/// and the release notes in Settings → General, offscreen. Each card's
/// content must fit the card. Set `NOTCHTUNE_WHATS_NEW_RENDER_DIR` to also
/// write the PNGs for a look.
@MainActor
struct WhatsNewRenderTests {
    @Test
    func eachYearIsGreetedOnceOnItsFirstDay() throws {
        var calendar = Calendar(identifier: .buddhist)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Toronto"))
        let start = NewYear.start(in: calendar)
        func due(_ seconds: Double, _ greeted: Int = 0) -> Int? {
            NewYear.due(at: start.addingTimeInterval(seconds), lastGreeted: greeted, calendar: calendar)
        }
        #expect(due(-1) == nil && due(0) == 2027 && due(86_399) == 2027 && due(86_400) == nil)
        #expect(due(5, 2027) == nil && due(365 * 86_400, 2027) == 2028)
        #expect(NewYear.next(after: start.addingTimeInterval(-5), calendar: calendar) == start)
        #expect(NewYear.next(after: start, calendar: calendar) == start.addingTimeInterval(365 * 86_400))
    }

    @Test
    func theNewYearCountsDownToZero() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Toronto"))
        let start = NewYear.start(in: calendar)
        #expect(start.ISO8601Format() == "2027-01-01T05:00:00Z", "midnight where the user is")
        func left(_ seconds: Double) -> NewYear.Left? { NewYear.left(at: start.addingTimeInterval(-seconds), until: start) }
        #expect(left(3 * 86_400 + 4 * 3_600 + 5 * 60 + 6) == .init(days: 3, hours: 4, minutes: 5, seconds: 6))
        #expect(left(0.4) == .init(days: 0, hours: 0, minutes: 0, seconds: 1))
        #expect(left(0) == nil && left(-86_400) == nil)
        let entry = try #require(WhatsNew.entry(for: "2.6.10"))
        #expect(entry.pages.first?.visual == .newYear)
        for (name, time) in [("burst", 0.45), ("fall", 1.6)] {
            _ = try render(card(entry, 0, holdsHeight: true).overlay { NewYearConfetti.pieces(at: time).padding(16) }, name: "new-year-\(name)")
        }
        _ = try render(NewYearCountdown.face(nil).frame(width: 172, height: 112).padding(16).background(.black), name: "new-year-here")
    }

    /// The toast-width panel, less the side insets the notch puts around it.
    private static let cardWidth = NotificationSurfaceMetrics.panelWidth - 2 * 16

    @Test
    func everyCardFitsAndRenders() throws {
        for entry in WhatsNew.entries {
            for index in entry.pages.indices {
                let natural = try render(card(entry, index, holdsHeight: false), name: nil)
                #expect(natural <= WhatsNewCardView.height, "\(entry.version) card \(index) needs \(natural)pt")
                _ = try render(card(entry, index, holdsHeight: true), name: "whats-new-\(entry.version)-\(index + 1)-\(entry.pages[index].id)")
            }
        }
    }

    @Test
    func theReleaseNotesRenderInGeneral() throws {
        let view = WhatsNewSettingsCard(
            currentVersion: WhatsNew.entries.first?.version,
            lang: LanguageManager.shared
        )
        // The theme's window chrome is AppKit, which ImageRenderer can't
        // draw; its type, tint and button styles are what matter here.
        .foregroundStyle(SettingsTheme.paper)
        .tint(SettingsTheme.accent)
        .buttonStyle(SettingsCapsuleButtonStyle())
        .frame(width: 640)
        .padding(24)
        .background(SettingsTheme.window)
        .environment(\.colorScheme, .dark)
        let height = try render(view, name: "whats-new-settings-general")
        #expect(height > 200)
    }

    private func card(_ entry: WhatsNewEntry, _ index: Int, holdsHeight: Bool) -> some View {
        WhatsNewCardView(entry: entry, pageIndex: index, holdsCardHeight: holdsHeight)
            .frame(width: Self.cardWidth)
            .padding(16)
            .background(Color.black)
            .environment(\.colorScheme, .dark)
    }

    private func render<V: View>(_ view: V, name: String?) throws -> CGFloat {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.nsImage)
        if let name, let directory = ProcessInfo.processInfo.environment["NOTCHTUNE_WHATS_NEW_RENDER_DIR"],
           let tiff = image.tiffRepresentation,
           let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
        }
        // Less the 16pt padding on each side added above for the picture.
        return image.size.height - 32
    }
}
