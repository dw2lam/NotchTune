import SwiftUI
import Foundation
import Testing
@testable import NotchTuneApp

@MainActor
struct CleanerTests {
    private func identity(_ path: String) -> FileIdentity? { SafePath.identity(path) }

    @Test func theAllowlistTakesOnlyListedPlaces() throws {
        let lab = try AppToolLab()
        let list = CleanerAllowlist(home: lab.home)
        let cache = try lab.file("home/Library/Caches/com.maker.App/data")
        let folder = lab.home + "/Library/Caches/com.maker.App"
        #expect(list.refusal(folder, category: .caches, identity: identity(folder)) == nil)
        // Not the root, nothing deeper, and no other category's place.
        let root = lab.home + "/Library/Caches"
        #expect(list.refusal(root, category: .caches, identity: identity(root)) == .outside)
        #expect(list.refusal(cache, category: .caches, identity: identity(cache)) == .outside)
        #expect(list.refusal(folder, category: .logs, identity: identity(folder)) == .outside)
        for path in ["home/Documents/a.txt", "home/Library/Application Support/x", "home/Library/Preferences/a.plist", "elsewhere/x"] {
            let path = try lab.file(path)
            for category in CleanerCategory.allCases {
                #expect(list.refusal(path, category: category, identity: identity(path)) == .outside)
            }
        }
        #expect(list.refusal(lab.home, category: .caches, identity: identity(lab.home)) == .outside)
        #expect(list.refusal("/", category: .caches, identity: identity("/")) == .outside)
    }

    @Test func traversalIsRefusedNotResolved() throws {
        let lab = try AppToolLab()
        let list = CleanerAllowlist(home: lab.home)
        let documents = try lab.file("home/Documents/a")
        try lab.file("home/Library/Caches/com.maker.App/data")
        for path in [
            "/Library/Caches/../../Documents", "/Library/Caches/..", "/Library/Caches/.", "/Library/Caches/com.maker.App/..",
            "/Library/Caches//com.maker.App", "/Library/Caches/com.maker.App/", "/Library/Caches/./com.maker.App",
        ] {
            #expect(list.refusal(lab.home + path, category: .caches, identity: identity(lab.home + path)) == .outside)
        }
        #expect(list.refusal(lab.home + "-other/Library/Caches/x", category: .caches, identity: nil) == .outside)
        #expect(SafePath.exists(documents))
    }

    @Test func linksNeverLeadOut() throws {
        let lab = try AppToolLab()
        let list = CleanerAllowlist(home: lab.home)
        try lab.file("precious/photo.jpg", bytes: 100_000)
        try lab.link("home/Library/Caches/com.maker.Link", to: lab.root + "/precious")
        let link = lab.home + "/Library/Caches/com.maker.Link"
        #expect(list.refusal(link, category: .caches, identity: identity(link)) == .link)
        // A root that is itself a link.
        try lab.link("home/Library/Logs", to: lab.root + "/precious")
        let inside = lab.home + "/Library/Logs/photo.jpg"
        #expect(list.refusal(inside, category: .logs, identity: identity(inside)) == .link)
        #expect(list.contents(of: "Library/Logs").isEmpty)
        // A link inside a cache counts for nothing and its target is not measured.
        try lab.link("home/Library/Caches/com.maker.App/out", to: lab.root + "/precious")
        #expect(try #require(SafePath.size(lab.home + "/Library/Caches/com.maker.App")) < 50_000)
    }

    @Test func aSwappedFileIsLeftAlone() throws {
        let lab = try AppToolLab()
        let path = lab.home + "/Library/Caches/com.maker.App"
        try lab.file("home/Library/Caches/com.maker.App/data")
        let old = identity(path)
        try FileManager.default.moveItem(atPath: path, toPath: lab.root + "/old")
        try lab.file("home/Library/Caches/com.maker.App/data")
        #expect(CleanerAllowlist(home: lab.home).refusal(path, category: .caches, identity: old) == .changed)
        #expect(CleanerAllowlist(home: lab.home).refusal(path, category: .caches, identity: nil) == .changed)
    }

    @Test func protectedCachesAreNeverOffered() async throws {
        let lab = try AppToolLab()
        for name in ["com.apple.bird", "com.apple.FontRegistry", "com.spotify.client", "com.native-instruments.Kontakt", "app.notchtune.dev",
                     "CloudKit", ".hidden", "com.maker.App", "com.apple.Music", "pip", "Weird Name"] {
            try lab.file("home/Library/Caches/\(name)/data")
        }
        let caches = await CleanerScanner(services: lab.services, audioFolders: []).scan(.caches)
        #expect(Set(caches.map(\.name)) == ["com.maker.App", "com.apple.Music", "Weird Name"])
        #expect(caches.filter(\.isRecommended).map(\.name) == ["com.maker.App"])
        let packages = await CleanerScanner(services: lab.services, audioFolders: []).scan(.packages)
        #expect(packages.map(\.name) == ["pip"])
    }

    @Test func openAppsKeepTheirCacheUnselected() async throws {
        let lab = try AppToolLab()
        try lab.file("home/Library/Caches/com.maker.App/data")
        try lab.file("home/Library/Caches/com.maker.App.helper/data")
        try lab.file("home/Library/Caches/com.maker.Apple/data")
        let found = await CleanerScanner(services: lab.services, running: ["com.maker.app"], audioFolders: []).scan(.caches)
        #expect(found.filter(\.isRecommended).map(\.name) == ["com.maker.Apple"])
    }

    @Test func onlyRemovedAppsLeaveLeftovers() async throws {
        let lab = try AppToolLab()
        try lab.app("Applications/Here.app", id: "com.here.App")
        for name in ["com.here.App", "com.here.Other", "com.gone.App", "com.apple.Thing", "org.sparkle-project.Sparkle", "com.known.App", "plain"] {
            try lab.file("home/Library/HTTPStorages/\(name)/data")
        }
        lab.known = ["com.known.App": "/Volumes/Else/Known.app"]
        try lab.plist("home/Library/LaunchAgents/com.gone.App.agent.plist", ["Label": "com.gone.App.agent", "Program": lab.root + "/nowhere/app"])
        try lab.plist("home/Library/LaunchAgents/com.far.App.plist", ["Label": "com.far.App", "Program": "/Volumes/Disk/app"])
        try lab.plist("home/Library/LaunchAgents/com.bare.App.plist", ["Label": "com.bare.App", "ProgramArguments": ["sh", "-c", "x"]])
        try lab.plist("home/Library/LaunchAgents/com.alive.App.plist", ["Label": "com.alive.App", "Program": "/bin/sh"])
        let found = await CleanerScanner(services: lab.services, audioFolders: []).scan(.leftovers)
        #expect(Set(found.map(\.name)) == ["com.gone.App", "com.gone.App.agent.plist"])
    }

    @Test func oldDownloadsAreListedNotSelected() async throws {
        let lab = try AppToolLab()
        let old = try lab.file("home/Downloads/old.zip")
        lab.now = Date().addingTimeInterval(100 * 86_400)
        let found = await CleanerScanner(services: lab.services, downloadDays: 90).scan(.downloads)
        #expect(found.map(\.path) == [old])
        #expect(found.allSatisfy { !$0.isRecommended })
        #expect(await CleanerScanner(services: lab.services, downloadDays: 180).scan(.downloads).isEmpty)
        #expect(!CleanerRules.isOld([], now: Date(), days: 30))
        #expect(!CleanerRules.isOld([.distantPast], now: Date(), days: 0))
    }

    /// A folder's own dates say nothing about the files further down.
    @Test func aFolderIsAsOldAsItsNewestFile() async throws {
        let lab = try AppToolLab()
        let edited = try lab.file("home/Downloads/project/src/deep/main.swift")
        try lab.file("home/Downloads/archive/src/deep/main.swift")
        lab.now = Date().addingTimeInterval(100 * 86_400)
        try FileManager.default.setAttributes([.modificationDate: lab.now.addingTimeInterval(-86_400)], ofItemAtPath: edited)
        let scanner = CleanerScanner(services: lab.services, downloadDays: 90)
        let found = await scanner.scan(.downloads)
        #expect(found.map(\.name) == ["archive"])
        // Too much to look through isn't old.
        #expect(CleanerScanner.dates(lab.home + "/Downloads/archive", limit: 4)?.count == 4)
        #expect(CleanerScanner.dates(lab.home + "/Downloads/archive", limit: 3) == nil)
        // Edited after the scan, it stays.
        let other = lab.home + "/Downloads/archive/src/deep/main.swift"
        try FileManager.default.setAttributes([.modificationDate: lab.now], ofItemAtPath: other)
        #expect(scanner.clean(found).kept == ["archive"] && SafePath.exists(other))
    }

    /// An app opened since the scan keeps its cache, unless it was open then
    /// and the cache was ticked by hand.
    @Test func anAppOpenedSinceKeepsItsCache() async throws {
        let lab = try AppToolLab()
        try lab.file("home/Library/Caches/com.maker.App/data")
        try lab.file("home/Library/Caches/com.other.App/data")
        let before = await CleanerScanner(services: lab.services, running: ["com.other.app"], audioFolders: []).scan(.caches)
        #expect(before.filter(\.isRecommended).map(\.name) == ["com.maker.App"])
        let now = CleanerScanner(services: lab.services, running: ["com.maker.app", "com.other.app"], audioFolders: [])
        #expect(now.clean(before).kept == ["com.maker.App"])
        #expect(lab.events("trash") == ["home/Library/Caches/com.other.App"])
    }

    @Test func oldSimulatorsComeFromSimctl() async throws {
        let lab = try AppToolLab()
        let gone = UUID().uuidString, fine = UUID().uuidString, unknown = UUID().uuidString
        for id in [gone, fine, unknown] { try lab.file("home/Library/Developer/CoreSimulator/Devices/\(id)/data") }
        let tool = try lab.file("dev/usr/bin/simctl", text: "")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool)
        lab.respond = { _ in
            AppToolOutput(status: 0, output: Data("""
            {"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-17-2":[{"udid":"\(gone)","isAvailable":false,"name":"iPhone 15"},
            {"udid":"\(fine)","isAvailable":true,"name":"iPhone 16"},{"udid":"../../x","isAvailable":false,"name":"Bad"}]}}
            """.utf8))
        }
        let found = await CleanerScanner(services: lab.services, developerFolder: lab.root + "/dev").scan(.simulators)
        #expect(found.map(\.name) == ["iPhone 15 · iOS 17.2"])
        #expect(found.first?.isRecommended == false)
        #expect(lab.commands.map(\.executable) == [tool])
    }

    @Test func nothingMovesWithoutTheConfirmation() async throws {
        let lab = try AppToolLab()
        try lab.file("home/Library/Caches/com.maker.App/data", bytes: 50_000)
        try lab.file("home/Library/Caches/com.apple.Music/data")
        try lab.file("home/Documents/letter.txt")
        let model = CleanerModel(services: lab.services, options: lab.options(.cleaner))
        model.developerFolder = { nil }
        model.scan()
        await waitUntil("scanned") { model.phase == .results }
        #expect(model.selectedItems.map(\.name) == ["com.maker.App"])
        model.confirm()
        #expect(lab.events("trash").isEmpty)
        model.confirming = .clean
        #expect(lab.events("trash").isEmpty)
        model.confirm()
        await waitUntil("cleaned") { if case .done = model.phase { true } else { false } }
        #expect(lab.events("trash") == ["home/Library/Caches/com.maker.App"])
        #expect(lab.exists("home/Library/Caches/com.apple.Music") && lab.exists("home/Documents/letter.txt"))
        #expect(lab.events("emptyTrash").isEmpty)
        model.confirming = .emptyTrash
        model.confirm()
        await waitUntil("emptied") { model.trashEmptied == true }
        #expect(lab.events("emptyTrash").count == 1)
    }

    @Test func cleaningChecksEachItemAgain() async throws {
        let lab = try AppToolLab()
        try lab.file("home/Library/Caches/com.maker.App/data")
        try lab.file("home/Library/Caches/com.other.App/data")
        let scanner = CleanerScanner(services: lab.services, audioFolders: [])
        let items = await scanner.scan(.caches)
        #expect(items.count == 2)
        // One is swapped for a link after the scan.
        try FileManager.default.removeItem(atPath: lab.home + "/Library/Caches/com.maker.App")
        try lab.link("home/Library/Caches/com.maker.App", to: lab.home + "/Documents")
        let outcome = scanner.clean(items)
        #expect(outcome.moved == 1 && outcome.kept == ["com.maker.App"])
        #expect(lab.events("trash") == ["home/Library/Caches/com.other.App"])
        // A forged item changes nothing either.
        let path = try lab.file("home/Documents/letter.txt")
        let forged = CleanerItem(path: path, category: .caches, name: "x", size: 1, identity: try #require(SafePath.identity(path)), isRecommended: true)
        #expect(scanner.clean([forged]).moved == 0)
        #expect(SafePath.exists(path))
    }

    @Test func stoppingAScanForgetsIt() async throws {
        let lab = try AppToolLab()
        try lab.file("home/Library/Caches/com.maker.App/data")
        let model = CleanerModel(services: lab.services, options: lab.options(.cleaner))
        model.developerFolder = { nil }
        model.scan()
        model.cancel()
        try await Task.sleep(for: .milliseconds(200))
        #expect(model.phase == .idle && model.items.isEmpty)
    }

    @Test func badOptionsFallBack() throws {
        let lab = try AppToolLab()
        lab.defaults.set(12, forKey: "tools.cleaner.downloadDays")
        lab.defaults.set(["logs", "nonsense"], forKey: "tools.cleaner.skipped")
        let model = CleanerModel(services: lab.services, options: lab.options(.cleaner))
        #expect(model.downloadDays == 90)
        #expect(model.categories == Set(CleanerCategory.allCases).subtracting([.logs]))
    }

    @Test func itDraws() async throws {
        let lab = try AppToolLab()
        for (name, size) in [("com.figma.Desktop", 48), ("com.tinyspeck.slackmacgap", 31), ("com.apple.Music", 12), ("com.microsoft.VSCode", 22), ("Homebrew", 60), ("pip", 9)] {
            try lab.file("home/Library/Caches/\(name)/data", bytes: size * 1_000_000)
        }
        try lab.file("home/Library/Logs/DiagnosticReports/x.ips", bytes: 3_000_000)
        try lab.file("home/Library/Developer/Xcode/DerivedData/App/x", bytes: 90_000_000)
        try lab.file("home/Downloads/Installer.dmg", bytes: 40_000_000)
        lab.now = Date().addingTimeInterval(200 * 86_400)
        let model = CleanerModel(services: lab.services, options: lab.options(.cleaner))
        model.developerFolder = { nil }
        let size = CGSize(width: 660, height: 620)
        try renderWindow(AnyView(CleanerView(model: model, needsAccess: true)), name: "cleaner-idle", size: size)
        model.scan()
        await waitUntil("scanned") { model.phase == .results }
        model.expanded = [.caches]
        try renderWindow(AnyView(CleanerView(model: model, needsAccess: true)), name: "cleaner-results", size: size)
        model.confirming = .clean
        try renderWindow(AnyView(CleanerView(model: model)), name: "cleaner-confirm", size: size)
        model.confirm()
        await waitUntil("cleaned") { if case .done = model.phase { true } else { false } }
        try renderWindow(AnyView(CleanerView(model: model)), name: "cleaner-done", size: size)
        try renderSettings(AnyView(CleanerSettings(model: model)), name: "cleaner")
    }
}
