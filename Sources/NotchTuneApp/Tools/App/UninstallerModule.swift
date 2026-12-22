import SwiftUI

@MainActor
final class UninstallerModule: AppWindowModule {
    let model: UninstallerModel
    /// Only while the window is open.
    private var quitObserver: NSObjectProtocol?
    private let workspaceCenter: NotificationCenter

    init(_ context: ToolContext, _ services: AppToolServices, workspaceCenter: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        model = UninstallerModel(services: services)
        self.workspaceCenter = workspaceCenter
        super.init(.uninstaller, context, services)
        model.hasAccess = { [weak self] in self?.hasFullDiskAccess ?? false }
    }

    override var windowContent: AnyView {
        AnyView(UninstallerView(model: model, needsAccess: !hasFullDiskAccess) { [weak self] in self?.askForFullDiskAccess() })
    }
    override func windowWillOpen() {
        model.load()
        guard quitObserver == nil else { return }
        // The app may be quit from its own menu while its files are listed.
        quitObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { _ = self?.model.checkRunning() }
        }
    }

    override func windowClosed() {
        if let quitObserver { workspaceCenter.removeObserver(quitObserver) }
        quitObserver = nil
        model.rest()
    }

    override func stop() {
        super.stop()
        model.reset()
    }
}

struct UninstallerView: View {
    @Bindable var model: UninstallerModel
    var needsAccess = false
    var askForAccess: () -> Void = {}
    @State private var isTargeted = false

    var body: some View {
        AppToolPage(title: "Uninstaller", subtitle: subtitle, symbol: ToolFeatureID.uninstaller.info.symbol) {
            switch model.phase {
            case .plan, .done: AppToolButton("All Apps", symbol: "chevron.left") { model.back() }
            case .list, .reading, .removing: EmptyView()
            }
        } content: {
            if let problem = model.problem { AppToolNote(problem, symbol: "exclamationmark.triangle", isWarning: true) }
            switch model.phase {
            case .list: list
            case .reading(let name):
                AppToolPlaceholder(symbol: "magnifyingglass", title: "Looking for files of \(name)…", text: "", isBusy: true) {}
            case .plan(let plan): details(plan)
            case .removing(let name):
                AppToolPlaceholder(symbol: "trash", title: "Moving \(name) to the Trash…", text: "", isBusy: true) {}
            case .done(let name, let outcome): done(name, outcome)
            }
        } footer: {
            if case .plan(let plan) = model.phase {
                let items = model.chosen(plan)
                AppToolActionBar {
                    Text("\(items.count + 1) item\(items.isEmpty ? "" : "s") · \((plan.bundle.size + items.reduce(0) { $0 + $1.size }).fileSize)")
                } trailing: {
                    AppToolButton("Move to Trash…", symbol: "trash", kind: .primary) { model.askToRemove() }
                        .disabled(model.runningPID != nil)
                }
            }
        }
        .overlay {
            if isTargeted {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(V6Palette.paper.opacity(0.5), style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        .appToolDrop(isTargeted: $isTargeted) { model.drop($0) }
        .appToolSheet(isShown: model.isConfirming) {
            if case .plan(let plan) = model.phase {
                let items = [plan.bundle] + model.chosen(plan)
                AppToolConfirmation(
                    title: "Move \(plan.app.name) to the Trash?",
                    message: "\(items.reduce(0) { $0 + $1.size }.fileSize) in all. You can put everything back until you empty the Trash.",
                    rows: items.map {
                        AppToolConfirmRow(id: $0.id, title: $0.kind == .app ? plan.app.fileName : $0.kind.rawValue,
                                          detail: model.services.short($0.path), value: $0.size.fileSize)
                    },
                    action: "Move to Trash", cancel: { model.isConfirming = false }, confirm: { model.confirm() }
                )
            }
        }
    }

    private var subtitle: String {
        if case .plan(let plan) = model.phase { return plan.app.bundleID }
        return "Pick an app, or drop one here."
    }

    @ViewBuilder
    private var list: some View {
        AppToolSearchField(prompt: "Find an app", text: $model.query)
        let apps = model.visibleApps
        if apps.isEmpty {
            AppToolPlaceholder(symbol: "app.dashed", title: model.isLoading ? "Reading your apps…" : "No app found",
                               text: model.isLoading ? "" : "Apps that are part of macOS aren't listed.", isBusy: model.isLoading) {}
        } else {
            AppToolRows {
                LazyVStack(spacing: 0) {
                    ForEach(apps) { app in
                        if app.id != apps.first?.id { AppToolRowDivider(inset: 54) }
                        UninstallerAppRow(app: app) { model.choose(app.path) }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func details(_ plan: UninstallPlan) -> some View {
        HStack(spacing: 14) {
            AppToolIcon(path: plan.app.path, size: 48)
            VStack(alignment: .leading, spacing: 3) {
                Text(plan.app.name).font(.system(size: 15, weight: .semibold))
                Text((plan.app.version.isEmpty ? "" : "Version \(plan.app.version) · ") + plan.bundle.size.fileSize)
                    .font(.system(size: 12)).monospacedDigit().foregroundStyle(V6Palette.paper.opacity(0.55))
            }
            Spacer()
        }
        .padding(.vertical, 4)
        if model.runningPID != nil {
            AppToolNote(symbol: "exclamationmark.triangle", isWarning: true, text: "\(plan.app.name) is open. Quit it first.") {
                AppToolButton("Quit", label: "Quit \(plan.app.name)") { model.quit() }
            }
        }
        if let cask = plan.cask {
            AppToolNote("Homebrew installed this as “\(cask)”. Uninstall it there instead, so Homebrew knows it's gone.", symbol: "mug")
        }
        if plan.hasOtherCopy {
            AppToolNote("There's another copy of this app on your Mac, so its files stay.")
        } else {
            group("Its files", plan.leftovers.filter(\.isExact), empty: "Nothing else was found for this app.")
            let named = plan.leftovers.filter { !$0.isExact }
            if !named.isEmpty {
                group("Same name", named, empty: "")
                AppToolNote("These carry the app's name but not its identifier. Check that they aren't another app's.")
            }
            if needsAccess {
                AppToolNote(symbol: "lock", text: "Sandboxed apps keep their files in a container. Seeing it needs \(PermissionKind.fullDiskAccess.title).") {
                    AppToolButton("Allow…", label: "Allow \(PermissionKind.fullDiskAccess.title)", action: askForAccess)
                }
            }
        }
    }

    @ViewBuilder
    private func group(_ title: String, _ items: [UninstallItem], empty: String) -> some View {
        AppToolSectionTitle(title, detail: items.isEmpty ? nil : items.reduce(0) { $0 + $1.size }.fileSize)
        if items.isEmpty {
            AppToolNote(empty)
        } else {
            AppToolRows {
                ForEach(items) { item in
                    if item.id != items.first?.id { AppToolRowDivider(inset: 44) }
                    HStack(spacing: 8) {
                        AppToolCheckbox("\(item.kind.rawValue), \((item.path as NSString).lastPathComponent)", isOn: model.selected.contains(item.id)) { model.toggle(item) }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.kind.rawValue).font(.system(size: 12, weight: .medium))
                            Text(model.services.short(item.path))
                                .font(.system(size: 10.5)).foregroundStyle(V6Palette.paper.opacity(0.45)).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer(minLength: 8)
                        Text(item.size.fileSize).font(.system(size: 11.5)).monospacedDigit().foregroundStyle(V6Palette.paper.opacity(0.65))
                        AppToolIconButton(symbol: "magnifyingglass", label: "Show in Finder", size: 20) { model.services.reveal([item.path]) }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                }
            }
        }
    }

    @ViewBuilder
    private func done(_ name: String, _ outcome: Uninstaller.Outcome) -> some View {
        if outcome.appStayed {
            AppToolPlaceholder(symbol: "exclamationmark.triangle", title: "\(name) couldn't be moved",
                               text: "macOS didn't allow it, or the app changed. Nothing was touched. You can drag it to the Trash in Finder, which can ask for your password.") {
                AppToolButton("Show in Finder") { model.services.reveal(outcome.kept.map(\.path)) }
            }
        } else {
            AppToolPlaceholder(symbol: "checkmark.circle", title: "\(name) is in the Trash",
                               text: "\(outcome.moved) item\(outcome.moved == 1 ? "" : "s"), \(outcome.bytes.fileSize). Empty the Trash to get the space back.") {}
            if !outcome.kept.isEmpty {
                AppToolNote(symbol: "exclamationmark.triangle", isWarning: true,
                            text: "\(outcome.kept.count) item\(outcome.kept.count == 1 ? "" : "s") couldn't be moved.") {
                    AppToolButton("Show in Finder") { model.services.reveal(outcome.kept.map(\.path)) }
                }
            }
        }
    }
}

private struct UninstallerAppRow: View {
    let app: InstalledApp
    let choose: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: choose) {
            HStack(spacing: 12) {
                AppToolIcon(path: app.path)
                Text(app.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Spacer(minLength: 8)
                Text(app.version).font(.system(size: 11.5)).monospacedDigit().foregroundStyle(V6Palette.paper.opacity(0.45))
                Image(systemName: "chevron.right").font(.system(size: 9.5, weight: .bold)).foregroundStyle(V6Palette.paper.opacity(0.35))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(V6Palette.paper.opacity(isHovered ? 0.05 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel("Uninstall \(app.name)")
    }
}
