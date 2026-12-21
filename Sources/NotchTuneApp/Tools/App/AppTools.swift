import Foundation

enum AppTools {
    @MainActor
    static func modules(_ context: ToolContext) -> [any ToolModule] { [] }
}
