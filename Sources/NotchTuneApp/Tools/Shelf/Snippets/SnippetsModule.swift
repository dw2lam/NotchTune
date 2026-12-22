// Ported from Vorssaint (Sources/Vorssaint/Services/Snippets/TextSnippetService.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import Carbon.HIToolbox
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// Short triggers that turn into longer text as they're typed.
@MainActor
@Observable
final class SnippetsModule: ToolModule {
    let id = ToolFeatureID.snippets

    private(set) var library = SnippetLibrary()
    var exclusions: [String] = [] {
        didSet {
            guard exclusions != oldValue else { return }
            options.set(exclusions, "exclusions")
            updateSuspension()
        }
    }
    /// Listening for triggers. False until macOS allows it.
    private(set) var isListening = false
    private(set) var justCopied: UUID?

    @ObservationIgnored private let context: ToolContext
    @ObservationIgnored private let services: ShelfServices
    @ObservationIgnored private let options: ShelfOptions
    @ObservationIgnored private let store: ShelfPrivateStore
    @ObservationIgnored private let inserter: SnippetInserter
    @ObservationIgnored private let replay: @MainActor ([CGEvent]) -> Void
    @ObservationIgnored private var typer: SnippetTyper?
    /// A password field has the keyboard, or the Mac is locked.
    @ObservationIgnored private let isSecureInput: @Sendable () -> Bool
    @ObservationIgnored private var tap: ShelfKeyTap?
    @ObservationIgnored private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var isRunning = false
    /// Apps macOS doesn't let NotchTune type into, found out once each.
    @ObservationIgnored private var refused: Set<String> = []

    private static let file = "snippets.json"

    init(
        context: ToolContext, services: ShelfServices, inserter: SnippetInserter? = nil,
        isSecureInput: @escaping @Sendable () -> Bool = { IsSecureEventInputEnabled() },
        replay: @escaping @MainActor ([CGEvent]) -> Void = SnippetsModule.post
    ) {
        self.context = context
        self.services = services
        self.inserter = inserter ?? SnippetInserter(services: services)
        self.isSecureInput = isSecureInput
        self.replay = replay
        options = ShelfOptions(context.defaults, .snippets)
        store = ShelfPrivateStore(folder: services.storage.appendingPathComponent("Snippets", isDirectory: true), isBackedUp: true)
    }

    // MARK: Life

    func start() {
        guard !isRunning else { return }
        isRunning = true
        exclusions = options.strings("exclusions", [])
        refused = []
        let typer = SnippetTyper(isSecureInput: isSecureInput) { [weak self] match, key in
            Task { @MainActor in await self?.expand(match, key: key) }
        }
        self.typer = typer
        tap = ShelfKeyTap(
            services.makeTap, events: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak typer] type, event in
            guard let typer else { return event }
            return typer.handle(type, event)
        }
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.didActivateApplicationNotification)
        observe(.default, NSWindow.didBecomeKeyNotification)
        observe(.default, NSWindow.didResignKeyNotification)
        let permissionChanged = Notification.Name("com.apple.accessibility.api")
        let distributed = DistributedNotificationCenter.default()
        observers.append((distributed, distributed.addObserver(
            forName: permissionChanged, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.refused = [] } }))
        observe(
            DistributedNotificationCenter.default(), .init(kTISNotifySelectedKeyboardInputSourceChanged as String)
        )
        updateSuspension()
        loading = Task { [weak self] in
            await self?.load()
            if !Task.isCancelled { self?.loading = nil }
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        tap?.stop()
        tap = nil
        if let typer { replay(typer.finished()) }
        typer = nil
        isListening = false
        for (center, token) in observers { center.removeObserver(token) }
        observers = []
        loading?.cancel()
        loading = nil
        services.paster.restoreBeforeQuitting()
        store.flush()
        library = SnippetLibrary()
    }

    func waitUntilLoaded() async { await loading?.value }

    private func load() async {
        let loaded = await store.load([Snippet].self, from: Self.file)
        guard isRunning, !Task.isCancelled else { return }
        loading = nil
        // Some may have been made while this was reading.
        let early = library.snippets
        if case let .value(saved) = loaded { library.snippets = saved }
        early.forEach { library.save($0) }
        if early.isEmpty { libraryChanged() } else { save() }
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name) {
        observers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateSuspension() }
        }))
    }

    private func updateSuspension() {
        guard let typer else { return }
        let app = services.frontmost()?.bundleIdentifier
        typer.setSuspended(app.map { exclusions.contains($0) || refused.contains($0) } ?? false, for: "app")
        // Its own search fields and the snippet editor.
        typer.setSuspended(NSApp?.keyWindow != nil, for: "window")
        typer.setSuspended(Self.isComposing(), for: "input method")
        syncTap()
    }

    /// Pinyin, Kana and the like turn keys into characters later on.
    private static func isComposing() -> Bool {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let type = TISGetInputSourceProperty(source, kTISPropertyInputSourceType)
        else { return false }
        let name = Unmanaged<CFString>.fromOpaque(type).takeUnretainedValue() as String
        return name != kTISTypeKeyboardLayout as String
    }

    /// No triggers, no listening.
    private func syncTap() {
        if library.snippets.contains(where: { $0.isOn && !$0.trigger.isEmpty }) { tap?.start() } else { tap?.stop() }
        let isListening = tap?.isRunning ?? false
        if self.isListening != isListening { self.isListening = isListening }
    }

    private func libraryChanged() {
        typer?.setSnippets(library.snippets)
        syncTap()
    }

    private func save() {
        libraryChanged()
        // Before the saved ones are in, this would write over them.
        if isRunning, loading == nil { store.save(library.snippets, as: Self.file) }
    }

    // MARK: Editing

    func save(_ snippet: Snippet) {
        library.save(snippet)
        save()
    }

    func delete(_ snippet: Snippet) {
        library.remove(snippet.id)
        save()
    }

    func importSnippets(_ data: Data) -> String {
        do {
            let result = try library.importing(data)
            save()
            return Self.summary(of: result)
        } catch {
            return "That file isn’t a list of snippets."
        }
    }

    static func summary(of result: SnippetLibrary.ImportResult) -> String {
        var parts: [String] = []
        if result.added > 0 { parts.append("\(result.added) added") }
        if result.updated > 0 { parts.append("\(result.updated) updated") }
        if result.skipped > 0 { parts.append("\(result.skipped) already here") }
        guard !parts.isEmpty else { return "There were no snippets in that file." }
        var text = parts.joined(separator: ", ") + "."
        if result.switchedOff > 0 { text += " \(result.switchedOff) switched off because the trigger is taken." }
        return text
    }

    func chooseImport() -> String? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.prompt = "Import"
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        guard let data = try? Data(contentsOf: url) else { return "That file couldn’t be read." }
        return importSnippets(data)
    }

    func chooseExport() -> String? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Snippets.json"
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        do {
            try library.exported().write(to: url, options: .atomic)
            return "Exported \(library.snippets.count)."
        } catch {
            return "Couldn’t save that file."
        }
    }

    // MARK: Expanding

    private func expand(_ match: SnippetMatcher.Match, key: CGKeyCode) async {
        var target = await services.target()
        // No trigger is ever read from a password field.
        target.isSecure = false
        var isThere = true
        if await services.canPaste() {
            isThere = await inserter.insert(
                match.snippet, replacing: match.typed, thenPressing: match.isFollowedByKey ? key : nil, into: target
            )
        } else if let app = services.frontmost()?.bundleIdentifier {
            // Off in this app until the permission changes.
            refused.insert(app)
            updateSuspension()
        }
        if let typer { replay(typer.finished(hasLeft: !isThere)) }
    }

    /// Keys typed during an expansion, in order, marked so no tap sees them
    /// twice.
    static func post(_ events: [CGEvent]) {
        for event in events {
            event.setIntegerValueField(.eventSourceUserData, value: ToolEventTap.ownEventMark)
            event.post(tap: .cgSessionEventTap)
        }
    }

    /// From the list in the notch.
    func paste(_ snippet: Snippet) async {
        guard context.ensurePermissions(for: id) else { return }
        let start = await services.target()
        guard await services.canPaste() else {
            await copy(snippet)
            context.notice(ShelfServices.pasteItYourself)
            return
        }
        guard let target = await services.returnKeyboardToFrontApp(context, from: start) else {
            await copy(snippet)
            return
        }
        await inserter.insert(snippet, into: target)
    }

    func copy(_ snippet: Snippet) async {
        let text = await inserter.fill(snippet).text
        await services.board.write(as: .copied) { $0.setString(text, forType: .string) }
        justCopied = snippet.id
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.4))
            if self?.justCopied == snippet.id { self?.justCopied = nil }
        }
    }

    func edit() { context.openSettings(id) }

    func notchSection(isLive: Bool) -> AnyView? { AnyView(SnippetsSection(module: self, isLive: isLive)) }
    var settingsView: AnyView? { AnyView(SnippetsSettings(module: self)) }
}
