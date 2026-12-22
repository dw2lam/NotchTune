import AppKit
import SwiftUI

/// Sizes shared by the bar's view and the window around it.
enum CommandBarLayout {
    static let width: CGFloat = 660
    static let fieldHeight: CGFloat = 58
    static let rowHeight: CGFloat = 46
    static let listPadding: CGFloat = 8
    static let footerHeight: CGFloat = 32
    static let messageHeight: CGFloat = 64
    static let outputHeight: CGFloat = 220
    /// More rows than this scroll.
    static let visibleRows = 8

    static func height(rows: Int, hasOutput: Bool, hasMessage: Bool) -> CGFloat {
        if hasOutput { return fieldHeight + 1 + outputHeight + footerHeight }
        if rows > 0 { return fieldHeight + 1 + CGFloat(min(rows, visibleRows)) * rowHeight + listPadding * 2 + footerHeight }
        return hasMessage ? fieldHeight + 1 + messageHeight : fieldHeight
    }

    /// Centred, its field a quarter of the way down, on the pointer's screen.
    /// The field stays put as rows come and go.
    static func frame(height: CGFloat, on screen: CGRect) -> CGRect {
        let width = min(width, screen.width - 32)
        let top = screen.maxY - (screen.height * 0.22).rounded()
        let y = max(screen.minY + 16, top - height)
        return CGRect(x: (screen.midX - width / 2).rounded(), y: y, width: width, height: height)
    }
}

extension CommandBarSession {
    /// Nothing to list, and worth saying so.
    var message: String? {
        guard rows.isEmpty, output == nil else { return nil }
        if query.trimmingCharacters(in: .whitespaces).isEmpty {
            return options.suggests ? "Try an app, 12*4, 5 ft in cm, time in Tokyo or :fire" : nil
        }
        return isSearching ? nil : "Nothing matches “\(query)”"
    }

    var contentHeight: CGFloat {
        // While the first rows are on their way the panel keeps its field.
        CommandBarLayout.height(rows: rows.count, hasOutput: output != nil, hasMessage: message != nil)
    }
}

struct CommandBarView: View {
    let session: CommandBarSession

    var body: some View {
        VStack(spacing: 0) {
            field
            if session.output != nil || !session.rows.isEmpty || session.message != nil {
                Rectangle().fill(V6Palette.paper.opacity(0.08)).frame(height: 1)
            }
            if let output = session.output {
                CommandBarOutputView(output: output)
                    .frame(height: CommandBarLayout.outputHeight)
                footer
            } else if !session.rows.isEmpty {
                list
                footer
            } else if let message = session.message {
                Text(message)
                    .font(.system(size: 13))
                    .foregroundStyle(V6Palette.paper.opacity(0.5))
                    .frame(maxWidth: .infinity)
                    .frame(height: CommandBarLayout.messageHeight)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(V6Palette.paper)
        .background(LaunchPlate())
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var field: some View {
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(V6Palette.paper.opacity(0.45))
                .accessibilityHidden(true)
            CommandBarField(session: session)
                .frame(height: 28)
        }
        .padding(.horizontal, 20)
        .frame(height: CommandBarLayout.fieldHeight)
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(session.rows.enumerated()), id: \.element.id) { index, item in
                        CommandBarRow(
                            item: item, index: index, query: session.query,
                            isSelected: item.id == session.selectedID, isConfirming: item.id == session.confirmingID
                        )
                        .onHover { if $0 { session.hover(item) } }
                        .onTapGesture { session.run(item) }
                        .accessibilityAction { session.run(item) }
                    }
                }
                .padding(CommandBarLayout.listPadding)
            }
            .scrollIndicators(session.rows.count > CommandBarLayout.visibleRows ? .automatic : .hidden)
            .frame(height: CGFloat(min(session.rows.count, CommandBarLayout.visibleRows)) * CommandBarLayout.rowHeight
                + CommandBarLayout.listPadding * 2)
            .onChange(of: session.selectedID) { _, id in
                if let id { proxy.scrollTo(id) }
                // The keyboard stays in the field, so say what it's on.
                if NSWorkspace.shared.isVoiceOverEnabled, let item = session.selected {
                    AccessibilityNotification.Announcement(item.title).post()
                }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 14) {
            if session.output != nil {
                hint("↩", "Copy")
            } else {
                hint("↩", session.confirmingID != nil ? "Confirm" : actionName)
                hint("⇥", "Complete")
                if session.selected?.revealPath != nil { hint("⌘↩", "Show in Finder") }
            }
            Spacer()
            hint("esc", "Close")
        }
        .padding(.horizontal, 18)
        .frame(height: CommandBarLayout.footerHeight)
        .background(V6Palette.paper.opacity(0.035))
        .accessibilityHidden(true)
    }

    private var actionName: String {
        switch session.selected?.action {
        case .tile, .script: "Run"
        case .copy: "Copy"
        case .complete: "Continue"
        case .window: "Switch"
        case .emoji: "Insert"
        default: "Open"
        }
    }

    private func hint(_ key: String, _ text: String) -> some View {
        HStack(spacing: 5) {
            Text(key)
                .font(.system(size: 10, weight: .semibold))
                .padding(.horizontal, 5)
                .frame(minWidth: 18, minHeight: 16)
                .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(V6Palette.paper.opacity(0.1)))
            Text(text).font(.system(size: 11))
        }
        .foregroundStyle(V6Palette.paper.opacity(0.5))
    }
}

struct CommandBarRow: View {
    let item: CommandBarItem
    let index: Int
    let query: String
    let isSelected: Bool
    let isConfirming: Bool

    var body: some View {
        HStack(spacing: 12) {
            LaunchIconView(icon: item.icon, size: 28)
            VStack(alignment: .leading, spacing: 1) {
                title
                    .font(.system(size: item.source == .calculator ? 17 : 14, weight: item.source == .calculator ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if !item.subtitle.isEmpty, item.source != .apps {
                    Text(item.subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(V6Palette.paper.opacity(0.48))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 12)
            if isConfirming, let confirmation = item.confirmation {
                Text(confirmation)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(IslandDesignPalette.Status.waitingForApproval)
            } else if index < 9 {
                Text("⌘\(index + 1)")
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(V6Palette.paper.opacity(isSelected ? 0.5 : 0.25))
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: CommandBarLayout.rowHeight)
        .background {
            if isSelected {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(isConfirming
                        ? IslandDesignPalette.Status.waitingForApproval.opacity(0.14) : V6Palette.paper.opacity(0.11))
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.subtitle.isEmpty ? item.title : "\(item.title), \(item.subtitle)")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    /// The letters that matched stand out a little.
    private var title: Text {
        guard item.source != .calculator, item.source != .web else { return Text(item.title) }
        let marked = CommandBarSearch.highlightOffsets(title: item.title, query: query)
        guard !marked.isEmpty else { return Text(item.title) }
        var text = AttributedString()
        for (offset, character) in item.title.enumerated() {
            var piece = AttributedString(String(character))
            if marked.contains(offset) { piece.font = .system(size: 14, weight: .semibold) }
            text += piece
        }
        return Text(text)
    }
}

struct LaunchIconView: View {
    let icon: CommandBarIcon
    var size: CGFloat = 28

    var body: some View {
        Group {
            switch icon {
            case let .app(path) where LaunchIcons.isDistant(path):
                LaunchDistantIcon(path: path).id(path)
            case let .app(path):
                Image(nsImage: LaunchIcons.file(path)).resizable().interpolation(.high)
            case let .fileType(type, isFolder):
                Image(nsImage: LaunchIcons.type(type, isFolder: isFolder)).resizable().interpolation(.high)
            case let .symbol(name):
                RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
                    .fill(V6Palette.paper.opacity(0.1))
                    .overlay {
                        Image(systemName: name)
                            .font(.system(size: size * 0.46, weight: .medium))
                            .foregroundStyle(V6Palette.paper.opacity(0.85))
                    }
                    .padding(size * 0.04)
            case let .text(text):
                Text(text).font(.system(size: size * 0.82))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// The icon of something on another disk or a share: a plain one until the
/// disk has answered.
private struct LaunchDistantIcon: View {
    let path: String
    @State private var image: NSImage?

    var body: some View {
        Image(nsImage: image ?? LaunchIcons.standIn(path)).resizable().interpolation(.high)
            .task { image = await LaunchIcons.load(path) }
    }
}

private struct CommandBarOutputView: View {
    let output: CommandBarSession.Output

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if let result = output.result {
                    Image(systemName: result.succeeded ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .foregroundStyle(result.succeeded
                            ? IslandDesignPalette.Status.completed : IslandDesignPalette.Status.waitingForApproval)
                } else {
                    ProgressView().controlSize(.small)
                }
                Text(output.title).font(.system(size: 13, weight: .semibold))
            }
            if let result = output.result {
                ScrollView {
                    Text(result.output)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(V6Palette.paper.opacity(0.8))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The text field. AppKit's own, because its field editor keeps arrows and
/// Return for an input method that's composing, and only hands us the rest.
struct CommandBarField: NSViewRepresentable {
    let session: CommandBarSession

    func makeCoordinator() -> Coordinator { Coordinator(session) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 21, weight: .regular)
        field.textColor = NSColor(V6Palette.paper)
        field.placeholderAttributedString = NSAttributedString(string: "Search or calculate", attributes: [
            .font: NSFont.systemFont(ofSize: 21), .foregroundColor: NSColor(V6Palette.paper.opacity(0.32)),
        ])
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.cell?.lineBreakMode = .byClipping
        field.delegate = context.coordinator
        field.setAccessibilityLabel("Command bar")
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        let editor = field.currentEditor() as? NSTextView
        if field.stringValue != session.query, editor?.hasMarkedText() != true {
            field.stringValue = session.query
            editor?.setSelectedRange(NSRange(location: (session.query as NSString).length, length: 0))
        }
        if context.coordinator.opening != session.openings {
            context.coordinator.opening = session.openings
            DispatchQueue.main.async {
                guard let window = field.window, window.isVisible else { return }
                window.makeFirstResponder(field)
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        private let session: CommandBarSession
        var opening = 0

        init(_ session: CommandBarSession) { self.session = session }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            session.query = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            switch command {
            case #selector(NSResponder.moveDown(_:)): session.move(1)
            case #selector(NSResponder.moveUp(_:)): session.move(-1)
            case #selector(NSResponder.insertNewline(_:)): session.runSelected()
            case #selector(NSResponder.insertTab(_:)): session.complete()
            case #selector(NSResponder.insertBacktab(_:)): break
            case #selector(NSResponder.cancelOperation(_:)): session.cancel()
            default: return false
            }
            return true
        }
    }
}
