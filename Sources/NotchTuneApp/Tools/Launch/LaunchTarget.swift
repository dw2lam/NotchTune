import Foundation

/// Something a ring slice or a pinned tile can open.
struct LaunchTarget: Codable, Equatable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case app, file, url, tile, keys, media, ring
    }

    var kind: Kind
    /// A path, an address, a tile's id, a media key or a ring's id.
    var value = ""
    var keys: ToolShortcut?

    /// Can it run at all? Whether the app or file still exists is found out
    /// when it's opened, not by asking the disk each time.
    var isValid: Bool {
        switch kind {
        case .app, .file, .tile: !value.isEmpty
        case .url: LaunchURL.normalized(value) != nil
        case .keys: keys != nil
        case .media: LaunchMediaKey(rawValue: value) != nil
        case .ring: UUID(uuidString: value) != nil
        }
    }

    var path: String? {
        kind == .app || kind == .file ? (value as NSString).expandingTildeInPath : nil
    }

    static func path(_ path: String) -> LaunchTarget {
        LaunchTarget(
            kind: path.lowercased().hasSuffix(".app") ? .app : .file,
            value: (path as NSString).abbreviatingWithTildeInPath
        )
    }

    /// A dragged or picked address: a file is itself, anything else a link.
    static func url(_ url: URL) -> LaunchTarget? {
        if url.isFileURL { return .path(url.path) }
        guard let address = LaunchURL.normalized(url.absoluteString) else { return nil }
        return LaunchTarget(kind: .url, value: address)
    }
}

/// How a target is shown and run, given the app's tiles.
@MainActor
struct LaunchTargetResolver {
    var tiles: [String: ToolTile] = [:]
    var ringName: (String) -> String? = { _ in nil }

    /// Nil for a tool whose feature is off, or a ring that's gone.
    func title(_ target: LaunchTarget) -> String? {
        switch target.kind {
        case .app, .file:
            let name = (target.path ?? "").split(separator: "/").last.map(String.init) ?? "Folder"
            return target.kind == .app && name.lowercased().hasSuffix(".app") ? String(name.dropLast(4)) : name
        case .url:
            let host = URL(string: LaunchURL.normalized(target.value) ?? "")?.host ?? target.value
            return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        case .tile: return tiles[target.value]?.title
        case .keys: return target.keys?.label
        case .media: return LaunchMediaKey(rawValue: target.value)?.title
        case .ring: return ringName(target.value)
        }
    }

    func icon(_ target: LaunchTarget) -> CommandBarIcon {
        switch target.kind {
        case .app, .file: .app(path: target.path ?? "")
        case .url: .symbol("globe")
        case .tile: .symbol(tiles[target.value]?.symbol ?? "wrench.and.screwdriver")
        case .keys: .symbol("keyboard")
        case .media: .symbol(LaunchMediaKey(rawValue: target.value)?.symbol ?? "playpause.fill")
        case .ring: .symbol("circle.hexagongrid")
        }
    }
}

extension ToolContext {
    /// Whether macOS lets us type in and read other apps. Looks again when the
    /// last answer was no: it may have been granted since, and that's cheap.
    var canControlApps: Bool {
        if !permissions.isUsable(.accessibility) { permissions.refresh() }
        return permissions.isUsable(.accessibility)
    }
}

/// Runs a target. Keys and media keys need control of other apps; the click
/// that asked for them is the moment to ask for it.
@MainActor
struct LaunchTargetRunner {
    var system: LaunchSystem
    var canControl: () -> Bool
    var askControl: () -> Void
    var closeNotch: () -> Void
    var notice: (String) -> Void

    func run(_ target: LaunchTarget, title: String, tile: ToolTile?) {
        switch target.kind {
        case .app, .file:
            if let path = target.path, !system.open(path) { notice("\(title) isn't there any more.") }
        case .url:
            if let url = LaunchURL.normalized(target.value).flatMap(URL.init) { system.openURL(url) }
        case .tile:
            guard let tile else { return }
            if tile.closesNotch { closeNotch() }
            // One turn later, so the ring is gone before a capture starts.
            DispatchQueue.main.async { tile.action() }
        case .keys:
            guard let keys = target.keys else { return }
            if canControl() { system.press(keys) } else { askControl() }
        case .media:
            guard let key = LaunchMediaKey(rawValue: target.value) else { return }
            if canControl() { system.mediaKey(key) } else { askControl() }
        case .ring: break
        }
    }
}
