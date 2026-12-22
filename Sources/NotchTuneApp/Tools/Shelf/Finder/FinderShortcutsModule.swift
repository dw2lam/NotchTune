// Ported from Vorssaint (Sources/Vorssaint/Services/Finder/FinderCutPaste.swift, FinderRenameService.swift),
// GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import Carbon.HIToolbox
import Observation
import SwiftUI

/// ⌘X and ⌘V for files, F2 to rename, and pictures pasted as files. Finder
/// does the copying and moving itself, so its progress, its questions about
/// names that are taken and its Undo all work as usual.
@MainActor
@Observable
final class FinderShortcutsModule: ToolModule {
    static let finder = "com.apple.finder"

    let id = ToolFeatureID.finderShortcuts

    var keyOptions = FinderKeys.Options() {
        didSet {
            guard keyOptions != oldValue else { return }
            options.set(keyOptions.cutsAndPastes, "cutsAndPastes")
            options.set(keyOptions.renames, "renames")
            options.set(keyOptions.pastesImages, "pastesImages")
            keys?.setOptions(keyOptions)
        }
    }
    /// How many files were just cut, for a few seconds in the closed notch.
    private(set) var justCut: Int?

    @ObservationIgnored private let context: ToolContext
    @ObservationIgnored private let services: ShelfServices
    @ObservationIgnored private let options: ShelfOptions
    @ObservationIgnored private let focus: @Sendable (pid_t) -> FinderFocus
    @ObservationIgnored private let currentFolder: @Sendable () async -> URL?
    @ObservationIgnored private(set) var keys: FinderKeys?
    @ObservationIgnored private var tap: ShelfKeyTap?
    @ObservationIgnored private var observer: NSObjectProtocol?

    /// `currentFolder` is where Finder would put something pasted now.
    init(
        context: ToolContext, services: ShelfServices,
        focus: @escaping @Sendable (pid_t) -> FinderFocus = FinderFocus.current,
        currentFolder: @escaping @Sendable () async -> URL? = FinderShortcutsModule.insertionLocation
    ) {
        self.context = context
        self.services = services
        self.focus = focus
        self.currentFolder = currentFolder
        options = ShelfOptions(context.defaults, .finderShortcuts)
    }

    var isListening: Bool { tap?.isRunning ?? false }

    func start() {
        guard keys == nil else { return }
        keyOptions = FinderKeys.Options(
            cutsAndPastes: options.bool("cutsAndPastes", true), renames: options.bool("renames", true),
            pastesImages: options.bool("pastesImages", true)
        )
        let board = services.board
        let focus = focus
        let process = FinderProcess()
        let keys = FinderKeys(
            changeCount: { board.changeCount },
            types: { board.currentTypes },
            focus: { process.id.map(focus) ?? .elsewhere },
            perform: { [weak self] action in Task { @MainActor in await self?.perform(action) } }
        )
        keys.setOptions(keyOptions)
        self.keys = keys
        let tap = ShelfKeyTap(services.makeTap, events: [.keyDown]) { [weak keys] type, event in
            guard let keys else { return event }
            return keys.handle(type, event)
        }
        self.tap = tap
        // Listens only while Finder is in front.
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.frontAppChanged(process) } }
        frontAppChanged(process)
    }

    func stop() {
        guard keys != nil else { return }
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observer = nil
        tap?.stop()
        tap = nil
        keys = nil
        justCut = nil
    }

    private final class FinderProcess: @unchecked Sendable {
        private let lock = NSLock()
        private var value: pid_t?
        var id: pid_t? {
            get { lock.withLock { value } }
            set { lock.withLock { value = newValue } }
        }
    }

    private func frontAppChanged(_ process: FinderProcess) {
        let app = services.frontmost()
        let isFinder = app?.bundleIdentifier == Self.finder
        process.id = isFinder ? app?.processIdentifier : nil
        if isFinder { tap?.start() } else { tap?.stop() }
    }

    // MARK: Actions

    private func perform(_ action: FinderKeys.Action) async {
        switch action {
        case .rename: services.keyboard.press(CGKeyCode(kVK_Return), [])
        case .cut: await cut()
        case .move:
            keys?.cutFinished(at: nil)
            justCut = nil
            // Finder's own "Move Item Here".
            services.keyboard.press(
                ShelfKeyboard.keyCode(typing: "v", fallback: kVK_ANSI_V), [.maskCommand, .maskAlternate]
            )
        case .pasteImage: await pasteImage()
        }
    }

    /// Finder copies the selection; remembering that copy is what makes the
    /// next paste a move.
    func cut() async {
        guard let keys else { return }
        let before = services.board.changeCount
        keys.cutBegan(from: before)
        services.keyboard.press(ShelfKeyboard.keyCode(typing: "c", fallback: kVK_ANSI_C), .maskCommand)
        var after = before
        var files = 0
        // Finder empties the clipboard first and writes the files a moment
        // later, so a new count alone doesn't mean it's done.
        for _ in 0..<50 where files == 0 {
            if services.board.changeCount != before {
                (after, files) = await services.board.read { board in
                    (board.changeCount, (board.pasteboardItems ?? []).count { $0.types.contains(.fileURL) })
                }
            }
            if files == 0 { try? await Task.sleep(for: .milliseconds(20)) }
        }
        guard files > 0 else {
            keys.cutFinished(at: nil)
            return
        }
        services.board.claim(after, as: .copied)
        keys.cutFinished(at: after)
        justCut = files
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            if self?.justCut == files { self?.justCut = nil }
        }
    }

    func pasteImage() async {
        guard let png = await services.board.read(PastedImage.png) else { return }
        guard let folder = await currentFolder() else {
            context.notice("To paste images as files, allow Finder under \(PermissionKind.automation.title) in System Settings.")
            return
        }
        let name = PastedImage.fileName(Date())
        let isSaved = await Task.detached(priority: .userInitiated) {
            (try? PastedImage.write(png, to: folder, name: name)) != nil
        }.value
        if !isSaved { context.notice("Couldn’t save the image in that folder.") }
    }

    /// Asks Finder, which macOS lets the user allow the first time. Runs
    /// apart from the app, so a slow answer holds nothing up.
    nonisolated static func insertionLocation() async -> URL? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                process.arguments = ["-e", "tell application \"Finder\" to POSIX path of (insertion location as alias)"]
                let output = Pipe()
                process.standardOutput = output
                process.standardError = FileHandle.nullDevice
                guard (try? process.run()) != nil else { return continuation.resume(returning: nil) }
                // Long enough to answer the permission question.
                let timeout = DispatchWorkItem { process.terminate() }
                DispatchQueue.global().asyncAfter(deadline: .now() + 60, execute: timeout)
                let data = output.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                timeout.cancel()
                let path = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
                continuation.resume(returning: process.terminationStatus == 0 && path.hasPrefix("/")
                    ? URL(fileURLWithPath: path, isDirectory: true) : nil)
            }
        }
    }

    var closedActivity: ToolClosedActivity? {
        justCut.map { ToolClosedActivity(feature: id, symbol: "scissors", text: "\($0)", priority: .ambient) }
    }

    var settingsView: AnyView? { AnyView(FinderShortcutsSettings(module: self)) }
}

private struct FinderShortcutsSettings: View {
    @Bindable var module: FinderShortcutsModule

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsToggleRow(
                "Cut and paste files", subtitle: "⌘X then ⌘V moves them. Finder asks before replacing anything.",
                isOn: $module.keyOptions.cutsAndPastes
            )
            SettingsRowDivider()
            SettingsToggleRow("Rename with F2", isOn: $module.keyOptions.renames)
            SettingsRowDivider()
            SettingsToggleRow(
                "Paste images as files",
                subtitle: "⌘V in a folder saves a copied picture there. macOS asks once to control Finder.",
                isOn: $module.keyOptions.pastesImages
            )
        }
    }
}
