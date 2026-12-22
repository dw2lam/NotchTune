import SwiftUI

@MainActor
final class MessagingDownloadsModule: AppWindowModule {
    let model: MessagingDownloadsModel

    init(_ context: ToolContext, _ services: AppToolServices) {
        model = MessagingDownloadsModel(services: services, options: AppToolOptions(defaults: context.defaults, feature: .messagingDownloads))
        super.init(.messagingDownloads, context, services)
    }

    override var windowContent: AnyView { AnyView(MessagingDownloadsView(model: model)) }
    override var settingsView: AnyView? { AnyView(MessagingDownloadsSettings(model: model)) }
    override func windowWillOpen() { model.load() }
    override func windowClosed() { model.reset() }

    override func stop() {
        super.stop()
        model.reset()
    }
}

struct MessagingDownloadsSettings: View {
    @Bindable var model: MessagingDownloadsModel

    var body: some View {
        SettingsPickerRow("Suggest files older than", subtitle: "They start selected. Nothing moves until you confirm.",
                          selection: $model.age, segments: ChatFiles.ages.map { SettingsSegment($0, $0 == 1 ? "1 day" : "\($0) days") })
        SettingsRowDivider()
        SettingsPickerRow("Organize into", subtitle: "Folders inside Downloads, one for each chat app.", selection: $model.layout, segments: [
            SettingsSegment(.flat, "App"), SettingsSegment(.kind, "App and type"), SettingsSegment(.month, "App and month"),
        ])
        SettingsRowDivider()
        SettingsToggleRow("Trash duplicates", subtitle: "When organizing, a file identical to one already there goes to the Trash.",
                          isOn: $model.trashesDuplicates)
        ForEach(ChatFile.Kind.allCases) { kind in
            SettingsRowDivider()
            SettingsToggleRow("Suggest \(kind == .other ? "other files" : kind.title.lowercased())", isOn: Binding(
                get: { model.kinds.contains(kind) },
                set: { if $0 { model.kinds.insert(kind) } else { model.kinds.remove(kind) } }
            ))
        }
    }
}

struct MessagingDownloadsView: View {
    @Bindable var model: MessagingDownloadsModel

    var body: some View {
        AppToolPage(title: ToolFeatureID.messagingDownloads.title, subtitle: subtitle, symbol: ToolFeatureID.messagingDownloads.info.symbol) {
            if model.isWorking {
                ProgressView().controlSize(.small)
            } else {
                AppToolIconButton(symbol: "arrow.clockwise", label: "Look again", size: 28) { model.load() }
            }
        } content: {
            if let outcome = model.outcome { result(outcome) }
            if let problem = model.undoProblem { AppToolNote(problem, symbol: "exclamationmark.triangle", isWarning: true) }
            if !model.hasLoaded {
                AppToolPlaceholder(symbol: "tray", title: "Looking in Downloads…", text: "", isBusy: true) {}
            } else if model.files.isEmpty {
                AppToolPlaceholder(symbol: "checkmark.circle", title: "Nothing from a chat app",
                                   text: "Files that WhatsApp, Telegram, Signal and others save to Downloads show up here.") {}
            } else {
                AppToolRows {
                    LazyVStack(spacing: 0) {
                        ForEach(model.files) { file in
                            if file.id != model.files.first?.id { AppToolRowDivider(inset: 44) }
                            row(file)
                        }
                    }
                }
            }
        } footer: {
            if !model.files.isEmpty {
                AppToolActionBar {
                    Text("\(model.selected.count) selected · \(model.selectedBytes.fileSize)")
                } trailing: {
                    HStack(spacing: 8) {
                        AppToolButton("Organize…", symbol: "folder") { model.confirming = .organize }
                        AppToolButton("Move to Trash…", symbol: "trash", kind: .primary) { model.confirming = .trash }
                    }
                    .disabled(model.selected.isEmpty || model.isWorking)
                }
            }
        }
        .appToolSheet(isShown: model.confirming != nil) {
            let files = model.selectedFiles
            let isTrash = model.confirming == .trash
            let count = "\(files.count) file\(files.count == 1 ? "" : "s")"
            AppToolConfirmation(
                title: isTrash ? "Move \(count) to the Trash?" : "Organize \(count)?",
                message: isTrash ? "\(model.selectedBytes.fileSize) in all. The chats themselves aren't touched."
                    : "They move into folders inside Downloads.\(model.trashesDuplicates ? " Identical copies of files already there go to the Trash." : "")",
                rows: files.map { file in
                    AppToolConfirmRow(id: file.id, title: file.name,
                                      detail: isTrash ? "From \(file.app)" : "To " + ChatFileWorker.folder(for: file, layout: model.layout).joined(separator: "/"),
                                      value: file.size.fileSize)
                },
                action: isTrash ? "Move to Trash" : "Organize", isDestructive: isTrash,
                cancel: { model.confirming = nil }, confirm: { model.confirm() }
            )
        }
    }

    private var subtitle: String {
        guard model.hasLoaded, !model.files.isEmpty else { return "What chat apps saved to your Downloads folder." }
        return "\(model.files.count) in Downloads, \(model.files.reduce(0) { $0 + $1.size }.fileSize)"
    }

    private func result(_ outcome: ChatFileWorker.Outcome) -> some View {
        var parts: [String] = []
        if outcome.organized > 0 { parts.append("\(outcome.organized) organized") }
        if outcome.trashed > 0 { parts.append("\(outcome.trashed) moved to the Trash") }
        if !outcome.kept.isEmpty { parts.append("\(outcome.kept.count) left alone because they changed or macOS said no") }
        return AppToolNote(symbol: outcome.kept.isEmpty ? "checkmark.circle" : "exclamationmark.triangle", isWarning: !outcome.kept.isEmpty,
                           text: parts.joined(separator: ", ") + ".") {
            if !outcome.moves.isEmpty { AppToolButton("Undo") { model.undo() }.disabled(model.isWorking) }
        }
    }

    private func row(_ file: ChatFile) -> some View {
        let isKept = model.isKept(file)
        return HStack(spacing: 8) {
            AppToolCheckbox(file.name, isOn: model.selected.contains(file.id)) { model.toggle(file) }.disabled(isKept)
            Image(systemName: file.kind.symbol).font(.system(size: 12)).foregroundStyle(V6Palette.paper.opacity(0.55)).frame(width: 18)
                .accessibilityLabel(file.kind.title)
            VStack(alignment: .leading, spacing: 1) {
                Text(file.name).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle)
                Text("\(file.app) · \(file.downloaded.formatted(date: .abbreviated, time: .omitted))\(isKept ? " · Kept" : "")")
                    .font(.system(size: 10.5)).foregroundStyle(V6Palette.paper.opacity(0.45))
            }
            Spacer(minLength: 8)
            Text(file.size.fileSize).font(.system(size: 11.5)).monospacedDigit().foregroundStyle(V6Palette.paper.opacity(0.65))
            AppToolIconButton(symbol: isKept ? "pin.fill" : "pin", label: isKept ? "Stop keeping \(file.name)" : "Keep \(file.name)", size: 20) { model.toggleKept(file) }
            AppToolIconButton(symbol: "magnifyingglass", label: "Show \(file.name) in Finder", size: 20) { model.services.reveal([file.path]) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
}
