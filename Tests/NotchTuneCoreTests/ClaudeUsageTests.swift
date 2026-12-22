import Foundation
import Testing
@testable import NotchTuneCore

struct ClaudeUsageTests {
    @Test
    func modelScopedWeeklyWindowsAreParsedAndNamed() {
        let payload: [String: Any] = [
            "five_hour": ["used_percentage": 7],
            "seven_day": ["used_percentage": 83],
            "seven_day_fable": ["used_percentage": 32, "resets_at": 1_760_500_000],
            "seven_day_opus_4": ["utilization": 12.4],
            "seven_day_": ["used_percentage": 1],
            "seven_day_note": "not a window",
        ]

        let windows = ClaudeUsageLoader.modelWeeklyWindows(in: payload)

        #expect(windows?.map(\.model) == ["fable", "opus_4"])
        #expect(windows?.map(\.displayName) == ["Fable", "Opus 4"])
        #expect(windows?.first?.window.roundedUsedPercentage == 32)
        #expect(ClaudeUsageLoader.modelWeeklyWindows(in: ["seven_day": ["used_percentage": 1]]) == nil)
    }

    @Test
    func claudeUsageLoaderParsesCachedRateLimits() throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("open-island-claude-usage-\(UUID().uuidString)", isDirectory: true)
        let cacheURL = rootURL.appendingPathComponent("open-island-rl.json")

        defer {
            try? FileManager.default.removeItem(at: rootURL)
        }

        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        let payload = """
        {
          "five_hour": {
            "used_percentage": 42,
            "resets_at": 1760000000
          },
          "seven_day": {
            "used_percentage": 17.5,
            "resets_at": 1760500000
          }
        }
        """
        try payload.write(to: cacheURL, atomically: true, encoding: .utf8)

        let snapshot = try ClaudeUsageLoader.load(from: cacheURL)

        #expect(snapshot?.fiveHour?.roundedUsedPercentage == 42)
        #expect(snapshot?.sevenDay?.roundedUsedPercentage == 18)
        #expect(snapshot?.fiveHour?.resetsAt == Date(timeIntervalSince1970: 1_760_000_000))
        #expect(snapshot?.cachedAt != nil)
    }

    @Test
    func claudeUsageLoaderParsesUtilizationPayloadWithISO8601ResetDates() throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("open-island-claude-usage-iso-\(UUID().uuidString)", isDirectory: true)
        let cacheURL = rootURL.appendingPathComponent("open-island-rl.json")

        defer {
            try? FileManager.default.removeItem(at: rootURL)
        }

        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        let payload = """
        {
          "five_hour": {
            "utilization": 0,
            "resets_at": null
          },
          "seven_day": {
            "utilization": 23,
            "resets_at": "2026-02-09T12:00:00.462679+00:00"
          }
        }
        """
        try payload.write(to: cacheURL, atomically: true, encoding: .utf8)

        let snapshot = try ClaudeUsageLoader.load(from: cacheURL)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        #expect(snapshot?.fiveHour?.roundedUsedPercentage == 0)
        #expect(snapshot?.fiveHour?.resetsAt == nil)
        #expect(snapshot?.sevenDay?.roundedUsedPercentage == 23)
        #expect(snapshot?.sevenDay?.resetsAt == formatter.date(from: "2026-02-09T12:00:00.462679+00:00"))
    }

    /// Written by a status line script, so anything can be in it. Showing a
    /// reading like these used to end the app.
    @Test
    func readingsThatAreNotPercentagesAreSkipped() throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("notchtune-usage-nonsense-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)

        let claude = rootURL.appendingPathComponent("claude.json")
        try Data(#"{"five_hour":{"used_percentage":"nan"},"seven_day":{"used_percentage":1e300},"seven_day_opus":{"used_percentage":12}}"#.utf8).write(to: claude)
        let snapshot = try ClaudeUsageLoader.load(from: claude)
        #expect(snapshot?.fiveHour?.roundedUsedPercentage == nil)
        #expect(snapshot?.sevenDay?.roundedUsedPercentage == nil)

        let gemini = rootURL.appendingPathComponent("gemini.json")
        for contents in [
            #"{"windows":[{"label":"RPM","usedPercentage":1e300},{"label":"TPM","usedPercentage":7}]}"#,
            #"[{"label":"RPM","usedPercentage":1e300},{"label":"TPM","usedPercentage":7}]"#,
            #"{"RPM":{"used_percentage":1e300},"TPM":{"used_percentage":7}}"#,
        ] {
            try Data(contents.utf8).write(to: gemini)
            #expect(try GeminiUsageLoader.load(from: gemini)?.windows.map(\.roundedUsedPercentage) == [7], "\(contents)")
        }
    }

    @Test
    func claudeUsageLoaderPrefersMostRecentLegacyOrCurrentCache() throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("open-island-claude-usage-candidates-\(UUID().uuidString)", isDirectory: true)
        let currentCacheURL = rootURL.appendingPathComponent("open-island-rl.json")
        let legacyCacheURL = rootURL.appendingPathComponent("vibe-island-rl.json")

        defer {
            try? FileManager.default.removeItem(at: rootURL)
        }

        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        try """
        {
          "five_hour": {
            "used_percentage": 11,
            "resets_at": 1760000000
          }
        }
        """.write(to: legacyCacheURL, atomically: true, encoding: .utf8)
        try """
        {
          "five_hour": {
            "used_percentage": 77,
            "resets_at": 1760000100
          }
        }
        """.write(to: currentCacheURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_760_000_100)],
            ofItemAtPath: legacyCacheURL.path
        )
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_760_000_200)],
            ofItemAtPath: currentCacheURL.path
        )

        let snapshot = try ClaudeUsageLoader.load(from: [legacyCacheURL, currentCacheURL])

        #expect(snapshot?.fiveHour?.roundedUsedPercentage == 77)
    }

    @Test
    func claudeStatusLineInstallationManagerInstallsManagedScriptWithoutOverwritingCustomCommand() throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("open-island-claude-status-\(UUID().uuidString)", isDirectory: true)
        let claudeDirectory = rootURL.appendingPathComponent(".claude", isDirectory: true)
        let scriptDirectory = rootURL
            .appendingPathComponent(".open-island", isDirectory: true)
            .appendingPathComponent("bin", isDirectory: true)
        let manager = ClaudeStatusLineInstallationManager(
            claudeDirectory: claudeDirectory,
            scriptDirectoryURL: scriptDirectory
        )

        defer {
            try? FileManager.default.removeItem(at: rootURL)
        }

        let installed = try manager.install()

        #expect(installed.managedStatusLineInstalled)
        #expect(installed.statusLineCommand == installed.scriptURL.path)
        #expect(FileManager.default.fileExists(atPath: installed.scriptURL.path))

        let settingsObject = try jsonObject(from: Data(contentsOf: installed.settingsURL))
        let statusLine = settingsObject["statusLine"] as? [String: Any]
        #expect(statusLine?["command"] as? String == installed.scriptURL.path)
        #expect(statusLine?["type"] as? String == "command")

        let scriptContents = try String(contentsOf: installed.scriptURL, encoding: .utf8)
        #expect(scriptContents.contains(installed.cacheURL.path))
        #expect(scriptContents.contains(".rate_limits // empty"))

        let uninstalled = try manager.uninstall()
        #expect(!uninstalled.managedStatusLineInstalled)
        #expect(!FileManager.default.fileExists(atPath: installed.scriptURL.path))
    }

    @Test
    func claudeStatusLineInstallationManagerRepairsMissingLegacyManagedScript() throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("open-island-claude-repair-\(UUID().uuidString)", isDirectory: true)
        let claudeDirectory = rootURL.appendingPathComponent(".claude", isDirectory: true)
        let scriptDirectory = rootURL
            .appendingPathComponent(".open-island", isDirectory: true)
            .appendingPathComponent("bin", isDirectory: true)
        let legacyScriptDirectory = rootURL
            .appendingPathComponent(".vibe-island", isDirectory: true)
            .appendingPathComponent("bin", isDirectory: true)
        let manager = ClaudeStatusLineInstallationManager(
            claudeDirectory: claudeDirectory,
            scriptDirectoryURL: scriptDirectory,
            legacyScriptDirectoryURL: legacyScriptDirectory
        )
        let settingsURL = claudeDirectory.appendingPathComponent("settings.json")
        let legacyScriptURL = legacyScriptDirectory.appendingPathComponent(ClaudeStatusLineInstallationManager.legacyManagedScriptName)

        defer {
            try? FileManager.default.removeItem(at: rootURL)
        }

        try FileManager.default.createDirectory(at: claudeDirectory, withIntermediateDirectories: true)
        let settingsData = try JSONSerialization.data(
            withJSONObject: [
                "statusLine": [
                    "type": "command",
                    "command": legacyScriptURL.path,
                ],
            ],
            options: [.prettyPrinted, .sortedKeys]
        )
        try settingsData.write(to: settingsURL, options: .atomic)

        let brokenStatus = try manager.status()
        #expect(brokenStatus.managedStatusLineConfigured)
        #expect(!brokenStatus.managedStatusLineInstalled)
        #expect(brokenStatus.managedStatusLineNeedsRepair)
        #expect(!brokenStatus.hasConflictingStatusLine)

        let repairedStatus = try manager.install()
        #expect(repairedStatus.managedStatusLineConfigured)
        #expect(repairedStatus.managedStatusLineInstalled)
        #expect(!repairedStatus.managedStatusLineNeedsRepair)
        #expect(repairedStatus.statusLineCommand == repairedStatus.scriptURL.path)
        #expect(FileManager.default.fileExists(atPath: repairedStatus.scriptURL.path))
    }

    @Test
    func claudeStatusLineInstallationManagerUninstallsBrokenManagedConfiguration() throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("open-island-claude-uninstall-broken-\(UUID().uuidString)", isDirectory: true)
        let claudeDirectory = rootURL.appendingPathComponent(".claude", isDirectory: true)
        let scriptDirectory = rootURL
            .appendingPathComponent(".open-island", isDirectory: true)
            .appendingPathComponent("bin", isDirectory: true)
        let legacyScriptDirectory = rootURL
            .appendingPathComponent(".vibe-island", isDirectory: true)
            .appendingPathComponent("bin", isDirectory: true)
        let manager = ClaudeStatusLineInstallationManager(
            claudeDirectory: claudeDirectory,
            scriptDirectoryURL: scriptDirectory,
            legacyScriptDirectoryURL: legacyScriptDirectory
        )
        let settingsURL = claudeDirectory.appendingPathComponent("settings.json")
        let legacyScriptURL = legacyScriptDirectory.appendingPathComponent(ClaudeStatusLineInstallationManager.legacyManagedScriptName)

        defer {
            try? FileManager.default.removeItem(at: rootURL)
        }

        try FileManager.default.createDirectory(at: claudeDirectory, withIntermediateDirectories: true)
        let settingsData = try JSONSerialization.data(
            withJSONObject: [
                "statusLine": [
                    "type": "command",
                    "command": legacyScriptURL.path,
                ],
            ],
            options: [.prettyPrinted, .sortedKeys]
        )
        try settingsData.write(to: settingsURL, options: .atomic)

        let uninstalledStatus = try manager.uninstall()
        #expect(!uninstalledStatus.managedStatusLineConfigured)
        #expect(!uninstalledStatus.managedStatusLineInstalled)
        #expect(!uninstalledStatus.managedStatusLineNeedsRepair)
        #expect(!uninstalledStatus.hasStatusLine)
    }

    @Test
    func claudeStatusLineInstallationManagerRejectsExistingCustomStatusLine() throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("open-island-claude-conflict-\(UUID().uuidString)", isDirectory: true)
        let claudeDirectory = rootURL.appendingPathComponent(".claude", isDirectory: true)
        let scriptDirectory = rootURL
            .appendingPathComponent(".open-island", isDirectory: true)
            .appendingPathComponent("bin", isDirectory: true)
        let manager = ClaudeStatusLineInstallationManager(
            claudeDirectory: claudeDirectory,
            scriptDirectoryURL: scriptDirectory
        )
        let settingsURL = claudeDirectory.appendingPathComponent("settings.json")

        defer {
            try? FileManager.default.removeItem(at: rootURL)
        }

        try FileManager.default.createDirectory(at: claudeDirectory, withIntermediateDirectories: true)
        let settingsData = try JSONSerialization.data(
            withJSONObject: [
                "theme": "dark",
                "statusLine": [
                    "type": "command",
                    "command": "/usr/local/bin/custom-status",
                ],
            ],
            options: [.prettyPrinted, .sortedKeys]
        )
        try settingsData.write(to: settingsURL, options: .atomic)

        let status = try manager.status()
        #expect(status.hasConflictingStatusLine)
        #expect(status.statusLineCommand == "/usr/local/bin/custom-status")

        do {
            _ = try manager.install()
            Issue.record("Expected install to reject an existing custom status line")
        } catch let error as ClaudeStatusLineInstallationError {
            switch error {
            case let .existingStatusLineConflict(command):
                #expect(command == "/usr/local/bin/custom-status")
            default:
                Issue.record("Unexpected Claude status line error: \(error)")
            }
        }
    }

    @Test
    func claudeStatusLineInstallationManagerWrapsExistingCustomStatusLine() throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("open-island-claude-wrap-\(UUID().uuidString)", isDirectory: true)
        let claudeDirectory = rootURL.appendingPathComponent(".claude", isDirectory: true)
        let scriptDirectory = rootURL
            .appendingPathComponent(".open-island", isDirectory: true)
            .appendingPathComponent("bin", isDirectory: true)
        let manager = ClaudeStatusLineInstallationManager(
            claudeDirectory: claudeDirectory,
            scriptDirectoryURL: scriptDirectory
        )
        let settingsURL = claudeDirectory.appendingPathComponent("settings.json")

        defer {
            try? FileManager.default.removeItem(at: rootURL)
        }

        let originalCommand = "/usr/local/bin/custom-status --flag"
        let originalStatusLine: [String: Any] = [
            "type": "command",
            "command": originalCommand,
            "padding": 0,
        ]

        try FileManager.default.createDirectory(at: claudeDirectory, withIntermediateDirectories: true)
        try JSONSerialization.data(
            withJSONObject: [
                "theme": "dark",
                "statusLine": originalStatusLine,
            ],
            options: [.prettyPrinted, .sortedKeys]
        ).write(to: settingsURL, options: .atomic)

        let wrapped = try manager.installAsWrapper()

        #expect(wrapped.managedStatusLineInstalled)
        #expect(wrapped.managedStatusLineIsWrapper)
        #expect(wrapped.statusLineCommand == wrapped.scriptURL.path)

        let delegateURL = scriptDirectory
            .appendingPathComponent(ClaudeStatusLineInstallationManager.wrappedDelegateScriptName)
        #expect(FileManager.default.fileExists(atPath: wrapped.scriptURL.path))
        #expect(FileManager.default.fileExists(atPath: delegateURL.path))

        let wrapperContents = try String(contentsOf: wrapped.scriptURL, encoding: .utf8)
        #expect(wrapperContents.contains(wrapped.cacheURL.path))
        #expect(wrapperContents.contains(delegateURL.path))

        let delegateContents = try String(contentsOf: delegateURL, encoding: .utf8)
        #expect(delegateContents.contains(originalCommand))

        let settingsAfterInstall = try jsonObject(from: Data(contentsOf: settingsURL))
        let savedOriginal = settingsAfterInstall[notchTuneOriginalStatusLineKey] as? [String: Any]
        #expect(savedOriginal?["command"] as? String == originalCommand)
        #expect((settingsAfterInstall["statusLine"] as? [String: Any])?["command"] as? String == wrapped.scriptURL.path)

        let uninstalled = try manager.uninstall()
        #expect(!uninstalled.managedStatusLineInstalled)
        #expect(!uninstalled.managedStatusLineIsWrapper)
        #expect(!FileManager.default.fileExists(atPath: wrapped.scriptURL.path))
        #expect(!FileManager.default.fileExists(atPath: delegateURL.path))

        let settingsAfterUninstall = try jsonObject(from: Data(contentsOf: settingsURL))
        #expect(settingsAfterUninstall[notchTuneOriginalStatusLineKey] == nil)
        let restored = settingsAfterUninstall["statusLine"] as? [String: Any]
        #expect(restored?["command"] as? String == originalCommand)
        #expect(restored?["padding"] as? Int == 0)
    }

    /// Cleaning up ~/.notchtune takes our scripts, not the user's own line,
    /// which only the settings remember then.
    @Test
    func repairingAMissingWrapperKeepsTheCustomStatusLine() throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("notchtune-wrapper-repair-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        let originalCommand = "/usr/local/bin/custom-status --flag"

        for key in [notchTuneOriginalStatusLineKey, legacyOriginalStatusLineKey] {
            let home = rootURL.appendingPathComponent(key, isDirectory: true)
            let claudeDirectory = home.appendingPathComponent(".claude", isDirectory: true)
            let scriptDirectory = home.appendingPathComponent("bin", isDirectory: true)
            let settingsURL = claudeDirectory.appendingPathComponent("settings.json")
            let manager = ClaudeStatusLineInstallationManager(
                claudeDirectory: claudeDirectory,
                scriptDirectoryURL: scriptDirectory,
                legacyScriptDirectoryURL: home.appendingPathComponent("legacy-bin", isDirectory: true)
            )
            try FileManager.default.createDirectory(at: claudeDirectory, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: [
                "statusLine": [
                    "type": "command",
                    "command": scriptDirectory.appendingPathComponent(ClaudeStatusLineInstallationManager.managedScriptName).path,
                ],
                key: ["type": "command", "command": originalCommand],
            ]).write(to: settingsURL)
            #expect(try manager.status().managedStatusLineNeedsRepair)

            let repaired = try manager.install()
            #expect(repaired.managedStatusLineInstalled)
            #expect(repaired.managedStatusLineIsWrapper)
            let delegateURL = scriptDirectory.appendingPathComponent(ClaudeStatusLineInstallationManager.wrappedDelegateScriptName)
            #expect(try String(contentsOf: repaired.scriptURL, encoding: .utf8).contains(delegateURL.path))
            #expect(try String(contentsOf: delegateURL, encoding: .utf8).contains(originalCommand))
            #expect(FileManager.default.isExecutableFile(atPath: delegateURL.path))

            try manager.uninstall()
            let restored = try jsonObject(from: Data(contentsOf: settingsURL))["statusLine"] as? [String: Any]
            #expect(restored?["command"] as? String == originalCommand)
        }
    }

    @Test
    func claudeStatusLineInstallAutoFallsBackToWrapperViaHandler() throws {
        // Simulates HookInstallationCoordinator's catch-and-fall-back behavior.
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("open-island-claude-fallback-\(UUID().uuidString)", isDirectory: true)
        let claudeDirectory = rootURL.appendingPathComponent(".claude", isDirectory: true)
        let scriptDirectory = rootURL
            .appendingPathComponent(".open-island", isDirectory: true)
            .appendingPathComponent("bin", isDirectory: true)
        let manager = ClaudeStatusLineInstallationManager(
            claudeDirectory: claudeDirectory,
            scriptDirectoryURL: scriptDirectory
        )
        let settingsURL = claudeDirectory.appendingPathComponent("settings.json")

        defer { try? FileManager.default.removeItem(at: rootURL) }

        try FileManager.default.createDirectory(at: claudeDirectory, withIntermediateDirectories: true)
        try JSONSerialization.data(
            withJSONObject: [
                "statusLine": ["type": "command", "command": "/usr/local/bin/custom-status"],
            ],
            options: [.prettyPrinted, .sortedKeys]
        ).write(to: settingsURL, options: .atomic)

        let finalStatus: ClaudeStatusLineInstallationStatus
        do {
            finalStatus = try manager.install()
        } catch ClaudeStatusLineInstallationError.existingStatusLineConflict {
            finalStatus = try manager.installAsWrapper()
        }

        #expect(finalStatus.managedStatusLineIsWrapper)
        #expect(finalStatus.managedStatusLineInstalled)
    }
}

private func jsonObject(from data: Data) throws -> [String: Any] {
    let object = try JSONSerialization.jsonObject(with: data)
    return object as? [String: Any] ?? [:]
}
