import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class DiskImageInstallerModule: AppWindowModule {
    let model: DiskImageModel
    /// Only while "Offer when I open a disk image" is on.
    private var mountObserver: NSObjectProtocol?
    private let workspaceCenter: NotificationCenter
    var watchesMounts: Bool { mountObserver != nil }

    init(_ context: ToolContext, _ services: AppToolServices, workspaceCenter: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        model = DiskImageModel(services: services, options: AppToolOptions(defaults: context.defaults, feature: .diskImageInstaller))
        self.workspaceCenter = workspaceCenter
        super.init(.diskImageInstaller, context, services)
    }

    override var windowSize: CGSize { CGSize(width: 560, height: 440) }
    override var windowContent: AnyView { AnyView(DiskImageView(model: model)) }
    override var settingsView: AnyView? { AnyView(DiskImageSettings(model: model)) }
    override func windowClosed() { model.rest() }

    override func start() {
        super.start()
        model.onOfferChange = { [weak self] in self?.watchMounts() }
        watchMounts()
    }

    override func stop() {
        super.stop()
        model.onOfferChange = {}
        watchMounts()
        model.rest()
    }

    override func prepareForQuit() {
        model.ejectNow()
        stop()
    }

    private func watchMounts() {
        let isWanted = isRunning && model.offersOnMount
        if isWanted, mountObserver == nil {
            mountObserver = workspaceCenter.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] note in
                guard let volume = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
                let isBrowsable = (try? volume.resourceValues(forKeys: [.volumeIsBrowsableKey]))?.volumeIsBrowsable ?? false
                let path = volume.path
                guard isBrowsable else { return }
                MainActor.assumeIsolated { self?.mounted(path) }
            }
        } else if !isWanted, let observer = mountObserver {
            workspaceCenter.removeObserver(observer)
            mountObserver = nil
        }
    }

    func mounted(_ volume: String) {
        // Left by an install that finished after the window closed.
        if !isWindowOpen, case .done = model.phase { model.rest() }
        Task { [weak self] in
            guard let self, await model.offer(volume: volume), isRunning else { return }
            // Beside what you're doing, without taking the keyboard.
            open(activating: false)
        }
    }
}

struct DiskImageSettings: View {
    @Bindable var model: DiskImageModel

    var body: some View {
        SettingsToggleRow("Offer when I open a disk image", subtitle: "Shows the installer when an image with one app opens in Finder.",
                          isOn: $model.offersOnMount)
        SettingsRowDivider()
        SettingsToggleRow("Install only for me", subtitle: "Into the Applications folder in your home folder.", isOn: $model.installsForMe)
        SettingsRowDivider()
        SettingsToggleRow("Move the image to the Trash", subtitle: "Once the app is installed. Off, you're offered it each time.", isOn: $model.trashesImage)
    }
}

struct DiskImageView: View {
    @Bindable var model: DiskImageModel
    @State private var isTargeted = false

    var body: some View {
        AppToolPage(title: "Disk Image Installer", subtitle: model.image?.name ?? "Copies the app, then ejects the image.",
                    symbol: ToolFeatureID.diskImageInstaller.info.symbol) {
            switch model.phase {
            case .choosing, .packages, .done, .failed: AppToolButton("Another Image") { model.startOver() }
            case .idle, .opening, .installing: EmptyView()
            }
        } content: {
            switch model.phase {
            case .idle: dropZone
            case .opening(let name):
                AppToolPlaceholder(symbol: "opticaldisc", title: "Opening \(name)…", text: "macOS checks the image first. A big one takes a while.", isBusy: true) {}
            case .choosing: choices
            case .packages(let packages):
                AppToolPlaceholder(symbol: "shippingbox", title: "This one is an installer package",
                                   text: "\((packages.first.map { ($0 as NSString).lastPathComponent }) ?? "It") runs its own steps, so NotchTune only shows it in Finder.") {
                    AppToolButton("Show in Finder") { model.services.reveal(packages) }
                }
            case .installing(let name):
                AppToolPlaceholder(symbol: "square.and.arrow.down", title: "Installing \(name)…", text: "", isBusy: true) {}
            case .done(let path): done(path)
            case .failed(let problem):
                AppToolPlaceholder(symbol: "exclamationmark.triangle", title: "That didn't work", text: problem) {}
            }
        } footer: {}
        .appToolDrop(isTargeted: $isTargeted) { model.receive($0) }
        .appToolSheet(isShown: model.question != nil || model.isConfirmingTrash) {
            if let question = model.question {
                confirmation(question)
            } else if let image = model.image {
                AppToolConfirmation(title: "Move the image to the Trash?", message: "The app stays installed.",
                                    rows: [AppToolConfirmRow(id: image.path, title: image.name, detail: model.services.short(image.path),
                                                             value: (SafePath.size(image.path) ?? 0).fileSize)],
                                    action: "Move to Trash", cancel: { model.isConfirmingTrash = false }, confirm: { model.trashImage() })
            }
        }
    }

    private var dropZone: some View {
        VStack(spacing: 12) {
            Image(systemName: "opticaldisc").font(.system(size: 30, weight: .light)).foregroundStyle(V6Palette.paper.opacity(isTargeted ? 0.9 : 0.5))
                .accessibilityHidden(true)
            Text("Drop a disk image here").font(.system(size: 14, weight: .semibold))
            Text("It opens read-only, and you confirm before anything is installed.")
                .font(.system(size: 12)).foregroundStyle(V6Palette.paper.opacity(0.55))
            AppToolButton("Choose…", label: "Choose a disk image", action: choose)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 250)
        .background {
            let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
            shape.fill(V6Palette.paper.opacity(isTargeted ? 0.09 : 0.035))
                .overlay(shape.strokeBorder(V6Palette.paper.opacity(isTargeted ? 0.5 : 0.18), style: StrokeStyle(lineWidth: 1.2, dash: [6, 5])))
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.diskImage]
        panel.message = "Choose a disk image to install from"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.receive([url.path])
    }

    @ViewBuilder
    private var choices: some View {
        if model.found.count > 1 { AppToolSectionTitle("Which app?") }
        AppToolRows {
            ForEach(model.found) { item in
                if item.id != model.found.first?.id { AppToolRowDivider(inset: 70) }
                HStack(spacing: 14) {
                    AppToolIcon(path: item.app.path, size: 42)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.app.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                        Text(item.app.version.isEmpty ? item.app.bundleID : "Version \(item.app.version)")
                            .font(.system(size: 11.5)).monospacedDigit().foregroundStyle(V6Palette.paper.opacity(0.55))
                        signature(item)
                    }
                    Spacer(minLength: 8)
                    AppToolButton("Install…", kind: .primary, label: "Install \(item.app.name)") { model.ask(item) }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
        AppToolNote("macOS still checks the app the first time you open it.", symbol: "checkmark.shield")
    }

    @ViewBuilder
    private func signature(_ item: DiskImageApp) -> some View {
        let isFine = item.signer != nil && !item.isDamaged
        HStack(spacing: 4) {
            Image(systemName: isFine ? "checkmark.seal" : "exclamationmark.triangle").font(.system(size: 9.5, weight: .semibold))
            Text(item.isDamaged ? "The app doesn't match its signature" : item.signer.map { "Signed by \(Self.short($0))" } ?? "Not signed by a known developer")
                .lineLimit(1)
        }
        .font(.system(size: 11))
        .foregroundStyle(isFine ? V6Palette.paper.opacity(0.5) : IslandDesignPalette.Status.waitingAggregate)
    }

    /// "Developer ID Application: Maker Inc. (ABCDE12345)"
    static func short(_ signer: String) -> String {
        let name = signer.split(separator: ":", maxSplits: 1).last.map { $0.trimmingCharacters(in: .whitespaces) } ?? signer
        return name.replacingOccurrences(of: #" \([A-Z0-9]{10}\)$"#, with: "", options: .regularExpression)
    }

    @ViewBuilder
    private func confirmation(_ question: DiskImageModel.Question) -> some View {
        let name = question.item.app.name
        let place = model.installsForMe ? "your own Applications folder" : "Applications"
        let warning = question.item.isDamaged ? " The app doesn't match its signature: only go on if you trust where it came from." : ""
        if question.runningPID != nil {
            AppToolConfirmation(title: "\(name) is open", message: "Quit it before replacing it. It may ask you to save first.",
                                action: "Quit \(name)", isDestructive: false, cancel: { model.question = nil }, confirm: { model.quitExisting() })
        } else if let existing = question.existing {
            AppToolConfirmation(title: "Replace \(name)?",
                                message: "The version you have goes to the Trash. Its settings and documents stay.\(model.trashesImage ? " The image goes to the Trash too." : "")\(warning)",
                                rows: [
                                    AppToolConfirmRow(id: "old", title: "In \(place)", detail: existing.path, value: existing.version),
                                    AppToolConfirmRow(id: "new", title: "On the image", detail: question.item.app.path, value: question.item.app.version),
                                ],
                                action: "Replace", cancel: { model.question = nil }, confirm: { model.confirmInstall() })
        } else {
            AppToolConfirmation(title: "Install \(name)?", message: "It's copied to \(place), and the image is ejected\(model.trashesImage ? " and moved to the Trash" : "").\(warning)",
                                action: "Install", isDestructive: false, cancel: { model.question = nil }, confirm: { model.confirmInstall() })
        }
    }

    @ViewBuilder
    private func done(_ path: String) -> some View {
        let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        AppToolPlaceholder(symbol: "checkmark.circle", title: "\(name) is installed",
                           text: model.imageTrashed ? "The image is in the Trash."
                               : model.isStillOpen ? "Something is using the image, so it couldn't be ejected." : "The image was ejected.") {
            HStack(spacing: 8) {
                AppToolButton("Open", kind: .primary, label: "Open \(name)") { model.services.open(URL(fileURLWithPath: path)) }
                AppToolButton("Show in Finder") { model.services.reveal([path]) }
                if model.isStillOpen {
                    AppToolButton("Eject Image") { model.ejectAgain() }
                } else if !model.imageTrashed {
                    AppToolButton("Trash Image…") { model.isConfirmingTrash = true }
                }
            }
        }
    }
}
