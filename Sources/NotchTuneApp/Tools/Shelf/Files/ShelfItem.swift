// Ported from Vorssaint (Sources/Vorssaint/Services/Shelf/ShelfSupport.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import Foundation

/// Something parked on the shelf. Files stay where they are: the shelf only
/// remembers them, and follows one that's renamed or moved.
struct ShelfItem: Codable, Identifiable, Equatable, Sendable {
    enum Content: Codable, Equatable, Sendable {
        /// `path` is where it was last seen.
        case file(bookmark: Data?, path: String)
        case text(String)
        case link(String)
    }

    var id = UUID()
    var content: Content
    var addedAt: Date
    var isPinned = false
    /// Dropped together: drawn, dragged and removed as one stack.
    var stack: UUID?

    var path: String? { if case let .file(_, path) = content { path } else { nil } }
    var isFile: Bool { path != nil }

    var title: String {
        switch content {
        case let .file(_, path): (path as NSString).lastPathComponent
        case let .text(text): ShelfText.firstLine(text, limit: 60)
        case let .link(link):
            URL(string: link)?.host().map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } ?? link
        }
    }

    func isSame(as other: ShelfItem) -> Bool {
        switch (content, other.content) {
        case let (.file(_, a), .file(_, b)): a == b
        case let (.text(a), .text(b)): a == b
        case let (.link(a), .link(b)): a == b
        default: false
        }
    }
}

/// One tile: an item, or several dropped together.
struct ShelfStack: Identifiable, Equatable {
    let id: UUID
    var items: [ShelfItem]

    var isPinned: Bool { items.allSatisfy(\.isPinned) }
    var title: String {
        items.count == 1 ? items[0].title
            : "\(items.count) \(items.allSatisfy(\.isFile) ? "files" : "items")"
    }
}

enum ShelfList {
    static let maxItems = 200
    static let maxTextLength = 200_000

    /// Puts new items first. One that's there already moves up, keeping its
    /// pin. The oldest unpinned ones make way past the limit.
    static func adding(_ new: [ShelfItem], to items: [ShelfItem]) -> [ShelfItem] {
        var added: [ShelfItem] = []
        for var item in new where !added.contains(where: { $0.isSame(as: item) }) {
            if let known = items.first(where: { $0.isSame(as: item) }) {
                item.id = known.id
                item.isPinned = known.isPinned
            }
            added.append(item)
        }
        var result = added + items.filter { old in !added.contains { $0.isSame(as: old) } }
        var excess = result.count - maxItems
        for index in result.indices.reversed() where excess > 0 && !result[index].isPinned {
            result.remove(at: index)
            excess -= 1
        }
        return result
    }

    /// Pinned tiles first, otherwise newest first.
    static func stacks(_ items: [ShelfItem]) -> [ShelfStack] {
        var order: [UUID] = []
        var groups: [UUID: [ShelfItem]] = [:]
        for item in items {
            let key = item.stack ?? item.id
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(item)
        }
        let stacks = order.map { ShelfStack(id: $0, items: groups[$0]!) }
        return stacks.filter(\.isPinned) + stacks.filter { !$0.isPinned }
    }

    static func expired(_ items: [ShelfItem], days: Int, now: Date) -> [ShelfItem] {
        guard days > 0 else { return [] }
        let oldest = now.addingTimeInterval(-Double(days) * 86400)
        return items.filter { !$0.isPinned && $0.addedAt < oldest }
    }

    // MARK: From a pasteboard

    static let droppedTypes: [NSPasteboard.PasteboardType] = [.fileURL, .URL, .string]
        + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }

    /// What a drop or a copy holds: files, or else links, or else text.
    static func contents(of board: NSPasteboard) -> [ShelfItem.Content] {
        let files = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !files.isEmpty { return files.prefix(maxItems).map(file) }
        guard !PasteboardMark.isSecret(board.allTypeNames) else { return [] }
        let links = (board.readObjects(forClasses: [NSURL.self]) as? [URL] ?? [])
            .map(\.absoluteString).filter { ClipboardText.link($0) != nil }
        if !links.isEmpty { return links.prefix(maxItems).map { .link($0) } }
        guard let text = board.string(forType: .string),
              text.contains(where: { !$0.isWhitespace && !$0.isNewline })
        else { return [] }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if ClipboardText.link(trimmed) != nil { return [.link(trimmed)] }
        return [.text(String(text.prefix(maxTextLength)))]
    }

    static func file(_ url: URL) -> ShelfItem.Content {
        let url = url.standardizedFileURL
        return .file(bookmark: try? url.bookmarkData(options: .minimalBookmark), path: url.path)
    }

    /// Where a file is now, following a rename or a move. Never mounts a
    /// disk or asks for anything.
    static func locate(_ content: ShelfItem.Content) -> (content: ShelfItem.Content, exists: Bool) {
        guard case let .file(bookmark, path) = content else { return (content, true) }
        if let bookmark {
            var isStale = false
            if let url = try? URL(
                resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                relativeTo: nil, bookmarkDataIsStale: &isStale
            ), FileManager.default.fileExists(atPath: url.path) {
                // `.Trashes` is the one on other disks.
                let trash = url.pathComponents.contains { $0 == ".Trash" || $0 == ".Trashes" }
                return (isStale || url.path != path ? file(url) : content, !trash)
            }
        }
        guard FileManager.default.fileExists(atPath: path) else { return (content, false) }
        // What came from Myspace has none yet, so it couldn't be followed.
        return (bookmark == nil ? file(URL(fileURLWithPath: path)) : content, true)
    }
}
