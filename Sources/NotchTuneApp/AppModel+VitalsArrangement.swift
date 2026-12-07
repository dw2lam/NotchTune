import Foundation

/// Arrange mode for the Vitals tab's widgets (press and hold a widget).
/// Edits land in `vitalsLayout`, the same saved layout Settings edits.
extension AppModel {
    var isArrangingVitals: Bool {
        overlay.isArrangingVitals
    }

    /// Only from the open notch on the Vitals tab; closing the notch or
    /// leaving the tab ends it.
    func beginArrangingVitals() {
        guard notchStatus == .opened, islandActiveTab == .system, !overlay.isArrangingVitals else { return }
        overlay.isArrangingVitals = true
    }

    func endArrangingVitals() {
        overlay.isArrangingVitals = false
    }

    /// What the Vitals tab is handed to run its arrange mode.
    var vitalsArrangeControl: VitalsArrangeControl {
        VitalsArrangeControl(
            isArranging: isArrangingVitals,
            usesGlass: glassSettings.usesGlassControls
        ) { [weak self] arranging in
            if arranging {
                self?.beginArrangingVitals()
            } else {
                self?.endArrangingVitals()
            }
        }
    }
}
