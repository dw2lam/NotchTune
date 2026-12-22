import SwiftUI
import AppKit
import Testing
@testable import NotchTuneApp

@MainActor
struct DiskImageInstallerTests {
    /// A pretend image whose volume is a folder; hdiutil, codesign and ditto
    /// are played by the lab.
    func lab(_ prepare: (AppToolLab) throws -> Void = { try $0.app("volume/Tool.app", id: "com.maker.Tool", version: "2.0") }) throws -> AppToolLab {
        let lab = try AppToolLab()
        try lab.file("home/Downloads/Tool.dmg")
        lab.quarantine(lab.home + "/Downloads/Tool.dmg", "0083;65a1b2c3;Safari;1")
        try prepare(lab)
        let volume = lab.root + "/volume", image = lab.home + "/Downloads/Tool.dmg"
        lab.respond = { command in
            switch (command.arguments.first, (command.executable as NSString).lastPathComponent) {
            case ("attach", _):
                let plist: [String: Any] = ["system-entities": [["dev-entry": "/dev/disk9"], ["mount-point": volume]]]
                return AppToolOutput(status: 0, output: try! PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0))
            case ("info", "hdiutil"):
                let images = SafePath.exists(volume + "/.mounted") ? [["image-path": image, "system-entities": [["mount-point": volume]]] as [String: Any]] : []
                return AppToolOutput(status: 0, output: try! PropertyListSerialization.data(fromPropertyList: ["images": images], format: .xml, options: 0))
            case (_, "ditto"):
                do { try FileManager.default.copyItem(atPath: command.arguments[1], toPath: command.arguments[2]) } catch { return AppToolOutput(status: 1) }
                return AppToolOutput(status: 0)
            case (_, "codesign"):
                return AppToolOutput(status: 0, errors: "Authority=Developer ID Application: Maker Inc. (ABCDE12345)\nAuthority=Apple Root CA\n")
            default: return AppToolOutput(status: 0)
            }
        }
        return lab
    }

    private func model(_ lab: AppToolLab) -> DiskImageModel { DiskImageModel(services: lab.services, options: lab.options(.diskImageInstaller)) }

    private func isDone(_ model: DiskImageModel) -> Bool { if case .done = model.phase { true } else { false } }
    private func hdiutil(_ lab: AppToolLab) -> [String] {
        lab.commands.filter { $0.executable == "/usr/bin/hdiutil" }.map { $0.arguments[0] }
    }

    @Test func installsAfterTheConfirmation() async throws {
        let lab = try lab()
        let model = model(lab)
        try renderWindow(AnyView(DiskImageView(model: model)), name: "image-drop", size: CGSize(width: 560, height: 440))
        model.receive([lab.home + "/Downloads/Tool.dmg"])
        await waitUntil("opened") { model.phase == .choosing }
        let attach = try #require(lab.commands.first { $0.arguments.first == "attach" })
        #expect(attach.arguments.contains("-readonly") && attach.arguments.contains("-nobrowse"))
        #expect(model.found.first?.signer == "Developer ID Application: Maker Inc. (ABCDE12345)")
        #expect(DiskImageView.short("Developer ID Application: Maker Inc. (ABCDE12345)") == "Maker Inc.")
        try renderWindow(AnyView(DiskImageView(model: model)), name: "image-found", size: CGSize(width: 560, height: 440))
        model.ask(model.found[0])
        #expect(!lab.exists("Applications/Tool.app"))
        model.confirmInstall()
        await waitUntil("installed") { self.isDone(model) }
        #expect(lab.exists("Applications/Tool.app/Contents/MacOS/Tool"))
        // The download mark comes along, unchanged.
        #expect(SafePath.attribute("com.apple.quarantine", of: lab.applications + "/Tool.app") == Data("0083;65a1b2c3;Safari;1".utf8))
        #expect(hdiutil(lab) == ["info", "attach", "detach"])
        // The image stays until asked for.
        #expect(lab.events("trash").isEmpty)
        try renderWindow(AnyView(DiskImageView(model: model)), name: "image-done", size: CGSize(width: 560, height: 440))
        model.trashImage()
        await waitUntil("image gone") { model.imageTrashed }
        #expect(lab.events("trash") == ["home/Downloads/Tool.dmg"])
        // Nothing on the image was run.
        #expect(lab.commands.allSatisfy { ["/usr/bin/hdiutil", "/usr/bin/codesign", "/usr/bin/ditto"].contains($0.executable) })
        try renderSettings(AnyView(DiskImageSettings(model: model)), name: "image")
    }

    /// A Terminal window is still in one of its folders, say.
    @Test func anImageInUseIsntCalledEjected() async throws {
        let lab = try lab()
        let respond = lab.respond
        lab.respond = { $0.arguments.first == "detach" ? AppToolOutput(status: 16) : respond($0) }
        let model = model(lab)
        model.trashesImage = true
        model.receive([lab.home + "/Downloads/Tool.dmg"])
        await waitUntil("opened") { model.phase == .choosing }
        model.ask(model.found[0])
        model.confirmInstall()
        await waitUntil("installed") { self.isDone(model) }
        #expect(model.isStillOpen && lab.events("trash").isEmpty)
        try renderWindow(AnyView(DiskImageView(model: model)), name: "image-in-use", size: CGSize(width: 560, height: 440))
        lab.respond = respond
        model.ejectAgain()
        await waitUntil("image gone") { model.imageTrashed }
        #expect(!model.isStillOpen && lab.events("trash") == ["home/Downloads/Tool.dmg"])
    }

    /// Finder doesn't show what NotchTune opened, so nobody else would.
    @Test func anImageInUseIsEjectedOnTheWayOut() async throws {
        let lab = try lab()
        let respond = lab.respond
        lab.respond = { $0.arguments.first == "detach" ? AppToolOutput(status: 16) : respond($0) }
        let model = model(lab)
        model.receive([lab.home + "/Downloads/Tool.dmg"])
        await waitUntil("opened") { model.phase == .choosing }
        model.ask(model.found[0])
        model.confirmInstall()
        await waitUntil("installed") { self.isDone(model) }
        model.rest()
        await waitUntil("tried again") { self.hdiutil(lab).count { $0 == "detach" } == 2 }
    }

    @Test func replacingAsksAndKeepsTheOldOneInTheTrash() async throws {
        let lab = try lab()
        let old = try lab.app("Applications/Tool.app", id: "com.maker.Tool", version: "1.0")
        lab.running = [AppToolRunningApp(pid: 9, bundleID: "com.maker.Tool", path: old)]
        let model = model(lab)
        model.receive([lab.home + "/Downloads/Tool.dmg"])
        await waitUntil("opened") { model.phase == .choosing }
        model.ask(model.found[0])
        #expect(model.question?.existing?.version == "1.0" && model.question?.runningPID == 9)
        model.confirmInstall()
        #expect(model.phase == .choosing && lab.events("trash").isEmpty)
        lab.running = []
        model.ask(model.found[0])
        try renderWindow(AnyView(DiskImageView(model: model)), name: "image-replace", size: CGSize(width: 560, height: 440))
        model.confirmInstall()
        await waitUntil("installed") { self.isDone(model) }
        #expect(InstalledApps.read(old)?.version == "2.0")
        #expect(InstalledApps.read(lab.home + "/.Trash/Tool.app")?.version == "1.0")
    }

    @Test func refusesAStrangerWithTheSameName() async throws {
        let lab = try lab()
        try lab.app("Applications/Tool.app", id: "com.other.Tool")
        let model = model(lab)
        model.receive([lab.home + "/Downloads/Tool.dmg"])
        await waitUntil("opened") { model.phase == .choosing }
        model.ask(model.found[0])
        guard case .failed = model.phase else { Issue.record("It should have refused"); return }
        #expect(lab.events("trash").isEmpty)
        await waitUntil("ejected") { self.hdiutil(lab).last == "detach" }
    }

    @Test func aFailedCopyLeavesWhatWasThere() async throws {
        let lab = try lab()
        let old = try lab.app("Applications/Tool.app", id: "com.maker.Tool", version: "1.0")
        let respond = lab.respond
        lab.respond = { $0.executable.hasSuffix("ditto") ? AppToolOutput(status: 1) : respond($0) }
        let model = model(lab)
        model.receive([lab.home + "/Downloads/Tool.dmg"])
        await waitUntil("opened") { model.phase == .choosing }
        model.ask(model.found[0])
        model.confirmInstall()
        await waitUntil("failed") { if case .failed = model.phase { true } else { false } }
        #expect(InstalledApps.read(old)?.version == "1.0" && lab.events("trash").isEmpty)
    }

    /// Ejected in Finder and another image opened in its place, with the
    /// question still up.
    @Test(arguments: ["CDHash", "Authority", "damaged", "unsigned"])
    func onlyWhatWasCheckedIsInstalled(_ change: String) async throws {
        let lab = try lab()
        let old = try lab.app("Applications/Tool.app", id: "com.maker.Tool", version: "1.0")
        let respond = lab.respond
        func sign(_ hash: String, _ authority: String, isValid: Bool = true) {
            lab.respond = { command in
                guard command.executable.hasSuffix("codesign") else { return respond(command) }
                if change == "unsigned" { return AppToolOutput(status: 1, errors: "code object is not signed at all") }
                if command.arguments[0] == "--verify" { return AppToolOutput(status: isValid ? 0 : 1) }
                return AppToolOutput(status: 0, errors: "CDHash=\(hash)\nAuthority=\(authority)\n")
            }
        }
        sign("a1", "Maker")
        let model = model(lab)
        model.receive([lab.home + "/Downloads/Tool.dmg"])
        await waitUntil("opened") { model.phase == .choosing }
        model.ask(model.found[0])
        switch change {
        case "CDHash": sign("b2", "Maker")
        case "Authority": sign("a1", "Somebody")
        case "damaged": sign("a1", "Maker", isValid: false)
        default: try lab.app("volume/Tool.app", id: "com.maker.Tool", version: "2.0", bytes: 9_000)
        }
        model.confirmInstall()
        await waitUntil("refused") { if case .failed = model.phase { true } else { false } }
        #expect(InstalledApps.read(old)?.version == "1.0" && lab.events("trash").isEmpty)
    }

    @Test func linksAndBrokenBundlesArentApps() throws {
        let lab = try AppToolLab()
        let real = try lab.app("elsewhere/Real.app", id: "com.maker.Real")
        try lab.link("volume/Link.app", to: real)
        try lab.app("volume/.Hidden.app", id: "com.maker.Hidden")
        try lab.app("volume/Empty.app", id: "com.maker.Empty", info: ["CFBundleExecutable": "missing"])
        try lab.app("volume/Out.app", id: "com.maker.Out", info: ["CFBundleExecutable": "../../x"])
        try lab.app("volume/sub/Deep.app", id: "com.maker.Deep")
        #expect(DiskImages.apps(on: lab.root + "/volume").isEmpty)
        #expect(!DiskImages.isAppName("a/b.app") && !DiskImages.isAppName(".app") && DiskImages.isAppName("My Tool.app"))
    }

    @Test func packagesAreOnlyShown() async throws {
        let lab = try lab { try $0.file("volume/Setup.pkg") }
        let model = model(lab)
        model.receive([lab.home + "/Downloads/Tool.dmg"])
        await waitUntil("opened") { if case .packages = model.phase { true } else { false } }
        #expect(lab.events("reveal") == [lab.root + "/volume/Setup.pkg"])
        #expect(lab.commands.allSatisfy { $0.executable == "/usr/bin/hdiutil" })
        #expect(hdiutil(lab) == ["info", "attach"])
        model.rest()
        await waitUntil("ejected") { self.hdiutil(lab).last == "detach" }
    }

    /// Closed while one image opens, then given another.
    @Test func onlyTheLastImageIsShown() async throws {
        let lab = try lab()
        let first = lab.home + "/Downloads/Tool.dmg", second = try lab.file("home/Downloads/Other.dmg")
        try lab.app("volume2/Other.app", id: "com.maker.Other")
        let respond = lab.respond, volume = lab.root + "/volume2"
        lab.respond = { command in
            guard command.arguments.first == "attach", command.arguments.contains(second) else { return respond(command) }
            let plist: [String: Any] = ["system-entities": [["mount-point": volume]]]
            return AppToolOutput(status: 0, output: try! PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0))
        }
        let gates = [first: AppToolGate(), second: AppToolGate()]
        lab.hold = { command in
            guard command.arguments.first == "attach" else { return }
            for (image, gate) in gates where command.arguments.contains(image) { await gate.pass() }
        }
        let model = model(lab)
        model.receive([first])
        await waitUntil("attaching") { self.hdiutil(lab).last == "attach" }
        model.rest()
        model.receive([second])
        await gates[first]?.open()
        await waitUntil("the first is done with") { self.hdiutil(lab).contains("detach") || model.phase == .choosing }
        await gates[second]?.open()
        await waitUntil("opened") { model.phase == .choosing }
        #expect(model.image?.path == second && model.found.map(\.app.name) == ["Other"])
        #expect(lab.commands.filter { $0.arguments.first == "detach" }.allSatisfy { $0.arguments.contains(lab.root + "/volume") })
    }

    /// The window was closed while it copied.
    @Test func offersAgainAfterAnInstallNobodyWatched() async throws {
        let lab = try lab()
        let module = DiskImageInstallerModule(lab.context, lab.services, workspaceCenter: NotificationCenter())
        module.start()
        let model = module.model
        model.receive([lab.home + "/Downloads/Tool.dmg"])
        await waitUntil("opened") { model.phase == .choosing }
        model.ask(model.found[0])
        model.confirmInstall()
        module.windowClosed()
        await waitUntil("installed") { self.isDone(model) }
        module.mounted(lab.root + "/volume")
        #expect(model.phase == .idle && model.image == nil)
        module.stop()
    }

    /// Opened without showing in Finder, so nobody else would eject it.
    @Test func quittingEjectsWhatItOpened() async throws {
        let lab = try lab()
        let module = DiskImageInstallerModule(lab.context, lab.services, workspaceCenter: NotificationCenter())
        module.start()
        module.model.receive([lab.home + "/Downloads/Tool.dmg"])
        await waitUntil("opened") { module.model.phase == .choosing }
        let ejected = lab.root + "/ejected"
        lab.respond = { command in
            if command.arguments.first == "detach" { FileManager.default.createFile(atPath: ejected, contents: nil) }
            return AppToolOutput(status: 0)
        }
        (module as any ToolModule).prepareForQuit()
        #expect(lab.exists("ejected"))
    }

    @Test func offersOnlyWhenAskedTo() async throws {
        let lab = try lab()
        try lab.file("volume/.mounted")
        let center = NotificationCenter()
        let module = DiskImageInstallerModule(lab.context, lab.services, workspaceCenter: center)
        module.start()
        #expect(!module.watchesMounts)
        module.model.offersOnMount = true
        #expect(module.watchesMounts)
        // The lab lives in the temp folder, where build scripts mount theirs.
        #expect(await module.model.offer(volume: lab.root + "/volume") == false)
        module.stop()
        #expect(!module.watchesMounts)
        #expect(DiskImages.deservesOffer(image: "/Users/me/Downloads/A.dmg", home: "/Users/me", temporary: []))
        for image in ["/private/tmp/A.dmg", "/Users/me/Library/Caches/Homebrew/A.dmg", "/Users/me/A.sparseimage"] {
            #expect(!DiskImages.deservesOffer(image: image, home: "/Users/me", temporary: []))
        }
    }
}
