import AppKit
import SwiftUI

struct CommandBarSettingsView: View {
    let module: CommandBarModule
    let options: CommandBarOptions
    @State private var shortcut: ToolShortcut?
    @State private var ignored = ""

    init(module: CommandBarModule, options: CommandBarOptions) {
        self.module = module
        self.options = options
        options.load()
        _shortcut = State(initialValue: module.shortcut)
        _ignored = State(initialValue: options.ignored.joined(separator: ", "))
    }

    var body: some View {
        ToolShortcutRow(
            title: "Open the command bar", subtitle: "Press it again, or Esc, to close.",
            name: CommandBarModule.shortcutName, shortcut: shortcut
        ) {
            shortcut = $0
            module.setShortcut($0)
        }
        SettingsRowDivider()
        SettingsPickerRow(
            "Results", subtitle: "The most rows to show.",
            selection: Binding(get: { options.limit }, set: options.setLimit), style: .segmented,
            segments: CommandBarOptions.limits.map { SettingsSegment($0, "\($0)") }
        )
        SettingsRowDivider()
        SettingsToggleRow(
            "Suggest before typing", subtitle: "Starts with what you run most. Off shows only the field.",
            isOn: Binding(get: { options.suggests }, set: options.setSuggests)
        )
        SettingsRowDivider()
        SettingsStackedRow("Look in") {
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], spacing: 10) {
                ForEach(CommandBarSource.allCases) { source in
                    Toggle(source.title, isOn: Binding(get: { options.isOn(source) }, set: { options.set(source, on: $0) }))
                        .toggleStyle(.checkbox)
                        .font(SettingsMetrics.rowSubtitleFont)
                        .help(source.detail)
                        .accessibilityHint(source.detail)
                }
            }
        }
        if options.isOn(.files) {
            SettingsRowDivider()
            folders
            SettingsRowDivider()
            SettingsRow("Skip names", subtitle: "Folders and files to leave out, separated by commas, like build, *.log.") {
                TextField("None", text: $ignored)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 180)
                    .onSubmit { options.setIgnored(ignored) }
                    .onDisappear { options.setIgnored(ignored) }
                    .accessibilityLabel("Names to skip in file search")
            }
        }
        if options.isOn(.web) {
            SettingsRowDivider()
            SettingsPickerRow(
                "Search the web with", selection: Binding(get: { options.engine }, set: options.setEngine),
                segments: CommandBarSearchEngine.allCases.map { SettingsSegment($0, $0.title) }
            )
        }
        if options.isOn(.emoji) {
            SettingsRowDivider()
            SettingsToggleRow(
                "Type emoji at the cursor",
                subtitle: "Needs \(PermissionKind.accessibility.title). Without it, or when off, the emoji is copied.",
                isOn: Binding(get: { options.typesEmoji }, set: options.setTypesEmoji)
            )
            SettingsRowDivider()
            SettingsPickerRow(
                "Skin tone", selection: Binding(get: { options.skinTone }, set: options.setSkinTone), style: .segmented,
                segments: CommandBarEmoji.SkinTone.allCases.map { SettingsSegment($0, $0.swatch) }
            )
        }
        SettingsRowDivider()
        saved
        SettingsRowDivider()
        aliases
        SettingsRowDivider()
        SettingsRow("What you run", subtitle: "Kept on this Mac to order results. What you type is never saved.") {
            Button("Forget") { options.forgetUse() }
                .disabled(options.usage.isEmpty)
                .accessibilityLabel("Forget what you run")
        }
    }

    private var folders: some View {
        SettingsStackedRow("Folders to search", subtitle: "Your home folder leaves out Library.") {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(options.folders, id: \.self) { folder in
                    HStack(spacing: 8) {
                        Image(systemName: "folder").foregroundStyle(.secondary).accessibilityHidden(true)
                        Text(folder == "~" ? "Home" : folder).font(SettingsMetrics.rowSubtitleFont).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        SettingsIconButton(systemName: "minus", help: "Stop searching \(folder)") {
                            options.setFolders(options.folders.filter { $0 != folder })
                        }
                    }
                }
                HStack(spacing: 8) {
                    Button("Add Folder…", action: addFolder)
                    if !options.folders.contains("~") {
                        Button("Add Home") { options.setFolders(options.folders + ["~"]) }
                    }
                }
            }
        }
    }

    private var saved: some View {
        SettingsStackedRow(
            "Your shortcuts",
            subtitle: "Type the name to open one. In a link, \(CommandBarSaved.queryToken) stands for what you type after the name; a script gets it as its argument."
        ) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(options.saved) { item in
                    CommandBarSavedRow(item: item) { changed in
                        options.setSaved(options.saved.map { $0.id == changed.id ? changed : $0 })
                    } remove: {
                        options.setSaved(options.saved.filter { $0.id != item.id })
                    }
                }
                Button("Add Shortcut") { options.setSaved(options.saved + [CommandBarSaved()]) }
                    .disabled(options.saved.count >= CommandBarOptions.maxSaved)
            }
        }
    }

    private var aliases: some View {
        let targets = module.aliasTargets
        let titles = Dictionary(targets.flatMap(\.items).map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        return SettingsStackedRow("Short names", subtitle: "Type yours to put an app or tool first, like ps for Photoshop.") {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(options.aliases.keys.sorted(), id: \.self) { id in
                    CommandBarAliasRow(title: titles[id] ?? Self.fallbackTitle(id), alias: options.aliases[id] ?? "") {
                        options.setAlias($0, for: id)
                    }
                }
                Menu("Add Short Name") {
                    ForEach(targets, id: \.title) { group in
                        Menu(group.title) {
                            ForEach(group.items.filter { options.aliases[$0.id] == nil }, id: \.id) { item in
                                Button(item.title) { options.setAlias(Self.suggestedAlias(item.title), for: item.id) }
                            }
                        }
                    }
                }
                .fixedSize()
                .disabled(targets.isEmpty)
            }
        }
    }

    /// Before the index is ready, or for something that's gone.
    static func fallbackTitle(_ id: String) -> String {
        guard id.hasPrefix("app.") else { return "Not available now" }
        return ((id as NSString).lastPathComponent as NSString).deletingPathExtension
    }

    /// "Visual Studio Code" starts as "vsc", "Safari" as "sa".
    static func suggestedAlias(_ title: String) -> String {
        let words = CommandBarSearch.normalized(title).split(separator: " ")
        return words.count > 1 ? String(words.compactMap(\.first)) : String(words.first?.prefix(2) ?? "")
    }

    private func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Search"
        guard panel.runModal() == .OK else { return }
        options.setFolders(options.folders + panel.urls.map(\.path))
    }
}

private struct CommandBarSavedRow: View {
    let item: CommandBarSaved
    let change: (CommandBarSaved) -> Void
    let remove: () -> Void
    @State private var name: String
    @State private var destination: String

    init(item: CommandBarSaved, change: @escaping (CommandBarSaved) -> Void, remove: @escaping () -> Void) {
        self.item = item
        self.change = change
        self.remove = remove
        _name = State(initialValue: item.name)
        _destination = State(initialValue: item.destination)
    }

    var body: some View {
        HStack(spacing: 8) {
            SettingsMenuPicker(
                "Kind", selection: Binding(get: { item.kind }, set: { kind in save { $0.kind = kind } }),
                segments: CommandBarSaved.Kind.allCases.map { SettingsSegment($0, $0.title) }
            )
            TextField("Name", text: $name)
                .frame(width: 90)
                .accessibilityLabel("Shortcut name")
                .onChange(of: name) { save { $0.name = name } }
            TextField(item.kind.prompt, text: $destination)
                .accessibilityLabel("Shortcut destination")
                .onChange(of: destination) { save { $0.destination = destination } }
            if item.kind != .link {
                SettingsIconButton(systemName: "folder", help: "Choose…") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = item.kind == .place
                    panel.canChooseFiles = true
                    guard panel.runModal() == .OK, let path = panel.url?.path else { return }
                    destination = (path as NSString).abbreviatingWithTildeInPath
                }
            }
            SettingsIconButton(systemName: "minus", help: "Remove \(name.isEmpty ? "shortcut" : name)", action: remove)
        }
        .textFieldStyle(.roundedBorder)
        .font(SettingsMetrics.rowSubtitleFont)
    }

    private func save(_ edit: (inout CommandBarSaved) -> Void) {
        var changed = item
        changed.name = name
        changed.destination = destination
        edit(&changed)
        change(changed)
    }
}

private struct CommandBarAliasRow: View {
    let title: String
    let save: (String?) -> Void
    @State private var alias: String

    init(title: String, alias: String, save: @escaping (String?) -> Void) {
        self.title = title
        self.save = save
        _alias = State(initialValue: alias)
    }

    var body: some View {
        HStack(spacing: 8) {
            TextField("Name", text: $alias)
                .textFieldStyle(.roundedBorder)
                .frame(width: 90)
                .accessibilityLabel("Short name for \(title)")
                // An empty field is one being retyped, not a removal.
                .onChange(of: alias) { if !alias.isEmpty { save(alias) } }
            Text(title).font(SettingsMetrics.rowSubtitleFont).lineLimit(1)
            Spacer()
            SettingsIconButton(systemName: "minus", help: "Remove the short name for \(title)") { save(nil) }
        }
        .font(SettingsMetrics.rowSubtitleFont)
    }
}
