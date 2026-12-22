import SwiftUI

@MainActor
final class PortManagerModule: ToolModule {
    let id = ToolFeatureID.portManager
    let model: PortManagerModel

    init(_ context: ToolContext, _ services: AppToolServices) {
        model = PortManagerModel(services: services, options: AppToolOptions(defaults: context.defaults, feature: .portManager))
    }

    func start() {}
    func stop() { model.reset() }

    func notchSection(isLive: Bool) -> AnyView? { AnyView(PortManagerCard(model: model, isLive: isLive)) }
    var settingsView: AnyView? { AnyView(PortManagerSettings(model: model)) }
}

struct PortManagerSettings: View {
    @Bindable var model: PortManagerModel

    var body: some View {
        SettingsToggleRow("Show macOS services", subtitle: "Include ports opened by parts of macOS, such as AirPlay.",
                          isOn: $model.showsSystem)
    }
}

struct PortManagerCard: View {
    var model: PortManagerModel
    var isLive: Bool

    var body: some View {
        ToolCard("Ports", symbol: ToolFeatureID.portManager.info.symbol) {
            if model.hasLoaded, !model.visiblePorts.isEmpty {
                Text("\(model.visiblePorts.count) listening")
                    .font(.system(size: 11)).monospacedDigit()
                    .foregroundStyle(V6Palette.paper.opacity(0.5))
            }
        } content: {
            if model.failed {
                message("Couldn't read the list of ports.")
            } else if !model.hasLoaded {
                message("Looking for open ports…")
            } else if model.visiblePorts.isEmpty {
                message(model.hiddenCount > 0 ? "Nothing is listening except macOS itself." : "Nothing is listening.")
            } else {
                rows
            }
        }
        .task(id: isLive) {
            if isLive { await model.keepRefreshing() }
        }
    }

    @ViewBuilder
    private var rows: some View {
        let list = VStack(spacing: 2) {
            ForEach(model.visiblePorts) { row in
                if let stop = model.stop, stop.row.id == row.id {
                    PortStopRow(model: model, stop: stop)
                } else {
                    PortRow(model: model, row: row)
                }
            }
        }
        if model.visiblePorts.count > 6 {
            ScrollView { list }.frame(height: 6 * 32 + 14)
        } else {
            list
        }
    }

    private func message(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(V6Palette.paper.opacity(0.55))
    }
}

private struct PortRow: View {
    var model: PortManagerModel
    let row: ListeningPort
    @State private var isHovered = false
    @State private var copied = false

    var body: some View {
        HStack(spacing: 10) {
            Text(String(row.port))
                .font(.system(size: 12, weight: .semibold)).monospacedDigit()
                .frame(width: 46, alignment: .leading)
            Text(row.process)
                .font(.system(size: 12))
                .foregroundStyle(V6Palette.paper.opacity(0.85))
                .lineLimit(1)
            Text("\(String(row.pid)) · \(row.user)")
                .font(.system(size: 11)).monospacedDigit()
                .foregroundStyle(V6Palette.paper.opacity(0.4))
                .lineLimit(1)
            if row.isOnNetwork {
                Image(systemName: "wifi")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(IslandDesignPalette.Status.waitingAggregate.opacity(0.9))
                    .help("Open to other devices on your network")
                    .accessibilityLabel("Open to your network")
            }
            Spacer(minLength: 6)
            HStack(spacing: 5) {
                AppToolIconButton(symbol: copied ? "checkmark" : "doc.on.doc", label: "Copy \(row.copyText)", size: 22) {
                    model.services.copy(row.copyText)
                    copied = true
                }
                AppToolIconButton(symbol: "safari", label: "Open port \(row.port) in the browser", size: 22) {
                    if let url = row.browserURL { model.services.open(url) }
                }
                if model.mayStop(row) {
                    AppToolIconButton(symbol: "stop.fill", label: "Stop \(row.process)", size: 22) {
                        model.stop = .confirming(row)
                    }
                } else {
                    Color.clear.frame(width: 22, height: 22)
                }
            }
            .opacity(isHovered ? 1 : 0.65)
        }
        .foregroundStyle(V6Palette.paper)
        .padding(.horizontal, 8)
        .frame(height: 30)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(V6Palette.paper.opacity(isHovered ? 0.06 : 0)))
        .onHover {
            isHovered = $0
            if !$0 { copied = false }
        }
    }
}

/// The row while its process is being stopped: ask, wait, then offer force.
private struct PortStopRow: View {
    var model: PortManagerModel
    let stop: PortManagerModel.Stop

    var body: some View {
        HStack(spacing: 8) {
            Text(text)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(V6Palette.paper.opacity(0.9))
                .lineLimit(1)
            Spacer(minLength: 6)
            switch stop {
            case .confirming:
                AppToolButton("Cancel") { model.stop = nil }
                AppToolButton("Stop", kind: .destructive, label: "Stop \(stop.row.process)") { model.confirmStop() }
            case .stopping:
                ProgressView().controlSize(.mini)
            case .stillRunning:
                AppToolButton("Leave It") { model.stop = nil }
                AppToolButton("Force Stop", kind: .destructive) { model.confirmStop(force: true) }
            case .failed:
                AppToolButton("OK") { model.stop = nil }
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 36)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(IslandDesignPalette.Status.waitingForApproval.opacity(0.1))
        }
    }

    private var text: String {
        let name = stop.row.process
        return switch stop {
        case .confirming: "Stop \(name) (\(String(stop.row.pid)))? Unsaved work in it is lost."
        case .stopping: "Stopping \(name)…"
        case .stillRunning: "\(name) is still running."
        case .failed: "macOS wouldn't stop \(name)."
        }
    }
}
