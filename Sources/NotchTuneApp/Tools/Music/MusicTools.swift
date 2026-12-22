import Foundation

enum MusicTools {
    @MainActor
    static func modules(_ context: ToolContext) -> [any ToolModule] {
        let player = LiveMusicToolsPlayer { [weak context] in context?.model }
        return [
            LyricsModule(context: context, player: player),
            EqualizerModule(context: context, player: player),
        ]
    }
}
