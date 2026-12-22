import Foundation

enum EverydayTools {
    @MainActor
    static func modules(_ context: ToolContext) -> [any ToolModule] {
        [
            TimersModule(context),
            KeepAwakeModule(context),
            QuickTogglesModule(context),
            QuitAppsModule(context),
            CleaningModule(context),
        ]
    }
}
