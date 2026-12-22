import AppKit
import SwiftUI

// MARK: - Window

/// A feature's own window: dark, native, closes with Esc or ⌘W. Its views
/// exist only while it's open.
@MainActor
final class AppToolWindow: NSObject, NSWindowDelegate {
    private let title: String
    private let size: CGSize
    private let presents: Bool
    private let content: @MainActor () -> AnyView
    private let onClose: @MainActor () -> Void
    private var window: NSWindow?
    private(set) var isOpen = false

    init(title: String, size: CGSize, presents: Bool,
         onClose: @escaping @MainActor () -> Void = {}, content: @escaping @MainActor () -> AnyView) {
        self.title = title
        self.size = size
        self.presents = presents
        self.onClose = onClose
        self.content = content
    }

    func show(activating: Bool = true) {
        isOpen = true
        guard presents else { return }
        let window = window ?? makeWindow()
        self.window = window
        if activating {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        } else {
            window.orderFrontRegardless()
        }
    }

    func close() {
        if let window { window.close() } else { closed() }
    }

    func windowWillClose(_ notification: Notification) { closed() }

    private func closed() {
        guard isOpen else { return }
        isOpen = false
        window?.delegate = nil
        window = nil
        onClose()
    }

    private func makeWindow() -> NSWindow {
        let window = EscapableWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.title = title
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(SettingsTheme.window)
        window.contentMinSize = CGSize(width: min(size.width, 520), height: 380)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: content().environment(\.colorScheme, .dark))
        window.setContentSize(size)
        window.delegate = self
        window.center()
        return window
    }
}

private final class EscapableWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) { performClose(sender) }
}

/// A module whose tile opens a window. Off or closed, nothing of it runs.
@MainActor
class AppWindowModule: ToolModule {
    let id: ToolFeatureID
    let context: ToolContext
    let services: AppToolServices
    private(set) var isRunning = false
    private var window: AppToolWindow?
    var isWindowOpen: Bool { window?.isOpen ?? false }

    init(_ id: ToolFeatureID, _ context: ToolContext, _ services: AppToolServices) {
        self.id = id
        self.context = context
        self.services = services
    }

    var windowSize: CGSize { CGSize(width: 640, height: 560) }
    var windowContent: AnyView { AnyView(EmptyView()) }
    var tileTitle: String { id.title }
    /// The window closed: cancel what only it wanted.
    func windowClosed() {}
    /// The window is about to show.
    func windowWillOpen() {}
    var settingsView: AnyView? { nil }
    var closedActivity: ToolClosedActivity? { nil }

    func start() { isRunning = true }

    func stop() {
        isRunning = false
        window?.close()
        window = nil
    }

    func prepareForQuit() { stop() }

    var tiles: [ToolTile] {
        [ToolTile(id: "\(id.rawValue).open", feature: id, title: tileTitle, symbol: id.info.symbol) { [weak self] in
            self?.open()
        }]
    }

    func open(activating: Bool = true) {
        guard isRunning else { return }
        let window = window ?? AppToolWindow(
            title: id.title, size: windowSize, presents: services.showsWindows,
            onClose: { [weak self] in self?.windowClosed() },
            content: { [weak self] in self?.windowContent ?? AnyView(EmptyView()) }
        )
        self.window = window
        if !window.isOpen { windowWillOpen() }
        window.show(activating: activating)
    }

    func closeWindow() { window?.close() }

    /// Whether Full Disk Access is on. Never asks.
    var hasFullDiskAccess: Bool {
        context.permissions.refresh()
        return context.permissions.isUsable(.fullDiskAccess)
    }

    func askForFullDiskAccess() { context.ask(for: .fullDiskAccess) }
}

// MARK: - Options

/// A feature's saved options, under `tools.<feature>.`.
@MainActor
struct AppToolOptions {
    let defaults: UserDefaults
    let feature: ToolFeatureID

    func key(_ name: String) -> String { feature.defaultsPrefix + name }
    func bool(_ name: String, _ fallback: Bool) -> Bool { defaults.object(forKey: key(name)) as? Bool ?? fallback }
    func strings(_ name: String) -> [String] { defaults.stringArray(forKey: key(name)) ?? [] }
    func int(_ name: String, _ fallback: Int, allowed: [Int]) -> Int {
        guard let value = defaults.object(forKey: key(name)) as? Int, allowed.contains(value) else { return fallback }
        return value
    }
    func choice<T: RawRepresentable>(_ name: String, _ fallback: T) -> T where T.RawValue == String {
        guard let raw = defaults.string(forKey: key(name)) else { return fallback }
        return T(rawValue: raw) ?? fallback
    }
    func set(_ name: String, _ value: Any?) { defaults.set(value, forKey: key(name)) }
}

// MARK: - Pieces

/// A window's page: title, what it says under it, a scrolling body and a
/// bar of actions.
struct AppToolPage<Accessory: View, Content: View, Footer: View>: View {
    let title: String
    let subtitle: String
    var symbol: String
    @ViewBuilder var accessory: () -> Accessory
    @ViewBuilder var content: () -> Content
    @ViewBuilder var footer: () -> Footer

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(V6Palette.paper.opacity(0.85))
                    .frame(width: 38, height: 38)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(V6Palette.paper.opacity(0.08)))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 17, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(V6Palette.paper.opacity(0.55))
                        .lineLimit(2)
                }
                Spacer(minLength: 12)
                accessory()
            }
            .padding(.horizontal, 20)
            .padding(.top, 34)
            .padding(.bottom, 14)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) { content() }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 18)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            footer()
        }
        .foregroundStyle(V6Palette.paper)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(SettingsTheme.window)
    }
}

/// The strip of actions along a window's bottom edge.
struct AppToolActionBar<Leading: View, Trailing: View>: View {
    @ViewBuilder var leading: () -> Leading
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        VStack(spacing: 0) {
            Rectangle().fill(SettingsTheme.hairline).frame(height: 1)
            HStack(spacing: 10) {
                leading()
                    .font(.system(size: 12))
                    .foregroundStyle(V6Palette.paper.opacity(0.6))
                    .monospacedDigit()
                Spacer(minLength: 12)
                trailing()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
    }
}

struct AppToolButton: View {
    enum Kind { case primary, plain, destructive }
    let title: String
    var symbol: String?
    var kind: Kind = .plain
    var label: String?
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled

    init(_ title: String, symbol: String? = nil, kind: Kind = .plain, label: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.kind = kind
        self.label = label
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol).font(.system(size: 10.5, weight: .semibold)) }
                Text(title).lineLimit(1)
            }
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(ink)
            .padding(.horizontal, 12)
            .padding(.vertical, 5.5)
            .background(Capsule().fill(fill))
            .contentShape(Capsule())
            .fixedSize()
        }
        .buttonStyle(NotchPlainButtonStyle())
        .opacity(isEnabled ? 1 : 0.4)
        .onHover { isHovered = $0 }
        .accessibilityLabel(label ?? title)
    }

    private var ink: Color {
        switch kind {
        case .primary: V6Palette.ink
        case .plain: V6Palette.paper.opacity(0.9)
        case .destructive: IslandDesignPalette.Status.waitingForApproval
        }
    }

    private var fill: Color {
        switch kind {
        case .primary: V6Palette.paper.opacity(isHovered ? 1 : 0.9)
        case .plain: V6Palette.paper.opacity(isHovered ? 0.18 : 0.12)
        case .destructive: IslandDesignPalette.Status.waitingForApproval.opacity(isHovered ? 0.26 : 0.17)
        }
    }
}

/// A small round button with only a symbol.
struct AppToolIconButton: View {
    let symbol: String
    let label: String
    var size: CGFloat = 24
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.44, weight: .semibold))
                .foregroundStyle(V6Palette.paper.opacity(isHovered ? 1 : 0.65))
                .frame(width: size, height: size)
                .background(Circle().fill(V6Palette.paper.opacity(isHovered ? 0.14 : 0.07)))
                .contentShape(Circle())
        }
        .buttonStyle(NotchPlainButtonStyle())
        .opacity(isEnabled ? 1 : 0.4)
        .onHover { isHovered = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}

struct AppToolCheckbox: View {
    enum State { case off, some, on }
    let state: State
    let label: String
    let toggle: () -> Void

    init(_ label: String, state: State, toggle: @escaping () -> Void) {
        self.label = label
        self.state = state
        self.toggle = toggle
    }

    init(_ label: String, isOn: Bool, toggle: @escaping () -> Void) {
        self.init(label, state: isOn ? .on : .off, toggle: toggle)
    }

    var body: some View {
        Button(action: toggle) {
            let shape = RoundedRectangle(cornerRadius: 4.5, style: .continuous)
            shape.fill(state == .off ? Color.clear : SettingsTheme.accent)
                .overlay(shape.strokeBorder(V6Palette.paper.opacity(state == .off ? 0.35 : 0), lineWidth: 1.2))
                .overlay {
                    if state != .off {
                        Image(systemName: state == .on ? "checkmark" : "minus")
                            .font(.system(size: 9, weight: .heavy))
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: 16, height: 16)
                .padding(4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(state == .on ? "Selected" : state == .some ? "Partly selected" : "Not selected")
        .accessibilityAddTraits(state == .on ? .isSelected : [])
    }
}

/// Rows in one soft card, with a hairline between them.
struct AppToolRows<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content() }
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
                shape.fill(V6Palette.paper.opacity(0.055))
                    .overlay(shape.strokeBorder(V6Palette.paper.opacity(0.07), lineWidth: 0.5))
            }
    }
}

struct AppToolRowDivider: View {
    var inset: CGFloat = 14
    var body: some View {
        Rectangle().fill(V6Palette.paper.opacity(0.06)).frame(height: 0.5).padding(.leading, inset)
            .accessibilityHidden(true)
    }
}

struct AppToolSectionTitle: View {
    let title: String
    var detail: String?
    init(_ title: String, detail: String? = nil) {
        self.title = title
        self.detail = detail
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(V6Palette.paper.opacity(0.85))
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if let detail {
                Text(detail).font(.system(size: 11)).monospacedDigit().foregroundStyle(V6Palette.paper.opacity(0.5))
            }
        }
        .padding(.horizontal, 2)
        .padding(.top, 4)
    }
}

/// A line that explains something, with an action when there is one.
struct AppToolNote<Action: View>: View {
    var symbol = "info.circle"
    var isWarning = false
    let text: String
    @ViewBuilder var action: () -> Action

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(isWarning ? IslandDesignPalette.Status.waitingAggregate : V6Palette.paper.opacity(0.55))
                .accessibilityHidden(true)
            Text(text)
                .font(.system(size: 11.5))
                .foregroundStyle(V6Palette.paper.opacity(0.75))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            action()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(V6Palette.paper.opacity(0.04)))
    }
}

extension AppToolNote where Action == EmptyView {
    init(_ text: String, symbol: String = "info.circle", isWarning: Bool = false) {
        self.init(symbol: symbol, isWarning: isWarning, text: text) { EmptyView() }
    }
}

/// The middle of a window with nothing to list yet.
struct AppToolPlaceholder<Action: View>: View {
    let symbol: String
    let title: String
    let text: String
    var isBusy = false
    @ViewBuilder var action: () -> Action

    var body: some View {
        VStack(spacing: 12) {
            Group {
                if isBusy {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: 26, weight: .light))
                        .foregroundStyle(V6Palette.paper.opacity(0.5))
                }
            }
            .frame(height: 34)
            .accessibilityHidden(true)
            VStack(spacing: 4) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Text(text)
                    .font(.system(size: 12))
                    .foregroundStyle(V6Palette.paper.opacity(0.55))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            action()
        }
        .frame(maxWidth: 400)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 60)
    }
}

/// What a confirmation is about to act on.
struct AppToolConfirmRow: Identifiable, Equatable {
    let id: String
    let title: String
    let detail: String
    var value = ""
}

/// The last look before something is changed: every item, then the action.
/// Drawn over the window it belongs to.
struct AppToolConfirmation: View {
    let title: String
    let message: String
    var rows: [AppToolConfirmRow] = []
    let action: String
    var isDestructive = true
    let cancel: () -> Void
    let confirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: 15, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(V6Palette.paper.opacity(0.65))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !rows.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(rows) { row in
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(row.title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                                    Text(row.detail)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(V6Palette.paper.opacity(0.45))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer(minLength: 8)
                                Text(row.value)
                                    .font(.system(size: 11.5)).monospacedDigit()
                                    .foregroundStyle(V6Palette.paper.opacity(0.7))
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .accessibilityElement(children: .combine)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .frame(height: min(CGFloat(rows.count) * 42 + 8, 250))
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(V6Palette.paper.opacity(0.05)))
            }
            HStack(spacing: 8) {
                Spacer()
                AppToolButton("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                AppToolButton(action, kind: isDestructive ? .destructive : .primary, action: confirm)
            }
        }
        .padding(18)
        .frame(width: 440)
        .foregroundStyle(V6Palette.paper)
        .background {
            let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
            shape.fill(Color(red: 0.115, green: 0.11, blue: 0.105))
                .overlay(shape.strokeBorder(V6Palette.paper.opacity(0.12), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.5), radius: 24, y: 10)
        }
    }
}

extension View {
    /// Shows `sheet` over the window, dimming what's behind.
    func appToolSheet(isShown: Bool, @ViewBuilder sheet: () -> some View) -> some View {
        overlay {
            if isShown {
                ZStack {
                    Color.black.opacity(0.55).contentShape(Rectangle())
                        .accessibilityHidden(true)
                    sheet().padding(20)
                }
                .transition(.opacity)
            }
        }
    }

    /// Takes files dropped on it.
    func appToolDrop(isTargeted: Binding<Bool>, _ receive: @escaping @MainActor ([String]) -> Void) -> some View {
        dropDestination(for: URL.self) { urls, _ in
            let paths = urls.filter(\.isFileURL).map(\.path)
            guard !paths.isEmpty else { return false }
            receive(paths)
            return true
        } isTargeted: { isTargeted.wrappedValue = $0 }
    }
}

/// An app's icon, read only while its row is on screen.
struct AppToolIcon: View {
    let path: String
    var size: CGFloat = 28

    var body: some View {
        Image(nsImage: NSWorkspace.shared.icon(forFile: path))
            .resizable()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// A search field in the island's style.
struct AppToolSearchField: View {
    let prompt: String
    @Binding var text: String
    var onSubmit: () -> Void = {}

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(V6Palette.paper.opacity(0.45))
                .accessibilityHidden(true)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .onSubmit(onSubmit)
                .accessibilityLabel(prompt)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
        .background(Capsule().fill(V6Palette.paper.opacity(0.07)))
    }
}
