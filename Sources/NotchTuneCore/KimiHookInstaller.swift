import Foundation

public struct KimiHookInstallerManifest: Equatable, Codable, Sendable {
    public static let fileName = "open-island-kimi-hooks-install.json"

    public var hookCommand: String
    public var installedAt: Date

    public init(hookCommand: String, installedAt: Date = .now) {
        self.hookCommand = hookCommand
        self.installedAt = installedAt
    }
}

public struct KimiHookFileMutation: Equatable, Sendable, Codable {
    public var contents: String?
    public var changed: Bool
    public var managedHooksPresent: Bool

    public init(contents: String?, changed: Bool, managedHooksPresent: Bool) {
        self.contents = contents
        self.changed = changed
        self.managedHooksPresent = managedHooksPresent
    }
}

/// Installs/uninstalls NotchTune's managed `[[hooks]]` entries in Kimi's
/// `config.toml` (`KimiHookInstallationManager.resolvedDirectory`).
///
/// `PermissionRequest` is deliberately absent: Kimi fires it for observers
/// only, so a card shown for it couldn't approve anything.
///
/// Kimi CLI's hook protocol is byte-compatible with Claude Code (same stdin
/// JSON fields, same exit-code semantics), so the runtime side reuses
/// `ClaudeHookPayload`. What differs is the configuration file: Kimi reads
/// hooks from a TOML `[[hooks]]` array, not a JSON settings file.
///
/// The installer rewrites `config.toml` line-by-line. Each managed block is
/// preceded by a marker comment so uninstall can remove it safely without
/// touching user-authored entries that happen to share a command path.
public enum KimiHookInstaller {
    public static let markerComment = "# open-island: managed hook — do not edit"
    public static let managedTimeout = 45

    private static let eventSpecs: [(name: String, matcher: String?)] = [
        ("SessionStart", "startup|resume"),
        ("UserPromptSubmit", nil),
        ("Stop", nil),
        ("Notification", nil),
        ("PreToolUse", nil),
        ("PostToolUse", nil),
    ]

    public static func hookCommand(for binaryPath: String) -> String {
        "\(shellQuote(binaryPath)) --source kimi"
    }

    public static func installConfigTOML(
        existingContents: String?,
        hookCommand: String
    ) -> KimiHookFileMutation {
        let original = existingContents ?? ""
        let cleaned = stripManagedBlocks(from: original, managedCommand: hookCommand)

        var output = cleaned
        if !output.isEmpty, !output.hasSuffix("\n") {
            output += "\n"
        }
        if !output.isEmpty {
            output += "\n"
        }

        for spec in eventSpecs {
            output += renderManagedBlock(event: spec.name, matcher: spec.matcher, command: hookCommand)
        }

        return KimiHookFileMutation(
            contents: output,
            changed: output != original,
            managedHooksPresent: true
        )
    }

    public static func uninstallConfigTOML(
        existingContents: String?,
        managedCommand: String?
    ) -> KimiHookFileMutation {
        guard let existingContents, !existingContents.isEmpty else {
            return KimiHookFileMutation(contents: nil, changed: false, managedHooksPresent: false)
        }

        let cleaned = stripManagedBlocks(from: existingContents, managedCommand: managedCommand)
        let changed = cleaned != existingContents

        if cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return KimiHookFileMutation(contents: nil, changed: changed, managedHooksPresent: false)
        }

        return KimiHookFileMutation(contents: cleaned, changed: changed, managedHooksPresent: false)
    }

    /// Removes every managed `[[hooks]]` block. Identification prefers the
    /// marker comment (precise) and falls back to a command-value match for
    /// entries that were installed before the marker existed or by a prior
    /// Open Island / Vibe Island build.
    private static func stripManagedBlocks(from contents: String, managedCommand: String?) -> String {
        let document = CodexTOMLDocument(contents)
        let lines = document.rawLines
        let classified = document.lines
        var result: [String] = []
        var index = 0

        while index < lines.count {
            let isMarked = lines[index].trimmingCharacters(in: .whitespaces) == markerComment
            var header = index
            if isMarked {
                header += 1
                while header < lines.count, lines[header].trimmingCharacters(in: .whitespaces).isEmpty {
                    header += 1
                }
            }

            if header < lines.count, classified[header] == .header(path: ["hooks"], isArrayTable: true) {
                let blockEnd = endOfTomlBlock(startingAt: header, in: document)
                if isMarked || blockMatchesManagedCommand(Array(lines[header..<blockEnd]), managedCommand: managedCommand) {
                    index = blockEnd
                    if index < lines.count, lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
                        index += 1
                    }
                    continue
                }
            }

            result.append(lines[index])
            index += 1
        }

        return result.joined(separator: document.lineEnding)
    }

    /// Blank lines and comments after the last value belong to what follows.
    private static func endOfTomlBlock(startingAt start: Int, in document: CodexTOMLDocument) -> Int {
        let classified = document.lines
        var end = start + 1
        while end < classified.count {
            if case .header = classified[end] { break }
            end += 1
        }
        while end > start + 1 {
            let last = document.rawLines[end - 1].trimmingCharacters(in: .whitespaces)
            guard last.isEmpty || last.hasPrefix("#") else { break }
            end -= 1
        }
        return end
    }

    private static func blockMatchesManagedCommand(_ block: [String], managedCommand: String?) -> Bool {
        for line in block {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("command") else { continue }
            guard let equalsIndex = trimmed.firstIndex(of: "=") else { continue }

            let rhs = String(trimmed[trimmed.index(after: equalsIndex)...]).trimmingCharacters(in: .whitespaces)
            let value = tomlStringValue(rhs)

            if let managedCommand,
               tomlStringValue(managedCommand) == value {
                return true
            }

            if isLegacyNotchTuneHookCommand(value) {
                return true
            }
        }
        return false
    }

    /// Best-effort decode of a TOML basic or literal string. Full TOML
    /// escape handling is unnecessary — NotchTune only ever writes paths,
    /// which never contain control characters.
    private static func tomlStringValue(_ raw: String) -> String {
        var value = raw
        if value.hasPrefix("\"") && value.hasSuffix("\"") && value.count >= 2 {
            value = String(value.dropFirst().dropLast())
            value = value
                .replacingOccurrences(of: "\\\"", with: "\"")
                .replacingOccurrences(of: "\\\\", with: "\\")
            return value
        }
        if value.hasPrefix("'") && value.hasSuffix("'") && value.count >= 2 {
            return String(value.dropFirst().dropLast())
        }
        return value
    }

    private static func isLegacyNotchTuneHookCommand(_ command: String) -> Bool {
        let normalized = command.lowercased()
        guard normalized.contains("--source kimi") else {
            return false
        }

        return normalized.contains("notchtunehooks") || normalized.contains("openislandhooks")
            || normalized.contains("vibeislandhooks")
            || normalized.contains("open-island-bridge")
            || normalized.contains("vibe-island-bridge")
    }

    private static func renderManagedBlock(event: String, matcher: String?, command: String) -> String {
        var lines: [String] = [
            markerComment,
            "[[hooks]]",
            "event = \"\(event)\"",
        ]
        if let matcher {
            lines.append("matcher = \"\(matcher)\"")
        }
        lines.append("command = \(tomlStringLiteral(command))")
        lines.append("timeout = \(managedTimeout)")
        return lines.joined(separator: "\n") + "\n\n"
    }

    private static func tomlStringLiteral(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    private static func shellQuote(_ string: String) -> String {
        guard !string.isEmpty else { return "''" }
        return "'\(string.replacingOccurrences(of: "'", with: "'\\''"))'"
    }
}
