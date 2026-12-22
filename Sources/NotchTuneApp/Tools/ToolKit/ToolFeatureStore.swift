import Foundation
import Observation

/// Which features are on. Saved as two lists, turned on and turned off, so a
/// feature added later (or a default that changes) still gets its default.
@MainActor
@Observable
final class ToolFeatureStore {
    static let onKey = "tools.enabled"
    static let offKey = "tools.disabled"

    @ObservationIgnored let defaults: UserDefaults
    private(set) var enabled: Set<ToolFeatureID>
    /// After a feature is turned on or off (the host starts or stops it).
    @ObservationIgnored var onChange: ((ToolFeatureID, Bool) -> Void)?

    init(defaults: UserDefaults) {
        self.defaults = defaults
        enabled = Self.resolve(
            on: defaults.stringArray(forKey: Self.onKey) ?? [],
            off: defaults.stringArray(forKey: Self.offKey) ?? []
        )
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
