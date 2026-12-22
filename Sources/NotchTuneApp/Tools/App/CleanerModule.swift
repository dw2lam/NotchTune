import SwiftUI

@MainActor
final class CleanerModule: AppWindowModule {
    let model: CleanerModel

    init(_ context: ToolContext, _ services: AppToolServices) {
        model = CleanerModel(services: services, options: AppToolOptions(defaults: context.defaults, feature: .cleaner))
        super.init(.cleaner, context, services)
    }

    override var windowSize: CGSize { CGSize(width: 660, height: 620) }
    override var windowContent: AnyView {
        AnyView(CleanerView(model: model, needsAccess: !hasFullDiskAccess) { [weak self] in self?.askForFullDiskAccess() })
    }
    override var settingsView: AnyView? { AnyView(CleanerSettings(model: model)) }
    override func windowClosed() { model.rest() }

    override func stop() {
        super.stop()
        model.reset()
    }
}

struct CleanerSettings: View {
    @Bindable var model: CleanerModel

    var body: some View {
        SettingsPickerRow("Old downloads", subtitle: "What counts as old. Off leaves your Downloads folder alone.",
                          selection: $model.downloadDays, segments: CleanerRules.downloadAges.map {
            SettingsSegment($0, $0 == 0 ? "Off" : $0 == 365 ? "1 year" : "\($0) days")
        })
        ForEach(CleanerCategory.allCases.filter { $0 != .downloads }) { category in
            SettingsRowDivider()
            SettingsToggleRow(category.title, subtitle: category.explanation, isOn: Binding(
                get: { model.categories.contains(category) },
                set: { if $0 { model.categories.insert(category) } else { model.categories.remove(category) } }
            ))
        }
    }
}

struct CleanerView: View {
    @Bindable var model: CleanerModel
    var needsAccess = false
    var askForAccess: () -> Void = {}

    var body: some View {
        AppToolPage(title: "Cleaner", subtitle: subtitle, symbol: ToolFeatureID.cleaner.info.symbol) {
            switch model.phase {
            case .scanning:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    AppToolButton("Stop") { model.cancel() }
                }
            case .results: AppToolButton("Scan Again", symbol: "arrow.clockwise") { model.scan() }
            case .idle, .cleaning, .done: EmptyView()
            }
        } content: {
            content
        } footer: {
            if model.phase == .results, !model.items.isEmpty {
                AppToolActionBar {
                    Text("\(model.selected.count) selected · \(model.selectedBytes.fileSize)")
                } trailing: {
                    AppToolButton("Move to Trash…", symbol: "trash", kind: .primary) { model.confirming = .clean }
                        .disabled(model.selected.isEmpty)
                }
            }
        }
        .appToolSheet(isShown: model.confirming != nil) { confirmation }
    }

    private var subtitle: String {
        switch model.phase {
        case .idle: "Looks only when you ask, and only in your home folder."
        case .scanning(let category): category.map { "Looking at \($0.title.prefix(1).lowercased() + $0.title.dropFirst())…" } ?? "Looking…"
        case .results: "\(model.totalBytes.fileSize) found"
        case .cleaning: "Moving to the Trash…"
        case .done: "Done"
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .idle:
            AppToolPlaceholder(symbol: "sparkles", title: "Find space to reclaim",
                               text: "Caches, logs, build products and old downloads. You see every item and its size before anything moves.") {
                AppToolButton("Scan", kind: .primary) { model.scan() }
            }
            if needsAccess { accessNote }
        case .cleaning:
            AppToolPlaceholder(symbol: "trash", title: "Moving to the Trash…", text: "You can close this window.", isBusy: true) {}
        case .done(let outcome):
            AppToolPlaceholder(symbol: "checkmark.circle", title: outcome.moved == 0 ? "Nothing was moved" : "\(outcome.bytes.fileSize) moved to the Trash",
                               text: outcome.moved == 0 ? "" : "Empty the Trash to get the space back. Until then you can put anything back.") {
                HStack(spacing: 8) {
                    if outcome.moved > 0, model.trashEmptied != true {
                        AppToolButton("Empty Trash…") { model.confirming = .emptyTrash }
                    }
                    AppToolButton("Scan Again") { model.scan() }
                }
            }
            if model.trashEmptied == false { trashFailed }
            if !outcome.kept.isEmpty {
                AppToolNote("Left alone because they changed, are in use again or macOS said no: \(ListFormatter.localizedString(byJoining: Array(outcome.kept.prefix(8)))).",
                            symbol: "exclamationmark.triangle", isWarning: true)
            }
        case .scanning, .results:
            if model.phase == .results, model.items.isEmpty {
                AppToolPlaceholder(symbol: "checkmark.circle", title: "Nothing worth cleaning", text: "Your caches and logs are already small.") {}
            }
            ForEach(CleanerCategory.allCases) { category in
                let items = model.items.filter { $0.category == category }
                if !items.isEmpty { CleanerCategoryCard(model: model, category: category, items: items) }
            }
            if model.phase == .results { trashRow }
            if needsAccess { accessNote }
        }
    }

    private var accessNote: some View {
        AppToolNote(symbol: "lock", text: "With \(PermissionKind.fullDiskAccess.title) the Cleaner can also see your Trash.") {
            AppToolButton("Allow…", label: "Allow \(PermissionKind.fullDiskAccess.title)", action: askForAccess)
        }
    }

    private var trashFailed: some View {
        AppToolNote("Finder didn't empty the Trash. Allow NotchTune to control Finder, or empty it yourself.", symbol: "exclamationmark.triangle", isWarning: true)
    }

    @ViewBuilder
    private var trashRow: some View {
        if let size = model.trashSize, size > 0 {
            AppToolNote(symbol: "trash", text: "The Trash holds \(size.fileSize).") {
                AppToolButton("Empty…", label: "Empty Trash") { model.confirming = .emptyTrash }
            }
        }
        if model.trashEmptied == false { trashFailed }
    }

    @ViewBuilder
    private var confirmation: some View {
        if model.confirming == .clean {
            let items = model.selectedItems.sorted { $0.size > $1.size }
            AppToolConfirmation(
                title: "Move \(items.count) item\(items.count == 1 ? "" : "s") to the Trash?",
                message: "\(model.selectedBytes.fileSize) in all. You can put anything back until you empty the Trash.",
                rows: items.map {
                    AppToolConfirmRow(id: $0.id, title: $0.name, detail: ($0.path as NSString).abbreviatingWithTildeInPath, value: $0.size.fileSize)
                },
                action: "Move to Trash", cancel: { model.confirming = nil }, confirm: { model.confirm() }
            )
        } else {
            AppToolConfirmation(
                title: "Empty the Trash?",
                message: "Finder deletes everything in it for good, including things you put there yourself. This can't be undone.",
                action: "Empty Trash", cancel: { model.confirming = nil }, confirm: { model.confirm() }
            )
        }
    }
}

private struct CleanerCategoryCard: View {
    @Bindable var model: CleanerModel
    let category: CleanerCategory
    let items: [CleanerItem]
    /// Thousands of rows at once would hold the window up.
    @State private var limit = 50

    private var isExpanded: Bool { model.expanded.contains(category) }

    var body: some View {
        AppToolRows {
            let chosen = items.filter { model.selected.contains($0.id) }.count
            HStack(spacing: 10) {
                AppToolCheckbox(category.title, state: chosen == 0 ? .off : chosen == items.count ? .on : .some) { model.toggleAll(category) }
                Button {
                    if isExpanded { model.expanded.remove(category) } else { model.expanded.insert(category) }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: category.symbol)
                            .font(.system(size: 13, weight: .medium)).frame(width: 20)
                            .foregroundStyle(V6Palette.paper.opacity(0.65))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(category.title).font(.system(size: 13, weight: .medium))
                            Text(category.explanation).font(.system(size: 11)).foregroundStyle(V6Palette.paper.opacity(0.5))
                                .fixedSize(horizontal: false, vertical: true)
                                .multilineTextAlignment(.leading)
                        }
                        Spacer(minLength: 8)
                        Text(items.reduce(0) { $0 + $1.size }.fileSize).font(.system(size: 12.5, weight: .medium)).monospacedDigit()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9.5, weight: .bold))
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            .foregroundStyle(V6Palette.paper.opacity(0.4))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(category.title), \(items.count) items")
                .accessibilityHint(isExpanded ? "Hides the items" : "Shows the items")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            if isExpanded {
                ForEach(items.prefix(limit)) { item in
                    AppToolRowDivider(inset: 44)
                    row(item)
                }
                if items.count > limit {
                    AppToolRowDivider(inset: 44)
                    Button("Show \(min(100, items.count - limit)) more") { limit += 100 }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(V6Palette.paper.opacity(0.7))
                        .padding(.leading, 44).padding(.vertical, 8)
                }
            }
        }
    }

    private func row(_ item: CleanerItem) -> some View {
        HStack(spacing: 8) {
            AppToolCheckbox(item.name, isOn: model.selected.contains(item.id)) { model.toggle(item) }
            VStack(alignment: .leading, spacing: 1) {
                Text(item.name).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                Text(item.detail.isEmpty ? (item.path as NSString).abbreviatingWithTildeInPath : item.detail)
                    .font(.system(size: 10.5)).foregroundStyle(V6Palette.paper.opacity(0.42))
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Text(item.size.fileSize).font(.system(size: 11.5)).monospacedDigit().foregroundStyle(V6Palette.paper.opacity(0.65))
            AppToolIconButton(symbol: "magnifyingglass", label: "Show \(item.name) in Finder", size: 20) { model.services.reveal([item.path]) }
        }
        .padding(.leading, 40)
        .padding(.trailing, 14)
        .padding(.vertical, 5)
    }
}
