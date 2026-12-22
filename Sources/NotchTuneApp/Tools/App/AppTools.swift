import Foundation

enum AppTools {
    @MainActor
    static func modules(_ context: ToolContext) -> [any ToolModule] { modules(context, services: .live) }

    @MainActor
    static func modules(_ context: ToolContext, services: AppToolServices) -> [any ToolModule] {
        [
            AppUpdatesModule(context, services), CleanerModule(context, services), UninstallerModule(context, services),
            HomebrewModule(context, services), PortManagerModule(context, services), DiskImageInstallerModule(context, services),
            MessagingDownloadsModule(context, services),
        ]
    }
}
