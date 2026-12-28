import AppKit
import SwiftUI

struct ClipboardSection: View {
    var module: ClipboardHistoryModule
    var isLive: Bool

    @State private var query = ""
    @State private var kind: ClipboardEntry.Kind?
    private struct Request: Equatable {
        let history: UUID
        let query: String
        let kind: ClipboardEntry.Kind?
    }
    @State private var matches: (request: Request, ids: Set<UUID>)?
    @State private var isExpanded = false
    @State private var previewed: UUID?
    @State private var isClearing = false

    private static let shortCount = 4
    private static let longCount = 40

    init(module: ClipboardHistoryModule, isLive: Bool, previewed: UUID? = nil) {
        self.module = module
        self.isLive = isLive
        _previewed = State(initialValue: previewed)
    }

    var body: some View {
        let index = module.searchIndex
        let request = Request(history: index.id, query: query, kind: kind)
        let pending = !query.isEmpty && matches?.request != request
        let found = module.list.ordered.filter { entry in
            if query.isEmpty { return kind == nil || entry.kind == kind }
            return !pending && matches?.ids.contains(entry.id) == true
        }
        let isSearching = !query.isEmpty || kind != nil
        let limit = isExpanded || isSearching ? Self.longCount : ShelfMoreButton.rows(Self.shortCount, of: found.count)
        ToolCard("Clipboard", symbol: "doc.on.clipboard") {
            HStack(spacing: 2) {
                if !module.list.entries.isEmpty {
                    filterMenu
                    ShelfIconButton(symbol: "trash", label: "Clear history", isOn: isClearing) { isClearing.toggle() }
                }
                ShelfIconButton(
                    symbol: module.options.isPaused ? "play.fill" : "pause.fill",
                    label: module.options.isPaused ? "Resume recording" : "Pause recording",
                    isOn: module.options.isPaused
                ) { module.options.isPaused.toggle() }
            }
        } content: {
            if isClearing {
                ShelfConfirmBar(question: "Clear everything that isn’t pinned?", confirm: "Clear") {
                    module.clear()
                    isClearing = false
                } onCancel: { isClearing = false }
            }
            if module.isBlocked {
                ShelfNote(text: "macOS is keeping the clipboard from NotchTune. You can allow it in System Settings.")
            } else if module.options.isPaused {
                ShelfNote(text: "Paused. What you copy isn’t being saved.", button: "Resume") {
                    module.options.isPaused = false
                }
            }
            if module.list.entries.isEmpty {
                if !module.isBlocked, !module.options.isPaused {
                    ShelfNote(text: "Copy something and it’ll show up here.")
                }
            } else {
                ShelfSearchField(prompt: "Search what you’ve copied", text: $query)
                if pending {
                    ShelfNote(text: "Searching…")
                } else if found.isEmpty {
                    ShelfNote(text: "Nothing matches.")
                } else {
                    VStack(spacing: 2) {
                        ForEach(found.prefix(limit)) { entry in
                            ClipboardRow(module: module, entry: entry, isPreviewed: previewed == entry.id) {
                                withAnimation(.smooth(duration: 0.22)) {
                                    previewed = previewed == entry.id ? nil : entry.id
                                }
                            }
                        }
                    }
                    if !isSearching {
                        ShelfMoreButton(hidden: found.count - ShelfMoreButton.rows(Self.shortCount, of: found.count), isExpanded: $isExpanded)
                    }
                }
            }
        }
        .task(id: request) {
            guard !request.query.isEmpty else { matches = nil; return }
            let rows = await index.search(request.query, kind: request.kind, limit: Self.longCount)
            guard !Task.isCancelled else { return }
            matches = (request, Set(rows.map(\.id)))
        }
        .onAppear { if isLive { module.lookNow() } }
        .onChange(of: isLive) { _, isLive in
            if isLive { module.lookNow() } else { reset() }
        }
    }

    private func reset() {
        query = ""
        kind = nil
        isExpanded = false
        previewed = nil
        isClearing = false
    }

    private var filterMenu: some View {
        Menu {
            Picker("Show", selection: $kind) {
                Text("Everything").tag(ClipboardEntry.Kind?.none)
                ForEach(ClipboardEntry.Kind.allCases, id: \.self) { Text($0.filterName).tag(Optional($0)) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Image(systemName: "line.3.horizontal.decrease")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(V6Palette.paper.opacity(kind == nil ? 0.55 : 0.95))
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Filter")
        .accessibilityLabel("Filter by kind")
        .accessibilityValue(kind?.filterName ?? "Everything")
    }
}

private struct ClipboardRow: View {
    var module: ClipboardHistoryModule
    let entry: ClipboardEntry
    let isPreviewed: Bool
    let togglePreview: () -> Void
    @State private var image: NSImage?

    init(module: ClipboardHistoryModule, entry: ClipboardEntry, isPreviewed: Bool, togglePreview: @escaping () -> Void) {
        self.module = module
        self.entry = entry
        self.isPreviewed = isPreviewed
        self.togglePreview = togglePreview
        _image = State(initialValue: module.cachedThumbnail(entry))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ShelfRow(
                title: entry.title, subtitle: subtitle,
                hint: module.options.click == .copy ? "Copies it" : "Pastes it into the app you’re using"
            ) {
                Task { await module.use(entry) }
            } leading: {
                ShelfTile { tile }
            } detail: {
                if module.justCopied == entry.id {
                    Label("Copied", systemImage: "checkmark")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(IslandDesignPalette.Status.completed)
                } else {
                    if entry.isPinned {
                        Image(systemName: "pin.fill").font(.system(size: 9)).foregroundStyle(ShelfInk.detail)
                            .accessibilityLabel("Pinned")
                    }
                    ShelfDetailText(ShelfText.age(of: entry.copiedAt))
                }
            } actions: {
                if module.options.click == .copy {
                    ShelfIconButton(symbol: "arrow.turn.down.left", label: "Paste") { Task { await module.paste(entry) } }
                } else {
                    ShelfIconButton(symbol: "doc.on.doc", label: "Copy") { Task { await module.copy(entry) } }
                }
                ShelfIconButton(symbol: "eye", label: "Preview", isOn: isPreviewed, action: togglePreview)
                ShelfIconButton(
                    symbol: entry.isPinned ? "pin.slash" : "pin", label: entry.isPinned ? "Unpin" : "Pin"
                ) { module.setPinned(entry, !entry.isPinned) }
                ShelfIconButton(symbol: "xmark", label: "Delete") { module.delete(entry) }
            }
            .contextMenu { menu }
            if isPreviewed { preview.transition(.opacity) }
        }
        .task(id: entry.pictureFile) { if image == nil { image = await module.thumbnail(entry) } }
    }

    private var subtitle: String? {
        var parts: [String] = []
        switch entry.kind {
        case .image: if let picture = entry.picture { parts.append("\(picture.width) × \(picture.height)") }
        case .files: if entry.paths.count == 1 { parts.append((Self.shortPath(entry.paths[0]) as NSString).deletingLastPathComponent) }
        case .text:
            let lines = (entry.text ?? "").prefix(20_000).split(whereSeparator: \.isNewline).count
            if lines > 1 { parts.append("\(lines) lines") }
        case .link, .color: break
        }
        if let source = entry.source { parts.append(ShelfAppListRow.name(source)) }
        return parts.isEmpty ? nil : parts.joined(separator: "  ·  ")
    }

    private static func shortPath(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }

    @ViewBuilder private var tile: some View {
        switch entry.kind {
        case .color:
            Color(nsColor: entry.text.flatMap(ClipboardText.color) ?? .clear)
        case .image:
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                ShelfGlyph(symbol: entry.kind.symbol)
            }
        case .files:
            Image(nsImage: ShelfFileIcon.icon(forPath: entry.paths.first ?? "")).resizable().padding(3)
        case .text, .link:
            ShelfGlyph(symbol: entry.kind.symbol)
        }
    }

    @ViewBuilder private var preview: some View {
        Group {
            switch entry.kind {
            case .image:
                if let image {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: 180)
                        .accessibilityLabel("Copied image")
                }
            case .files:
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(entry.paths.prefix(8), id: \.self) { path in
                        Text(Self.shortPath(path)).lineLimit(1).truncationMode(.middle)
                    }
                    if entry.paths.count > 8 { Text("and \(entry.paths.count - 8) more") }
                }
            case .text, .link, .color:
                Text(String((entry.text ?? "").prefix(4000)))
                    .lineLimit(10)
                    .textSelection(.enabled)
            }
        }
        .font(.system(size: 11, design: entry.kind == .text ? .default : .monospaced))
        .foregroundStyle(V6Palette.paper.opacity(0.75))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.black.opacity(0.28)))
        .padding(.bottom, 4)
    }

    @ViewBuilder private var menu: some View {
        Button("Copy") { Task { await module.copy(entry) } }
        if entry.hasFormats { Button("Copy as Plain Text") { Task { await module.copy(entry, isPlain: true) } } }
        Button("Paste") { Task { await module.paste(entry) } }
        if entry.kind == .link { Button("Open Link") { module.open(entry) } }
        if entry.kind == .files { Button("Show in Finder") { module.open(entry) } }
        Divider()
        Button(entry.isPinned ? "Unpin" : "Pin") { module.setPinned(entry, !entry.isPinned) }
        Button("Delete", role: .destructive) { module.delete(entry) }
    }
}

struct ClipboardSettings: View {
    @Bindable var module: ClipboardHistoryModule

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ToolShortcutRow(
                title: "Open the Shelf", subtitle: "Opens the notch on what you’ve copied.",
                name: "clipboardHistory.open", shortcut: module.shortcut, onChange: module.setShortcut
            )
            SettingsRowDivider()
            SettingsPickerRow(
                "Clicking an item", selection: $module.options.click, style: .segmented,
                segments: [.init(.copy, "Copies it"), .init(.paste, "Pastes it")]
            )
            SettingsRowDivider()
            SettingsPickerRow(
                "Keep", subtitle: "Pinned items always stay.", selection: $module.options.count,
                segments: ClipboardOptions.counts.map { .init($0, "\($0) items") }
            )
            SettingsRowDivider()
            SettingsPickerRow(
                "Forget after", selection: $module.options.days,
                segments: ClipboardOptions.dayChoices.map { days in
                    .init(days, days == 0 ? "Never" : days == 1 ? "1 day" : "\(days) days")
                }
            )
            SettingsRowDivider()
            SettingsPickerRow(
                "Skip anything over", selection: $module.options.maxMegabytes,
                segments: ClipboardOptions.sizes.map { .init($0, "\($0) MB") }
            )
            SettingsRowDivider()
            SettingsToggleRow("Images and files", isOn: $module.options.savesImagesAndFiles)
            SettingsRowDivider()
            SettingsToggleRow(
                "Keep after quitting",
                subtitle: "Saved privately on this Mac. Off: nothing is written to disk.",
                isOn: $module.options.survivesQuit
            )
            SettingsRowDivider()
            SettingsToggleRow(
                "Skip text that looks like a password",
                subtitle: "Copies that apps mark as private are always skipped.",
                isOn: $module.options.skipsSecrets
            )
            SettingsRowDivider()
            ShelfAppListRow(
                title: "Never save from", subtitle: "Copies made while these apps are in front.",
                apps: $module.options.exclusions
            )
        }
    }
}
