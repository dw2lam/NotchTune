import Foundation

/// Every module, one list per folder under `Tools/`.
enum ToolRegistry {
    @MainActor
    static func modules(_ context: ToolContext) -> [any ToolModule] {
        AgentUsageTools.modules(context)
            + EverydayTools.modules(context)
            + SystemTools.modules(context)
            + ShelfTools.modules(context)
            + AudioTools.modules(context)
            + MusicTools.modules(context)
            + WindowTools.modules(context)
            + InputTools.modules(context)
            + CaptureTools.modules(context)
            + AppTools.modules(context)
            + LaunchTools.modules(context)
    }
}
