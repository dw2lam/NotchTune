import AppKit
import SwiftUI

enum SnapMode: String, CaseIterable, Sendable { case always, withOption, off }

struct WindowLayoutOptions: WindowOptionSet {
    static let gapChoices: [Double] = [0, 4, 8, 12, 16, 24, 32]

    var snap = SnapMode.always
    var edges = SnapEdges()
    var restoresSize = true
    /// A tap on the trackpad as a dragged window finds a place.
    var taps = true
    /// Off at first: it takes clicks with these modifiers from every app.
    var gesture = false
    var modifiers = GestureModifiers.controlCommand
    var gestureRaises = true
    var repeats = LayoutRepeat.resize
    var gaps = LayoutGaps()
    var excluded: [String] = []

    init() {}

    init(from store: OptionStore) {
        snap = store.choice("snap", .always)
        edges = SnapEdges(
            top: store.choice("edge.top", .maximize), bottom: store.choice("edge.bottom", .thirds),
            sides: store.choice("edge.sides", .half), corners: store.bool("edge.corners", true)
        )
        // 2.6.0 came with the bottom edge off and saved that along with any
        // other option. Turned off since, it stays off.
        if edges.bottom == .off, !store.bool("edge.sections", false) { edges.bottom = .thirds }
        taps = store.bool("snap.taps", true)
        restoresSize = store.bool("restoresSize", true)
        gesture = store.bool("gesture", false)
        modifiers = store.choice("gesture.modifiers", .controlCommand)
        gestureRaises = store.bool("gesture.raises", true)
        repeats = store.choice("repeats", .resize)
        gaps = LayoutGaps(
            inner: store.number("gap.inner", 0, in: 0...64), outer: store.number("gap.outer", 0, in: 0...64)
        )
        excluded = store.apps("excluded")
    }

    func save(to store: OptionStore) {
        store.set("snap", snap.rawValue)
        store.set("edge.top", edges.top.rawValue)
        store.set("edge.bottom", edges.bottom.rawValue)
        store.set("edge.sections", true)
        store.set("edge.sides", edges.sides.rawValue)
        store.set("edge.corners", edges.corners)
        store.set("snap.taps", taps)
        store.set("restoresSize", restoresSize)
        store.set("gesture", gesture)
        store.set("gesture.modifiers", modifiers.rawValue)
        store.set("gesture.raises", gestureRaises)
        store.set("repeats", repeats.rawValue)
        store.set("gap.inner", Double(gaps.inner))
        store.set("gap.outer", Double(gaps.outer))
        store.set("excluded", excluded)
    }
}

/// macOS has edge snapping of its own; with both on, a window snaps twice.
enum SystemTiling {
    static func isOn(_ read: (String) -> Any?) -> Bool {
        guard #available(macOS 15, *) else { return false }
        return ["EnableTilingByEdgeDrag", "EnableTopTilingByEdgeDrag"].contains { (read($0) as? NSNumber)?.boolValue ?? true }
    }

    static func isOn() -> Bool {
        isOn { CFPreferencesCopyAppValue($0 as CFString, "com.apple.WindowManager" as CFString) }
    }

    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.Desktop-Settings.extension")!
}

@MainActor
@Observable
final class WindowLayoutModule: ToolModule {
    let id = ToolFeatureID.windowLayout
    @ObservationIgnored private unowned let context: ToolContext
    @ObservationIgnored private let hub: WindowHub
    @ObservationIgnored private let picker: any LayoutPickerPresenting
    let options: OptionBox<WindowLayoutOptions>
    @ObservationIgnored let engine: LayoutEngine
    @ObservationIgnored private let watcher: WindowDragWatcher
    @ObservationIgnored private let dragger: WindowDragger
    @ObservationIgnored private let snapper: EdgeSnapper
    @ObservationIgnored private var isRunning = false
    /// Shown in Settings; saved by `ToolShortcutCenter`.
    private(set) var shortcuts: [String: ToolShortcut] = [:]
    static let pickerAction = "picker"

    init(
        context: ToolContext, hub: WindowHub, preview: (any SnapPreviewPresenting)? = nil,
        picker: (any LayoutPickerPresenting)? = nil
    ) {
        self.context = context
        self.hub = hub
        self.picker = picker ?? LayoutPickerPanel()
        options = OptionBox(.windowLayout) { context.defaults }
        engine = LayoutEngine(system: hub.system)
        snapper = EdgeSnapper(system: hub.system, engine: engine, preview: preview ?? SnapPreviewPanel())
        watcher = WindowDragWatcher(system: hub.system, taps: hub.taps, snapper: snapper)
        dragger = WindowDragger(system: hub.system, taps: hub.taps, snapper: snapper, activator: hub.activator)
        watcher.allows = { [engine] in engine.allows($0) }
        options.onChange = { [weak self] _ in self?.apply() }
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        options.load()
        loadShortcuts()
        apply()
        for name in LayoutAction.allCases.map(\.rawValue) + [Self.pickerAction] { register(name) }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        hub.shortcuts.removeAll(for: id)
        watcher.stop()
        dragger.stop()
        picker.hide()
        engine.forgetEverything()
    }

    private func apply() {
        guard isRunning else { return }
        let value = options.value
        engine.gaps = value.gaps
        engine.repeats = value.repeats
        engine.excluded = Set(value.excluded)
        dragger.excluded = engine.excluded
        snapper.edges = value.edges
        snapper.restoresSize = value.restoresSize
        snapper.onPlace = value.taps ? { NotchHaptics.perform(.click) } : nil
        if value.snap == .off { watcher.stop() } else { watcher.start(needsOption: value.snap == .withOption) }
        dragger.snap = value.snap
        dragger.raises = value.gestureRaises
        if value.gesture { dragger.start(value.modifiers) } else { dragger.stop() }
    }

    // MARK: Shortcuts

    private func loadShortcuts() {
        shortcuts = [:]
        for name in LayoutAction.allCases.map(\.rawValue) + [Self.pickerAction] {
            shortcuts[name] = ToolShortcutCenter.saved(id, name, in: context.defaults)
        }
    }

    private func register(_ name: String) {
        hub.shortcuts.set("\(id.rawValue).\(name)", shortcuts[name]) { [weak self] in
            guard let self else { return }
            if let action = LayoutAction(rawValue: name) { Task { await self.run(action) } } else { self.showPicker(isClick: false) }
        }
    }

    /// A shortcut never asks for permission, but it doesn't just do nothing.
    private func run(_ action: LayoutAction) async {
        guard await !engine.perform(action) else { return }
        if let problem = await problem(), isRunning { context.notice(problem) }
    }

    func problem() async -> String? { hub.system.isAccessOff() ? needsAccess : await engine.problem() }

    private var needsAccess: String { "Window Layout needs \(PermissionKind.accessibility.title). Allow it in Settings." }

    func setShortcut(_ shortcut: ToolShortcut?, for name: String) {
        ToolShortcutCenter.save(shortcut, id, name, in: context.defaults)
        shortcuts[name] = shortcut
        if isRunning { register(name) }
    }

    /// Fills in the ones the user hasn't chosen.
    func useSuggestedShortcuts() {
        let taken = Set(shortcuts.values)
        for action in LayoutAction.allCases where shortcuts[action.rawValue] == nil {
            guard let suggestion = action.suggestedShortcut, !taken.contains(suggestion) else { continue }
            setShortcut(suggestion, for: action.rawValue)
        }
    }

    func clearShortcuts() {
        for name in Array(shortcuts.keys) { setShortcut(nil, for: name) }
    }

    /// Works as the app it takes over from does: Rectangle's own setup, or
    /// for the others the shortcuts they all come with.
    func adopt(_ app: SimilarApp) -> Adoption? {
        let (oldOptions, oldShortcuts) = (options.value, shortcuts)
        let undo = { [weak self] in
            guard let self else { return }
            options.value = oldOptions
            for action in LayoutAction.allCases { setShortcut(oldShortcuts[action.rawValue], for: action.rawValue) }
        }
        guard app.id == RectangleSetup.bundleID else {
            useSuggestedShortcuts()
            return Adoption(note: "The usual ⌃⌥ shortcuts are set.", undo: undo)
        }
        let setup = RectangleSetup { hub.system.otherAppsOption($0, RectangleSetup.bundleID) }
        options.value = setup.applied(to: options.value)
        // Its picker shortcut stays: Rectangle has none.
        for action in LayoutAction.allCases { setShortcut(setup.shortcuts[action], for: action.rawValue) }
        return Adoption(note: setup.summary, undo: undo)
    }

    // MARK: Picker

    /// Only a click may ask for permission; the shortcut just says what's missing.
    func showPicker(isClick: Bool = true) {
        if isClick {
            guard context.ensurePermissions(for: id) else { return }
        } else if hub.system.isAccessOff() {
            context.notice(needsAccess)
            return
        }
        Task {
            guard let front = await engine.frontWindow() else {
                context.notice("No window to arrange.")
                return
            }
            let hasDisplays = hub.system.screens().count > 1
            let canRestore = engine.record(for: front.window.handle) != nil
            picker.show(app: front.app, hasDisplays: hasDisplays, canRestore: canRestore) { [engine, system = hub.system] action in
                Task {
                    let live = await WindowWork.run { system.access.info(front.window.handle) }
                    await engine.perform(action, on: live ?? front.window)
                }
            }
        }
    }

    var tiles: [ToolTile] {
        [ToolTile(id: "windowLayout.picker", feature: id, title: "Arrange", symbol: "rectangle.split.2x2") { [weak self] in
            self?.showPicker()
        }]
    }

    var settingsView: AnyView? {
        options.load()
        return AnyView(WindowLayoutSettings(
            module: self, options: options, systemAlsoSnaps: SystemTiling.isOn()
        ))
    }
}
