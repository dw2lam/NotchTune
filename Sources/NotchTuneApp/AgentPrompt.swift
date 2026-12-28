import Foundation
import NotchTuneCore

/// Where an agent takes a message, as its terminal shows it. Told apart from
/// a menu it's asking something in, and from a message being written there.
struct AgentPrompt {
    private let mark: Character
    /// Claude Code draws a line above and below; Codex leaves one empty.
    private let isRuled: Bool

    /// Nil for agents whose prompt isn't known.
    init?(_ tool: AgentTool) {
        switch tool {
        case .claudeCode: (mark, isRuled) = ("❯", true)
        case .codex: (mark, isRuled) = ("›", false)
        default: return nil
        }
    }

    /// `screen` with its colours: the hint in an empty prompt is dim.
    func isEmpty(on screen: Data) -> Bool {
        // The screen's end is enough, and behind it can be days of output.
        let lines = String(decoding: screen.suffix(64 * 1_024), as: UTF8.self)
            .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).suffix(16).map(Self.runs)
        let plain = lines.map { $0.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let at = plain.lastIndex(where: { $0.first == mark }), plain.indices.contains(at + 1) else { return false }
        if isRuled {
            guard at > 0, plain[at - 1].hasPrefix("────"), plain[at + 1].hasPrefix("────") else { return false }
        } else {
            guard plain[at + 1].isEmpty else { return false }
        }
        let hasHint = lines[at].contains { $0.isDim && !$0.text.allSatisfy(\.isWhitespace) }
        let typed = lines[at].filter { !$0.isDim && !(hasHint && $0.isInverse && $0.text.count == 1) }.map(\.text).joined()
        return typed.trimmingCharacters(in: .whitespacesAndNewlines) == String(mark)
    }

    private struct Run {
        var text = ""
        var isDim = false
        /// The cursor, over a hint's first letter.
        var isInverse = false
    }

    private static func runs(_ line: Substring) -> [Run] {
        var runs = [Run()]
        var rest = line
        while let escape = rest.firstIndex(of: "\u{1b}") {
            runs[runs.count - 1].text += rest[..<escape]
            rest = rest[escape...].dropFirst()
            guard rest.first == "[", let end = rest.dropFirst().firstIndex(where: { ("@"..."~").contains($0) }) else { continue }
            if rest[end] == "m" {
                var next = Run(isDim: runs[runs.count - 1].isDim, isInverse: runs[runs.count - 1].isInverse)
                var codes = rest[rest.index(after: rest.startIndex)..<end].split(separator: ";", omittingEmptySubsequences: false)[...]
                while let code = codes.popFirst() {
                    switch code {
                    case "", "0": next = Run()
                    case "2": next.isDim = true
                    case "7": next.isInverse = true
                    case "22": next.isDim = false
                    case "27": next.isInverse = false
                    // A colour's own numbers follow.
                    case "38", "48", "58": codes = codes.dropFirst(codes.first == "5" ? 2 : 4)
                    default: break
                    }
                }
                runs.append(next)
            }
            rest = rest[rest.index(after: end)...]
        }
        runs[runs.count - 1].text += rest
        return runs
    }
}
