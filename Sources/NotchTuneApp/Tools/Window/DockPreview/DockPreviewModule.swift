// Ported from Vorssaint (Services/DockPreview/DockPreviewService.swift, DockPreviewSupport.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import SwiftUI

struct DockPreviewOptions: WindowOptionSet {
    static let delays = 100.0...1500.0

    var delay = 250.0
    var showsPictures = true
    var size = PreviewSize.medium
    var showsMinimized = true
    var onlyThisSpace = false
    var excluded: [String] = []

    init() {}

    init(from store: OptionStore) {
        delay = store.number("delay", 250, in: Self.delays)
        showsPictures = store.bool("showsPictures", true)
        size = store.choice("size", .medium)
        showsMinimized = store.bool("showsMinimized", true)
        onlyThisSpace = store.bool("onlyThisSpace", false)
        excluded = store.apps("excluded")
    }

    func save(to store: OptionStore) {
        store.set("delay", delay)
        store.set("showsPictures", showsPictures)
        store.set("size", size.rawValue)
        store.set("showsMinimized", showsMinimized)
        store.set("onlyThisSpace", onlyThisSpace)
        store.set("excluded", excluded)
    }
}

enum DockPreviewGeometry {
    static let gap: CGFloat = 8
    static let margin: CGFloat = 8
    /// Slack around the panel, so grazing its edge doesn't close it.
    static let slack: CGFloat = 8

    /// Beside the icon, away from the Dock, and inside the screen.
    static func panelFrame(icon: CGRect, size: CGSize, screen: WindowScreen, layout: DockLayout) -> CGRect {
        let area = screen.frame.insetBy(dx: margin, dy: margin)
        let size = CGSize(width: min(size.width, area.width), height: min(size.height, area.height))
        func inside(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat { min(max(value, low), max(low, high)) }
        // The Dock reports its icons' depth wrong on some systems and while
        // it slides; a Dock that stays put is better measured by the space
        // it takes from the screen.
        let depth = layout.tileSize + 22
        let x: CGFloat, y: CGFloat
        switch layout.edge {
        case .bottom:
            let dock = layout.hidesItself ? screen.frame.maxY - depth : min(screen.visibleFrame.maxY, screen.frame.maxY - 20)
            x = inside(icon.midX - size.width / 2, area.minX, area.maxX - size.width)
            y = inside(dock - gap - size.height, area.minY, area.maxY - size.height)
        case .left:
            let dock = layout.hidesItself ? screen.frame.minX + depth : max(screen.visibleFrame.minX, screen.frame.minX + 20)
            x = inside(dock + gap, area.minX, area.maxX - size.width)
            y = inside(icon.midY - size.height / 2, area.minY, area.maxY - size.height)
        case .right:
            let dock = layout.hidesItself ? screen.frame.maxX - depth : min(screen.visibleFrame.maxX, screen.frame.maxX - 20)
            x = inside(dock - gap - size.width, area.minX, area.maxX - size.width)
            y = inside(icon.midY - size.height / 2, area.minY, area.maxY - size.height)
        }
        return CGRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
    }

    /// The way from the icon to the panel. Only as wide as the icon: the
    /// union of both would swallow the neighboring icons.
    static func corridor(icon: CGRect, panel: CGRect, edge: DockEdge) -> CGRect {
        switch edge {
        case .bottom:
            return CGRect(x: icon.minX - 12, y: panel.maxY - 4, width: icon.width + 24, height: max(0, icon.maxY - panel.maxY + 40))
        case .left:
            return CGRect(x: icon.minX - 40, y: icon.minY - 12, width: max(0, panel.minX + 4 - icon.minX + 40), height: icon.height + 24)
        case .right:
            return CGRect(x: panel.maxX - 4, y: icon.minY - 12, width: max(0, icon.maxX - panel.maxX + 44), height: icon.height + 24)
        }
    }
}

@MainActor
@Observable
final class DockPreviewModel {
    let app: RunningApp
    let edge: DockEdge
    let size: PreviewSize
    let showsPictures: Bool
    var windows: [AppWindow]
    let thumbnails: WindowThumbnails?
    /// For still renders.
    var hovered: String?

    init(app: RunningApp, edge: DockEdge, size: PreviewSize, showsPictures: Bool, windows: [AppWindow], thumbnails: WindowThumbnails?) {
        self.app = app
        self.edge = edge
        self.size = size
        self.showsPictures = showsPictures
        self.windows = windows
        self.thumbnails = thumbnails
    }
}

struct DockPreviewActions {
    var open: @MainActor (AppWindow) -> Void = { _ in }
    var close: @MainActor (AppWindow) -> Void = { _ in }
    var toggleMinimized: @MainActor (AppWindow) -> Void = { _ in }
}

@MainActor
protocol DockPreviewPresenting: AnyObject {
    /// `maximum` limits the panel to the screen; returns the size it wants.
    func prepare(_ model: DockPreviewModel, maximum: CGSize, actions: DockPreviewActions) -> CGSize
    func show(_ frame: CGRect)
    func hide()
}

/// Rest the pointer on a running app's Dock icon to see its windows.
@MainActor
final class DockPreviewModule: ToolModule {
    let id = ToolFeatureID.dockPreview
    private let hub: WindowHub
    private let presenter: any DockPreviewPresenting
    let options: OptionBox<DockPreviewOptions>
    private let shared = Locked(Shared())
    private var tokens: [(NotificationCenter, NSObjectProtocol)] = []

    private struct Shared: Sendable {
        var screens: [WindowScreen] = []
        var layout = DockLayout()
        var point = CGPoint.zero
        /// A hover is waiting or a panel is up: every move matters.
        var isBusy = false
        var isScheduled = false
        var panel: CGRect?
    }

    private struct Session {
        let icon: DockIcon
        let model: DockPreviewModel
        var panel: CGRect
        var corridor: CGRect
        let screen: WindowScreen
    }

    private var armed: (icon: DockIcon, task: Task<Void, Never>)?
    private var session: Session?
    private var hide: Task<Void, Never>?
    private var pictures: Task<Void, Never>?
    /// The icon that was just clicked: no preview until the pointer leaves it.
    private var dismissed: pid_t?

    init(context: ToolContext, hub: WindowHub, presenter: (any DockPreviewPresenting)? = nil) {
        self.hub = hub
        self.presenter = presenter ?? DockPreviewPanel()
        options = OptionBox(.dockPreview) { context.defaults }
        options.onChange = { [weak self] _ in self?.close() }
    }

    var isShowing: Bool { session != nil }

    func start() {
        guard tokens.isEmpty else { return }
        options.load()
        refresh()
        let centers: [(NotificationCenter, Notification.Name, Bool)] = [
            (hub.system.workspace, NSWorkspace.didActivateApplicationNotification, false),
            (.default, NSApplication.didChangeScreenParametersNotification, true),
            (hub.system.workspace, NSWorkspace.activeSpaceDidChangeNotification, true),
        ]
        tokens = centers.map { center, name, closes in
            (center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refresh()
                    if closes { self?.close() }
                }
            })
        }
        addTaps()
    }

    func stop() {
        hub.taps.remove(.dockPreview)
        for (center, token) in tokens { center.removeObserver(token) }
        tokens = []
        close()
        dismissed = nil
        hub.thumbnails.clear()
        shared.withLock { $0 = Shared() }
    }

    private func refresh() {
        let screens = hub.system.screens(), layout = hub.system.dock.layout()
        shared.withLock {
            $0.screens = screens
            $0.layout = layout
        }
    }

    private func addTaps() {
        let shared = shared
        // Nobody would see the pointer leave: the panel would stay up.
        let lost: @MainActor @Sendable () -> Void = { [weak self] in self?.close() }
        hub.taps.add(.dockPreview, to: .moves, events: [.mouseMoved], onLost: lost) { [weak self] _, event in
            // Nearly every move is nowhere near the Dock, with nothing open:
            // those end here, without waking the main thread.
            let wakes = shared.withLock { state in
                state.point = event.location
                guard !state.isScheduled, state.isBusy || state.layout.isNear(event.location, screens: state.screens) else {
                    return false
                }
                state.isScheduled = true
                return true
            }
            if wakes { Task { @MainActor in await self?.follow() } }
            return event
        }
        hub.taps.add(.dockPreview, to: .clicks, events: [.leftMouseDown, .rightMouseDown], onLost: lost) { [weak self] _, event in
            let state = shared.value
            if state.isBusy, state.panel?.contains(event.location) != true { Task { @MainActor in self?.dismiss() } }
            return event
        }
    }

    // MARK: Following the pointer

    private func follow() async {
        var movedOn = true
        while movedOn {
            let seen = shared.value.point
            await step()
            // The next look comes a few frames later, so a fast mouse costs
            // no more than a slow one. The last move is never missed.
            try? await Task.sleep(for: .milliseconds(30))
            movedOn = shared.withLock { state in
                state.isScheduled = state.point != seen
                    && (state.isBusy || state.layout.isNear(state.point, screens: state.screens))
                return state.isScheduled
            }
        }
    }

    private func step() async {
        guard !tokens.isEmpty else { return }
        let state = shared.value, point = state.point
        if let session, session.panel.insetBy(dx: -DockPreviewGeometry.slack, dy: -DockPreviewGeometry.slack).contains(point) {
            cancelHide()
            disarm()
            return
        }
        var icon: DockIcon?
        if state.layout.isNear(point, screens: state.screens) {
            icon = await WindowWork.run { [dock = hub.system.dock] in dock.icon(at: point) }
            guard !tokens.isEmpty else { return }
        }
        if icon?.app.pid != dismissed { dismissed = nil }
        if let found = icon, found.app.pid == hub.system.ownPID || found.app.pid == dismissed
            || options.value.excluded.contains(found.app.bundleID ?? "") {
            icon = nil
        }
        guard let icon else {
            disarm()
            if let session, !session.corridor.contains(point) { closeSoon() }
            return
        }
        if session?.icon.app.pid == icon.app.pid {
            cancelHide()
            disarm()
            return
        }
        cancelHide()
        arm(icon)
    }

    /// Waits for the pointer to rest. With a panel already up, moving along
    /// the Dock hands it over quickly.
    private func arm(_ icon: DockIcon) {
        guard armed?.icon.app.pid != icon.app.pid else { return }
        disarm()
        let wait = session == nil ? options.value.delay : 90
        armed = (icon, Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(wait)))
            guard let self, !Task.isCancelled else { return }
            let windows = await self.windows(of: icon.app.pid)
            let point = self.shared.value.point
            let current = await WindowWork.run { [dock = self.hub.system.dock] in dock.icon(at: point) }
            guard !Task.isCancelled else { return }
            self.armed = nil
            // Gone by now, or the Dock didn't say: the next move starts over.
            guard current?.app.pid == icon.app.pid else { return self.updateBusy() }
            self.open(icon, windows)
        })
        updateBusy()
    }

    private func disarm() {
        guard let armed else { return }
        armed.task.cancel()
        self.armed = nil
        updateBusy()
    }

    private func windows(of pid: pid_t) async -> [AppWindow] {
        let options = options.value
        return Array(await WindowCatalog.list(hub.system, only: pid).filter { window in
            window.handle != nil && (options.showsMinimized || !window.isMinimized)
                && (!options.onlyThisSpace || !window.isElsewhere)
        }.prefix(12))
    }

    private func open(_ icon: DockIcon, _ windows: [AppWindow]) {
        let state = shared.value
        guard !windows.isEmpty, let screen = state.screens.containing(icon.frame.center) ?? state.screens.containing(state.point) else {
            return close()
        }
        pictures?.cancel()
        let options = options.value
        let model = DockPreviewModel(
            app: icon.app, edge: state.layout.edge, size: options.size,
            showsPictures: options.showsPictures && hub.system.canCapture(), windows: windows, thumbnails: hub.thumbnails
        )
        present(Session(icon: icon, model: model, panel: .zero, corridor: .zero, screen: screen))
        if model.showsPictures {
            pictures = hub.thumbnails.keepFresh(windows.filter { !$0.isElsewhere }, maxPixels: options.size.width * 2.5)
        }
    }

    private func present(_ next: Session) {
        var next = next
        let layout = shared.value.layout, area = next.screen.visibleFrame
        let size = presenter.prepare(
            next.model, maximum: CGSize(width: area.width - 24, height: area.height - 24),
            actions: DockPreviewActions(
                open: { [weak self] in self?.choose($0) }, close: { [weak self] in self?.closeWindow($0) },
                toggleMinimized: { [weak self] in self?.toggleMinimized($0) }
            )
        )
        next.panel = DockPreviewGeometry.panelFrame(icon: next.icon.frame, size: size, screen: next.screen, layout: layout)
        next.corridor = DockPreviewGeometry.corridor(icon: next.icon.frame, panel: next.panel, edge: layout.edge)
        session = next
        presenter.show(next.panel)
        updateBusy()
    }

    private func updateBusy() {
        let isBusy = armed != nil || session != nil, panel = session?.panel
        shared.withLock {
            $0.isBusy = isBusy
            $0.panel = panel
        }
    }

    // MARK: Closing

    private func closeSoon() {
        guard hide == nil else { return }
        hide = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled else { return }
            self?.close()
        }
    }

    private func cancelHide() {
        hide?.cancel()
        hide = nil
    }

    private func dismiss() {
        dismissed = session?.icon.app.pid ?? armed?.icon.app.pid
        close()
    }

    func close() {
        cancelHide()
        disarm()
        pictures?.cancel()
        pictures = nil
        guard session != nil else { return }
        session = nil
        presenter.hide()
        updateBusy()
    }

    // MARK: Cards

    private func choose(_ window: AppWindow) {
        close()
        hub.activator.activate(window)
    }

    private func closeWindow(_ window: AppWindow) {
        guard let handle = window.handle else { return }
        change(window.app.pid) { [access = hub.system.access] in access.close(handle) }
    }

    private func toggleMinimized(_ window: AppWindow) {
        guard let handle = window.handle else { return }
        change(window.app.pid) { [access = hub.system.access] in access.setMinimized(!window.isMinimized, handle) }
    }

    /// Changes a window, then shows what became of it. A window that asks to
    /// save first is still there, and stays in the list.
    private func change(_ pid: pid_t, _ work: @escaping @Sendable () -> Bool) {
        Task { [weak self] in
            _ = await WindowWork.inOrder(work)
            for wait in [250, 500] {
                try? await Task.sleep(for: .milliseconds(wait))
                guard let self, self.session?.icon.app.pid == pid else { return }
                let fresh = await self.windows(of: pid)
                guard let session = self.session, session.icon.app.pid == pid else { return }
                guard !fresh.isEmpty else { return self.close() }
                // In place, so nothing moves under the pointer.
                let old = session.model.windows.map(\.id)
                let next = fresh.sorted { (old.firstIndex(of: $0.id) ?? .max) < (old.firstIndex(of: $1.id) ?? .max) }
                guard next != session.model.windows else { continue }
                session.model.windows = next
                self.present(session)
            }
        }
    }

    var settingsView: AnyView? {
        options.load()
        return AnyView(DockPreviewSettings(options: options, canCapture: hub.system.canCapture()))
    }
}

// MARK: - Panel

@MainActor
final class DockPreviewPanel: DockPreviewPresenting {
    private var panel: WindowPanel?

    func prepare(_ model: DockPreviewModel, maximum: CGSize, actions: DockPreviewActions) -> CGSize {
        let panel = panel ?? WindowPanel()
        panel.acceptsMouseMovedEvents = true
        self.panel = panel
        return panel.setView(DockPreviewView(model: model, maximum: maximum, actions: actions), maximum: maximum)
    }

    func show(_ frame: CGRect) {
        panel?.place(frame)
        panel?.orderFrontRegardless()
    }

    func hide() {
        panel?.orderOut(nil)
        panel = nil
    }
}

struct DockPreviewView: View {
    let model: DockPreviewModel
    var maximum = CGSize(width: 1400, height: 800)
    var actions = DockPreviewActions()

    private static let spacing: CGFloat = 6
    private static let padding: CGFloat = 8

    private var isVertical: Bool { model.edge != .bottom || !model.showsPictures }

    var body: some View {
        let cards = ForEach(model.windows) { window in
            if model.showsPictures {
                DockPreviewCard(model: model, window: window, actions: actions)
            } else {
                DockPreviewRow(model: model, window: window, actions: actions)
            }
        }
        Group {
            if isVertical {
                scroller(.vertical, limit: maximum.height) { VStack(spacing: Self.spacing) { cards } }
            } else {
                scroller(.horizontal, limit: maximum.width) { HStack(spacing: Self.spacing) { cards } }
            }
        }
        .background(WindowPanelSurface(radius: 18))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(model.app.name) windows")
    }

    /// Scrolls only once there are more windows than fit.
    @ViewBuilder
    private func scroller(_ axis: Axis.Set, limit: CGFloat, @ViewBuilder content: () -> some View) -> some View {
        let count = CGFloat(model.windows.count)
        let step = axis == .horizontal
            ? model.size.width + DockPreviewCard.padding * 2
            : (model.showsPictures ? DockPreviewCard.height(model.size) : DockPreviewRow.height)
        let length = count * step + (count - 1) * Self.spacing + Self.padding * 2
        if length > limit {
            ScrollView(axis, showsIndicators: false) { content().padding(Self.padding) }
                .frame(width: axis == .horizontal ? limit : nil, height: axis == .vertical ? limit : nil)
                .fixedSize(horizontal: axis == .vertical, vertical: axis == .horizontal)
        } else {
            content().padding(Self.padding).fixedSize()
        }
    }
}

private struct DockPreviewCard: View {
    static let padding: CGFloat = 6
    static func height(_ size: PreviewSize) -> CGFloat { (size.width * 0.625).rounded() + padding * 2 + 22 }

    let model: DockPreviewModel
    let window: AppWindow
    let actions: DockPreviewActions
    @State private var isPointedAt = false

    private var isHovered: Bool { isPointedAt || model.hovered == window.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            WindowPicture(window: window, image: window.windowID.flatMap { model.thumbnails?.images[$0] }, width: model.size.width)
                .overlay(alignment: .topTrailing) {
                    DockPreviewButtons(window: window, actions: actions).padding(5).opacity(isHovered ? 1 : 0)
                }
            HStack(spacing: 5) {
                Text(window.name)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(V6Palette.paper.opacity(isHovered ? 1 : 0.8))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                WindowStateBadges(window: window)
            }
            .frame(width: model.size.width - 6, height: 16)
            .padding(.horizontal, 3)
        }
        .padding(Self.padding)
        .background {
            RoundedRectangle(cornerRadius: 13, style: .continuous).fill(V6Palette.paper.opacity(isHovered ? 0.13 : 0))
        }
        .dockPreviewInteraction(window, isHovered: $isPointedAt, actions: actions)
    }
}

/// The same without pictures: one line per window.
private struct DockPreviewRow: View {
    static let height: CGFloat = 34

    let model: DockPreviewModel
    let window: AppWindow
    let actions: DockPreviewActions
    @State private var isPointedAt = false

    private var isHovered: Bool { isPointedAt || model.hovered == window.id }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: window.isMinimized ? "minus.rectangle" : "macwindow")
                .font(.system(size: 12))
                .foregroundStyle(V6Palette.paper.opacity(0.55))
                .frame(width: 18)
                .accessibilityHidden(true)
            Text(window.name)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(V6Palette.paper.opacity(isHovered ? 1 : 0.85))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            if isHovered { DockPreviewButtons(window: window, actions: actions) } else { WindowStateBadges(window: window) }
        }
        .padding(.horizontal, 9)
        .frame(width: 270, height: Self.height)
        .background {
            RoundedRectangle(cornerRadius: 11, style: .continuous).fill(V6Palette.paper.opacity(isHovered ? 0.13 : 0))
        }
        .dockPreviewInteraction(window, isHovered: $isPointedAt, actions: actions)
    }
}

private struct DockPreviewButtons: View {
    let window: AppWindow
    let actions: DockPreviewActions

    var body: some View {
        HStack(spacing: 4) {
            if !window.isFullscreen {
                WindowCardButton(
                    symbol: window.isMinimized ? "arrow.up.left.and.arrow.down.right" : "minus",
                    label: window.isMinimized ? "Bring back \(window.name)" : "Minimize \(window.name)"
                ) { actions.toggleMinimized(window) }
            }
            WindowCardButton(symbol: "xmark", label: "Close \(window.name)") { actions.close(window) }
        }
    }
}

private extension View {
    func dockPreviewInteraction(_ window: AppWindow, isHovered: Binding<Bool>, actions: DockPreviewActions) -> some View {
        contentShape(Rectangle())
            .onHover { isHovered.wrappedValue = $0 }
            .onTapGesture { actions.open(window) }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(window.spokenLabel)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { actions.open(window) }
    }
}

// MARK: - Settings

struct DockPreviewSettings: View {
    @Bindable var options: OptionBox<DockPreviewOptions>
    var canCapture = false

    var body: some View {
        WindowSliderRow(
            title: "Delay", subtitle: "How long the pointer rests on an icon first.", value: $options.value.delay,
            range: DockPreviewOptions.delays, label: WindowSliderRow.seconds
        )
        SettingsRowDivider()
        SettingsToggleRow(
            "Show pictures of windows",
            subtitle: canCapture || !options.value.showsPictures
                ? "Off: a plain list of titles." : "A plain list until \(PermissionKind.screenRecording.title) is allowed.",
            isOn: $options.value.showsPictures
        )
        if options.value.showsPictures {
            SettingsPickerRow("Size", selection: $options.value.size, style: .segmented, segments: PreviewSize.segments)
        }
        SettingsRowDivider()
        SettingsToggleRow("Show minimized windows", isOn: $options.value.showsMinimized)
        SettingsToggleRow("Only windows on this desktop", isOn: $options.value.onlyThisSpace)
        SettingsRowDivider()
        WindowAppListRow(title: "Except", subtitle: "No previews for these apps.", apps: $options.value.excluded)
    }
}
