import Foundation
import Testing
@testable import NotchTuneCore

/// Pins the rule that an installer never damages a config it can't fully see:
/// unreadable is not empty, and uninstalling never deletes the user's file.
struct HookConfigSafetyTests {
    private let fileManager = FileManager.default

    private func scratchDirectory() throws -> URL {
        let url = fileManager.temporaryDirectory
            .appendingPathComponent("notchtune-config-safety-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func fakeBinary(in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent("NotchTuneHooks")
        try Data("#!/bin/sh\n".utf8).write(to: url)
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    /// A config the installer can see exists but can't read.
    private func lockedFile(at url: URL, contents: String) throws {
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url)
        try fileManager.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
    }

    private func unlockAndRead(_ url: URL) throws -> String {
        try fileManager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        return try String(contentsOf: url, encoding: .utf8)
    }

    @Test
    func readTellsMissingFromUnreadable() throws {
        let root = try scratchDirectory()
        defer { try? fileManager.removeItem(at: root) }

        #expect(try HookConfigFile.read(root.appendingPathComponent("absent.json")) == nil)

        let locked = root.appendingPathComponent("locked.json")
        try lockedFile(at: locked, contents: "{}")
        #expect(throws: HookConfigFileError.self) {
            try HookConfigFile.read(locked)
        }
        _ = try unlockAndRead(locked)
    }

    @Test
    func uninstallLeavesAnUnreadableConfigInPlace() throws {
        let root = try scratchDirectory()
        defer { try? fileManager.removeItem(at: root) }

        let binary = root.appendingPathComponent("managed/NotchTuneHooks")
        let cases: [(url: URL, uninstall: () throws -> Void)] = [
            (root.appendingPathComponent("claude/settings.json"), {
                try ClaudeHookInstallationManager(claudeDirectory: root.appendingPathComponent("claude"), managedHooksBinaryURL: binary).uninstall()
            }),
            (root.appendingPathComponent("codex/hooks.json"), {
                try CodexHookInstallationManager(codexDirectory: root.appendingPathComponent("codex"), managedHooksBinaryURL: binary, featureKeyProvider: { .current }).uninstall()
            }),
            (root.appendingPathComponent("gemini/settings.json"), {
                try GeminiHookInstallationManager(geminiDirectory: root.appendingPathComponent("gemini"), managedHooksBinaryURL: binary).uninstall()
            }),
            (root.appendingPathComponent("cursor/hooks.json"), {
                try CursorHookInstallationManager(cursorDirectory: root.appendingPathComponent("cursor"), managedHooksBinaryURL: binary).uninstall()
            }),
            (root.appendingPathComponent("agy/hooks.json"), {
                try AntigravityHookInstallationManager(configDirectory: root.appendingPathComponent("agy"), managedHooksBinaryURL: binary).uninstall()
            }),
            (root.appendingPathComponent("kimi/config.toml"), {
                try KimiHookInstallationManager(kimiDirectory: root.appendingPathComponent("kimi"), managedHooksBinaryURL: binary).uninstall()
            }),
        ]

        for (url, uninstall) in cases {
            try lockedFile(at: url, contents: "keep me")
            #expect(throws: HookConfigFileError.self) { try uninstall() }
            #expect(try unlockAndRead(url) == "keep me")
        }
    }

    @Test
    func installLeavesAnUnreadableConfigInPlace() throws {
        let root = try scratchDirectory()
        defer { try? fileManager.removeItem(at: root) }

        let source = try fakeBinary(in: root)
        let directory = root.appendingPathComponent("claude")
        let settings = directory.appendingPathComponent("settings.json")
        try lockedFile(at: settings, contents: #"{"theme":"dark"}"#)

        let manager = ClaudeHookInstallationManager(
            claudeDirectory: directory,
            managedHooksBinaryURL: root.appendingPathComponent("managed/NotchTuneHooks")
        )
        #expect(throws: HookConfigFileError.self) {
            try manager.install(hooksBinaryURL: source)
        }
        #expect(try unlockAndRead(settings) == #"{"theme":"dark"}"#)
    }

    @Test
    func nonUTF8TomlIsNotTreatedAsEmpty() throws {
        let root = try scratchDirectory()
        defer { try? fileManager.removeItem(at: root) }

        let source = try fakeBinary(in: root)
        let binary = root.appendingPathComponent("managed/NotchTuneHooks")
        let bytes = Data([0x6D, 0x6F, 0x64, 0x65, 0x6C, 0x3D, 0xFF, 0xFE, 0x0A])

        let codexDirectory = root.appendingPathComponent("codex")
        try fileManager.createDirectory(at: codexDirectory, withIntermediateDirectories: true)
        let codexConfig = codexDirectory.appendingPathComponent("config.toml")
        try bytes.write(to: codexConfig)
        let codex = CodexHookInstallationManager(
            codexDirectory: codexDirectory,
            managedHooksBinaryURL: binary,
            featureKeyProvider: { .current }
        )
        #expect(throws: HookConfigFileError.notUTF8(path: codexConfig.path)) {
            try codex.install(hooksBinaryURL: source)
        }
        #expect(try Data(contentsOf: codexConfig) == bytes)

        let kimiDirectory = root.appendingPathComponent("kimi")
        try fileManager.createDirectory(at: kimiDirectory, withIntermediateDirectories: true)
        let kimiConfig = kimiDirectory.appendingPathComponent("config.toml")
        try bytes.write(to: kimiConfig)
        let kimi = KimiHookInstallationManager(kimiDirectory: kimiDirectory, managedHooksBinaryURL: binary)
        #expect(throws: HookConfigFileError.notUTF8(path: kimiConfig.path)) {
            try kimi.install(hooksBinaryURL: source)
        }
        #expect(try Data(contentsOf: kimiConfig) == bytes)
    }

    @Test
    func uninstallKeepsAConfigThatOnlyHeldOurHooks() throws {
        let root = try scratchDirectory()
        defer { try? fileManager.removeItem(at: root) }

        let source = try fakeBinary(in: root)
        let binary = root.appendingPathComponent("managed/NotchTuneHooks")

        let claude = ClaudeHookInstallationManager(claudeDirectory: root.appendingPathComponent("claude"), managedHooksBinaryURL: binary)
        try claude.install(hooksBinaryURL: source)
        try claude.uninstall()
        #expect(fileManager.fileExists(atPath: root.appendingPathComponent("claude/settings.json").path))

        let cursor = CursorHookInstallationManager(cursorDirectory: root.appendingPathComponent("cursor"), managedHooksBinaryURL: binary)
        try cursor.install(hooksBinaryURL: source)
        try cursor.uninstall()
        #expect(fileManager.fileExists(atPath: root.appendingPathComponent("cursor/hooks.json").path))

        let kimi = KimiHookInstallationManager(kimiDirectory: root.appendingPathComponent("kimi"), managedHooksBinaryURL: binary)
        try kimi.install(hooksBinaryURL: source)
        try kimi.uninstall()
        #expect(fileManager.fileExists(atPath: root.appendingPathComponent("kimi/config.toml").path))
    }

    @Test
    func installWritesThroughASymlinkedConfig() throws {
        let root = try scratchDirectory()
        defer { try? fileManager.removeItem(at: root) }

        let source = try fakeBinary(in: root)
        let dotfiles = root.appendingPathComponent("dotfiles/settings.json")
        try fileManager.createDirectory(at: dotfiles.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"theme":"dark"}"#.utf8).write(to: dotfiles)

        let directory = root.appendingPathComponent("claude")
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let link = directory.appendingPathComponent("settings.json")
        try fileManager.createSymbolicLink(at: link, withDestinationURL: dotfiles)

        let manager = ClaudeHookInstallationManager(
            claudeDirectory: directory,
            managedHooksBinaryURL: root.appendingPathComponent("managed/NotchTuneHooks")
        )
        try manager.install(hooksBinaryURL: source)

        #expect(try fileManager.destinationOfSymbolicLink(atPath: link.path) == dotfiles.path)
        #expect(try String(contentsOf: dotfiles, encoding: .utf8).contains("NotchTuneHooks"))
    }

    /// A copy of the link would show the new settings, not the old ones.
    @Test
    func theBackupOfASymlinkedConfigKeepsTheOldSettings() throws {
        let root = try scratchDirectory()
        defer { try? fileManager.removeItem(at: root) }

        let source = try fakeBinary(in: root)
        let binary = root.appendingPathComponent("managed/NotchTuneHooks")
        let cases: [(folder: String, file: String, contents: String, install: (URL) throws -> Void)] = [
            ("claude", "settings.json", #"{"theme":"dark"}"#, {
                try ClaudeHookInstallationManager(claudeDirectory: $0, managedHooksBinaryURL: binary).install(hooksBinaryURL: source)
            }),
            ("statusline", "settings.json", #"{"theme":"dark"}"#, {
                try ClaudeStatusLineInstallationManager(
                    claudeDirectory: $0,
                    scriptDirectoryURL: root.appendingPathComponent("bin"),
                    legacyScriptDirectoryURL: root.appendingPathComponent("legacy-bin")
                ).install()
            }),
            ("codex", "hooks.json", #"{"note":"mine"}"#, {
                try CodexHookInstallationManager(codexDirectory: $0, managedHooksBinaryURL: binary, featureKeyProvider: { .current }).install(hooksBinaryURL: source)
            }),
            ("cursor", "hooks.json", #"{"note":"mine"}"#, {
                try CursorHookInstallationManager(cursorDirectory: $0, managedHooksBinaryURL: binary).install(hooksBinaryURL: source)
            }),
            ("gemini", "settings.json", #"{"note":"mine"}"#, {
                try GeminiHookInstallationManager(geminiDirectory: $0, managedHooksBinaryURL: binary).install(hooksBinaryURL: source)
            }),
            ("antigravity", "hooks.json", #"{"note":{}}"#, {
                try AntigravityHookInstallationManager(configDirectory: $0, managedHooksBinaryURL: binary).install(hooksBinaryURL: source)
            }),
            ("kimi", "config.toml", "default_model = \"k2\"\n", {
                try KimiHookInstallationManager(kimiDirectory: $0, managedHooksBinaryURL: binary).install(hooksBinaryURL: source)
            }),
            ("opencode", "config.json", #"{"plugin":["file:///x/open-island.js"]}"#, {
                try OpenCodePluginInstallationManager(openCodeConfigDirectory: $0).install(pluginSourceData: Data("// plugin".utf8))
            }),
        ]

        for (folder, file, contents, install) in cases {
            let dotfile = root.appendingPathComponent("dotfiles/\(folder)-\(file)")
            let directory = root.appendingPathComponent(folder)
            try fileManager.createDirectory(at: dotfile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(contents.utf8).write(to: dotfile)
            try fileManager.createSymbolicLink(at: directory.appendingPathComponent(file), withDestinationURL: dotfile)

            try install(directory)

            let backup = try #require(try fileManager.contentsOfDirectory(atPath: directory.path).first { $0.contains(".backup.") }, "\(folder)")
            #expect(try String(contentsOf: directory.appendingPathComponent(backup), encoding: .utf8) == contents, "\(folder)")
        }
    }

    /// Asking `codex` which flag it wants can take seconds.
    @Test
    func aCodexConfigSavedDuringTheInstallIsKept() throws {
        let root = try scratchDirectory()
        defer { try? fileManager.removeItem(at: root) }

        let source = try fakeBinary(in: root)
        let directory = root.appendingPathComponent("codex")
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let config = directory.appendingPathComponent("config.toml")
        let hooks = directory.appendingPathComponent("hooks.json")
        try Data("model = \"old\"\n".utf8).write(to: config)

        try CodexHookInstallationManager(
            codexDirectory: directory,
            managedHooksBinaryURL: root.appendingPathComponent("managed/NotchTuneHooks"),
            featureKeyProvider: {
                try? Data("model = \"new\"\n".utf8).write(to: config)
                try? Data(#"{"note":"mine"}"#.utf8).write(to: hooks)
                return .current
            }
        ).install(hooksBinaryURL: source)

        #expect(try String(contentsOf: config, encoding: .utf8).contains("model = \"new\""))
        #expect(try String(contentsOf: hooks, encoding: .utf8).contains("mine"))
    }

    /// A script named after ours, or one our binary is only a part of, is the
    /// user's, whichever event it's on.
    @Test
    func installingTheCodexHooksKeepsScriptsNamedAfterThem() throws {
        let root = try scratchDirectory()
        defer { try? fileManager.removeItem(at: root) }

        let source = try fakeBinary(in: root)
        let binary = root.appendingPathComponent("managed/NotchTuneHooks")
        let directory = root.appendingPathComponent("codex")
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let mine = [
            "~/bin/audit-NotchTuneHooks.sh",
            "python3 '/x/watch.py' --log /x/NotchTuneHooks",
            "'/x/NotchTuneHooks' | tee ~/hooks.log",
        ]
        let old = [
            "'/x y/OpenIslandHooks'",
            "/x\\ y/VibeIslandHooks",
            "~/.vibe-island/bin/vibe-island-bridge --source codex",
            "\"/x y/NotchTuneHooks\" --source codex",
        ]
        let groups = [["hooks": (mine + old).map { ["type": "command", "command": $0] }]]
        let hooks = directory.appendingPathComponent("hooks.json")
        try JSONSerialization.data(withJSONObject: ["hooks": ["Stop": groups, "PostToolUse": groups]]).write(to: hooks)

        let manager = CodexHookInstallationManager(codexDirectory: directory, managedHooksBinaryURL: binary, featureKeyProvider: { .current })
        func commands(_ event: String) throws -> [String] {
            let object = try JSONSerialization.jsonObject(with: Data(contentsOf: hooks)) as? [String: Any]
            let groups = (object?["hooks"] as? [String: Any])?[event] as? [[String: Any]] ?? []
            return groups.flatMap { $0["hooks"] as? [[String: Any]] ?? [] }.compactMap { $0["command"] as? String }
        }

        try manager.install(hooksBinaryURL: source)
        #expect(try commands("Stop") == mine + ["'\(binary.path)'"])
        #expect(try commands("PostToolUse") == mine)
        #expect(HookHealthCheck.checkCodex(codexDirectory: directory, managedHooksBinaryURL: binary).errors.isEmpty)

        try manager.uninstall()
        #expect(try commands("Stop") == mine)
        #expect(try commands("PostToolUse") == mine)
    }

    /// Reading the file means laying it out our way, which changes one that
    /// was written by hand.
    @Test
    func codexHooksAreOnlyInstalledWhenOursAreThere() throws {
        let root = try scratchDirectory()
        defer { try? fileManager.removeItem(at: root) }

        let source = try fakeBinary(in: root)
        let directory = root.appendingPathComponent("codex")
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let hooks = directory.appendingPathComponent("hooks.json")
        let manager = CodexHookInstallationManager(
            codexDirectory: directory,
            managedHooksBinaryURL: root.appendingPathComponent("managed/NotchTuneHooks"),
            featureKeyProvider: { .current }
        )

        for contents in [
            #"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"echo done"}]}]}}"#,
            #"{"hooks":{"Stop":[{"hooks":[]}]}}"#,
        ] {
            try Data(contents.utf8).write(to: hooks)
            #expect(try !manager.status().managedHooksPresent, "\(contents)")
        }

        #expect(try manager.install(hooksBinaryURL: source).managedHooksPresent)
        let installed = try JSONSerialization.jsonObject(with: Data(contentsOf: hooks))
        try JSONSerialization.data(withJSONObject: installed).write(to: hooks)
        #expect(try manager.status().managedHooksPresent)
    }

    @Test
    func reinstallingTheCodexHooksRemembersWhoTurnedTheFlagOn() throws {
        let root = try scratchDirectory()
        defer { try? fileManager.removeItem(at: root) }

        let source = try fakeBinary(in: root)
        let cases = [("ours", "model = \"x\"\n", false), ("theirs", "[features]\nhooks = true\n", true)]
        for (folder, contents, isLeftOn) in cases {
            let directory = root.appendingPathComponent(folder)
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            let config = directory.appendingPathComponent("config.toml")
            try Data(contents.utf8).write(to: config)
            let manager = CodexHookInstallationManager(
                codexDirectory: directory,
                managedHooksBinaryURL: root.appendingPathComponent("managed/NotchTuneHooks"),
                featureKeyProvider: { .current }
            )

            try manager.install(hooksBinaryURL: source)
            #expect(try manager.install(hooksBinaryURL: source).featureFlagEnabled, "\(folder)")
            #expect(try manager.uninstall().featureFlagEnabled == isLeftOn, "\(folder)")
            #expect(try String(contentsOf: config, encoding: .utf8).contains(contents), "\(folder)")
        }
    }

    /// Synced dotfiles bring our hooks along without the note we keep about them.
    @Test
    func uninstallWorksWithoutItsManifest() throws {
        let root = try scratchDirectory()
        defer { try? fileManager.removeItem(at: root) }

        let source = try fakeBinary(in: root)
        let binary = root.appendingPathComponent("managed/NotchTuneHooks")
        func folder(_ name: String) -> URL { root.appendingPathComponent(name) }
        let codex = CodexHookInstallationManager(codexDirectory: folder("codex"), managedHooksBinaryURL: binary, featureKeyProvider: { .current })
        let claude = ClaudeHookInstallationManager(claudeDirectory: folder("claude"), managedHooksBinaryURL: binary)
        let qoder = ClaudeHookInstallationManager(claudeDirectory: folder("qoder"), managedHooksBinaryURL: binary, hookSource: "qoder")
        let cursor = CursorHookInstallationManager(cursorDirectory: folder("cursor"), managedHooksBinaryURL: binary)
        let gemini = GeminiHookInstallationManager(geminiDirectory: folder("gemini"), managedHooksBinaryURL: binary)
        let kimi = KimiHookInstallationManager(kimiDirectory: folder("kimi"), managedHooksBinaryURL: binary)

        let cases: [(String, () throws -> Bool, () throws -> Bool)] = [
            ("codex", { try codex.install(hooksBinaryURL: source).managedHooksPresent }, { try codex.uninstall().managedHooksPresent }),
            ("claude", { try claude.install(hooksBinaryURL: source).managedHooksPresent }, { try claude.uninstall().managedHooksPresent }),
            ("qoder", { try qoder.install(hooksBinaryURL: source).managedHooksPresent }, { try qoder.uninstall().managedHooksPresent }),
            ("cursor", { try cursor.install(hooksBinaryURL: source).managedHooksPresent }, { try cursor.uninstall().managedHooksPresent }),
            ("gemini", { try gemini.install(hooksBinaryURL: source).managedHooksPresent }, { try gemini.uninstall().managedHooksPresent }),
            ("kimi", { try kimi.install(hooksBinaryURL: source).managedHooksPresent }, { try kimi.uninstall().managedHooksPresent }),
        ]
        for (name, install, uninstall) in cases {
            #expect(try install(), "\(name)")
            for file in try fileManager.contentsOfDirectory(at: folder(name), includingPropertiesForKeys: nil)
            where file.lastPathComponent.contains("install") {
                try fileManager.removeItem(at: file)
            }
            #expect(try !uninstall(), "\(name)")
            for file in try fileManager.contentsOfDirectory(at: folder(name), includingPropertiesForKeys: nil)
            where !file.lastPathComponent.contains(".backup.") {
                #expect(try !String(contentsOf: file, encoding: .utf8).contains("NotchTuneHooks"), "\(file.path)")
            }
        }
    }

    // MARK: Hooks binary

    @Test
    func updateRestoresAMissingBinaryWhenAskedTo() throws {
        let root = try scratchDirectory()
        defer { try? fileManager.removeItem(at: root) }

        let source = try fakeBinary(in: root)
        let installed = root.appendingPathComponent("bin/NotchTuneHooks")

        #expect(try !ManagedHooksBinary.updateIfNeeded(from: source, to: installed, restoreIfMissing: false))
        #expect(!fileManager.fileExists(atPath: installed.path))

        #expect(try ManagedHooksBinary.updateIfNeeded(from: source, to: installed))
        #expect(fileManager.isExecutableFile(atPath: installed.path))
    }

    @Test
    func failedUpdateKeepsTheWorkingBinaryAndLeavesNoStagingFile() throws {
        let root = try scratchDirectory()
        defer { try? fileManager.removeItem(at: root) }

        let installed = root.appendingPathComponent("bin/NotchTuneHooks")
        try fileManager.createDirectory(at: installed.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("working".utf8).write(to: installed)

        #expect(throws: (any Error).self) {
            try ManagedHooksBinary.install(from: root.appendingPathComponent("gone"), to: installed)
        }

        #expect(try String(contentsOf: installed, encoding: .utf8) == "working")
        #expect(try fileManager.contentsOfDirectory(atPath: installed.deletingLastPathComponent().path) == ["NotchTuneHooks"])
    }

    @Test
    func updateReplacesAChangedBinary() throws {
        let root = try scratchDirectory()
        defer { try? fileManager.removeItem(at: root) }

        let source = try fakeBinary(in: root)
        let installed = root.appendingPathComponent("bin/NotchTuneHooks")
        try fileManager.createDirectory(at: installed.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("old".utf8).write(to: installed)

        #expect(try ManagedHooksBinary.updateIfNeeded(from: source, to: installed))
        #expect(try Data(contentsOf: installed) == Data(contentsOf: source))
        #expect(fileManager.isExecutableFile(atPath: installed.path))
    }
}
