import SwiftUI

@MainActor
final class HomebrewModule: AppWindowModule {
    let model: HomebrewModel

    init(_ context: ToolContext, _ services: AppToolServices) {
        model = HomebrewModel(services: services, options: AppToolOptions(defaults: context.defaults, feature: .homebrew))
        super.init(.homebrew, context, services)
    }

    override var windowSize: CGSize { CGSize(width: 680, height: 600) }
    override var windowContent: AnyView { AnyView(HomebrewView(model: model)) }
    override var settingsView: AnyView? { AnyView(HomebrewSettings(model: model)) }
    override func windowWillOpen() { model.load() }
    override func windowClosed() { model.rest() }

    override func stop() {
        super.stop()
        model.reset()
    }

    /// An install goes on with the window closed; the notch says so.
    override var closedActivity: ToolClosedActivity? {
        guard model.operation?.result == .running else { return nil }
        return ToolClosedActivity(feature: .homebrew, symbol: id.info.symbol, text: "brew", priority: .progress)
    }
}

struct HomebrewSettings: View {
    @Bindable var model: HomebrewModel

    var body: some View {
        SettingsToggleRow("Check for updates when opened", subtitle: "Homebrew refreshes its catalog online. Off, use the refresh button.",
                          isOn: $model.checksUpdatesOnOpen)
        SettingsRowDivider()
        SettingsToggleRow("Show dependencies", subtitle: "List packages that were installed because another one needs them.",
                          isOn: $model.showsDependencies)
    }
}

struct HomebrewView: View {
    @Bindable var model: HomebrewModel

    var body: some View {
        AppToolPage(title: "Homebrew", subtitle: subtitle, symbol: ToolFeatureID.homebrew.info.symbol) {
            if model.brew != nil {
                HStack(spacing: 8) {
                    AppToolButton("Clean Up…") { model.pending = BrewAction(kind: .cleanup) }
                    AppToolIconButton(symbol: "arrow.clockwise", label: "Check for updates", size: 28) { model.load(checkUpdates: true) }
                }
                .disabled(isBusy)
            }
        } content: {
            if !model.hasLoaded {
                AppToolPlaceholder(symbol: "mug", title: "Asking Homebrew…", text: "This takes a few seconds.", isBusy: true) {}
            } else if model.brew == nil {
                AppToolPlaceholder(symbol: "mug", title: "Homebrew isn't installed",
                                   text: "Homebrew is a free package manager for the Mac. Once it's installed, your packages show up here.") {
                    AppToolButton("Open brew.sh") { model.services.open(URL(string: "https://brew.sh")!) }
                }
            } else {
                list
            }
        } footer: {
            if model.brew != nil, !model.updates.isEmpty {
                AppToolActionBar {
                    Text(model.updates.count == 1 ? "1 update" : "\(model.updates.count) updates")
                } trailing: {
                    AppToolButton("Update All…", kind: .primary) { model.pending = BrewAction(kind: .upgradeAll) }
                        .disabled(isBusy)
                }
            }
        }
        .appToolSheet(isShown: model.pending != nil || model.operation != nil) {
            if let action = model.pending {
                AppToolConfirmation(
                    title: action.kind == .cleanup ? "Clean up Homebrew?" : "\(action.title)?", message: action.question,
                    rows: action.kind == .upgradeAll ? model.updates.map {
                        AppToolConfirmRow(id: $0.id, title: $0.name, detail: $0.token, value: Self.change($0))
                    } : [],
                    action: Self.verb(action), isDestructive: action.kind == .uninstall,
                    cancel: { model.pending = nil }, confirm: { model.confirm() }
                )
            } else if let operation = model.operation {
                HomebrewOperationSheet(model: model, operation: operation)
            }
        }
    }

    private var isBusy: Bool { model.isLoading || model.isCheckingUpdates || model.operation?.result == .running }

    private var subtitle: String {
        if model.isCheckingUpdates { return "Checking for updates…" }
        if model.isLoading { return "Reading your packages…" }
        guard model.brew != nil, model.hasLoaded else { return ToolFeatureID.homebrew.info.summary }
        let casks = model.packages.filter { $0.kind == .cask }.count
        let formulae = model.packages.count - casks
        return "\(casks) app\(casks == 1 ? "" : "s") and \(formulae) formula\(formulae == 1 ? "" : "e")"
    }

    static func verb(_ action: BrewAction) -> String {
        switch action.kind {
        case .install: "Install"
        case .uninstall: "Uninstall"
        case .upgrade: "Update"
        case .upgradeAll: "Update All"
        case .cleanup: "Clean Up"
        }
    }

    static func change(_ package: BrewPackage) -> String {
        [package.installed, package.latest].compactMap(\.self).joined(separator: " → ")
    }

    @ViewBuilder
    private var list: some View {
        HStack(spacing: 10) {
            AppToolSearchField(prompt: "Find a package", text: $model.query) { model.searchOnline() }
            SettingsMenuPicker("Show", selection: $model.filter, segments: [
                SettingsSegment(.all, "All"), SettingsSegment(.updates, "Updates"),
                SettingsSegment(.casks, "Apps"), SettingsSegment(.formulae, "Formulae"),
            ])
        }
        if let problem = model.problem {
            AppToolNote(problem, symbol: "exclamationmark.triangle", isWarning: true)
        }
        let rows = model.visible
        if !rows.isEmpty {
            AppToolRows {
                ForEach(rows) { package in
                    if package.id != rows.first?.id { AppToolRowDivider() }
                    BrewRow(model: model, package: package, isBusy: isBusy)
                }
            }
        } else if model.query.isEmpty, model.filter == .updates, !model.hasCheckedUpdates {
            let isChecking = model.isLoading || model.isCheckingUpdates
            AppToolPlaceholder(symbol: "arrow.clockwise", title: isChecking ? "Checking for updates…" : "Updates haven't been checked",
                               text: isChecking ? "" : "Use the refresh button above to look for newer versions.", isBusy: isChecking) {}
        } else if model.query.isEmpty {
            AppToolPlaceholder(symbol: "checkmark.circle", title: model.filter == .updates ? "Everything is up to date" : "Nothing here",
                               text: model.filter == .updates ? "Homebrew has no newer versions." : "Search above to find something to install.") {}
        }
        if !model.query.isEmpty { searchResults }
    }

    @ViewBuilder
    private var searchResults: some View {
        if model.isSearching {
            AppToolNote(symbol: "magnifyingglass", text: "Searching Homebrew for “\(model.query)”…") { ProgressView().controlSize(.small) }
        } else if let results = model.results {
            AppToolSectionTitle("Available to install", detail: results.isEmpty ? nil : "\(results.count)")
            if results.isEmpty {
                AppToolNote("Homebrew has nothing else called “\(model.query)”.")
            } else {
                AppToolRows {
                    ForEach(results) { package in
                        if package.id != results.first?.id { AppToolRowDivider() }
                        BrewRow(model: model, package: package, isBusy: isBusy)
                    }
                }
            }
        } else {
            AppToolNote(symbol: "magnifyingglass", text: "Not installed yet? Search Homebrew for “\(model.query)”.") {
                AppToolButton("Search") { model.searchOnline() }
            }
        }
    }
}

private struct BrewRow: View {
    var model: HomebrewModel
    let package: BrewPackage
    var isBusy: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: package.kind == .cask ? "macwindow" : "terminal")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(V6Palette.paper.opacity(0.5))
                .frame(width: 20)
                .accessibilityLabel(package.kind == .cask ? "App" : "Formula")
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(package.name).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                    if let installed = package.installed {
                        Text(package.hasUpdate ? HomebrewView.change(package) : installed)
                            .font(.system(size: 11)).monospacedDigit()
                            .foregroundStyle(package.hasUpdate ? IslandDesignPalette.Status.running : V6Palette.paper.opacity(0.4))
                            .lineLimit(1)
                    }
                    if package.isPinned {
                        Image(systemName: "pin.fill").font(.system(size: 9)).foregroundStyle(V6Palette.paper.opacity(0.4))
                            .accessibilityLabel("Pinned")
                    }
                }
                if !package.summary.isEmpty {
                    Text(package.summary).font(.system(size: 11)).foregroundStyle(V6Palette.paper.opacity(0.5)).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if let page = package.homepage.flatMap(URL.init(string:)), page.scheme == "https" || page.scheme == "http" {
                AppToolIconButton(symbol: "safari", label: "Open the website of \(package.name)") { model.services.open(page) }
            }
            if package.installed == nil {
                AppToolButton("Install…", label: "Install \(package.name)") { model.pending = BrewAction(kind: .install, package: package) }
                    .disabled(isBusy)
            } else {
                if package.hasUpdate, !package.isPinned {
                    AppToolButton("Update…", label: "Update \(package.name)") { model.pending = BrewAction(kind: .upgrade, package: package) }
                        .disabled(isBusy)
                }
                AppToolIconButton(symbol: "trash", label: "Uninstall \(package.name)") {
                    model.pending = BrewAction(kind: .uninstall, package: package)
                }
                .disabled(isBusy)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}

/// Live output of what brew is doing.
struct HomebrewOperationSheet: View {
    var model: HomebrewModel
    let operation: HomebrewModel.Operation

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                switch operation.result {
                case .running: ProgressView().controlSize(.small)
                case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(IslandDesignPalette.Status.completed)
                case .failed, .needsTerminal:
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(IslandDesignPalette.Status.waitingAggregate)
                case .cancelled: Image(systemName: "xmark.circle.fill").foregroundStyle(V6Palette.paper.opacity(0.5))
                }
                Text(operation.action.title).font(.system(size: 15, weight: .semibold))
                Spacer()
                Text(status).font(.system(size: 12)).foregroundStyle(V6Palette.paper.opacity(0.55))
            }
            ScrollViewReader { proxy in
                ScrollView {
                    Text(operation.log)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(V6Palette.paper.opacity(0.8))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                    Color.clear.frame(height: 1).id("end")
                }
                .onChange(of: operation.log) { proxy.scrollTo("end", anchor: .bottom) }
            }
            .frame(height: 240)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.black.opacity(0.45)))
            if operation.result == .needsTerminal {
                Text("This one asks for your administrator password. Copy the command and run it in a terminal.")
                    .font(.system(size: 12)).foregroundStyle(V6Palette.paper.opacity(0.7))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Spacer()
                if operation.result == .running {
                    AppToolButton("Stop", kind: .destructive) { model.cancelOperation() }
                } else {
                    if operation.result == .needsTerminal { AppToolButton("Copy Command", symbol: "doc.on.doc") { model.copyCommand() } }
                    AppToolButton("Done", kind: .primary) { model.dismissOperation() }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(18)
        .frame(width: 540)
        .foregroundStyle(V6Palette.paper)
        .background {
            let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
            shape.fill(Color(red: 0.115, green: 0.11, blue: 0.105))
                .overlay(shape.strokeBorder(V6Palette.paper.opacity(0.12), lineWidth: 0.5))
        }
    }

    private var status: String {
        switch operation.result {
        case .running: "Working…"
        case .done: "Done"
        case .failed: "Didn't finish"
        case .needsTerminal: "Needs a terminal"
        case .cancelled: "Stopped"
        }
    }
}
