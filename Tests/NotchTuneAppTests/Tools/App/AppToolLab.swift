import AppKit
import SwiftUI
import Testing
@testable import NotchTuneApp

/// A made-up Mac in a temp folder: a home, an Applications folder, and
/// services that write down what they were asked. Nothing real is touched.
final class AppToolLab: @unchecked Sendable {
    let root: String
    var home: String { root + "/home" }
    var applications: String { root + "/Applications" }
    private let lock = NSLock()
    private var log: [String] = []
    private var commandLog: [AppToolCommand] = []
    var respond: @Sendable (AppToolCommand) -> AppToolOutput = { _ in AppToolOutput(status: 0) }
    /// Runs before `respond`, to keep a program going for a while.
    var hold: @Sendable (AppToolCommand) async -> Void = { _ in }
    var answer: @Sendable (URL) -> AppToolFetch = { _ in .failed }
    var signalResult: Int32 = 0
    var running: [AppToolRunningApp] = []
    var known: [String: String] = [:]
    var copies: [String] = []
    var refusesTrash: Set<String> = []
    var now = Date()
    let defaults: UserDefaults
    private let suite = "notchtune.tests.\(UUID().uuidString)"

    init() throws {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("notchtune-app-tools-\(UUID().uuidString)")
        root = folder.path
        defaults = UserDefaults(suiteName: scratchSuite(suite))!
        for name in ["home/Library", "Applications", "home/Applications", "home/.Trash", "home/Downloads"] {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: true)
        }
    }

    deinit {
        defaults.removePersistentDomain(forName: scratchSuite(suite))
        try? FileManager.default.removeItem(atPath: root)
    }

    private func note(_ line: String) { lock.withLock { log.append(line) } }
    var events: [String] { lock.withLock { log } }
    var commands: [AppToolCommand] { lock.withLock { commandLog } }
    func events(_ kind: String) -> [String] { events.filter { $0.hasPrefix(kind + " ") }.map { String($0.dropFirst(kind.count + 1)) } }

    var services: AppToolServices {
        AppToolServices(
            home: home, applicationFolders: [applications, home + "/Applications"], brewPaths: [root + "/brew/bin/brew"],
            run: { [self] command, output in
                lock.withLock { commandLog.append(command) }
                await hold(command)
                let answer = respond(command)
                output?(answer.text)
                return answer
            },
            trash: { [self] path in
                note("trash " + path.replacingOccurrences(of: root + "/", with: ""))
                guard !refusesTrash.contains(path) else { throw CocoaError(.fileWriteNoPermission) }
                let place = ChatFileWorker.free(home + "/.Trash/" + (path as NSString).lastPathComponent)
                try FileManager.default.moveItem(atPath: path, toPath: place)
                return place
            },
            emptyTrash: { [self] in note("emptyTrash "); return true },
            fetch: { [self] url in note("fetch " + url.absoluteString); return answer(url) },
            signal: { [self] pid, signal in note("signal \(pid) \(signal)"); return signalResult },
            runningApps: { [self] in running },
            quitApp: { [self] pid in note("quit \(pid)"); running.removeAll { $0.pid == pid } },
            appPath: { [self] in known[$0] },
            appPaths: { [self] _ in copies },
            open: { [self] in note("open " + $0.absoluteString) },
            reveal: { [self] in note("reveal " + $0.joined(separator: ",")) },
            copy: { [self] in note("copy " + $0) },
            notify: { [self] id, _, body in note("notify \(id): \(body)") },
            now: { [self] in now }, showsWindows: false
        )
    }

    @MainActor func options(_ feature: ToolFeatureID) -> AppToolOptions { AppToolOptions(defaults: defaults, feature: feature) }

    @MainActor var context: ToolContext {
        ToolContext(store: ToolFeatureStore(defaults: defaults), permissions: PermissionCenter(probe: PermissionProbe(status: { _ in .denied }, notifications: { .allowed })))
    }

    /// Writes a file below the root, with its folders.
    @discardableResult
    func file(_ relative: String, bytes: Int = 4_096, text: String? = nil) throws -> String {
        let path = root + "/" + relative
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try (text.map { Data($0.utf8) } ?? Data(repeating: 7, count: bytes)).write(to: URL(fileURLWithPath: path))
        return path
    }

    @discardableResult
    func app(_ relative: String, id: String, version: String = "1.0", info extra: [String: Any] = [:], bytes: Int = 8_192) throws -> String {
        let path = root + "/" + relative
        let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        try file(relative + "/Contents/MacOS/" + name, bytes: bytes)
        var info: [String: Any] = ["CFBundleIdentifier": id, "CFBundleShortVersionString": version, "CFBundleVersion": version,
                                   "CFBundleExecutable": name, "CFBundlePackageType": "APPL"]
        info.merge(extra) { $1 }
        try plist(relative + "/Contents/Info.plist", info)
        return path
    }

    @discardableResult
    func plist(_ relative: String, _ value: [String: Any]) throws -> String {
        let path = try file(relative)
        try PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0).write(to: URL(fileURLWithPath: path))
        return path
    }

    func link(_ relative: String, to target: String) throws {
        let path = root + "/" + relative
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: target)
    }

    func quarantine(_ path: String, _ value: String) {
        let bytes = Array(value.utf8)
        setxattr(path, "com.apple.quarantine", bytes, bytes.count, 0, 0)
    }

    func exists(_ relative: String) -> Bool { SafePath.exists(root + "/" + relative) }

    /// An empty stand-in for brew; it's never run.
    func installBrew() throws {
        let path = try file("brew/bin/brew", text: "#!/bin/sh\nexit 1\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
    }
}

/// Something a pretend program waits for.
actor AppToolGate {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func pass() async {
        if !isOpen { await withCheckedContinuation { waiting.append($0) } }
    }

    func open() {
        isOpen = true
        for one in waiting { one.resume() }
        waiting = []
    }
}

/// Waits for work a model does in the background.
@MainActor
func waitUntil(_ what: Comment = "it finishes", _ condition: () -> Bool) async {
    for _ in 0..<3_000 {
        if condition() { return }
        try? await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("Waited too long until \(what)")
}

/// Draws a feature's whole window offscreen.
@MainActor
func renderWindow(_ view: AnyView, name: String, size: CGSize = CGSize(width: 640, height: 560)) throws {
    try renderToolView(view.frame(height: size.height).clipShape(RoundedRectangle(cornerRadius: 12)), name: "app-" + name, width: size.width)
}

/// Draws settings rows in the card they sit in.
@MainActor
func renderSettings(_ view: AnyView?, name: String) throws {
    let view = try #require(view)
    try renderToolView(VStack(spacing: 0) { view }.background(SettingsTheme.window), name: "app-settings-" + name)
}
