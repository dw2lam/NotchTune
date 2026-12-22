import Foundation
import Testing
@testable import NotchTuneCore

struct HooksBinaryLocatorTests {
    @Test
    func locateFindsBundledHelperBinaryInsideAppBundle() throws {
        let rootURL = temporaryRootURL(named: "hooks-binary-locator")
        let executableDirectory = rootURL
            .appendingPathComponent("NotchTune.app", isDirectory: true)
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("MacOS", isDirectory: true)
        let helperBinaryURL = rootURL
            .appendingPathComponent("NotchTune.app", isDirectory: true)
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Helpers", isDirectory: true)
            .appendingPathComponent("NotchTuneHooks")

        defer {
            try? FileManager.default.removeItem(at: rootURL)
        }

        try makeExecutable(at: helperBinaryURL, contents: "bundled-helper")

        let locatedURL = HooksBinaryLocator.locate(
            currentDirectory: rootURL,
            executableDirectory: executableDirectory,
            environment: [:]
        )

        #expect(locatedURL?.path == helperBinaryURL.standardizedFileURL.path)
    }

    @Test
    func locateFindsLegacyBundledHelperBinaryInsideAppBundle() throws {
        let rootURL = temporaryRootURL(named: "hooks-binary-locator-legacy")
        let executableDirectory = rootURL
            .appendingPathComponent("NotchTune.app", isDirectory: true)
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("MacOS", isDirectory: true)
        let helperBinaryURL = rootURL
            .appendingPathComponent("NotchTune.app", isDirectory: true)
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Helpers", isDirectory: true)
            .appendingPathComponent("VibeIslandHooks")

        defer {
            try? FileManager.default.removeItem(at: rootURL)
        }

        try makeExecutable(at: helperBinaryURL, contents: "legacy-bundled-helper")

        let locatedURL = HooksBinaryLocator.locate(
            currentDirectory: rootURL,
            executableDirectory: executableDirectory,
            environment: [:]
        )

        #expect(locatedURL?.path == helperBinaryURL.standardizedFileURL.path)
    }
}

private func temporaryRootURL(named name: String) -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("open-island-\(name)-\(UUID().uuidString)", isDirectory: true)
}

private func makeExecutable(at url: URL, contents: String) throws {
    try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    try Data(contents.utf8).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
}

struct ManagedHookCommandTests {
    @Test(arguments: ["claude", "gemini", "cursor", "kimi", "antigravity"])
    func aHookOfOursIsKnownUnderEveryName(source: String) {
        for name in ["NotchTuneHooks", "OpenIslandHooks", "VibeIslandHooks", "open-island-bridge", "vibe-island-bridge"] {
            #expect(ManagedHooksBinary.isOurs("'/Users/o'\\''neil/My Apps/\(name)' --source \(source)", for: source))
            #expect(!ManagedHooksBinary.isOurs("/usr/local/bin/\(name) --source other", for: source))
        }
    }

    /// The user's own hooks that merely mention ours stay theirs.
    @Test
    func aHookOfTheUsersIsLeftAlone() {
        for command in [
            "/usr/bin/tee ~/notchtunehooks.log --source claude",
            "python3 wrap.py /opt/NotchTuneHooks --source claude",
            "/opt/NotchTuneHooks --source claude | tee log",
            "",
        ] {
            #expect(!ManagedHooksBinary.isOurs(command, for: "claude"))
        }
    }

    @Test
    func codexHooksNameNoAgent() {
        #expect(ManagedHooksBinary.isOurs("'/opt/NotchTuneHooks'"))
        #expect(!ManagedHooksBinary.isOurs("'/opt/other'"))
    }
}
