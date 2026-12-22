// Ported from Vorssaint (Sources/Vorssaint/Services/CommandBar/CommandBarLinks.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import Foundation

/// A place the user goes to often, saved under a name of their choosing: a
/// site, a search that takes what's typed after the name, a folder or file,
/// or a script.
struct CommandBarSaved: Codable, Identifiable, Equatable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case link, place, script

        var title: String {
            switch self {
            case .link: "Link"
            case .place: "File or folder"
            case .script: "Script"
            }
        }

        var symbol: String {
            switch self {
            case .link: "link"
            case .place: "folder"
            case .script: "terminal"
            }
        }

        var prompt: String {
            switch self {
            case .link: "https://example.com/search?q={query}"
            case .place: "~/Projects"
            case .script: "~/bin/deploy.sh"
            }
        }
    }

    var id = UUID()
    var name = ""
    var kind = Kind.link
    var destination = ""

    /// Stands for what's typed after the name.
    static let queryToken = "{query}"

    var takesQuery: Bool { kind == .script || destination.contains(Self.queryToken) }

    init(id: UUID = UUID(), name: String = "", kind: Kind = .link, destination: String = "") {
        self.id = id
        self.name = name
        self.kind = kind
        self.destination = destination
    }

    /// A field at a time, so one saved before a field existed still loads
    /// instead of taking the whole list down with it.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? values.decode(UUID.self, forKey: .id)) ?? UUID()
        name = (try? values.decode(String.self, forKey: .name)) ?? ""
        kind = (try? values.decode(Kind.self, forKey: .kind)) ?? .link
        destination = (try? values.decode(String.self, forKey: .destination)) ?? ""
    }

    var isComplete: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty
            && !destination.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// What was typed after this one's name: "gh swift" for "gh" is "swift".
    /// Nil when the query doesn't name it ("ghost").
    static func argument(query: String, name: String) -> String? {
        let name = CommandBarSearch.normalized(name)
        guard !name.isEmpty, CommandBarSearch.normalized(query).hasPrefix(name + " ") else { return nil }
        // From the original text: what someone searches for keeps its
        // capitals and accents.
        let words = query.split(whereSeparator: \.isWhitespace)
        let nameWords = name.split(separator: " ").count
        guard words.count > nameWords else { return nil }
        return words.dropFirst(nameWords).joined(separator: " ")
    }

    /// Everything that isn't unreserved, including the "+" and "&" that would
    /// otherwise change what a search means.
    static func escaped(_ value: String) -> String {
        var allowed = CharacterSet(charactersIn: "-._~")
        allowed.insert(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    /// The row for this one, given what was typed after its name.
    func item(argument: String? = nil) -> CommandBarItem {
        let destination = destination.trimmingCharacters(in: .whitespaces)
        let expanded = (destination as NSString).expandingTildeInPath
        let action: CommandBarAction
        var subtitle = destination
        switch kind {
        case .link where takesQuery:
            if let argument {
                action = .openURL(LaunchURL.normalized(
                    destination.replacingOccurrences(of: Self.queryToken, with: Self.escaped(argument))) ?? destination)
                subtitle = "Search for “\(argument)”"
            } else {
                action = .complete(name + " ")
                subtitle = "Type what to search for"
            }
        case .link:
            action = .openURL(LaunchURL.normalized(destination) ?? destination)
        case .place:
            action = .open(path: expanded.replacingOccurrences(of: Self.queryToken, with: argument ?? ""))
        case .script:
            action = .script(path: expanded, argument: argument ?? "")
            subtitle = argument.map { "Run with “\($0)”" } ?? "Run script"
        }
        return CommandBarItem(
            id: "saved.\(id.uuidString)", source: .saved, title: name, subtitle: subtitle,
            icon: .symbol(kind.symbol), action: action
        )
    }
}

/// Web addresses as people type them.
enum LaunchURL {
    /// "example.com/page" becomes https; explicit schemes (mailto:, app
    /// links) stay as typed; nil for what can't be opened.
    static func normalized(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(" ") else { return nil }
        if hasScheme(trimmed) {
            guard let url = URL(string: trimmed) else { return nil }
            if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
                return url.host?.isEmpty == false ? trimmed : nil
            }
            return trimmed
        }
        let candidate = "https://" + trimmed
        guard let url = URL(string: candidate), url.host?.isEmpty == false else { return nil }
        return candidate
    }

    /// "example.com:8080" is a host and port, "tel:5551234" a scheme: digits
    /// after the colon only mean a port when what's before looks like a host.
    private static func hasScheme(_ value: String) -> Bool {
        if value.contains("://") { return true }
        guard value.first?.isLetter == true, let colon = value.firstIndex(of: ":"),
              value[..<colon].allSatisfy({ $0.isLetter || $0.isNumber || "+-.".contains($0) })
        else { return false }
        let after = value.index(after: colon)
        guard after < value.endIndex else { return false }
        guard value[after].isNumber else { return true }
        let prefix = value[..<colon]
        return !prefix.contains(".") && prefix.lowercased() != "localhost"
    }

    /// A web address typed on its own, or nil when the text should stay a
    /// search. The system detector keeps file names, numbers and email
    /// addresses out.
    static func typed(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Every address has a dot or a scheme; skip the detector otherwise.
        guard trimmed.contains(".") || trimmed.contains("://"), !trimmed.contains(" "),
              let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        else { return nil }
        let whole = NSRange(location: 0, length: trimmed.utf16.count)
        guard let match = detector.firstMatch(in: trimmed, range: whole), match.range == whole,
              let scheme = match.url?.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let address = normalized(trimmed), let url = URL(string: address), url.host?.isEmpty == false
        else { return nil }
        return url
    }
}
