import Foundation

enum AgentUsageTools {
    @MainActor
    static func modules(_ context: ToolContext) -> [any ToolModule] { [] }
}
