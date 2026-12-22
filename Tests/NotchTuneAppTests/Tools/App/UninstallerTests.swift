import SwiftUI
import Foundation
import Testing
@testable import NotchTuneApp

@MainActor
struct UninstallerTests {
    private func app(_ lab: AppToolLab) throws -> InstalledApp {
        try Uninstaller.check(lab.app("Applications/Sketchy.app", id: "com.maker.Sketchy")).get()
    }

    @Test func refusesWhatIsntAnOrdinaryApp() throws {
        let lab = try AppToolLab()
        let outer = try lab.app("Applications/Outer.app", id: "com.maker.Outer")
        let inner = try lab.app("Applications/Outer.app/Contents/Helpers/Inner.app", id: "com.maker.Inner")
        try lab.link("Applications/Alias.app", to: outer)
        func refusal(_ path: String) -> UninstallRefusal? {
            if case .failure(let refusal) = Uninstaller.check(path) { refusal } else { nil }
        }
        #expect(refusal(outer) == nil)
        #expect(refusal(inner) == .insideAnotherApp)
        #expect(refusal(lab.applications + "/Alias.app") == .link)
        #expect(refusal(lab.home) == .notAnApp)
        #expect(refusal(lab.applications + "/Gone.app") == .notAnApp)
        #expect(refusal(lab.applications + "/../Applications/Outer.app") == .notAnApp)
        #expect(refusal("/System/Applications/Calculator.app") == .system)
        #expect(refusal(try lab.app("Applications/Pages.app", id: "com.apple.iWork.Pages")) == .system)
        #expect(refusal(try lab.app("Applications/NotchTune.app", id: "app.notchtune.dev")) == .system)
        #expect(refusal(try lab.app("Applications/One.app", id: "one")) == .unidentified)
        #expect(refusal(try lab.app("Applications/Star.app", id: "com.*.x")) == .unidentified)
        #expect(refusal(try lab.app("Applications/Dots.app", id: "../../x")) == .unidentified)
    }

    @Test func matchesOnlyExactNames() throws {
        let lab = try AppToolLab()
        let app = try app(lab)
        for name in ["com.maker.Sketchy", "com.maker.Sketchy2", "com.maker.Sketchy.beta", "com.maker", "Sketchy", "Sketchy Pro", "Sketch"] {
            try lab.file("home/Library/Application Support/\(name)/data")
        }
        let uuid = UUID().uuidString
        for name in ["com.maker.Sketchy.plist", "com.maker.Sketchy.beta.plist", "Sketchy.plist", "ByHost/com.maker.Sketchy.\(uuid).plist",
                     "ByHost/com.maker.Sketchy.Other.\(uuid).plist"] {
            try lab.file("home/Library/Preferences/\(name)")
        }
        try lab.file("home/Library/Containers/com.maker.Sketchy/data")
        try lab.file("home/Documents/Sketchy/drawing")
        let plan = try #require(Uninstaller(services: lab.services).plan(for: app))
        let names = plan.leftovers.map { String($0.path.dropFirst(lab.home.count + 9)) }
        #expect(Set(names) == ["Application Support/com.maker.Sketchy", "Application Support/Sketchy", "Preferences/com.maker.Sketchy.plist",
                               "Preferences/ByHost/com.maker.Sketchy.\(uuid).plist"])
        #expect(plan.leftovers.filter { !$0.isExact }.map { ($0.path as NSString).lastPathComponent } == ["Sketchy"])
        // The container shows only with access.
        let allowed = try #require(Uninstaller(services: lab.services, readsContainers: true).plan(for: app))
        #expect(allowed.leftovers.contains { $0.kind == .container })
    }

    @Test func loginItemsMustBeTheApps() throws {
        let lab = try AppToolLab()
        let app = try app(lab)
        try lab.plist("home/Library/LaunchAgents/helper.plist", ["Label": "anything", "ProgramArguments": [app.path + "/Contents/MacOS/Sketchy"]])
        try lab.plist("home/Library/LaunchAgents/com.maker.Sketchy.plist", ["Label": "com.maker.Sketchy", "Program": "/bin/sh"])
        try lab.plist("home/Library/LaunchAgents/other.plist", ["Label": "com.maker.Sketchy.x", "Program": app.path + "Pro/x"])
        let plan = try #require(Uninstaller(services: lab.services).plan(for: app))
        #expect(plan.leftovers.map { ($0.path as NSString).lastPathComponent } == ["helper.plist"])
    }

    @Test func aSecondCopyKeepsTheFiles() throws {
        let lab = try AppToolLab()
        let app = try app(lab)
        try lab.app("home/Applications/Sketchy.app", id: "com.maker.Sketchy")
        try lab.file("home/Library/Caches/com.maker.Sketchy/data")
        let plan = try #require(Uninstaller(services: lab.services).plan(for: app))
        #expect(plan.hasOtherCopy && plan.leftovers.isEmpty)
    }

    @Test func aSecondCopyOutsideTheUsualFoldersKeepsTheFilesToo() throws {
        let lab = try AppToolLab()
        let app = try app(lab)
        try lab.file("home/Library/Caches/com.maker.Sketchy/data")
        let uninstaller = Uninstaller(services: lab.services)
        // macOS also lists the app itself, ones that are gone, thrown away or built by Xcode.
        lab.copies = [app.path, lab.home + "/Gone/Sketchy.app",
                      try lab.app("home/.Trash/Sketchy.app", id: app.bundleID),
                      try lab.app("home/Library/Developer/Xcode/DerivedData/Sketchy/Sketchy.app", id: app.bundleID)]
        let plan = try #require(uninstaller.plan(for: app))
        #expect(!plan.hasOtherCopy && plan.leftovers.count == 1)

        lab.copies.append(try lab.app("home/Developer/Apps/Sketchy.app", id: app.bundleID))
        let second = try #require(uninstaller.plan(for: app))
        #expect(second.hasOtherCopy && second.leftovers.isEmpty)
        // Found only after the first plan was made.
        let outcome = uninstaller.remove(plan, leftovers: plan.leftovers)
        #expect(outcome.moved == 1 && outcome.kept == plan.leftovers)
        #expect(lab.exists("home/Library/Caches/com.maker.Sketchy"))
    }

    @Test func linksInTheLibraryArentFollowed() throws {
        let lab = try AppToolLab()
        let app = try app(lab)
        try lab.file("precious/com.maker.Sketchy/photo")
        try lab.link("home/Library/Caches", to: lab.root + "/precious")
        try lab.link("home/Library/Application Support/com.maker.Sketchy", to: lab.root + "/precious")
        let plan = try #require(Uninstaller(services: lab.services).plan(for: app))
        #expect(plan.leftovers.isEmpty)
    }

    @Test func knowsAHomebrewAppWithoutRunningBrew() throws {
        let lab = try AppToolLab()
        let app = try app(lab)
        try lab.link("brew/Caskroom/sketchy/1.0/Sketchy.app", to: app.path)
        #expect(Uninstaller(services: lab.services).plan(for: app)?.cask == "sketchy")
        #expect(lab.commands.isEmpty)
    }

    @Test func anOpenAppMustQuitFirst() async throws {
        let lab = try AppToolLab()
        let app = try app(lab)
        try lab.file("home/Library/Caches/com.maker.Sketchy/data")
        lab.running = [AppToolRunningApp(pid: 77, bundleID: app.bundleID, path: app.path)]
        let model = UninstallerModel(services: lab.services)
        model.choose(app.path + "/")
        await waitUntil("planned") { if case .plan = model.phase { true } else { false } }
        #expect(model.runningPID == 77)
        model.askToRemove()
        #expect(!model.isConfirming)
        model.quit()
        await waitUntil("it quit") { model.runningPID == nil }
        #expect(lab.events("quit") == ["77"])
        model.askToRemove()
        #expect(model.isConfirming)
        // Opened again while the question is up.
        lab.running = [AppToolRunningApp(pid: 78, bundleID: app.bundleID, path: app.path)]
        model.confirm()
        #expect(model.runningPID == 78 && lab.events("trash").isEmpty)
        lab.running = []
        model.checkRunning()
        model.askToRemove()
        model.confirm()
        await waitUntil("removed") { if case .done = model.phase { true } else { false } }
        #expect(lab.events("trash") == ["Applications/Sketchy.app", "home/Library/Caches/com.maker.Sketchy"])
    }

    /// Quit from its own menu, with the window open.
    @Test func anAppQuitElsewhereIsNoticed() async throws {
        let lab = try AppToolLab()
        let app = try app(lab)
        let center = NotificationCenter()
        let module = UninstallerModule(lab.context, lab.services, workspaceCenter: center), model = module.model
        module.start()
        module.open(activating: false)
        lab.running = [AppToolRunningApp(pid: 77, bundleID: app.bundleID, path: app.path)]
        model.choose(app.path)
        await waitUntil("planned") { model.runningPID == 77 }
        lab.running = []
        center.post(name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        #expect(model.runningPID == nil)
    }

    @Test func ifTheAppStaysSoDoItsFiles() throws {
        let lab = try AppToolLab()
        let app = try app(lab)
        try lab.file("home/Library/Caches/com.maker.Sketchy/data")
        let uninstaller = Uninstaller(services: lab.services)
        let plan = try #require(uninstaller.plan(for: app))
        lab.refusesTrash = [app.path]
        #expect(uninstaller.remove(plan, leftovers: plan.leftovers).appStayed)
        #expect(lab.exists("home/Library/Caches/com.maker.Sketchy"))
        lab.refusesTrash = []
        // Something that was never in the plan doesn't go along.
        let path = try lab.file("home/Documents/letter.txt")
        let forged = UninstallItem(path: path, kind: .caches, size: 1, identity: try #require(SafePath.identity(path)), isExact: true)
        let outcome = uninstaller.remove(plan, leftovers: plan.leftovers + [forged])
        #expect(outcome.moved == 2 && outcome.kept == [forged] && SafePath.exists(path))
        #expect(!uninstaller.allows(forged, app: app))
    }

    @Test func itDraws() async throws {
        let lab = try AppToolLab()
        let app = try app(lab)
        try lab.app("Applications/Harbor.app", id: "com.harbor.App", version: "4.12.1")
        try lab.app("Applications/Notebook.app", id: "com.notebook.App", version: "2026.3")
        try lab.app("Applications/Pages.app", id: "com.apple.iWork.Pages")
        for path in ["Application Support/com.maker.Sketchy/a", "Caches/com.maker.Sketchy/a", "Preferences/com.maker.Sketchy.plist",
                     "Saved Application State/com.maker.Sketchy.savedState/a", "Application Support/Sketchy/a"] {
            try lab.file("home/Library/" + path, bytes: 3_400_000)
        }
        lab.running = [AppToolRunningApp(pid: 77, bundleID: app.bundleID, path: app.path)]
        let model = UninstallerModel(services: lab.services)
        model.load()
        await waitUntil("listed") { !model.isLoading }
        #expect(model.apps.map(\.name) == ["Harbor", "Notebook", "Sketchy"])
        try renderWindow(AnyView(UninstallerView(model: model)), name: "uninstaller-list")
        model.choose(app.path)
        await waitUntil("planned") { if case .plan = model.phase { true } else { false } }
        try renderWindow(AnyView(UninstallerView(model: model, needsAccess: true)), name: "uninstaller-plan", size: CGSize(width: 640, height: 720))
        lab.running = []
        model.askToRemove()
        try renderWindow(AnyView(UninstallerView(model: model)), name: "uninstaller-confirm")
    }
}
