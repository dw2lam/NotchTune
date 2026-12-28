// Ported from Vorssaint (Sources/Vorssaint/Services/CommandBar/CommandBarFileSearch.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import CoreServices
import Foundation
import UniformTypeIdentifiers

struct FoundFile: Equatable, Sendable {
    let path: String
    let type: String
}

/// Finds files by name through the index macOS already keeps. Nothing is
/// indexed or watched here; a query runs only while the bar is open.
///
/// `MDQuery` rather than `NSMetadataQuery` for one reason: it can be told to
/// stop at a thousand names. A broad word has hundreds of thousands of
/// answers on a full disk, and the newer class can't say no to them.
///
/// The files themselves are never read, not even their attributes: names and
/// types come from the index, so no folder access prompt can appear.
final class CommandBarFileSearch: @unchecked Sendable {
    private let queue = DispatchQueue(label: "app.notchtune.commandbar.files", qos: .userInitiated)
    private let lock = NSLock()
    private var generation = 0
    private var active: MDQuery?

    /// The files matching `query`. A newer search, or `cancel()`, stops an
    /// older one, which then answers nothing.
    func search(_ query: String, folders: [String], ignored: [String]) async -> [FoundFile] {
        guard let expression = CommandBarFileSearchSupport.expression(for: query), !folders.isEmpty else { return [] }
        let run = cancel()
        return await withCheckedContinuation { continuation in
            queue.async { [self] in
                continuation.resume(returning: execute(expression, folders: folders, ignored: ignored, run: run))
            }
        }
    }

    @discardableResult
    func cancel() -> Int {
        lock.withLock {
            generation += 1
            if let active { MDQueryStop(active) }
            active = nil
            return generation
        }
    }

    private func execute(_ expression: String, folders: [String], ignored: [String], run: Int) -> [FoundFile] {
        let home = NSHomeDirectory()
        let scopes = CommandBarFileSearchSupport.resolvedScopes(
            folders, homeDirectory: home,
            homeChildren: folders.contains("~") || folders.contains(home)
                ? ((try? FileManager.default.contentsOfDirectory(atPath: home)) ?? []).sorted() : [],
            isSearchableDirectory: Self.isFolder
        )
        guard !scopes.isEmpty, let query = MDQueryCreate(kCFAllocatorDefault, expression as CFString, nil, nil),
              lock.withLock({ () -> Bool in
                  guard generation == run else { return false }
                  active = query
                  return true
              })
        else { return [] }
        defer { lock.withLock { if generation == run { active = nil } } }
        MDQuerySetMaxCount(query, CommandBarFileSearchSupport.candidateLimit)
        MDQuerySetSearchScope(query, scopes as CFArray, 0)
        guard MDQueryExecute(query, CFOptionFlags(kMDQuerySynchronous.rawValue)) else { return [] }
        var types: [String: String] = [:]
        var paths: [String] = []
        for index in 0..<MDQueryGetResultCount(query) {
            guard let raw = MDQueryGetResultAtIndex(query, index) else { continue }
            let item = Unmanaged<MDItem>.fromOpaque(raw).takeUnretainedValue()
            guard let path = MDItemCopyAttribute(item, kMDItemPath) as? String else { continue }
            types[path] = MDItemCopyAttribute(item, kMDItemContentType) as? String ?? ""
            paths.append(path)
        }
        guard lock.withLock({ generation == run }) else { return [] }
        let ranked = paths.sorted {
            let a = ($0 as NSString).lastPathComponent, b = ($1 as NSString).lastPathComponent
            let order = a.localizedCaseInsensitiveCompare(b)
            return order == .orderedSame ? $0 < $1 : order == .orderedAscending
        }
        return CommandBarFileSearchSupport.offerable(
            paths: ranked, patterns: CommandBarFileSearchSupport.shippedIgnores + ignored, isPackage: Self.isPackage
        ).map { FoundFile(path: $0, type: types[$0] ?? "") }
    }

    private static func isFolder(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
            && !isPackage(path)
    }

    /// By extension, so a file in a protected folder is never touched.
    static func isPackage(_ path: String) -> Bool {
        let ext = (path as NSString).pathExtension
        guard !ext.isEmpty else { return false }
        // Launch Services can return dynamic types even for standard bundles
        // when its registry is unavailable. Never descend into their helpers.
        switch ext.lowercased() {
        case "app", "bundle", "framework", "plugin", "appex", "xpc": return true
        default: break
        }
        return UTType(filenameExtension: ext, conformingTo: .package).map { !$0.isDynamic } ?? false
    }

    static func item(_ file: FoundFile, home: String = NSHomeDirectory()) -> CommandBarItem {
        let isFolder = file.type == UTType.folder.identifier
        return CommandBarItem(
            id: "file.\(file.path)", source: .files, title: (file.path as NSString).lastPathComponent,
            subtitle: CommandBarFileSearchSupport.abbreviating((file.path as NSString).deletingLastPathComponent, homeDirectory: home),
            icon: .fileType(file.type, isFolder: isFolder), action: .open(path: file.path)
        )
    }
}
