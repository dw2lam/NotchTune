import SwiftUI
import AppKit
import Testing
@testable import NotchTuneApp

@MainActor
struct AppUpdatesTests {
    private let machine = AppUpdateFeeds.Machine(macOS: "15.2.0", darwin: "24.2.0", architecture: "arm64")

    private func appcast(_ items: String) -> Data {
        Data("""
        <?xml version="1.0"?><rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><title>x</title>\(items)</channel></rss>
        """.utf8)
    }

    @Test(arguments: [("1.10", "1.9", true), ("1.2.0", "1.2", false), ("2.0", "10.0", false), ("5", "5beta", true), ("v3.1", "3.0", true),
                      ("3.5.262,260717d", "3.5.262", false), ("1.0", "1.0", false)])
    func versions(candidate: String, installed: String, isNewer: Bool) {
        #expect(AppVersion.isNewer(candidate, than: installed) == isNewer)
    }

    @Test func onlyPublicHTTPSAddresses() {
        #expect(AppUpdateFeeds.publicURL("https://updates.example.com/appcast.xml") != nil)
        for bad in ["http://example.com/a", "file:///etc/passwd", "https://localhost/a", "https://127.0.0.1/a", "https://[::1]/a",
                    "https://user:pass@example.com/", "https://printer.local/a", "https://2130706433/", "", "ftp://example.com"] {
            #expect(AppUpdateFeeds.publicURL(bad) == nil)
        }
        let info: [String: Any] = [:]
        #expect(AppUpdateFeeds.feed(info: info, configuration: "provider: github\nowner: me\nrepo: thing\n")?.url.absoluteString
            == "https://github.com/me/thing/releases/latest/download/latest-mac.yml")
        #expect(AppUpdateFeeds.feed(info: info, configuration: "provider: github\nowner: ..\nrepo: thing\n") == nil)
        #expect(AppUpdateFeeds.feed(info: info, configuration: "provider: generic\nurl: https://x.example.com/a\ntoken: abc\n") == nil)
    }

    @Test func picksTheNewestReleaseThisMacCanRun() throws {
        let feed = appcast("""
        <item><sparkle:version>120</sparkle:version><sparkle:shortVersionString>1.2</sparkle:shortVersionString><sparkle:releaseNotesLink>https://x.example.com/notes</sparkle:releaseNotesLink><enclosure url="https://x.example.com/1.2.zip"/></item>
        <item><sparkle:version>130</sparkle:version><sparkle:shortVersionString>1.3</sparkle:shortVersionString><sparkle:minimumSystemVersion>16.0</sparkle:minimumSystemVersion><enclosure url="https://x.example.com/1.3.zip"/></item>
        <item><sparkle:version>140</sparkle:version><sparkle:shortVersionString>1.4</sparkle:shortVersionString><sparkle:channel>beta</sparkle:channel><enclosure url="https://x.example.com/1.4.zip"/></item>
        <item><enclosure url="https://x.example.com/1.1.zip" sparkle:version="110" sparkle:shortVersionString="1.1"/></item>
        """)
        let releases = try #require(AppUpdateFeeds.releases(feed, format: .appcast))
        let app = InstalledApp(name: "Tool", bundleID: "com.maker.Tool", path: "/x/Tool.app", version: "1.0", build: "100")
        let update = try #require(AppUpdateFeeds.update(for: app, in: releases, format: .appcast, machine: machine))
        #expect(update.latest == "1.2" && update.installed == "1.0" && update.notes?.path == "/notes")
        var current = app
        current.build = "120"
        #expect(AppUpdateFeeds.update(for: current, in: releases, format: .appcast, machine: machine) == nil)
        #expect(AppUpdateFeeds.releases(Data("<html/>".utf8), format: .appcast) == nil)
        #expect(AppUpdateFeeds.releases(Data("<!DOCTYPE x [<!ENTITY a SYSTEM \"file:///etc/passwd\">]><rss><channel/></rss>".utf8), format: .appcast) == nil)
        let manifest = try #require(AppUpdateFeeds.releases(Data("version: 2.0.0\nfiles:\n  - url: a.zip\nminimumSystemVersion: 25.0.0\n".utf8), format: .manifest))
        #expect(AppUpdateFeeds.update(for: app, in: manifest, format: .manifest, machine: machine) == nil)
    }

    private func check(_ lab: AppToolLab) -> AppUpdateCheck {
        AppUpdateCheck(services: lab.services, machine: machine, country: "ca")
    }

    @Test func asksEachAppOnlyItsOwnPlace() async throws {
        let lab = try AppToolLab()
        try lab.installBrew()
        try lab.app("Applications/Tool.app", id: "com.maker.Tool", info: ["SUFeedURL": "https://x.example.com/appcast.xml"])
        try lab.app("Applications/Store.app", id: "com.store.App")
        try lab.file("Applications/Store.app/Contents/_MASReceipt/receipt")
        // Homebrew's app isn't asked twice, though it has a feed too.
        try lab.app("Applications/Harbor.app", id: "com.harbor.App", version: "4.12.1", info: ["SUFeedURL": "https://harbor.example.com/a.xml"])
        try lab.app("Applications/Silent.app", id: "com.silent.App")
        try lab.app("Applications/Pages.app", id: "com.apple.iWork.Pages", info: ["SUFeedURL": "https://apple.example.com/a.xml"])
        let feed = appcast("<item><sparkle:version>2.0</sparkle:version><enclosure url=\"https://x.example.com/2.zip\"/></item>")
        lab.answer = { url in
            url.host == "itunes.apple.com"
                ? .data(Data(#"{"results":[{"kind":"mac-software","bundleId":"com.store.App","version":"3.0","trackViewUrl":"https://apps.apple.com/app/id1"}]}"#.utf8))
                : url.host == "x.example.com" ? .data(feed) : .failed
        }
        lab.respond = BrewSample.respond
        let result = await check(lab).run()
        #expect(result.items.map(\.name) == ["Harbor", "Store", "Tool"])
        #expect(result.items.map(\.latest) == ["4.13.0", "3.0", "2.0"])
        #expect(result.items.first?.cask == "harbor")
        #expect(result.withoutSource == 1 && result.unchecked.isEmpty)
        let fetched = lab.events("fetch")
        #expect(fetched.count == 2)
        // The store hears of its own app and no other.
        #expect(fetched.filter { $0.contains("itunes") }.allSatisfy { $0.contains("com.store.App") && !$0.contains("maker") && !$0.contains("silent") })
        #expect(lab.commands.map(\.arguments) == [["info", "--json=v2", "--installed"], ["outdated", "--cask", "--greedy", "--json=v2"]])
    }

    /// A second copy of an app Homebrew looks after, in the other folder.
    @Test func onlyTheCopyHomebrewInstalledIsHomebrews() async throws {
        let lab = try AppToolLab()
        try lab.installBrew()
        let info = ["SUFeedURL": "https://x.example.com/appcast.xml"]
        let managed = try lab.app("Applications/Harbor.app", id: "com.harbor.App", version: "4.12.1", info: info)
        let own = try lab.app("home/Applications/Harbor.app", id: "com.harbor.App", version: "4.0", info: info)
        lab.respond = BrewSample.respond
        let feed = appcast("<item><sparkle:version>4.13.0</sparkle:version><enclosure url=\"https://x.example.com/2.zip\"/></item>")
        lab.answer = { _ in .data(feed) }
        // Without the link there's no telling which one it is.
        #expect(await check(lab).run().items.map(\.source) == [.feed, .feed])
        try lab.link("brew/Caskroom/harbor/4.12.1,8790/Harbor.app", to: managed)
        let items = await check(lab).run().items
        #expect(items.first { $0.path == managed }?.cask == "harbor")
        #expect(items.first { $0.path == own }?.source == .feed)
    }

    @Test func ignoredAppsArentAskedAbout() async throws {
        let lab = try AppToolLab()
        try lab.app("Applications/Tool.app", id: "com.maker.Tool", info: ["SUFeedURL": "https://x.example.com/appcast.xml"])
        var check = check(lab)
        check.ignored = ["com.maker.Tool"]
        #expect(await check.run().items.isEmpty)
        check = self.check(lab)
        check.sources = .init(feeds: false, appStore: false, homebrew: false)
        _ = await check.run()
        #expect(lab.events("fetch").isEmpty && lab.commands.isEmpty)
    }

    @Test func aFailureIsNamedNotHidden() async throws {
        let lab = try AppToolLab()
        try lab.app("Applications/Tool.app", id: "com.maker.Tool", info: ["SUFeedURL": "https://x.example.com/appcast.xml"])
        #expect(await check(lab).run().unchecked == ["Tool"])
    }

    @Test func theScheduleNeverHurries() {
        let now = Date()
        #expect(AppUpdateSchedule.manual.next(after: nil, now: now) == nil)
        #expect(AppUpdateSchedule.daily.next(after: now, now: now) == now.addingTimeInterval(86_400))
        #expect(AppUpdateSchedule.weekly.next(after: now.addingTimeInterval(-86_400), now: now) == now.addingTimeInterval(6 * 86_400))
        #expect(AppUpdateSchedule.daily.next(after: .distantPast, now: now) == now.addingTimeInterval(300))
        #expect(AppUpdateSchedule.daily.next(after: .distantFuture, now: now) == now.addingTimeInterval(300))
    }

    @Test func byDefaultNothingWaits() throws {
        let lab = try AppToolLab()
        let module = AppUpdatesModule(lab.context, lab.services, workspaceCenter: NotificationCenter())
        module.start()
        #expect(module.nextCheck == nil && !module.watchesWake)
        module.model.schedule = .weekly
        #expect(module.nextCheck != nil && module.watchesWake)
        module.stop()
        #expect(module.nextCheck == nil && !module.watchesWake)
        module.start()
        #expect(module.nextCheck != nil)
        module.model.schedule = .manual
        #expect(module.nextCheck == nil && !module.watchesWake)
        module.stop()
        #expect(lab.events("fetch").isEmpty)
        lab.defaults.set("hourly", forKey: "tools.appUpdates.schedule")
        #expect(AppUpdatesModel(services: lab.services, options: lab.options(.appUpdates)).schedule == .manual)
    }

    @Test func announcesEachUpdateOnce() async throws {
        let lab = try AppToolLab()
        try lab.app("Applications/Tool.app", id: "com.maker.Tool", info: ["SUFeedURL": "https://x.example.com/appcast.xml"])
        let feed = appcast("<item><sparkle:version>2.0</sparkle:version><enclosure url=\"https://x.example.com/2.zip\"/></item>")
        lab.answer = { _ in .data(feed) }
        let model = AppUpdatesModel(services: lab.services, options: lab.options(.appUpdates))
        for _ in 0..<2 {
            model.check(isScheduled: true)
            await waitUntil("checked") { !model.isChecking }
        }
        #expect(lab.events("notify") == ["notchtune.appUpdates.available: Tool 2.0 is available."])
        let item = try #require(model.items.first)
        model.ignore(item, onlyThisVersion: true)
        #expect(model.items.isEmpty)
        let again = AppUpdatesModel(services: lab.services, options: lab.options(.appUpdates))
        #expect(again.rules == [AppUpdateRule(bundleID: "com.maker.Tool", name: "Tool", version: "2.0")])
        again.removeRule(again.rules[0])
        #expect(again.rules.isEmpty)
    }

    @Test func aCheckWithoutTheInternetDoesntAnnounceItAgain() async throws {
        let lab = try AppToolLab()
        try lab.app("Applications/Tool.app", id: "com.maker.Tool", info: ["SUFeedURL": "https://x.example.com/appcast.xml"])
        let feed = appcast("<item><sparkle:version>2.0</sparkle:version><enclosure url=\"https://x.example.com/2.zip\"/></item>")
        let model = AppUpdatesModel(services: lab.services, options: lab.options(.appUpdates))
        for answer in [AppToolFetch.data(feed), .failed, .data(feed)] {
            lab.answer = { _ in answer }
            model.check(isScheduled: true)
            await waitUntil("checked") { !model.isChecking }
        }
        #expect(lab.events("notify").count == 1)
    }

    @Test func updatingACaskNeedsTheConfirmation() async throws {
        let lab = try AppToolLab()
        try lab.installBrew()
        lab.respond = BrewSample.respond
        try lab.app("Applications/Harbor.app", id: "com.harbor.App", version: "4.12.1")
        try lab.app("Applications/Tool.app", id: "com.maker.Tool", info: ["SUFeedURL": "https://x.example.com/appcast.xml"])
        try lab.app("Applications/Silent.app", id: "com.silent.App")
        let feed = appcast("<item><sparkle:version>2.0</sparkle:version><link>https://x.example.com/notes</link><enclosure url=\"https://x.example.com/2.zip\"/></item>")
        lab.answer = { _ in .data(feed) }
        let model = AppUpdatesModel(services: lab.services, options: lab.options(.appUpdates))
        try renderWindow(AnyView(AppUpdatesView(model: model)), name: "updates-empty")
        model.check()
        await waitUntil("checked") { !model.isChecking }
        try renderWindow(AnyView(AppUpdatesView(model: model)), name: "updates-list")
        model.pending = model.items.first { $0.cask != nil }
        try renderWindow(AnyView(AppUpdatesView(model: model)), name: "updates-confirm")
        #expect(!lab.commands.contains { $0.arguments.first == "upgrade" })
        model.confirmUpgrade()
        await waitUntil("upgraded") { model.items.count == 1 }
        #expect(lab.commands.last?.arguments == ["upgrade", "--cask", "--greedy", "harbor"])
        model.openToUpdate(model.items[0])
        #expect(lab.events("open").first?.hasSuffix("/Applications/Tool.app/") == true)
        model.ignore(model.items[0], onlyThisVersion: false)
        try renderSettings(AnyView(AppUpdatesSettings(model: model)), name: "updates")
    }

    /// Quitting or turning the feature off leaves brew to finish.
    @Test func anUpgradeOutlivesTheFeature() async throws {
        let lab = try AppToolLab()
        try lab.installBrew()
        lab.respond = BrewSample.respond
        try lab.app("Applications/Harbor.app", id: "com.harbor.App", version: "4.12.1")
        let module = AppUpdatesModule(lab.context, lab.services, workspaceCenter: NotificationCenter()), model = module.model
        module.start()
        model.check()
        await waitUntil("checked") { !model.isChecking }
        let item = try #require(model.items.first { $0.cask != nil })
        let gate = AppToolGate(), stopped = CaptureFlag()
        lab.hold = { command in
            guard command.arguments.first == "upgrade" else { return }
            await withTaskCancellationHandler { await gate.pass() } onCancel: { stopped.raise() }
        }
        model.pending = item
        model.confirmUpgrade()
        await waitUntil("upgrading") { lab.commands.last?.arguments.first == "upgrade" }
        module.prepareForQuit()
        try await Task.sleep(for: .milliseconds(50))
        #expect(!stopped.isRaised && model.upgrades == [item.id: .running])
        await gate.open()
        await waitUntil("done") { model.upgrades.isEmpty }
    }
}
