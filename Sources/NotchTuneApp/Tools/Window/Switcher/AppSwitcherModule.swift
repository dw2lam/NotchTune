// Ported from Vorssaint (Services/Switcher/AppSwitcher.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import Carbon.HIToolbox
import SwiftUI

/// What the switcher's panel shows.
@MainActor
@Observable
final class SwitcherModel {
    var session: SwitcherSession
    var layout: SwitcherLayout
    let hasKeys: Bool
    let thumbnails: WindowThumbnails?

    init(session: SwitcherSession, layout: SwitcherLayout, hasKeys: Bool = true, thumbnails: WindowThumbnails? = nil) {
        self.session = session
        self.layout = layout
        self.hasKeys = hasKeys
        self.thumbnails = thumbnails
    }
}

struct SwitcherActions {
    var point: @MainActor (AppWindow) -> Void = { _ in }
    var choose: @MainActor (AppWindow) -> Void = { _ in }
    var close: @MainActor (AppWindow) -> Void = { _ in }
}

@MainActor
protocol SwitcherPresenting: AnyObject {
    /// In the window server's coordinates. Called again when the size changes.
    func show(_ model: SwitcherModel, frame: CGRect, actions: SwitcherActions)
    func hide()
    func announce(_ text: String)
}

/// Hold a shortcut, step through windows, let go to switch.
@MainActor
@Observable
final class AppSwitcherModule: ToolModule {
    let id = ToolFeatureID.appSwitcher
    static let everything = "open", frontApp = "appWindows"
    static let suggested: [String: ToolShortcut] = [
        everything: ToolShortcut(keyCode: UInt16(kVK_Tab), modifiers: .option),
        frontApp: ToolShortcut(keyCode: UInt16(kVK_ANSI_Grave), modifiers: .option),
    ]
    private static let commandTab = ToolShortcut(keyCode: UInt16(kVK_Tab), modifiers: .command)

    let options: OptionBox<SwitcherOptions>
    private(set) var shortcuts: [String: ToolShortcut] = [:]
    @ObservationIgnored private var hasShortcuts = false

    @ObservationIgnored private unowned let context: ToolContext
    @ObservationIgnored private let hub: WindowHub
    @ObservationIgnored private let presenter: any SwitcherPresenting
    @ObservationIgnored private let takeover: CommandTabTakeover
    /// Something else has ⌘Tab. Not asked for again until the option or the
    /// permission changes, or every app switch would try it.
    @ObservationIgnored private var isCommandTabRefused = false
    @ObservationIgnored private let keyName: @MainActor (UInt16) -> String
    @ObservationIgnored let tracker: WindowUseTracker
    @ObservationIgnored private var tokens: [(NotificationCenter, NSObjectProtocol)] = []

    /// One press-and-hold, from the shortcut to the choice.
    private struct Hold {
        let number: Int
        let scope: SwitcherScope
        let trigger: ToolShortcut
        let front: pid_t?
        let display: WindowScreen?
        /// Where the pointer rested when the list last changed.
        var pointer: CGPoint
        /// Nil while the windows are being listed.
        var model: SwitcherModel?
        /// Presses that came before the list did.
        var steps: Int
        var wasReleased = false
        /// Stays open with no key held.
        var isPinned: Bool
        var isShown = false
        var hasPointed = false
        /// Presses of the trigger after the first, by who reported them.
        var seen: [Source: Int] = [:]
        var counted = 0
    }

    private enum Source { case shortcut, tap }

    @ObservationIgnored private var hold: Hold?
    @ObservationIgnored private var number = 0
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var pictures: Task<Void, Never>?
    @ObservationIgnored private let shared = Locked(Shared())

    /// What the tap's thread needs to decide on its own.
    private struct Shared: Sendable {
        var isOpen = false
        /// Keys whose press was kept, so their repeats and releases are too.
        var down: Set<UInt16> = []
        var panel: CGRect?
    }

    init(
        context: ToolContext, hub: WindowHub, presenter: (any SwitcherPresenting)? = nil,
        system: SystemShortcuts = .live, keyName: @escaping @MainActor (UInt16) -> String = ToolShortcut.keyName
    ) {
        self.context = context
        self.hub = hub
        self.presenter = presenter ?? SwitcherPanel()
        self.keyName = keyName
        takeover = CommandTabTakeover(system) { context.defaults }
        tracker = WindowUseTracker(system: hub.system)
        options = OptionBox(.appSwitcher) { context.defaults }
        options.onChange = { [weak self] _ in self?.optionsChanged() }
    }

    var isOpen: Bool { hold != nil }
    var canTakeCommandTab: Bool { takeover.isAvailable }

    // MARK: On and off

    func start() {
        guard tokens.isEmpty else { return }
        options.load()
        takeover.giveBack()
        loadShortcuts()
        tracker.start()
        // ⌘Tab is only taken while the switcher can really answer it, so a
        // permission granted or withdrawn later has to be noticed.
        let centers: [(NotificationCenter, Notification.Name, Bool)] = [
            (hub.system.workspace, NSWorkspace.didActivateApplicationNotification, false),
            (DistributedNotificationCenter.default(), .accessPermissionChanged, true),
        ]
        tokens = centers.map { center, name, recheck in
            (center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                guard recheck else { return MainActor.assumeIsolated { self?.updateCommandTab() } }
                // The answer changes a moment after the notification.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    MainActor.assumeIsolated { self?.updateCommandTab(recheck: true) }
                }
            })
        }
        for name in Self.suggested.keys { register(name) }
        hub.shortcuts.onLoss = { [weak self] in self?.updateCommandTab() }
        updateCommandTab()
    }

    func stop() {
        guard !tokens.isEmpty else { return }
        for (center, token) in tokens { center.removeObserver(token) }
        tokens = []
        cancel()
        hub.shortcuts.onLoss = nil
        isCommandTabRefused = false
        hub.shortcuts.removeAll(for: id)
        hub.taps.remove(.switcher)
        shared.withLock { $0 = Shared() }
        takeover.giveBack()
        tracker.stop()
        hub.thumbnails.clear()
    }

    func prepareForQuit() { takeover.giveBack() }

    private func optionsChanged() {
        guard !tokens.isEmpty else { return }
        cancel()
        updateCommandTab()
    }

    // MARK: Shortcuts

    private func loadShortcuts() {
        hasShortcuts = true
        for (name, suggestion) in Self.suggested {
            shortcuts[name] = ToolShortcutCenter.saved(id, name, default: suggestion, in: context.defaults)
        }
    }

    func setShortcut(_ shortcut: ToolShortcut?, for name: String) {
        ToolShortcutCenter.save(shortcut, id, name, in: context.defaults)
        shortcuts[name] = shortcut
        if !tokens.isEmpty { register(name) }
    }

    private func register(_ name: String) { register(name, shortcuts[name], isFrontApp: name == Self.frontApp) }

    /// Takes the shortcut, and the same with ⇧ to go the other way.
    private func register(_ name: String, _ shortcut: ToolShortcut?, isFrontApp: Bool = false) {
        var reversed: ToolShortcut?
        if let shortcut, !shortcut.flags.contains(.shift) {
            reversed = ToolShortcut(keyCode: shortcut.keyCode, modifiers: shortcut.flags.union(.shift))
        }
        for (name, combination, steps) in [(name, shortcut, 1), (name + ".reverse", reversed, -1)] {
            hub.shortcuts.set("\(id.rawValue).\(name)", combination) { [weak self] in
                guard let self, let shortcut else { return }
                self.press(shortcut, isFrontApp: isFrontApp, steps: steps)
            }
        }
    }

    /// Only with access to every app: with some left out, the switcher could
    /// miss the keys that steer it, and ⌘Tab has to work everywhere.
    private func updateCommandTab(recheck: Bool = false) {
        let wants = !tokens.isEmpty && options.value.takesCommandTab && hub.system.accessStatus(recheck) == .allowed
        if !wants || recheck { isCommandTabRefused = false }
        if wants, !takeover.isActive, !isCommandTabRefused, takeover.take() { register("commandTab", Self.commandTab) }
        guard takeover.isActive, !wants || !answersCommandTab else { return }
        // macOS gets it back: with nobody to answer, ⌘Tab would be dead.
        register("commandTab", nil)
        takeover.giveBack()
        guard wants else { return }
        isCommandTabRefused = true
        context.notice("Something else uses ⌘Tab or ⇧⌘Tab, so they stay with the macOS app switcher.")
    }

    /// Whether ⌘Tab and ⇧⌘Tab both really are shortcuts of the switcher's,
    /// chosen by the user or taken here.
    private var answersCommandTab: Bool {
        let held = (Self.suggested.keys + ["commandTab"]).flatMap { [$0, $0 + ".reverse"] }
            .compactMap { hub.shortcuts.shortcut("\(id.rawValue).\($0)") }
        let reversed = ToolShortcut(keyCode: Self.commandTab.keyCode, modifiers: [.command, .shift])
        return held.contains(Self.commandTab) && held.contains(reversed)
    }

    // MARK: Opening

    private func press(_ shortcut: ToolShortcut, isFrontApp: Bool, steps: Int) {
        guard hold == nil else {
            if isNewPress(.shortcut) { step(steps) }
            return
        }
        guard !hub.system.isAccessOff() else {
            context.notice("App Switcher needs \(PermissionKind.accessibility.title). Allow it in Settings.")
            return
        }
        let front = hub.system.frontApp()
        if isFrontApp, front == nil || front?.pid == hub.system.ownPID { return }
        let screens = hub.system.screens(), pointer = hub.system.pointer()
        number += 1
        hold = Hold(
            number: number, scope: isFrontApp ? .app(front?.pid ?? 0) : .everything, trigger: shortcut, front: front?.pid,
            display: screens.containing(pointer) ?? screens.first, pointer: pointer, steps: steps,
            isPinned: options.value.staysOpen || heldFlags(shortcut).isEmpty
        )
        listen()
        let number = number
        tasks = [
            Task { [weak self] in await self?.gather(number) },
            Task { [weak self] in await self?.watchKeys(number) },
        ]
    }

    private func heldFlags(_ shortcut: ToolShortcut) -> CGEventFlags {
        CGEventFlags(rawValue: UInt64(shortcut.flags.subtracting(.shift).rawValue))
    }

    private func windows(for hold: Hold) async -> [AppWindow] {
        let only: pid_t? = if case .app(let pid) = hold.scope { pid } else { nil }
        let found = await WindowCatalog.list(hub.system, only: only)
        return SwitcherFilter.apply(
            WindowCatalog.byUse(found, uses: tracker.uses, appUses: tracker.appUses), options: options.value,
            scope: hold.scope, screens: hub.system.screens(), display: hold.display
        )
    }

    private func gather(_ number: Int) async {
        guard let started = hold else { return }
        let windows = await windows(for: started)
        guard var hold, hold.number == number else { return }
        guard !windows.isEmpty else { return cancel() }
        let session = SwitcherSession(windows, current: hold.front, steps: hold.steps)
        let model = SwitcherModel(
            session: session, layout: layout(windows.count, hold), hasKeys: options.value.hasKeys, thumbnails: hub.thumbnails
        )
        hold.model = model
        self.hold = hold
        // Let go already: switch without showing anything.
        if hold.wasReleased, !hold.isPinned { return choose() }
        try? await Task.sleep(for: .milliseconds(70))
        guard self.hold?.number == number, !Task.isCancelled else { return }
        show()
    }

    private func layout(_ count: Int, _ hold: Hold) -> SwitcherLayout {
        SwitcherLayout(
            look: options.value.look, size: options.value.size, count: count,
            on: hold.display?.visibleFrame.size ?? CGSize(width: 1200, height: 800)
        )
    }

    private func show() {
        guard let model = hold?.model, let area = hold?.display?.visibleFrame else { return }
        let frame = model.layout.frame(in: area)
        shared.withLock { $0.panel = frame }
        presenter.show(model, frame: frame, actions: SwitcherActions(
            point: { [weak self] in self?.point(at: $0) },
            choose: { [weak self] in self?.choose($0) },
            close: { [weak self] in self?.act(.close, on: $0) }
        ))
        guard hold?.isShown == false else { return }
        hold?.isShown = true
        if let name = model.session.selection?.spokenLabel { presenter.announce(name) }
        updatePictures()
    }

    private func updatePictures() {
        pictures?.cancel()
        pictures = nil
        guard let model = hold?.model, model.layout.look == .pictures else { return }
        pictures = hub.thumbnails.keepFresh(model.session.all.filter { !$0.isElsewhere }, maxPixels: model.layout.picture * 2.2)
    }

    // MARK: Keys

    private func listen() {
        shared.withLock { $0 = Shared(isOpen: true) }
        let shared = shared
        hub.taps.add(.switcher, to: .keys, events: [.keyDown, .keyUp, .flagsChanged], onLost: { [weak self] in
            // Nothing steers it any more, and its keys reach the front app.
            self?.cancel()
            self?.updateCommandTab(recheck: true)
        }) { [weak self] type, event in
            let code = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
            switch type {
            case .keyDown:
                let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
                let isOpen: Bool? = shared.withLock { state in
                    if state.isOpen { state.down.insert(code) }
                    // The Return that chose a window, still held, mustn't
                    // type into it.
                    return state.isOpen ? true : isRepeat && state.down.contains(code) ? false : nil
                }
                guard let isOpen else { return event }
                if isOpen {
                    let isShifted = event.flags.contains(.maskShift)
                    Task { @MainActor in self?.key(code, isShifted: isShifted, isRepeat: isRepeat) }
                }
                return nil
            case .keyUp:
                let (wasDown, isDone): (Bool, Bool) = shared.withLock { state in
                    (state.down.remove(code) != nil, !state.isOpen && state.down.isEmpty)
                }
                if isDone { Task { @MainActor in self?.stopListening() } }
                return wasDown ? nil : event
            default:
                let flags = event.flags
                Task { @MainActor in self?.flagsChanged(flags) }
                return event
            }
        }
        hub.taps.add(.switcher, to: .clicks, events: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _, event in
            let state = shared.value
            if state.isOpen, let panel = state.panel, !panel.contains(event.location) { Task { @MainActor in self?.cancel() } }
            return event
        }
    }

    private func stopListening() {
        guard hold == nil else { return }
        hub.taps.remove(.switcher)
    }

    /// The tap may miss the moment the keys are let go: it can start a
    /// little late, and password fields hide the keyboard from it.
    private func watchKeys(_ number: Int) async {
        // Once pinned open, no key has to be held: nothing left to watch.
        while hold?.number == number, hold?.isPinned == false, !Task.isCancelled {
            flagsChanged(hub.system.flags())
            try? await Task.sleep(for: .milliseconds(40))
        }
    }

    private func flagsChanged(_ flags: CGEventFlags) {
        guard let hold, !hold.isPinned, !hold.wasReleased, !flags.isSuperset(of: heldFlags(hold.trigger)) else { return }
        self.hold?.wasReleased = true
        if hold.model != nil { choose() }
    }

    /// The same press can arrive as a shortcut and through the tap, in any
    /// order. It's new only to the one that has reported the most.
    private func isNewPress(_ source: Source) -> Bool {
        guard hold != nil else { return false }
        hold!.seen[source, default: 0] += 1
        guard hold!.seen[source]! > hold!.counted else { return false }
        hold!.counted += 1
        return true
    }

    private func step(_ steps: Int, wraps: Bool = true) {
        guard hold?.model != nil else {
            hold?.steps += steps
            return
        }
        change { $0.move(steps, wraps: wraps) }
    }

    private func change(byPointer: Bool = false, _ body: (inout SwitcherSession) -> Void) {
        guard let model = hold?.model else { return }
        if !byPointer {
            hold?.hasPointed = false
            hold?.pointer = hub.system.pointer()
        }
        let old = model.session.selected
        body(&model.session)
        if model.session.selected != old, hold?.isShown == true, let name = model.session.selection?.spokenLabel {
            presenter.announce(name)
        }
    }

    private func key(_ code: UInt16, isShifted: Bool, isRepeat: Bool) {
        guard let hold else { return }
        let key = SwitcherKey.read(
            code, name: keyName(code), isShifted: isShifted, trigger: hold.trigger.keyCode,
            isSearching: hold.model?.session.isSearching ?? false, hasKeys: options.value.hasKeys
        )
        switch key {
        case .move(let steps):
            // Shortcuts don't repeat and arrows aren't one: only the tap
            // reports those.
            if isRepeat || code != hold.trigger.keyCode || isNewPress(.tap) { step(steps, wraps: !isRepeat) }
        case .row(let rows): change { [columns = hold.model?.layout.columns ?? 1] in $0.moveRow(rows, columns: columns) }
        case .cancel: cancel()
        case .choose: if !isRepeat { choose() }
        case .search:
            // Typing needs both hands: the keys can be let go from here on.
            guard hold.model != nil else { return }
            self.hold?.isPinned = true
            change { $0.startSearch() }
        case .type(let text): change { $0.type(text) }
        case .delete: change { $0.deleteBackward() }
        case .close, .quit, .minimize, .hide:
            if !isRepeat, let window = hold.model?.session.selection { act(key, on: window) }
        case .ignore: break
        }
    }

    /// Only once the pointer really moves: the list often opens right
    /// under it, and can scroll under it.
    private func point(at window: AppWindow) {
        guard let hold, options.value.followsPointer else { return }
        if !hold.hasPointed {
            guard hold.pointer.distance(to: hub.system.pointer()) > 3 else { return }
            self.hold?.hasPointed = true
        }
        change(byPointer: true) { $0.select(window.id) }
    }

    // MARK: Acting on a window

    private func act(_ key: SwitcherKey, on window: AppWindow) {
        guard let hold else { return }
        let system = hub.system, number = hold.number
        switch key {
        case .quit: _ = system.quit(window.app.pid)
        case .hide: if window.isHidden { system.unhide(window.app.pid) } else { system.hide(window.app.pid) }
        default:
            guard let handle = window.handle else { return }
            Task {
                await WindowWork.inOrder {
                    _ = key == .close ? system.access.close(handle) : system.access.setMinimized(!window.isMinimized, handle)
                }
            }
        }
        tasks.append(Task { [weak self] in
            // Closing and quitting take a moment, or an answer to "Save?".
            for wait in [250, 600, 1200] {
                try? await Task.sleep(for: .milliseconds(wait))
                guard !Task.isCancelled, let self, let hold = self.hold, hold.number == number else { return }
                await self.refresh(hold)
            }
        })
    }

    private func refresh(_ old: Hold) async {
        let fresh = await windows(for: old)
        guard let hold, hold.number == old.number, let model = hold.model else { return }
        guard !fresh.isEmpty else { return cancel() }
        let count = model.session.all.count
        change { $0.refresh(fresh) }
        guard fresh.count != count else { return }
        model.layout = layout(fresh.count, hold)
        if hold.isShown { show() }
        updatePictures()
    }

    // MARK: Closing

    private func choose(_ window: AppWindow? = nil) {
        guard let hold else { return }
        var window = window ?? hold.model?.session.selection
        end()
        guard let chosen = window else { return }
        tracker.note(window: chosen.windowID, pid: chosen.app.pid)
        // An app comes forward with all of its windows, as from the Dock.
        if options.value.entries == .apps, hold.scope == .everything, !chosen.isMinimized { window?.handle = nil }
        if let window { hub.activator.activate(window) }
    }

    func cancel() {
        guard hold != nil else { return }
        end()
    }

    private func end() {
        hold = nil
        for task in tasks { task.cancel() }
        tasks = []
        pictures?.cancel()
        pictures = nil
        presenter.hide()
        let isKeyDown = shared.withLock { state in
            state.isOpen = false
            state.panel = nil
            return !state.down.isEmpty
        }
        guard isKeyDown else { return hub.taps.remove(.switcher) }
        hub.taps.remove(.switcher, from: .clicks)
        let number = number
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            if self?.number == number { self?.stopListening() }
        }
    }

    var settingsView: AnyView? {
        options.load()
        // Once: the options read these, so setting them on every drawing
        // would ask for another, without end.
        if !hasShortcuts { loadShortcuts() }
        return AnyView(AppSwitcherSettings(
            module: self, options: options, canTakeCommandTab: takeover.isAvailable, canCapture: hub.system.canCapture()
        ))
    }
}
