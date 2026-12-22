import Foundation
import Observation

/// Something pinned to the quick panel.
struct QuickPanelPin: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    /// The user's name for it; empty shows the target's own.
    var name = ""
    var target: LaunchTarget
}

/// What's pinned and the panel's options, under `tools.quickPanel.`.
@MainActor
@Observable
final class QuickPanelStore {
    static let maxPins = 48
    static let maxRecents = 6
    static let columnChoices = [4, 5, 6]

    private(set) var pins: [QuickPanelPin] = []
    private(set) var columns = 5
    private(set) var showsRecents = false
    /// Paths of the apps last brought forward, newest first. Only while
    /// `showsRecents` is on.
    private(set) var recents: [String] = []

    /// Files that weren't there at the last look; not saved.
    var missing: Set<String> = []

    /// Pins can be taken away and dropped in; not saved.
    var isEditing = false

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let prefix = ToolFeatureID.quickPanel.defaultsPrefix
    @ObservationIgnored private var isLoaded = false
    @ObservationIgnored var onRecentsChange: (() -> Void)?

    init(defaults: UserDefaults) { self.defaults = defaults }

    private struct Failable: Decodable {
        let pin: QuickPanelPin?
        init(from decoder: Decoder) { pin = try? QuickPanelPin(from: decoder) }
    }

    func load() {
        guard !isLoaded else { return }
        isLoaded = true
        let saved = defaults.data(forKey: prefix + "pins")
            .flatMap { try? JSONDecoder().decode([Failable].self, from: $0) } ?? []
        var ids = Set<UUID>()
        pins = Array(saved.compactMap(\.pin).filter { Self.accepts($0.target) && ids.insert($0.id).inserted }.prefix(Self.maxPins))
        let savedColumns = defaults.integer(forKey: prefix + "columns")
        columns = Self.columnChoices.contains(savedColumns) ? savedColumns : 5
        showsRecents = defaults.object(forKey: prefix + "showsRecents") as? Bool ?? false
        recents = showsRecents ? Array((defaults.stringArray(forKey: prefix + "recents") ?? []).prefix(Self.maxRecents)) : []
    }

    /// The panel holds things to open. Keys, media and rings are a ring's.
    static func accepts(_ target: LaunchTarget) -> Bool {
        [.app, .file, .url, .tile].contains(target.kind) && target.isValid
    }

    private func save() { defaults.set(try? JSONEncoder().encode(pins), forKey: prefix + "pins") }

    /// Pins what isn't pinned yet; returns how many were added.
    @discardableResult
    func add(_ targets: [LaunchTarget], before id: UUID? = nil) -> Int {
        var fresh: [QuickPanelPin] = []
        for target in targets where Self.accepts(target) {
            guard pins.count + fresh.count < Self.maxPins, !pins.contains(where: { $0.target == target }),
                  !fresh.contains(where: { $0.target == target }) else { continue }
            fresh.append(QuickPanelPin(target: target))
        }
        guard !fresh.isEmpty else { return 0 }
        let at = id.flatMap { id in pins.firstIndex { $0.id == id } } ?? pins.count
        pins.insert(contentsOf: fresh, at: at)
        save()
        return fresh.count
    }

    func remove(_ id: UUID) {
        pins.removeAll { $0.id == id }
        save()
    }

    func rename(_ id: UUID, to name: String) {
        guard let at = pins.firstIndex(where: { $0.id == id }) else { return }
        pins[at].name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        save()
    }

    /// Moves a pin into another's place, the rest making room.
    func move(_ id: UUID, to target: UUID) {
        guard id != target, let from = pins.firstIndex(where: { $0.id == id }),
              let to = pins.firstIndex(where: { $0.id == target }) else { return }
        pins.insert(pins.remove(at: from), at: to)
        save()
    }

    /// The same by keyboard and VoiceOver.
    func move(_ id: UUID, by step: Int) {
        guard let from = pins.firstIndex(where: { $0.id == id }), pins.indices.contains(from + step) else { return }
        pins.swapAt(from, from + step)
        save()
    }

    func setColumns(_ value: Int) {
        guard Self.columnChoices.contains(value) else { return }
        columns = value
        defaults.set(value, forKey: prefix + "columns")
    }

    func setShowsRecents(_ on: Bool) {
        showsRecents = on
        defaults.set(on, forKey: prefix + "showsRecents")
        if !on {
            recents = []
            defaults.removeObject(forKey: prefix + "recents")
        }
        onRecentsChange?()
    }

    func noteApp(_ path: String) {
        guard showsRecents, path.hasSuffix(".app"), recents.first != path else { return }
        recents = Array(([path] + recents.filter { $0 != path }).prefix(Self.maxRecents))
    }

    /// Switching apps is frequent, so recents are written once, at the end.
    func saveRecents() {
        guard showsRecents else { return }
        defaults.set(recents, forKey: prefix + "recents")
    }

    /// Recent apps that aren't pinned already.
    var unpinnedRecents: [String] {
        let pinned = Set(pins.compactMap(\.target.path))
        return recents.filter { !pinned.contains($0) }
    }
}
