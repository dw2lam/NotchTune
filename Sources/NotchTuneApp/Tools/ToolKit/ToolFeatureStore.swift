import Foundation
import Observation

/// Which features are on, and the order their cards are in. Saved as two
/// lists, turned on and turned off, so a feature added later (or a default
/// that changes) still gets its default.
@MainActor
@Observable
final class ToolFeatureStore {
    static let onKey = "tools.enabled"
    static let offKey = "tools.disabled"
    static let cardOrderKey = "tools.cardOrder"

    @ObservationIgnored let defaults: UserDefaults
    private(set) var enabled: Set<ToolFeatureID>
    /// The cards that were moved in the notch, in their new order. A feature
    /// that isn't here comes after them, in catalog order.
    private(set) var cardOrder: [ToolFeatureID]
    /// After a feature is turned on or off (the host starts or stops it).
    @ObservationIgnored var onChange: ((ToolFeatureID, Bool) -> Void)?

    init(defaults: UserDefaults) {
        self.defaults = defaults
        enabled = Self.resolve(
            on: defaults.stringArray(forKey: Self.onKey) ?? [],
            off: defaults.stringArray(forKey: Self.offKey) ?? []
        )
        cardOrder = (defaults.stringArray(forKey: Self.cardOrderKey) ?? []).compactMap(ToolFeatureID.init(rawValue:))
    }

    nonisolated static func resolve(on: [String], off: [String]) -> Set<ToolFeatureID> {
        Set(ToolFeatureID.allCases.filter { id in
            if off.contains(id.rawValue) { return false }
            return id.info.defaultOn || on.contains(id.rawValue)
        })
    }

    func isEnabled(_ id: ToolFeatureID) -> Bool { enabled.contains(id) }

    func setEnabled(_ id: ToolFeatureID, _ on: Bool) {
        guard enabled.contains(id) != on else { return }
        if on { enabled.insert(id) } else { enabled.remove(id) }
        // Names a newer version saved stay in the lists.
        var onList = (defaults.stringArray(forKey: Self.onKey) ?? []).filter { $0 != id.rawValue }
        var offList = (defaults.stringArray(forKey: Self.offKey) ?? []).filter { $0 != id.rawValue }
        if on { onList.append(id.rawValue) } else { offList.append(id.rawValue) }
        defaults.set(onList, forKey: Self.onKey)
        defaults.set(offList, forKey: Self.offKey)
        onChange?(id, on)
    }

    /// Puts one tab's cards in this order; the other tabs' keep theirs.
    func setCardOrder(_ order: [ToolFeatureID]) {
        guard let home = order.first?.home else { return }
        let new = cardOrder.filter { $0.home != home } + order
        guard new != cardOrder else { return }
        cardOrder = new
        defaults.set(new.map(\.rawValue), forKey: Self.cardOrderKey)
    }

    /// Puts a card where another one is, among all of its tab's, those of
    /// features that are off included.
    func moveCard(_ id: ToolFeatureID, toPlaceOf target: ToolFeatureID) {
        var order = arranged(ToolFeatureID.allCases.filter { $0.home == id.home })
        guard id != target, let from = order.firstIndex(of: id), let to = order.firstIndex(of: target) else { return }
        order.remove(at: from)
        order.insert(id, at: to)
        setCardOrder(order)
    }

    /// `ids` (in catalog order) as their cards were arranged.
    func arranged(_ ids: [ToolFeatureID]) -> [ToolFeatureID] {
        cardOrder.filter(ids.contains) + ids.filter { !cardOrder.contains($0) }
    }

    /// The permissions the features that are on need, in display order.
    var neededPermissions: [PermissionKind] {
        PermissionKind.allCases.filter { !users(of: $0).isEmpty }
    }

    /// The features that are on and use `permission`.
    func users(of permission: PermissionKind) -> [ToolFeatureID] {
        ToolFeatureID.allCases.filter {
            enabled.contains($0) && ($0.permissions.contains(permission) || $0.optionalPermissions[permission] != nil)
        }
    }
}
