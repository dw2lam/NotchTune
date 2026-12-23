import Foundation

/// The window features share one `WindowHub`: one Accessibility layer, at
/// most three event taps, one set of thumbnails.
enum WindowTools {
    @MainActor
    static func modules(_ context: ToolContext) -> [any ToolModule] {
        let hub = WindowHub(system: .live(context.permissions))
        hub.activator.onStranded = { [weak context] in
            context?.notice("That window is on another desktop. Turn on “Move left a space” and “Move right a space” in macOS to go there.")
        }
        return [
            WindowLayoutModule(context: context, hub: hub),
            AppSwitcherModule(context: context, hub: hub),
            DockPreviewModule(context: context, hub: hub),
            DockClicksModule(context: context, hub: hub),
            MaximizeModule(context: context, hub: hub),
            SpacesOrderModule(context: context),
            QuitOnCloseModule(context: context, hub: hub),
            QuitProtectionModule(context: context, hub: hub),
            FocusFollowsMouseModule(context: context, hub: hub),
        ]
    }
}
