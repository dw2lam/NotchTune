import SwiftUI
import Foundation
import Testing
@testable import NotchTuneApp

enum BrewSample {
    static let installed = Data("""
    {"formulae":[
      {"name":"ripgrep","full_name":"ripgrep","desc":"Search tool like grep","homepage":"https://github.com/BurntSushi/ripgrep","versions":{"stable":"15.1.0"},"installed":[{"version":"15.0.0","installed_on_request":true}],"pinned":false},
      {"name":"pcre2","full_name":"pcre2","desc":"Perl compatible regular expressions","versions":{"stable":"10.47"},"installed":[{"version":"10.47","installed_on_request":false}],"pinned":false},
      {"name":"node","full_name":"node","desc":"JavaScript runtime","homepage":"https://nodejs.org/","versions":{"stable":"26.1.0"},"installed":[{"version":"25.2.0","installed_on_request":true}],"pinned":true}],
     "casks":[
      {"token":"harbor","name":["Harbor"],"desc":"Container desktop","homepage":"https://harbor.example.com/","version":"4.13.0,8812","installed":"4.12.1,8790","artifacts":[{"app":["Harbor.app"]}]},
      {"token":"renamed","name":["Renamed"],"version":"2.0","installed":"2.0","artifacts":[{"app":["Orig.app",{"target":"Renamed.app"}]}]},
      {"token":"--evil","name":["Evil"],"version":"1","installed":"1"}]}
    """.utf8)
    static let outdated = Data("""
    {"formulae":[{"name":"ripgrep","installed_versions":["15.0.0"],"current_version":"15.1.0","pinned":false},
      {"name":"node","installed_versions":["25.2.0"],"current_version":"26.1.0","pinned":true}],
     "casks":[{"name":"harbor","installed_versions":["4.12.1,8790"],"current_version":"4.13.0,8812"}]}
    """.utf8)

    static let respond: @Sendable (AppToolCommand) -> AppToolOutput = { command in
        switch command.arguments.first {
        case "info": AppToolOutput(status: 0, output: installed)
        case "outdated": AppToolOutput(status: 0, output: outdated)
        case "search": AppToolOutput(status: 0, output: Data("==> Casks\nfirefox\nfirefox@beta\n".utf8))
        default: AppToolOutput(status: 0, output: Data("==> Downloading\n==> Pouring\n".utf8))
        }
    }
}

@MainActor
struct HomebrewTests {
    @Test func onlyPlainTokensReachBrew() {
        for token in ["ripgrep", "openssl@3", "user/tap/tool", "c++filt", "7zip"] { #expect(Brew.isToken(token)) }
        for token in ["", "-f", "--force", "a b", "a;b", "$(x)", "../x", "a/../b", "/regex/", "a//b", "a\nb"] { #expect(!Brew.isToken(token)) }
        #expect(BrewAction(kind: .uninstall, package: BrewPackage(kind: .cask, token: "--all", name: "x")).arguments == nil)
        #expect(BrewAction(kind: .upgrade).arguments == nil)
        #expect(Brew.search("/b", "--desc", kind: .cask) == nil)
        #expect(Brew.search("/b", " visual studio  code ", kind: .cask)?.arguments == ["search", "--cask", "visual-studio-code"])
    }

    @Test func readsWhatsInstalled() throws {
        let packages = try #require(Brew.parseInstalled(BrewSample.installed))
        #expect(packages.map(\.token) == ["harbor", "node", "pcre2", "renamed", "ripgrep"])
        #expect(packages[3].apps == ["Renamed.app"])
        #expect(packages[2].isOnRequest == false)
        let updated = Brew.applying(try #require(Brew.parseOutdated(BrewSample.outdated)), to: packages)
        #expect(updated.filter(\.hasUpdate).map(\.token) == ["harbor", "node", "ripgrep"])
        #expect(updated[1].isPinned)
        #expect(Brew.parseInstalled(Data("Error: no".utf8)) == nil)
    }

    @Test func outputReadsLikeATerminal() {
        #expect(Brew.appending("\u{1B}[32mok\u{1B}[0m\r\n", to: "") == "ok\n")
        #expect(Brew.appending("\r50%", to: "10%") == "50%")
        #expect(Brew.appending("b\nc", to: "a") == "ab\nc")
        let long = Brew.appending(String(repeating: "x", count: Brew.logLimit + 10), to: "")
        #expect(long.utf8.count <= Brew.logLimit && long.hasPrefix("…"))
        #expect(Brew.needsTerminal("sudo: a terminal is required to read the password"))
    }

    @Test func noHomebrewRunsNothing() async throws {
        let lab = try AppToolLab()
        let model = HomebrewModel(services: lab.services, options: lab.options(.homebrew))
        model.load()
        #expect(model.hasLoaded && model.brew == nil && lab.commands.isEmpty)
        try renderWindow(AnyView(HomebrewView(model: model)), name: "homebrew-missing", size: CGSize(width: 680, height: 600))
    }

    @Test func changesWaitForTheConfirmation() async throws {
        let lab = try AppToolLab()
        try lab.installBrew()
        lab.respond = BrewSample.respond
        let model = HomebrewModel(services: lab.services, options: lab.options(.homebrew))
        model.load()
        await waitUntil("listed") { !model.updates.isEmpty }
        #expect(lab.commands.map(\.arguments) == [["info", "--json=v2", "--installed"], ["outdated", "--json=v2"]])
        #expect(lab.commands[0].environment["HOMEBREW_NO_AUTO_UPDATE"] == "1")
        // Pinned node stays out of the updates; a dependency out of the list.
        #expect(model.updates.map(\.token) == ["harbor", "ripgrep"])
        #expect(!model.visible.contains { $0.token == "pcre2" })
        let size = CGSize(width: 680, height: 600)
        try renderWindow(AnyView(HomebrewView(model: model)), name: "homebrew-list", size: size)

        model.pending = BrewAction(kind: .upgradeAll)
        try renderWindow(AnyView(HomebrewView(model: model)), name: "homebrew-confirm", size: size)
        #expect(lab.commands.count == 2)
        model.pending = BrewAction(kind: .uninstall, package: model.packages.first { $0.token == "harbor" })
        model.confirm()
        await waitUntil("done") { model.operation?.result == .done && !model.isLoading }
        // It may be silent for as long as a download or a build takes.
        #expect(lab.commands.contains { $0.arguments == ["uninstall", "--cask", "harbor"] && $0.timeout == .infinity })
        #expect(lab.commands[0].timeout <= 180)
        #expect(model.operation?.log.contains("Pouring") == true)
        try renderWindow(AnyView(HomebrewView(model: model)), name: "homebrew-output", size: size)
        model.dismissOperation()

        model.query = "firefox"
        model.searchOnline()
        await waitUntil("found") { model.results != nil }
        try renderWindow(AnyView(HomebrewView(model: model)), name: "homebrew-search", size: size)
        try renderSettings(AnyView(HomebrewSettings(model: model)), name: "homebrew")
    }

    /// "Up to date" needs an answer from Homebrew first.
    @Test func updatesCountAsCheckedOnlyOnceTheyAre() async throws {
        let lab = try AppToolLab()
        try lab.installBrew()
        lab.respond = { $0.arguments.first == "outdated" ? AppToolOutput(status: 1, errors: "Error: no network") : BrewSample.respond($0) }
        let model = HomebrewModel(services: lab.services, options: lab.options(.homebrew))
        model.checksUpdatesOnOpen = false
        model.load()
        await waitUntil("listed") { model.hasLoaded && !model.isLoading }
        #expect(!model.hasCheckedUpdates)
        model.filter = .updates
        try renderWindow(AnyView(HomebrewView(model: model)), name: "homebrew-unchecked", size: CGSize(width: 680, height: 600))
        model.load(checkUpdates: true)
        await waitUntil("failed") { model.problem != nil }
        #expect(!model.hasCheckedUpdates)
        lab.respond = BrewSample.respond
        model.load(checkUpdates: true)
        await waitUntil("checked") { model.hasCheckedUpdates }
        // An install lists the packages again, which takes nothing back.
        model.load(checkUpdates: false)
        await waitUntil("listed again") { !model.isLoading }
        #expect(model.hasCheckedUpdates && !model.updates.isEmpty)
    }

    /// A listed model with an install going on, held at `gate`.
    private func installing(_ lab: AppToolLab, _ model: HomebrewModel, until gate: AppToolGate, stopped: CaptureFlag = CaptureFlag()) async {
        lab.respond = BrewSample.respond
        model.checksUpdatesOnOpen = false
        model.load()
        await waitUntil("listed") { model.hasLoaded && !model.isLoading }
        lab.hold = { command in
            guard command.arguments.first == "install" else { return }
            await withTaskCancellationHandler { await gate.pass() } onCancel: {
                stopped.raise()
                Task { await gate.open() }
            }
        }
        model.pending = BrewAction(kind: .install, package: BrewPackage(kind: .cask, token: "firefox", name: "Firefox"))
        model.confirm()
        await waitUntil("installing") { lab.commands.last?.arguments.first == "install" }
    }

    /// Reopened, the window checks for updates; the end of an install takes
    /// that check's place, and the buttons must come back.
    @Test func theCheckLetsGoWhenAnInstallEnds() async throws {
        let lab = try AppToolLab()
        try lab.installBrew()
        let model = HomebrewModel(services: lab.services, options: lab.options(.homebrew))
        let install = AppToolGate(), check = AppToolGate()
        await installing(lab, model, until: install)
        let hold = lab.hold
        lab.hold = { command in
            await hold(command)
            if command.arguments.first == "outdated" { await check.pass() }
        }
        model.rest()
        model.load(checkUpdates: true)
        await waitUntil("checking") { model.isCheckingUpdates }
        await install.open()
        await waitUntil("installed") { model.operation?.result == .done && !model.isLoading }
        #expect(!model.isCheckingUpdates)
        await check.open()
    }

    @Test func onlyStopEndsAnInstall() async throws {
        let lab = try AppToolLab()
        try lab.installBrew()
        let module = HomebrewModule(lab.context, lab.services), model = module.model
        let gate = AppToolGate(), stopped = CaptureFlag()
        module.start()
        await installing(lab, model, until: gate, stopped: stopped)
        module.prepareForQuit()
        try await Task.sleep(for: .milliseconds(50))
        #expect(!stopped.isRaised)
        // Back on, it's still there, and nothing is started on top of it.
        module.start()
        #expect(model.operation?.result == .running)
        model.cancelOperation()
        await waitUntil("stopped") { stopped.isRaised }
    }

    /// The feature is off: brew isn't asked for a list nobody sees.
    @Test func anInstallThatEndsWhileOffIsForgotten() async throws {
        let lab = try AppToolLab()
        try lab.installBrew()
        let module = HomebrewModule(lab.context, lab.services), model = module.model
        let gate = AppToolGate()
        module.start()
        await installing(lab, model, until: gate)
        module.stop()
        let count = lab.commands.count
        #expect(model.operation?.result == .running)
        await gate.open()
        await waitUntil("forgotten") { model.operation == nil }
        #expect(lab.commands.count == count && !model.hasLoaded)
    }

    @Test func aPasswordGoesToTheTerminal() async throws {
        let lab = try AppToolLab()
        try lab.installBrew()
        lab.respond = { $0.arguments.first == "upgrade" ? AppToolOutput(status: 1, errors: "sudo: a password is required") : BrewSample.respond($0) }
        let model = HomebrewModel(services: lab.services, options: lab.options(.homebrew))
        model.load()
        await waitUntil("listed") { !model.updates.isEmpty }
        model.pending = BrewAction(kind: .upgrade, package: model.packages.first { $0.token == "harbor" })
        model.confirm()
        await waitUntil("refused") { model.operation?.result == .needsTerminal }
        model.copyCommand()
        #expect(lab.events("copy") == ["brew upgrade --cask harbor"])
    }
}
