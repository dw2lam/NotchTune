import Foundation

enum MusicTools {
    /// Whether the closed notch's music pill draws what these features offer
    /// (`LyricsModule.closedLine`, `EqualizerModule.closedBars`). An ambient
    /// `ToolClosedActivity` never shows while music plays, because the music
    /// pill takes its place. Until the pill reads them, the two options for
    /// the closed notch stay out of Settings and cost nothing.
    static let closedNotchIsWired = false

    @MainActor
    static func modules(_ context: ToolContext) -> [any ToolModule] {
        let player = LiveMusicToolsPlayer { [weak context] in context?.model }
        return [
            LyricsModule(context: context, player: player),
            EqualizerModule(context: context, player: player),
        ]
    }
}
