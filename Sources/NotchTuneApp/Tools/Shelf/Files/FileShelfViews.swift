import AppKit
import QuickLookUI
import SwiftUI

struct FileShelfSection: View {
    var module: FileShelfModule
    var isLive: Bool

    /// The tile that's open below the grid.
    @State private var opened: UUID?
    @State private var isClearing = false
    @State private var shareAnchor = ShelfShareAnchor()

    init(module: FileShelfModule, isLive: Bool, opened: UUID? = nil) {
        self.module = module
        self.isLive = isLive
        _opened = State(initialValue: opened)
    }

    var body: some View {
        let stacks = module.stacks
        ToolCard("Files", symbol: "tray.and.arrow.down") {
            HStack(spacing: 2) {
                if !stacks.isEmpty {
                    ShelfIconButton(symbol: "square.and.arrow.up", label: "Share everything on the shelf") {
                        shareAnchor.share(module.writers(module.items))
                    }
                    .background(shareAnchor)
                    ShelfIconButton(symbol: "trash", label: "Clear the shelf", isOn: isClearing) { isClearing.toggle() }
                }
                addMenu
            }
        } content: {
            if isClearing {
                ShelfConfirmBar(
                    question: module.clearsOwnFiles
                        ? "Clear what isn’t pinned? Files kept only here go to the Trash."
                        : "Clear everything that isn’t pinned? Your files stay where they are.",
                    confirm: "Clear"
                ) {
                    module.clear()
                    isClearing = false
                } onCancel: { isClearing = false }
            }
            if stacks.isEmpty {
                emptyWell
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 6), spacing: 8) {
                    ForEach(stacks) { stack in
                        ShelfTileView(module: module, stack: stack, isOpen: opened == stack.id) { toggle(stack) }
                    }
                }
                if let stack = stacks.first(where: { $0.id == opened }) {
                    ShelfPreview(module: module, stack: stack, isLive: isLive).transition(.opacity)
                }
            }
        }
        .overlay {
            if module.isDropTarget {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(IslandDesignPalette.Status.running.opacity(0.8), lineWidth: 1.5)
                    .allowsHitTesting(false)
            }
        }
        .animation(.smooth(duration: 0.15), value: module.isDropTarget)
        .task(id: isLive) { if isLive { await module.refresh() } }
        .onChange(of: isLive) { _, isLive in
            if !isLive {
                opened = nil
                isClearing = false
            }
        }
    }

    private func toggle(_ stack: ShelfStack) {
        withAnimation(.smooth(duration: 0.22)) { opened = opened == stack.id ? nil : stack.id }
    }

    private var emptyWell: some View {
        HStack(spacing: 10) {
            Text(module.isReceiving ? "Receiving files…" : "Drop files, text or links here, then drag them out anywhere.")
                .font(.system(size: 11.5))
                .foregroundStyle(V6Palette.paper.opacity(0.55))
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, minHeight: 44)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    V6Palette.paper.opacity(module.isDropTarget ? 0.4 : 0.16),
                    style: StrokeStyle(lineWidth: 1, dash: [4, 4])
                )
        }
    }

    private var addMenu: some View {
        Menu {
            Button("Choose Files…") { module.chooseFiles() }
            Button("From the Clipboard") { Task { await module.addClipboard() } }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(V6Palette.paper.opacity(0.55))
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Add to the shelf")
        .accessibilityLabel("Add to the shelf")
    }
}

private struct ShelfTileView: View {
    var module: FileShelfModule
    let stack: ShelfStack
    let isOpen: Bool
    let toggle: () -> Void
    @State private var isHovered = false
    @Environment(\.shelfRevealsActions) private var revealsActions

    private var isMissing: Bool { stack.items.allSatisfy { module.missing.contains($0.id) } }

    var body: some View {
        VStack(spacing: 5) {
            picture
            Text(isMissing ? "Missing" : stack.title)
                .font(.system(size: 10.5))
                .foregroundStyle(isMissing ? ShelfInk.detail : V6Palette.paper.opacity(0.8))
                .lineLimit(1)
                // A file's extension matters; the end of a sentence doesn't.
                .truncationMode(stack.items.allSatisfy { $0.path == nil } ? .tail : .middle)
        }
        .opacity(isMissing ? 0.5 : 1)
        .padding(.horizontal, 4)
        .padding(.top, 5)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(V6Palette.paper.opacity(isOpen ? 0.13 : (isHovered ? 0.08 : 0)))
        }
        .overlay { dragSource }
        .overlay(alignment: .topTrailing) { corner }
        .onHover { isHovered = $0 }
        .help(helpText)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(stack.items.count == 1 ? stack.title : "Stack of \(stack.title)")
        .accessibilityValue(stateText)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, toggle)
        .accessibilityActions {
            ForEach(ShelfMenuItem.items(for: stack, module: module).filter { !$0.title.isEmpty }) { item in
                Button(item.title, action: item.action)
            }
        }
    }

    private var stateText: String {
        [isMissing ? "Missing" : nil, stack.isPinned ? "Pinned" : nil].compactMap { $0 }.joined(separator: ", ")
    }

    /// The first three of a stack fan out a little.
    private static let tilts: [Double] = [0, 9, -9]
    private static let shifts: [CGSize] = [
        CGSize(width: 0, height: 2), CGSize(width: 7, height: -1), CGSize(width: -7, height: -1),
    ]

    private var picture: some View {
        let isStack = stack.items.count > 1
        return ZStack {
            ForEach(Array(stack.items.prefix(3).enumerated().reversed()), id: \.element.id) { index, item in
                ShelfItemPicture(module: module, item: item)
                    .scaleEffect(index == 0 ? 1 : 0.88)
                    .rotationEffect(.degrees(isStack ? Self.tilts[index] : 0))
                    .offset(isStack ? Self.shifts[index] : .zero)
                    .brightness(isStack && index > 0 ? -0.12 : 0)
            }
        }
        .frame(width: 44, height: 40)
        .overlay(alignment: .bottomTrailing) {
            if isStack {
                Text("\(stack.items.count)")
                    .font(.system(size: 9.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(V6Palette.ink)
                    .padding(.horizontal, 5)
                    .frame(minWidth: 16, minHeight: 16)
                    .background(Capsule().fill(V6Palette.paper))
                    .offset(x: 3, y: 2)
            }
        }
    }

    private var dragSource: ShelfDragSource {
        ShelfDragSource(
            isShelfItem: true, things: dragged, operations: module.dragOperations,
            menu: { ShelfMenuItem.items(for: stack, module: module) },
            onClick: toggle,
            onOpen: { if stack.items.count == 1 { module.open(stack.items[0]) } },
            onFinish: { module.dragFinished(stack, $0) }
        )
    }

    private func dragged() -> [(any NSPasteboardWriting, NSImage?)] {
        var things: [(any NSPasteboardWriting, NSImage?)] = []
        for item in stack.items where !module.missing.contains(item.id) {
            guard let writer = module.writers([item]).first else { continue }
            let picture = module.cachedThumbnail(item) ?? item.path.map { ShelfFileIcon.icon(forPath: $0) }
            things.append((writer, picture))
        }
        return things
    }

    @ViewBuilder private var corner: some View {
        if isHovered || revealsActions {
            Button { module.remove(Set(stack.items.map(\.id))) } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 7.5, weight: .bold))
                    .foregroundStyle(V6Palette.ink)
                    .frame(width: 16, height: 16)
                    .background(Circle().fill(V6Palette.paper.opacity(0.85)))
            }
            .buttonStyle(NotchPlainButtonStyle())
            .padding(4)
            .accessibilityHidden(true)
        } else if stack.isPinned {
            Image(systemName: "pin.fill")
                .font(.system(size: 8.5))
                .foregroundStyle(ShelfInk.detail)
                .padding(6)
                .accessibilityHidden(true)
        }
    }

    private var helpText: String {
        guard stack.items.count == 1 else { return stack.items.prefix(12).map(\.title).joined(separator: "\n") }
        return stack.items[0].path.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? stack.title
    }
}

/// A file's preview, a link's globe or the start of some text.
private struct ShelfItemPicture: View {
    var module: FileShelfModule
    let item: ShelfItem
    @State private var image: NSImage?

    init(module: FileShelfModule, item: ShelfItem) {
        self.module = module
        self.item = item
        _image = State(initialValue: module.cachedThumbnail(item))
    }

    var body: some View {
        Group {
            switch item.content {
            case let .file(_, path):
                if let image {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                } else {
                    Image(nsImage: ShelfFileIcon.icon(forPath: path)).resizable().aspectRatio(contentMode: .fit)
                }
            case let .text(text):
                Text(String(text.prefix(90)))
                    .font(.system(size: 5.5, weight: .medium))
                    .foregroundStyle(V6Palette.ink.opacity(0.75))
                    .lineLimit(6)
                    .padding(4)
                    .frame(width: 32, height: 39, alignment: .topLeading)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(V6Palette.paper))
            case .link:
                Image(systemName: "link")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(V6Palette.paper.opacity(0.85))
                    .frame(width: 36, height: 36)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous).fill(IslandDesignPalette.Status.running.opacity(0.32))
                    )
            }
        }
        .frame(maxWidth: 44, maxHeight: 40)
        .task(id: item.path) { if image == nil { image = await module.thumbnail(item) } }
    }
}

/// What a clicked tile opens: Quick Look, some text, or a stack's items.
private struct ShelfPreview: View {
    var module: FileShelfModule
    let stack: ShelfStack
    let isLive: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if stack.items.count > 1 {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 6), spacing: 8) {
                    ForEach(stack.items) { item in
                        ShelfTileView(module: module, stack: ShelfStack(id: item.id, items: [item]), isOpen: false) {
                            module.open(item)
                        }
                    }
                }
            } else if let item = stack.items.first {
                switch item.content {
                case .file:
                    if let url = module.url(item) {
                        if isLive {
                            ShelfQuickLook(url: url)
                                .frame(height: 220)
                                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                    } else {
                        ShelfNote(text: "This file was moved to another disk or deleted.", button: "Remove") {
                            module.remove([item.id])
                        }
                    }
                case let .text(text), let .link(text):
                    Text(String(text.prefix(4000)))
                        .font(.system(size: 11))
                        .foregroundStyle(V6Palette.paper.opacity(0.75))
                        .lineLimit(10)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            HStack(spacing: 6) {
                if stack.items.count == 1, stack.items[0].isFile || module.url(stack.items[0]) != nil {
                    ShelfPillButton(title: "Open") { module.open(stack.items[0]) }
                }
                if stack.items.contains(where: \.isFile) {
                    ShelfPillButton(title: "Show in Finder") { module.reveal(stack.items) }
                }
                ShelfPillButton(title: "AirDrop") { module.airDrop(stack.items) }
                ShelfPillButton(title: "Copy") { Task { await module.copy(stack.items) } }
                if stack.items.count > 1 { ShelfPillButton(title: "Unstack") { module.unstack(stack) } }
                Spacer(minLength: 0)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.black.opacity(0.28)))
    }
}

private struct ShelfQuickLook: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> NSView {
        guard let view = QLPreviewView(frame: .zero, style: .compact) else { return NSView() }
        view.shouldCloseWithWindow = false
        view.autostarts = false
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        guard let view = view as? QLPreviewView, (view.previewItem as? NSURL) != url as NSURL else { return }
        view.previewItem = url as NSURL
    }

    static func dismantleNSView(_ view: NSView, coordinator: ()) { (view as? QLPreviewView)?.close() }
}

extension ShelfMenuItem {
    @MainActor
    static func items(for stack: ShelfStack, module: FileShelfModule) -> [ShelfMenuItem] {
        let hasFiles = stack.items.contains { $0.isFile && !module.missing.contains($0.id) }
        var items: [ShelfMenuItem] = []
        if stack.items.count == 1, module.url(stack.items[0]) != nil {
            items.append(.init(title: "Open") { module.open(stack.items[0]) })
        }
        if hasFiles { items.append(.init(title: "Show in Finder") { module.reveal(stack.items) }) }
        if !stack.items.allSatisfy({ module.missing.contains($0.id) }) {
            items.append(.init(title: "Copy") { Task { await module.copy(stack.items) } })
        }
        items.append(.init(title: "AirDrop") { module.airDrop(stack.items) })
        items.append(.init(title: "") {})
        items.append(.init(title: stack.isPinned ? "Unpin" : "Pin") { module.setPinned(stack, !stack.isPinned) })
        if stack.items.count > 1 { items.append(.init(title: "Unstack") { module.unstack(stack) }) }
        items.append(.init(title: "Remove from Shelf") { module.remove(Set(stack.items.map(\.id))) })
        return items
    }
}

/// Where the system's share menu hangs from.
private struct ShelfShareAnchor: NSViewRepresentable {
    private let view = Holder()

    @MainActor private final class Holder { let view = NSView() }

    func makeNSView(context: Context) -> NSView { view.view }
    func updateNSView(_ view: NSView, context: Context) {}

    func share(_ things: [any NSPasteboardWriting]) {
        guard !things.isEmpty, view.view.window != nil else { return }
        NSSharingServicePicker(items: things)
            .show(relativeTo: view.view.bounds, of: view.view, preferredEdge: .minY)
    }
}

struct FileShelfSettings: View {
    @Bindable var module: FileShelfModule

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsToggleRow(
                "Remove after dragging out", subtitle: "Pinned items stay.", isOn: $module.removesAfterDrag
            )
            SettingsRowDivider()
            SettingsPickerRow(
                "Dragging to a folder", selection: $module.dragsCopies, style: .segmented,
                segments: [.init(false, "Moves"), .init(true, "Copies")]
            )
            SettingsRowDivider()
            SettingsToggleRow(
                "Stack files dropped together", subtitle: "Drag them out again in one go.", isOn: $module.stacksDrops
            )
            SettingsRowDivider()
            SettingsPickerRow(
                "Clear items after", selection: $module.days,
                segments: FileShelfModule.dayChoices.map { days in
                    .init(days, days == 0 ? "Never" : days == 1 ? "1 day" : "\(days) days")
                }
            )
            SettingsRowDivider()
            ToolShortcutRow(
                title: "Add what’s copied", subtitle: "Puts the clipboard’s contents on the shelf.",
                name: "fileShelf.add", shortcut: module.shortcut, onChange: module.setShortcut
            )
        }
    }
}
