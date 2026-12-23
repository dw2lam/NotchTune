import SwiftUI
import Foundation
import Testing
@testable import NotchTuneApp

@MainActor
struct AppToolModuleTests {
    @Test func everyFeatureOfTheGroupIsThere() throws {
        let lab = try AppToolLab()
        let ids = AppTools.modules(lab.context, services: lab.services).map(\.id)
        #expect(Set(ids) == [.appUpdates, .cleaner, .uninstaller, .homebrew, .portManager, .diskImageInstaller, .messagingDownloads])
    }

    /// On, idle and off again: no program, file, signal or address.
    @Test func turningOnDoesNothingByItself() async throws {
        let lab = try AppToolLab()
        try lab.installBrew()
        let modules = AppTools.modules(lab.context, services: lab.services)
        for module in modules {
            module.start()
            module.start()
            _ = module.tiles
            _ = module.closedActivity
            _ = module.settingsView
        }
        try await Task.sleep(for: .milliseconds(100))
        for module in modules {
            module.stop()
            module.stop()
        }
        #expect(lab.events.isEmpty && lab.commands.isEmpty)
    }

    @Test func aTileOpensItsWindowOnlyWhileOn() throws {
        let lab = try AppToolLab()
        let module = CleanerModule(lab.context, lab.services)
        module.open()
        #expect(!module.isWindowOpen)
        module.start()
        module.tiles.first?.action()
        #expect(module.isWindowOpen)
        module.stop()
        #expect(!module.isWindowOpen && lab.commands.isEmpty)
    }

    @Test func pathsAreJudgedAsWritten() throws {
        #expect(SafePath.components(of: "/a/b/c", below: "/a") == ["b", "c"])
        for path in ["/a", "/a/", "/ab/c", "/a/../b", "/a/./b", "/a//b", "/a/b/", "a/b"] {
            #expect(SafePath.components(of: path, below: "/a") == nil)
        }
        for id in ["com.apple.finder", "ABCDE12345.com.apple.Thing", "app.notchtune.dev", "com.apple"] { #expect(ProtectedApps.isProtected(id)) }
        for id in ["com.applejack.App", "com.maker.notchtuner", "org.apple.x"] { #expect(!ProtectedApps.isProtected(id)) }
    }

    /// Runs only `/bin/echo` and `/bin/sleep`, which change nothing.
    @Test func aChildIsBoundedAndCancellable() async {
        let hello = await AppToolProcess.run(AppToolCommand("/bin/echo", ["hello"]))
        #expect(hello.status == 0 && hello.text == "hello\n")
        let slow = await AppToolProcess.run(AppToolCommand("/bin/sleep", ["30"], timeout: 0.2))
        #expect(slow.timedOut && slow.status == -1)
        let task = Task { await AppToolProcess.run(AppToolCommand("/bin/sleep", ["30"])) }
        try? await Task.sleep(for: .milliseconds(100))
        task.cancel()
        #expect(await task.value.status == -1)
        #expect(await AppToolProcess.run(AppToolCommand("/nowhere/tool", [])).status == -1)
    }

    /// An install carries on when NotchTune quits. A pipe would close with
    /// the app and break it, and the app's own process group may be ended.
    @Test func aLongCommandDoesntLeanOnTheApp() async {
        final class Heard: @unchecked Sendable {
            private let lock = NSLock()
            private var chunks: [String] = []
            func add(_ chunk: String) { lock.withLock { chunks.append(chunk) } }
            var all: [String] { lock.withLock { chunks } }
        }
        let heard = Heard()
        let script = "stat -f %HT <&1; stat -f %HT <&2; echo $$; ps -o pgid= -p $$; echo warned >&2; sleep 0.4; echo end"
        let result = await AppToolProcess.run(Brew.command("/bin/sh", ["-c", script], isLong: true)) { chunk in
            heard.add(chunk)
        }
        let lines = result.text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        #expect(result.status == 0 && lines.count == 6, "\(result)")
        #expect(lines.prefix(2) == ["Regular File", "Regular File"])
        #expect(lines.count > 3 && lines[2] == lines[3], "It leads a group of its own")
        #expect(lines.suffix(2) == ["warned", "end"])
        #expect(heard.all.joined() == result.text)
        #expect(heard.all.first?.contains("end") == false, "It's heard while it runs")
        #expect(await AppToolProcess.run(Brew.command("/bin/sh", ["-c", "echo no; exit 3"], isLong: true)) == AppToolOutput(status: 3, output: Data("no\n".utf8)))
    }

    @Test func aLongCommandStillStops() async {
        let task = Task { await AppToolProcess.run(Brew.command("/bin/sleep", ["120"], isLong: true)) }
        try? await Task.sleep(for: .milliseconds(100))
        let asked = Date()
        task.cancel()
        #expect(await task.value.status == -1)
        #expect(Date().timeIntervalSince(asked) < 60)
    }
}
