import Foundation

enum CaptureTools {
    @MainActor
    static func modules(_ context: ToolContext) -> [any ToolModule] {
        [
            ScreenshotModule(context: context),
            RecordingModule(context: context),
            TextRecognitionModule(context: context),
            ColorPickerModule(context: context),
            MediaToolsModule(context: context),
        ]
    }
}
