import Foundation
import Observation

/// Where "Search the web" goes.
enum CommandBarSearchEngine: String, CaseIterable, Sendable {
    case google, duckDuckGo, bing, brave, ecosia, kagi, startpage

    var title: String {
        switch self {
        case .google: "Google"
        case .duckDuckGo: "DuckDuckGo"
        case .bing: "Bing"
        case .brave: "Brave"
        case .ecosia: "Ecosia"
        case .kagi: "Kagi"
        case .startpage: "Startpage"
        }
    }

    func url(for query: String) -> String {
        let query = CommandBarSaved.escaped(query)
        return switch self {
        case .google: "https://www.google.com/search?q=\(query)"
        case .duckDuckGo: "https://duckduckgo.com/?q=\(query)"
        case .bing: "https://www.bing.com/search?q=\(query)"
        case .brave: "https://search.brave.com/search?q=\(query)"
        case .ecosia: "https://www.ecosia.org/search?q=\(query)"
        case .kagi: "https://kagi.com/search?q=\(query)"
        case .startpage: "https://www.startpage.com/do/search?q=\(query)"
        }
    }
}

/// The command bar's options and what it has learned, under
/// `tools.commandBar.`. Nothing is read before `load()`.
@MainActor
@Observable
final class CommandBarOptions {
    static let limits = [6, 8, 12, 20]
    static let maxSaved = 60

    private(set) var disabled: Set<CommandBarSource> = []
    private(set) var limit = 8
    private(set) var suggests = true
    private(set) var engine = CommandBarSearchEngine.google
    private(set) var typesEmoji = true
    private(set) var skinTone = CommandBarEmoji.SkinTone.none
    private(set) var folders = ["~"]
    private(set) var ignored: [String] = []
    private(set) var saved: [CommandBarSaved] = []
    /// Row id to the name the user gave it.
    private(set) var aliases: [String: String] = [:]
    private(set) var usage: [String: CommandBarUse] = [:]
    /// Counts the indexes built, so Settings lists the apps once they're
    /// found. Not saved.
    var indexes = 0

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let prefix = ToolFeatureID.commandBar.defaultsPrefix
    @ObservationIgnored private var isLoaded = false
    /// After a change that alters the index (aliases, shortcuts, sources).
    @ObservationIgnored var onIndexChange: (() -> Void)?

    init(defaults: UserDefaults) { self.defaults = defaults }

    func load() {
        guard !isLoaded else { return }
        isLoaded = true
        disabled = Set((defaults.stringArray(forKey: prefix + "disabledSources") ?? []).compactMap(CommandBarSource.init))
        let savedLimit = defaults.integer(forKey: prefix + "limit")
        limit = Self.limits.contains(savedLimit) ? savedLimit : 8
        suggests = defaults.object(forKey: prefix + "suggests") as? Bool ?? true
        engine = defaults.string(forKey: prefix + "engine").flatMap(CommandBarSearchEngine.init) ?? .google
        typesEmoji = defaults.object(forKey: prefix + "typesEmoji") as? Bool ?? true
        skinTone = defaults.string(forKey: prefix + "skinTone").flatMap(CommandBarEmoji.SkinTone.init) ?? .none
        folders = defaults.stringArray(forKey: prefix + "folders") ?? ["~"]
        ignored = defaults.stringArray(forKey: prefix + "ignored") ?? []
        saved = decode([CommandBarSaved].self, "saved") ?? []
        aliases = defaults.dictionary(forKey: prefix + "aliases") as? [String: String] ?? [:]
        usage = CommandBarUsage.decode(defaults.data(forKey: prefix + "usage"))
    }

    private func decode<Value: Decodable>(_ type: Value.Type, _ key: String) -> Value? {
        defaults.data(forKey: prefix + key).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    func isOn(_ source: CommandBarSource) -> Bool { !disabled.contains(source) }

    func set(_ source: CommandBarSource, on: Bool) {
        if on { disabled.remove(source) } else { disabled.insert(source) }
        defaults.set(disabled.map(\.rawValue).sorted(), forKey: prefix + "disabledSources")
        onIndexChange?()
    }

    func setLimit(_ value: Int) {
        guard Self.limits.contains(value) else { return }
        limit = value
        defaults.set(value, forKey: prefix + "limit")
    }

    func setSuggests(_ on: Bool) { suggests = on; defaults.set(on, forKey: prefix + "suggests") }
    func setEngine(_ value: CommandBarSearchEngine) { engine = value; defaults.set(value.rawValue, forKey: prefix + "engine") }
    func setTypesEmoji(_ on: Bool) { typesEmoji = on; defaults.set(on, forKey: prefix + "typesEmoji") }
    func setSkinTone(_ value: CommandBarEmoji.SkinTone) { skinTone = value; defaults.set(value.rawValue, forKey: prefix + "skinTone") }

    func setFolders(_ value: [String]) {
        var seen = Set<String>()
        folders = value.map { ($0 as NSString).abbreviatingWithTildeInPath }.filter { !$0.isEmpty && seen.insert($0).inserted }
        defaults.set(folders, forKey: prefix + "folders")
    }

    func setIgnored(_ text: String) {
        ignored = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        defaults.set(ignored, forKey: prefix + "ignored")
    }

    func setSaved(_ value: [CommandBarSaved]) {
        saved = Array(value.prefix(Self.maxSaved))
        defaults.set(try? JSONEncoder().encode(saved), forKey: prefix + "saved")
        onIndexChange?()
    }

    func setAlias(_ alias: String?, for id: String) {
        let alias = alias?.trimmingCharacters(in: .whitespaces) ?? ""
        aliases[id] = alias.isEmpty ? nil : String(alias.prefix(40))
        defaults.set(aliases, forKey: prefix + "aliases")
        onIndexChange?()
    }

    func recordUse(of id: String, now: Double) {
        usage = CommandBarUsage.recording(usage, id: id, now: now)
        defaults.set(try? JSONEncoder().encode(usage), forKey: prefix + "usage")
    }

    func forgetUse() {
        usage = [:]
        defaults.removeObject(forKey: prefix + "usage")
    }
}
