// Ported from Vorssaint (Sources/Vorssaint/Services/MouseExceptions/
// MouseAppExceptionSupport.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit

/// An app in a list: its bundle identifier, or the path of a program that
/// has none (some games).
struct AppIdentity: RawRepresentable, Hashable, Sendable, Identifiable {
    let rawValue: String
    var id: String { rawValue }

    init(rawValue: String) { self.rawValue = rawValue }

    var isPath: Bool { rawValue.hasPrefix("/") }

    static func decode(_ raw: [String]?) -> [AppIdentity] {
        var seen: Set<String> = []
        return (raw ?? []).compactMap { entry in
            // A file name may really end in a space; an identifier can't.
            let value = entry.hasPrefix("/") ? entry : entry.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, seen.insert(value).inserted else { return nil }
            return AppIdentity(rawValue: value)
        }
    }
}

struct RunningApp: Equatable, Sendable {
    var pid: pid_t
    var bundleID: String?
    var bundlePath: String?
    var executablePath: String?
    var name: String?
    /// Has a Dock icon.
    var isRegular = true

    init(pid: pid_t, bundleID: String? = nil, bundlePath: String? = nil, executablePath: String? = nil, name: String? = nil) {
        self.pid = pid
        self.bundleID = bundleID
        self.bundlePath = bundlePath
        self.executablePath = executablePath
        self.name = name
    }

    init(_ app: NSRunningApplication) {
        self.init(pid: app.processIdentifier, bundleID: app.bundleIdentifier, bundlePath: app.bundleURL?.path,
                  executablePath: app.executableURL?.path, name: app.localizedName)
        isRegular = app.activationPolicy == .regular
    }

    /// How a list names this app.
    var identity: AppIdentity? { (bundleID ?? executablePath).map(AppIdentity.init(rawValue:)) }

    func matches(_ list: [AppIdentity]) -> Bool {
        list.contains { $0.rawValue == bundleID || $0.rawValue == executablePath }
    }
}

enum AppsToLeaveAlone {
    /// The processes a list covers now: the apps on it, and helpers that run
    /// from inside one of them (a game's window can belong to its helper).
    static func processes(_ list: [AppIdentity], running: [RunningApp]) -> Set<pid_t> {
        guard !list.isEmpty else { return [] }
        let listed = running.filter { $0.matches(list) }
        let folders = listed.compactMap(\.bundlePath).filter { $0.hasSuffix(".app") }.map { $0 + "/" }
        return Set(listed.map(\.pid)).union(running.filter { app in
            guard let path = app.executablePath else { return false }
            return folders.contains { path.hasPrefix($0) }
        }.map(\.pid))
    }
}
