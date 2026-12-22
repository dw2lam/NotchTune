import Foundation

/// Every module, one list per folder under `Tools/`.
enum ToolRegistry {
    @MainActor
    static func modules(_ context: ToolContext) -> [any ToolModule] {
        // The audio devices, for the Audio tab and the volume keys.
        let audio = AudioHub(hardware: LiveAudioHardware())
        return AgentUsageTools.modules(context)
            + EverydayTools.modules(context)
            + SystemTools.modules(context, audio: audio)
            + ShelfTools.modules(context)
            + AudioTools.modules(context, hub: audio)
            + MusicTools.modules(context)
            + WindowTools.modules(context)
            + InputTools.modules(context)
            + CaptureTools.modules(context)
            + AppTools.modules(context)
            + LaunchTools.modules(context)
    }
}
