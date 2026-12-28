// Ported from Vorssaint (Sources/Vorssaint/Services/Clipboard/ClipboardHistorySupport.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// One thing the user copied.
struct ClipboardEntry: Codable, Identifiable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable, CaseIterable {
        case text, link, color, image, files
    }

    struct Picture: Codable, Equatable, Sendable {
        /// SHA-256 of the PNG; names its file too.
        var hash: String
        var width: Int
        var height: Int
    }

    var id = UUID()
    var kind: Kind
    /// Text, link and colour.
    var text: String?
    /// Files, by path. Never copied, so a moved file is simply gone.
    var paths: [String] = []
    var picture: Picture?
    var byteCount: Int
    var copiedAt: Date
    var pinnedAt: Date?
    /// The app it came from.
    var source: String?
    /// There's formatting to paste along with the text.
    var hasFormats = false

    var isPinned: Bool { pinnedAt != nil }
    var formatsFile: String { "formats-\(id.uuidString)" }
    var pictureFile: String? { picture.map { "image-\($0.hash).png" } }
    var files: [String] { (hasFormats ? [formatsFile] : []) + (pictureFile.map { [$0] } ?? []) }

    /// Copying the same thing again moves it up instead of repeating it.
    func isSameContent(as other: ClipboardEntry) -> Bool {
        guard kind == other.kind else { return false }
        switch kind {
        case .text, .link, .color: return text == other.text
        case .image: return picture?.hash == other.picture?.hash
        case .files: return paths == other.paths
        }
    }

    var title: String {
        switch kind {
        case .text, .color: ShelfText.firstLine(text ?? "")
        case .link: ShelfText.link(text ?? "")
        case .image: "Image"
        case .files:
            paths.count == 1 ? (paths[0] as NSString).lastPathComponent
                : "\((paths.first.map { ($0 as NSString).lastPathComponent }) ?? "") and \(paths.count - 1) more"
        }
    }
}

/// What was read off the clipboard for one copy.
struct ClipboardCopy: Sendable {
    var entry: ClipboardEntry
    var png: Data?
    var formats: [String: Data] = [:]
}

enum ClipboardReader {
    struct Limits: Sendable {
        var maxBytes = 10 * 1024 * 1024
        var includesImagesAndFiles = true
        var skipsSecrets = false
    }

    static let maxFormatBytes = 512 * 1024
    static let maxTextBytes = 1024 * 1024
    static let maxFiles = 200

    /// Reads a copy, or nil when there's nothing to keep: a secret (never
    /// read), nothing usable, or too big. Runs on the pasteboard's queue.
    static func read(_ board: NSPasteboard, limits: Limits, source: String?, now: Date) -> ClipboardCopy? {
        let types = board.allTypeNames
        guard !types.isEmpty, !PasteboardMark.isPrivate(types) else { return nil }
        // Fetching a photo from an iPhone just to remember it takes a while
        // and shows on screen.
        if types.contains(PasteboardMark.remote), hasPicture(types) { return nil }

        let files = (board.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] ?? []).map(\.path)
        if !files.isEmpty {
            guard limits.includesImagesAndFiles, files.count <= maxFiles else { return nil }
            return ClipboardCopy(entry: ClipboardEntry(
                kind: .files, paths: files, byteCount: files.reduce(0) { $0 + $1.utf8.count }, copiedAt: now, source: source
            ))
        }

        if hasPicture(types), !prefersText(types, text: board.string(forType: .string)) {
            guard limits.includesImagesAndFiles, let image = picture(board, types: types, maxBytes: limits.maxBytes)
            else { return nil }
            return ClipboardCopy(
                entry: ClipboardEntry(
                    kind: .image, picture: image.info, byteCount: image.png.count, copiedAt: now, source: source
                ),
                png: image.png
            )
        }

        guard let text = board.string(forType: .string) ?? board.string(forType: .URL) else { return nil }
        let size = text.utf8.count
        guard size <= min(limits.maxBytes, maxTextBytes), text.contains(where: { !$0.isWhitespace && !$0.isNewline }) else { return nil }
        if limits.skipsSecrets, ClipboardText.looksSecret(text) { return nil }
        let kind = ClipboardText.kind(of: text)
        var formats: [String: Data] = [:]
        if kind == .text {
            for type in [NSPasteboard.PasteboardType.rtf, .html] where types.contains(type.rawValue) {
                formats[type.rawValue] = board.data(forType: type)
            }
            if formats.values.reduce(0, { $0 + $1.count }) > maxFormatBytes { formats = [:] }
        }
        return ClipboardCopy(
            entry: ClipboardEntry(
                kind: kind,
                text: kind == .text ? text : text.trimmingCharacters(in: .whitespacesAndNewlines),
                byteCount: size, copiedAt: now, source: source, hasFormats: !formats.isEmpty
            ),
            formats: formats
        )
    }

    private static func hasPicture(_ types: [String]) -> Bool {
        types.contains { UTType($0)?.conforms(to: .image) == true }
    }

    /// Spreadsheets and word processors add a picture of the text they
    /// copy; a browser adds a link's text to the picture it copies.
    static func prefersText(_ types: [String], text: String?) -> Bool {
        guard let text, text.contains(where: { !$0.isWhitespace && !$0.isNewline }) else { return false }
        let hasRichText = types.contains(NSPasteboard.PasteboardType.rtf.rawValue)
            || types.contains(NSPasteboard.PasteboardType.tabularText.rawValue)
            || types.contains(NSPasteboard.PasteboardType.rtfd.rawValue)
        return hasRichText && ClipboardText.kind(of: text) != .link
    }

    /// A picture copied from a web page or an editor, not text that comes
    /// with one.
    static func hasPictureOnly(_ types: [String], text: String?) -> Bool {
        hasPicture(types) && !prefersText(types, text: text)
    }

    private static func picture(
        _ board: NSPasteboard, types: [String], maxBytes: Int
    ) -> (png: Data, info: ClipboardEntry.Picture)? {
        let names = types.filter { UTType($0)?.conforms(to: .image) == true }
        // Already compressed first; a screenshot's TIFF is many times bigger.
        let order = [UTType.png.identifier, UTType.jpeg.identifier, UTType.heic.identifier]
        let sorted = order.filter(names.contains) + names.filter { !order.contains($0) }
        for name in sorted {
            guard let data = board.data(forType: .init(name)), data.count <= max(maxBytes * 8, 64 * 1024 * 1024),
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
            else { continue }
            let png = name == UTType.png.identifier ? data : encodePNG(image)
            guard let png, png.count <= maxBytes else { return nil }
            let hash = SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined()
            return (png, .init(hash: hash, width: image.width, height: image.height))
        }
        return nil
    }

    static func encodePNG(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}

enum ClipboardText {
    static func kind(of text: String) -> ClipboardEntry.Kind {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.utf16.count <= 4096 else { return .text }
        if color(trimmed) != nil { return .color }
        if link(trimmed) != nil { return .link }
        return .text
    }

    /// One web or mail link and nothing else.
    static func link(_ text: String) -> URL? {
        guard !text.contains(where: \.isWhitespace), let url = URL(string: text), let scheme = url.scheme?.lowercased()
        else { return nil }
        switch scheme {
        case "http", "https": return url.host()?.isEmpty == false ? url : nil
        case "mailto": return text.contains("@") ? url : nil
        default: return nil
        }
    }

    /// "#0af", "#00aaff", "#00aaff80", "rgb(0, 170, 255)"
    static func color(_ text: String) -> NSColor? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if text.hasPrefix("#") {
            var digits = String(text.dropFirst())
            guard digits.allSatisfy(\.isHexDigit) else { return nil }
            if digits.count == 3 || digits.count == 4 { digits = digits.map { "\($0)\($0)" }.joined() }
            guard digits.count == 6 || digits.count == 8, let value = UInt64(digits, radix: 16) else { return nil }
            let rgba = digits.count == 6 ? value << 8 | 0xFF : value
            func part(_ shift: UInt64) -> CGFloat { CGFloat((rgba >> shift) & 0xFF) / 255 }
            return NSColor(srgbRed: part(24), green: part(16), blue: part(8), alpha: part(0))
        }
        guard text.hasPrefix("rgb"), let open = text.firstIndex(of: "("), text.hasSuffix(")"), text.count <= 40,
              ["rgb", "rgba"].contains(text[..<open].trimmingCharacters(in: .whitespaces))
        else { return nil }
        let parts = text[text.index(after: open)...].dropLast()
            .split(whereSeparator: { ", /".contains($0) }).map(String.init)
        guard parts.count == 3 || parts.count == 4 else { return nil }
        let channels = parts.prefix(3).compactMap(Double.init)
        guard channels.count == 3, channels.allSatisfy({ (0...255).contains($0) }) else { return nil }
        var alpha = 1.0
        if parts.count == 4 {
            let isPercent = parts[3].hasSuffix("%")
            guard let value = Double(isPercent ? String(parts[3].dropLast()) : parts[3]) else { return nil }
            alpha = isPercent ? value / 100 : value
            guard (0...1).contains(alpha) else { return nil }
        }
        return NSColor(srgbRed: channels[0] / 255, green: channels[1] / 255, blue: channels[2] / 255, alpha: alpha)
    }

    /// Probably a password, key or token: one long run mixing letters,
    /// digits and symbols, or a known key's prefix. Links and IDs aren't.
    static func looksSecret(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("-----BEGIN"), text.contains("PRIVATE KEY") { return true }
        guard (8...400).contains(text.count), !text.contains(where: { $0.isWhitespace }) else { return false }
        let prefixes = [
            "sk-", "sk_live_", "sk_test_", "rk_live_", "ghp_", "gho_", "ghs_", "ghu_", "github_pat_", "glpat-",
            "xoxb-", "xoxp-", "xapp-", "AKIA", "ASIA", "AIza", "ya29.", "npm_", "pypi-", "hf_", "eyJhbGciOi",
        ]
        if text.count >= 16, prefixes.contains(where: text.hasPrefix) { return true }
        guard text.count >= 20, text.count <= 160, UUID(uuidString: text) == nil, link(text) == nil,
              !text.contains("/"), !text.contains("@")
        else { return false }
        return text.contains(where: \.isLetter) && text.contains(where: \.isNumber)
            && text.contains { $0.isPunctuation || $0.isSymbol }
    }
}

/// The list's rules: no repeats, newest first, pinned items kept.
struct ClipboardList: Equatable, Sendable {
    struct Limits: Equatable, Sendable {
        var count = 100
        /// 0 keeps them until the count does.
        var days = 30
        /// Everything on disk, together.
        var bytes = 500 * 1024 * 1024
        /// Text lives in one file, rewritten with every copy.
        var textBytes = 20 * 1024 * 1024
    }

    private(set) var entries: [ClipboardEntry] = []

    init(_ entries: [ClipboardEntry] = []) {
        self.entries = entries.sorted { $0.copiedAt > $1.copiedAt }
    }

    /// Adds a copy, or moves the same one up. Returns the entry as listed.
    @discardableResult
    mutating func add(_ entry: ClipboardEntry) -> ClipboardEntry {
        var entry = entry
        if let index = entries.firstIndex(where: { $0.isSameContent(as: entry) }) {
            let known = entries.remove(at: index)
            entry.id = known.id
            entry.pinnedAt = known.pinnedAt
            entry.source = entry.source ?? known.source
        }
        entries.insert(entry, at: 0)
        return entry
    }

    mutating func touch(_ id: UUID, at date: Date) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        var entry = entries.remove(at: index)
        entry.copiedAt = date
        entries.insert(entry, at: 0)
    }

    mutating func setPinned(_ id: UUID, _ date: Date?) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].pinnedAt = date
    }

    mutating func remove(_ id: UUID) { entries.removeAll { $0.id == id } }

    /// Everything but the pinned items.
    mutating func clear() { entries.removeAll { !$0.isPinned } }

    /// Lets go of what's over the limits. Pinned items always stay.
    mutating func trim(to limits: Limits, now: Date) {
        let oldest = limits.days > 0 ? now.addingTimeInterval(-Double(limits.days) * 86400) : .distantPast
        var count = 0, bytes = 0, textBytes = 0
        entries = entries.filter { entry in
            if entry.isPinned { return true }
            let text = entry.kind == .image ? 0 : entry.byteCount
            guard entry.copiedAt >= oldest, count < limits.count, bytes + entry.byteCount <= limits.bytes,
                  textBytes + text <= limits.textBytes
            else { return false }
            count += 1
            bytes += entry.byteCount
            textBytes += text
            return true
        }
    }

    /// Pinned first (latest pin on top), then newest.
    var ordered: [ClipboardEntry] {
        entries.filter(\.isPinned).sorted { ($0.pinnedAt ?? .distantPast) > ($1.pinnedAt ?? .distantPast) }
            + entries.filter { !$0.isPinned }
    }

}

/// One immutable history snapshot. A new copy can reuse an ID with a
/// different source, so never share the index across history changes.
actor ClipboardSearch {
    nonisolated let id = UUID()
    private let list: ClipboardList
    private var names: [String: String] = [:]
    private var indexed: [UUID: Data] = [:]
    private var remaining = ClipboardList.Limits().textBytes
    private let appName: @Sendable (String) -> String

    init(_ list: ClipboardList, appName: @escaping @Sendable (String) -> String = { $0 }) {
        self.list = list
        self.appName = appName
    }

    /// Every word can be anywhere in the copy, its file names, kind or app.
    func search(_ query: String, kind: ClipboardEntry.Kind? = nil, limit: Int = .max) -> [ClipboardEntry] {
        let words = Self.folded(query).split(whereSeparator: \.isWhitespace).map { Data($0.utf8) }
        var found: [ClipboardEntry] = []
        for entry in list.ordered {
            if Task.isCancelled || found.count >= limit { break }
            guard kind == nil || entry.kind == kind else { continue }
            if !words.isEmpty {
                let text = searchableText(entry)
                guard words.allSatisfy({ text.range(of: $0) != nil }) else { continue }
            }
            found.append(entry)
        }
        return found
    }

    private func searchableText(_ entry: ClipboardEntry) -> Data {
        if let cached = indexed[entry.id] { return cached }
        var text = entry.text ?? ""
        text += " " + entry.paths.map { ($0 as NSString).lastPathComponent }.joined(separator: " ")
        text += " " + entry.kind.name
        if let source = entry.source {
            let name = names[source] ?? appName(source)
            names[source] = name
            text += " " + name
        }
        let bytes = Data(Self.folded(text).utf8)
        // Pins are exempt from the history size limit. Bound the extra copy.
        if bytes.count <= remaining {
            remaining -= bytes.count
            indexed[entry.id] = bytes
        }
        return bytes
    }

    private static func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .precomposedStringWithCanonicalMapping
    }
}

extension ClipboardEntry.Kind {
    var name: String {
        switch self {
        case .text: "Text"
        case .link: "Link"
        case .color: "Color"
        case .image: "Image"
        case .files: "File"
        }
    }

    var filterName: String {
        switch self {
        case .text: "Text"
        case .link: "Links"
        case .color: "Colors"
        case .image: "Images"
        case .files: "Files"
        }
    }

    var symbol: String {
        switch self {
        case .text: "text.alignleft"
        case .link: "link"
        case .color: "paintpalette"
        case .image: "photo"
        case .files: "doc"
        }
    }
}
