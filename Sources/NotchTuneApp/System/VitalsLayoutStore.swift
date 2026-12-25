import Foundation
import Observation

/// The saved Vitals layout (`VitalsLayout`), as one versioned JSON value in
/// UserDefaults. `AppModel` owns the app's store (`AppModel.vitalsLayout`);
/// the notch's arrange mode and Settings both edit through `update`.
@MainActor
@Observable
final class VitalsLayoutStore {
    static let defaultsKey = "vitals.layout"

    private(set) var layout: VitalsLayout

    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let key: String

    /// `defaults` nil keeps the layout in memory only (previews, renders).
    init(defaults: UserDefaults?, key: String = VitalsLayoutStore.defaultsKey) {
        self.defaults = defaults
        self.key = key
        layout = defaults.flatMap { Self.load(from: $0, key: key) } ?? .default
    }

    /// In memory, starting from `layout`.
    convenience init(layout: VitalsLayout) {
        self.init(defaults: nil)
        self.layout = layout
    }

    /// Applies `edit` and saves the result when it changed.
    func update(_ edit: (inout VitalsLayout) -> Void) {
        var next = layout
        edit(&next)
        guard next != layout else { return }
        layout = next
        save()
    }

    /// Back to the default order, everything shown, default options.
    func reset() {
        update { $0 = .default }
    }

    /// The same, but each widget keeps its Value / Percentage choice and the
    /// tab its look (their own cards in Settings).
    func resetKeepingFigures() {
        update { layout in
            let figures = layout.figureStyles
            layout = VitalsLayout(figureStyles: figures, look: layout.look)
        }
    }

    // MARK: Persistence

    /// Nil when nothing is saved or it can't be read at all (the default
    /// layout takes over rather than an empty tab).
    static func load(from defaults: UserDefaults, key: String = defaultsKey) -> VitalsLayout? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(VitalsLayout.self, from: data)
    }

    private func save() {
        guard let defaults, let data = try? JSONEncoder().encode(layout) else { return }
        defaults.set(data, forKey: key)
    }
}
