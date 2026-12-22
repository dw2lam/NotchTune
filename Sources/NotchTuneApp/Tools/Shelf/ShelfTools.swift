/// The Shelf tab's features and the clipboard helpers behind it.
enum ShelfTools {
    @MainActor
    static func modules(_ context: ToolContext) -> [any ToolModule] {
        modules(context, services: ShelfServices(permissions: context.permissions))
    }

    @MainActor
    static func modules(_ context: ToolContext, services: ShelfServices) -> [any ToolModule] {
        let shelf = FileShelfModule(context: context, services: services)
        let downloads = DownloadsModule(context: context)
        downloads.addToShelf = { [weak shelf] in shelf?.add(urls: [$0]) }
        return [
            NotesModule(context: context, services: services),
            ClipboardHistoryModule(context: context, services: services),
            shelf,
            downloads,
            SnippetsModule(context: context, services: services),
            ClipboardAutoClearModule(context: context, services: services),
            PlainPasteModule(context: context, services: services),
            CleanLinksModule(context: context, services: services),
            FinderShortcutsModule(context: context, services: services),
        ]
    }
}
