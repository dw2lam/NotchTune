import SwiftUI

struct SnippetsSection: View {
    var module: SnippetsModule
    var isLive: Bool
    @State private var query = ""
    @State private var isExpanded = false

    private static let shortCount = 4

    var body: some View {
        let all = module.library.snippets
        let found = module.library.search(query)
        let shortCount = ShelfMoreButton.rows(Self.shortCount, of: found.count)
        ToolCard("Snippets", symbol: "text.badge.plus") {
            if all.isEmpty {
                Color.clear.frame(width: 1, height: 22)
            } else {
                ShelfIconButton(symbol: "plus", label: "New snippet") { module.edit() }
            }
        } content: {
            if all.isEmpty {
                ShelfNote(text: "Save text you type often, then type its trigger to get it.", button: "New Snippet") { module.edit() }
            } else {
                if all.count > Self.shortCount { ShelfSearchField(prompt: "Search snippets", text: $query) }
                if found.isEmpty {
                    ShelfNote(text: "Nothing matches.")
                } else {
                    VStack(spacing: 2) {
                        ForEach(found.prefix(isExpanded || !query.isEmpty ? 40 : shortCount), content: row)
                    }
                    if query.isEmpty { ShelfMoreButton(hidden: found.count - shortCount, isExpanded: $isExpanded) }
                }
            }
        }
        .onChange(of: isLive) { _, isLive in
            if !isLive {
                query = ""
                isExpanded = false
            }
        }
    }

    private func row(_ snippet: Snippet) -> some View {
        ShelfRow(
            title: snippet.title,
            subtitle: snippet.name.isEmpty ? (snippet.folder.isEmpty ? nil : snippet.folder) : ShelfText.firstLine(snippet.text),
            hint: "Pastes it into the app you’re using"
        ) {
            Task { await module.paste(snippet) }
        } leading: {
            ShelfTile { ShelfGlyph(symbol: "text.quote") }
        } detail: {
            if module.justCopied == snippet.id {
                Label("Copied", systemImage: "checkmark")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(IslandDesignPalette.Status.completed)
            } else if !snippet.trigger.isEmpty {
                Text(snippet.trigger)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(V6Palette.paper.opacity(snippet.isOn ? 0.75 : 0.35))
                    .lineLimit(1)
                    .padding(.horizontal, 7)
                    .frame(height: 19)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(ShelfInk.well))
            }
        } actions: {
            ShelfIconButton(symbol: "arrow.turn.down.left", label: "Paste") { Task { await module.paste(snippet) } }
            ShelfIconButton(symbol: "doc.on.doc", label: "Copy") { Task { await module.copy(snippet) } }
        }
    }
}

struct SnippetsSettings: View {
    @Bindable var module: SnippetsModule
    /// The snippet being edited, saved or not.
    @State private var draft: Snippet?
    @State private var message: String?

    init(module: SnippetsModule, editing: Snippet? = nil) {
        self.module = module
        _draft = State(initialValue: editing)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsStackedRow(
                "Your snippets", subtitle: "Type a trigger anywhere and it turns into the text. Never in password fields."
            ) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(module.library.folders, id: \.name) { folder in
                        if !folder.name.isEmpty {
                            Text(folder.name)
                                .font(SettingsMetrics.rowSubtitleFont.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.top, 4)
                        }
                        ForEach(folder.snippets) { snippet in
                            if draft?.id == snippet.id { editor } else { line(snippet) }
                        }
                    }
                    if let draft, !module.library.snippets.contains(where: { $0.id == draft.id }) { editor }
                    HStack(spacing: 8) {
                        Button("New Snippet") { draft = Snippet() }.disabled(draft != nil)
                        Spacer()
                        Button("Import…") { message = module.chooseImport() ?? message }
                        Button("Export…") { message = module.chooseExport() ?? message }
                            .disabled(module.library.snippets.isEmpty)
                    }
                    .padding(.top, 2)
                    if let message {
                        Text(message).font(SettingsMetrics.rowSubtitleFont).foregroundStyle(.secondary)
                    }
                }
            }
            SettingsRowDivider()
            ShelfAppListRow(
                title: "Off in", subtitle: "Triggers do nothing while these apps are in front.",
                apps: $module.exclusions
            )
        }
    }

    private func line(_ snippet: Snippet) -> some View {
        Button { draft = snippet } label: {
            HStack(spacing: 10) {
                Text(snippet.trigger.isEmpty ? "—" : snippet.trigger)
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .lineLimit(1)
                    .frame(width: 90, alignment: .leading)
                Text(snippet.title).lineLimit(1)
                Spacer(minLength: 8)
                if !snippet.isOn { Text("Off").font(SettingsMetrics.rowSubtitleFont).foregroundStyle(.secondary) }
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
            }
            .font(.system(size: 12))
            .opacity(snippet.isOn ? 1 : 0.6)
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(SettingsTheme.paper.opacity(0.05)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(snippet.title), trigger \(snippet.trigger.isEmpty ? "none" : snippet.trigger)")
        .accessibilityHint("Edits it")
    }

    @ViewBuilder private var editor: some View {
        if let draft {
            SnippetEditor(
                snippet: Binding(get: { self.draft ?? draft }, set: { self.draft = $0 }),
                folders: module.library.folders.map(\.name).filter { !$0.isEmpty },
                clash: module.library.snippets.first { $0.hasSameTrigger(as: draft) },
                isNew: !module.library.snippets.contains { $0.id == draft.id }
            ) {
                module.save($0)
                self.draft = nil
            } onDelete: {
                module.delete(draft)
                self.draft = nil
            } onCancel: { self.draft = nil }
        }
    }
}

private struct SnippetEditor: View {
    @Binding var snippet: Snippet
    let folders: [String]
    let clash: Snippet?
    let isNew: Bool
    let onSave: (Snippet) -> Void
    let onDelete: () -> Void
    let onCancel: () -> Void
    @State private var isDeleting = false

    private static let variables: [(name: String, text: String)] = [
        ("Date", "{{date}}"), ("Time", "{{time}}"), ("In a week", "{{date+7d}}"), ("Own format", "{{date:yyyy-MM-dd}}"),
        ("Clipboard", SnippetTemplate.clipboard), ("Cursor", SnippetTemplate.cursor),
    ]

    private var problem: String? {
        if Snippet.cleanTrigger(snippet.trigger) == nil {
            return "A trigger is one word of up to \(Snippet.maxTrigger) characters."
        }
        if let clash { return "“\(clash.title)” already has this trigger." }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                TextField("Trigger, like ;addr", text: $snippet.trigger)
                    .font(.system(size: 12, design: .monospaced))
                    .frame(width: 150)
                    .accessibilityLabel("Trigger")
                TextField("Name (optional)", text: $snippet.name).accessibilityLabel("Name")
                TextField("Folder", text: $snippet.folder).frame(width: 110).accessibilityLabel("Folder")
                if !folders.isEmpty {
                    Menu {
                        ForEach(folders, id: \.self) { folder in Button(folder) { snippet.folder = folder } }
                        Divider()
                        Button("None") { snippet.folder = "" }
                    } label: { Image(systemName: "folder") }
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .accessibilityLabel("Choose a folder")
                }
            }
            .textFieldStyle(.roundedBorder)
            TextEditor(text: $snippet.text)
                .font(.system(size: 12))
                .scrollContentBackground(.hidden)
                .padding(6)
                .frame(height: 96)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.black.opacity(0.25)))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(SettingsTheme.surfaceStroke, lineWidth: 1)
                        .allowsHitTesting(false)
                )
                .accessibilityLabel("Text")
            ShelfFlowLayout(spacing: 6) {
                ForEach(Self.variables, id: \.text) { variable in
                    Button(variable.name) { snippet.text += variable.text }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(SettingsTheme.paper.opacity(0.09)))
                        .help("Adds \(variable.text)")
                        .accessibilityLabel("Add \(variable.name)")
                }
            }
            HStack(spacing: 16) {
                Toggle("Wait for a space", isOn: $snippet.waitsForSpace)
                    .help("Expands once a space, Tab or Return follows the trigger")
                Toggle("Match case", isOn: $snippet.matchesCase)
                Toggle("On", isOn: $snippet.isOn)
            }
            .toggleStyle(.checkbox)
            .font(.system(size: 12))
            if let problem {
                Text(problem).font(SettingsMetrics.rowSubtitleFont).foregroundStyle(SettingsTheme.caution)
            }
            HStack(spacing: 8) {
                if !isNew { Button("Delete…", role: .destructive) { isDeleting = true } }
                Spacer()
                Button("Cancel", action: onCancel)
                Button("Save") {
                    var result = snippet
                    result.trigger = Snippet.cleanTrigger(snippet.trigger) ?? ""
                    result.folder = snippet.folder.trimmingCharacters(in: .whitespaces)
                    onSave(result)
                }
                .disabled(problem != nil || snippet.text.isEmpty)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(SettingsTheme.paper.opacity(0.06)))
        .confirmationDialog("Delete this snippet?", isPresented: $isDeleting) {
            Button("Delete", role: .destructive, action: onDelete)
        }
    }
}
