import Foundation

enum LaunchTools {
    @MainActor
    static func modules(_ context: ToolContext) -> [any ToolModule] {
        [CommandBarModule(context), RadialMenuModule(context), QuickPanelModule(context)]
    }
}
