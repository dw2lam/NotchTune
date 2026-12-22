import SwiftUI
import UniformTypeIdentifiers

/// The panel on its own, floating.
struct QuickPanelFloatingView: View {
    let module: QuickPanelModule
    let store: QuickPanelStore

    var body: some View {
        QuickPanelGrid(module: module, store: store, isFloating: true)
            .padding(.horizontal, QuickPanelLayout.padding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(LaunchPlate())
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

/// The pinned grid, with recent apps under it if they're wanted. The same in
/// the floating panel and in the notch.
struct QuickPanelGrid: View {
    let module: QuickPanelModule
    let store: QuickPanelStore
    var isFloating = false
    /// On screen in the notch. The floating panel looks for its files itself.
    var isLive = false
    private var isEditing: Bool { store.isEditing }
    @State private var dragged: UUID?
    @State private var isDropTarget = false
    @State private var link: String?

    var body: some View {
        let pinned = module.pinned, recent = module.recent
        VStack(alignment: .leading, spacing: 0) {
            header
            if pinned.isEmpty {
                empty
            } else if isFloating, QuickPanelLayout.rows(pinned.count, store.columns) > QuickPanelLayout.maxRows {
                ScrollView { grid(pinned) }
                    .frame(height: CGFloat(QuickPanelLayout.maxRows) * QuickPanelLayout.cell.height)
            } else {
                grid(pinned)
            }
            if !recent.isEmpty {
                Text("Recent apps")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(V6Palette.paper.opacity(0.45))
                    .padding(.leading, 6)
                    .frame(height: QuickPanelLayout.sectionTitle)
                grid(recent)
            }
        }
        .foregroundStyle(V6Palette.paper)
        .contentShape(Rectangle())
        .task(id: isLive ? module.files : []) { if isLive { await module.checkFiles() } }
        .onDrop(of: [.utf8PlainText, .fileURL, .url], isTargeted: $isDropTarget) { providers in
            if dragged != nil {
                dragged = nil
                return true
            }
            Self.load(providers) { store.add($0) }
            return true
        }
        .overlay {
            if isDropTarget, dragged == nil {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(V6Palette.paper.opacity(0.35), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    .allowsHitTesting(false)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            if let link {
                TextField("example.com", text: Binding(get: { link }, set: { self.link = $0 }))
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(V6Palette.paper.opacity(0.09)))
                    .onSubmit(addLink)
                    .accessibilityLabel("Link to pin")
                button("checkmark", "Pin link", action: addLink)
                button("xmark", "Cancel") { self.link = nil }
            } else {
                HStack(spacing: 6) {
                    if !isFloating {
                        Image(systemName: "square.grid.3x2")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(V6Palette.paper.opacity(0.55))
                    }
                    Text("Quick Panel")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(V6Palette.paper.opacity(0.85))
                }
                .padding(.leading, isFloating ? 6 : 0)
                Spacer()
                if !store.pins.isEmpty {
                    button(isEditing ? "checkmark" : "pencil", isEditing ? "Done" : "Edit pins") { store.isEditing.toggle() }
                }
                Menu {
                    Button("App…") { choose(apps: true) }
                    Button("File or Folder…") { choose(apps: false) }
                    Button("Link…") { link = "" }
                    if !module.availableTiles.isEmpty {
                        Menu("Tool") {
                            ForEach(module.availableTiles) { tile in
                                Button(tile.title) { store.add([LaunchTarget(kind: .tile, value: tile.id)]) }
                            }
                        }
                    }
                } label: {
                    Image(systemName: "plus").font(.system(size: 11, weight: .semibold))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(width: 24, height: 24)
                .disabled(store.pins.count >= QuickPanelStore.maxPins)
                .accessibilityLabel("Pin something")
                // It stays open while something is dragged in, so it needs a
                // way out that isn't a click elsewhere.
                if isFloating, isEditing || store.pins.isEmpty { button("xmark", "Close") { module.close() } }
            }
        }
        .frame(height: isFloating ? QuickPanelLayout.header : 24)
    }

    private var empty: some View {
        VStack(spacing: 6) {
            Image(systemName: "square.grid.3x2").font(.system(size: 20)).foregroundStyle(V6Palette.paper.opacity(0.35))
            Text("Drop apps, files or links here, or press +")
                .font(.system(size: 12))
                .foregroundStyle(V6Palette.paper.opacity(0.5))
        }
        .frame(maxWidth: .infinity)
        .frame(height: QuickPanelLayout.emptyHeight - 8)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(V6Palette.paper.opacity(0.14), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
        }
        .padding(.bottom, 8)
    }

    private func grid(_ tiles: [QuickPanelModule.Tile]) -> some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: store.columns), spacing: 0
        ) {
            ForEach(tiles) { cell($0) }
        }
    }

    @ViewBuilder
    private func cell(_ tile: QuickPanelModule.Tile) -> some View {
        let view = QuickPanelCell(tile: tile, isEditing: isEditing && tile.pin != nil) {
            if let pin = tile.pin { store.remove(pin) }
        } run: {
            module.run(tile)
        }
        .contextMenu { menu(tile) }
        if let pin = tile.pin {
            view
                .opacity(dragged == pin ? 0.35 : 1)
                // A drag let go outside the panel never reports back; the
                // next plain hover shows it's over.
                .onHover { if $0 { dragged = nil } }
                .onDrag {
                    dragged = pin
                    // Kept to this app, so no other takes it for text.
                    let provider = NSItemProvider()
                    provider.registerDataRepresentation(forTypeIdentifier: UTType.utf8PlainText.identifier, visibility: .ownProcess) {
                        $0(Data(pin.uuidString.utf8), nil)
                        return nil
                    }
                    return provider
                }
                .onDrop(of: [.utf8PlainText, .fileURL, .url], delegate: QuickPanelDrop(target: pin, store: store, dragged: $dragged))
                .accessibilityAction(named: "Move earlier") { store.move(pin, by: -1) }
                .accessibilityAction(named: "Move later") { store.move(pin, by: 1) }
                .accessibilityAction(named: "Remove") { store.remove(pin) }
        } else {
            view
        }
    }

    @ViewBuilder
    private func menu(_ tile: QuickPanelModule.Tile) -> some View {
        Button("Open") { module.run(tile) }.disabled(tile.isMissing)
        if tile.target.path != nil { Button("Show in Finder") { module.reveal(tile) }.disabled(tile.isMissing) }
        Divider()
        if let pin = tile.pin {
            Button("Remove") { store.remove(pin) }
        } else {
            Button("Pin") { store.add([LaunchTarget.path(tile.target.value)]) }
        }
    }

    private func button(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(V6Palette.paper.opacity(0.65))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(NotchPlainButtonStyle())
        .help(label)
        .accessibilityLabel(label)
    }

    private func addLink() {
        if let url = LaunchURL.normalized(link ?? "") { store.add([LaunchTarget(kind: .url, value: url)]) }
        link = nil
    }

    /// The open panel takes the keyboard, which closes the floating panel;
    /// it comes back with what was picked.
    private func choose(apps: Bool) {
        if isFloating { module.close() }
        LaunchAddMenu.choose(apps: apps) { store.add($0) }
        if isFloating { module.open() }
    }

    /// Reads dropped files and links, then hands them over in one go.
    static func load(_ providers: [NSItemProvider], then add: @escaping @MainActor ([LaunchTarget]) -> Void) {
        Task { @MainActor in
            var targets: [LaunchTarget] = []
            for provider in providers where provider.canLoadObject(ofClass: URL.self) {
                let url: URL? = await withCheckedContinuation { continuation in
                    _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
                }
                if let target = url.flatMap(LaunchTarget.url) { targets.append(target) }
            }
            add(targets)
        }
    }
}

private struct QuickPanelDrop: DropDelegate {
    let target: UUID
    let store: QuickPanelStore
    @Binding var dragged: UUID?

    func dropEntered(info: DropInfo) {
        if let dragged { withAnimation(.easeOut(duration: 0.16)) { store.move(dragged, to: target) } }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: dragged == nil ? .copy : .move) }

    func performDrop(info: DropInfo) -> Bool {
        if dragged != nil {
            dragged = nil
        } else {
            let target = target, store = store
            QuickPanelGrid.load(info.itemProviders(for: [.fileURL, .url])) { store.add($0, before: target) }
        }
        return true
    }
}

private struct QuickPanelCell: View {
    let tile: QuickPanelModule.Tile
    let isEditing: Bool
    let remove: () -> Void
    let run: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button { if !isEditing { run() } } label: {
            VStack(spacing: 6) {
                LaunchIconView(icon: tile.icon, size: 40)
                Text(tile.title)
                    .font(.system(size: 11))
                    .foregroundStyle(V6Palette.paper.opacity(0.8))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.horizontal, 5)
            .frame(maxWidth: .infinity)
            .frame(height: QuickPanelLayout.cell.height - 4)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(V6Palette.paper.opacity(isHovered ? 0.09 : 0)))
            .opacity(tile.isMissing ? 0.4 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(NotchPlainButtonStyle())
        .frame(height: QuickPanelLayout.cell.height)
        .onHover { isHovered = $0 }
        .help(tile.isMissing ? "\(tile.title) isn't available" : tile.title)
        .accessibilityLabel(tile.isMissing ? "\(tile.title), not available" : tile.title)
        .overlay(alignment: .topTrailing) {
            if isEditing {
                Button(action: remove) {
                    Image(systemName: "minus.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(V6Palette.ink, V6Palette.paper)
                        .font(.system(size: 15))
                        .padding(4)
                }
                .buttonStyle(NotchPlainButtonStyle())
                .accessibilityLabel("Remove \(tile.title)")
                .padding(.trailing, 6)
            }
        }
    }
}

struct QuickPanelSettingsView: View {
    let module: QuickPanelModule
    let store: QuickPanelStore
    @State private var shortcut: ToolShortcut?

    init(module: QuickPanelModule, store: QuickPanelStore) {
        self.module = module
        self.store = store
        store.load()
        _shortcut = State(initialValue: module.shortcut)
    }

    var body: some View {
        ToolShortcutRow(
            title: "Open the quick panel", subtitle: "Appears at the pointer. It's also a tile in the Tools tab.",
            name: QuickPanelModule.shortcutName, shortcut: shortcut
        ) {
            shortcut = $0
            module.setShortcut($0)
        }
        SettingsRowDivider()
        SettingsPickerRow(
            "Columns", selection: Binding(get: { store.columns }, set: { store.setColumns($0) }), style: .segmented,
            segments: QuickPanelStore.columnChoices.map { SettingsSegment($0, "\($0)") }
        )
        SettingsRowDivider()
        SettingsToggleRow(
            "Recent apps", subtitle: "Adds the last \(QuickPanelStore.maxRecents) apps you used under your pins.",
            isOn: Binding(get: { store.showsRecents }, set: { store.setShowsRecents($0) })
        )
        SettingsRowDivider()
        pins
    }

    private var pins: some View {
        let tiles = module.pinned
        return SettingsStackedRow("Pinned", subtitle: "Or press the pencil in the panel: it stays open while you drop in apps, files and links. Drag pins to reorder them.") {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(tiles.enumerated()), id: \.element.id) { index, tile in
                    QuickPanelPinRow(
                        tile: tile, name: store.pins.first { $0.id == tile.pin }?.name ?? "",
                        isFirst: index == 0, isLast: index == tiles.count - 1, store: store
                    )
                }
                LaunchAddMenu(title: "Pin", tiles: module.availableTiles) { store.add($0) }
                    .disabled(store.pins.count >= QuickPanelStore.maxPins)
            }
        }
        .task(id: module.files) { await module.checkFiles() }
    }
}

private struct QuickPanelPinRow: View {
    let tile: QuickPanelModule.Tile
    let isFirst: Bool
    let isLast: Bool
    let store: QuickPanelStore
    @State private var name: String

    init(tile: QuickPanelModule.Tile, name: String, isFirst: Bool, isLast: Bool, store: QuickPanelStore) {
        self.tile = tile
        self.isFirst = isFirst
        self.isLast = isLast
        self.store = store
        _name = State(initialValue: name)
    }

    var body: some View {
        HStack(spacing: 8) {
            LaunchIconView(icon: tile.icon, size: 22).opacity(tile.isMissing ? 0.5 : 1)
            TextField(tile.title, text: $name)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Name of \(tile.title)")
                .onChange(of: name) { if let pin = tile.pin { store.rename(pin, to: name) } }
            if let pin = tile.pin {
                SettingsIconButton(systemName: "chevron.up", help: "Move \(tile.title) earlier") { store.move(pin, by: -1) }.disabled(isFirst)
                SettingsIconButton(systemName: "chevron.down", help: "Move \(tile.title) later") { store.move(pin, by: 1) }.disabled(isLast)
                SettingsIconButton(systemName: "minus", help: "Remove \(tile.title)") { store.remove(pin) }
            }
        }
        .font(SettingsMetrics.rowSubtitleFont)
    }
}
