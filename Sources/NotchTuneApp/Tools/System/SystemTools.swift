import Foundation

enum SystemTools {
    /// `extraBrightness` is left out: macOS takes the extra headroom back
    /// about a second after HDR content stops being presented, so it would
    /// need an overlay that redraws several times a second for as long as
    /// it's on.
    @MainActor
    static func modules(_ context: ToolContext) -> [any ToolModule] {
        [
            DisplaysModule(context), BluetoothSleepModule(context), SystemAlertsModule(context),
            MenuBarReadoutsModule(context), NotificationFeedModule(context),
        ]
    }
}
