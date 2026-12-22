import Foundation

/// The window features share one `WindowHub`: one Accessibility layer, at
/// most three event taps, one set of thumbnails.
enum WindowTools {
    @MainActor
    static func modules(_ context: ToolContext) -> [any ToolModule] {
        let hub = WindowHub()
        return [
            WindowLayoutModule(context: context, hub: hub),
            DockClicksModule(context: context, hub: hub),
            MaximizeModule(context: context, hub: hub),
            SpacesOrderModule(context: context),
            QuitOnCloseModule(context: context, hub: hub),
            QuitProtectionModule(context: context, hub: hub),
            FocusFollowsMouseModule(context: context, hub: hub),
        ]
    }
}
