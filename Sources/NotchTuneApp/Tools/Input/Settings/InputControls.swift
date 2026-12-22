import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// A labelled slider with its value beside it.
struct InputSliderRow: View {
    let title: String
    var subtitle: String?
    @Binding var value: Int
    let range: ClosedRange<Int>
    var step = 1
    let readout: (Int) -> String

    var body: some View {
        SettingsRow {
            SettingsRowLabel(title: title, subtitle: subtitle).accessibilityHidden(true)
        } accessory: {
            InputSlider(title: title, value: $value, range: range, step: step, readout: readout)
                .accessibilityHint(subtitle ?? "")
        }
    }
}

struct InputSlider: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    var step = 1
    var width: CGFloat = 170
    let readout: (Int) -> String

    var body: some View {
        HStack(spacing: 10) {
            // Without the slider's own step: it would draw a tick for each.
            Slider(value: Binding(
                get: { Double(value) },
                set: {
                    let rounded = Int(($0 / Double(step)).rounded()) * step
                    let new = min(max(rounded, range.lowerBound), range.upperBound)
                    if new != value { value = new }
                }
            ), in: Double(range.lowerBound)...Double(range.upperBound)) { Text(title) }
                .labelsHidden()
                .controlSize(.small)
                .frame(width: width)
                .accessibilityValue(readout(value))
            Text(readout(value))
                .font(.system(size: 13))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 56, alignment: .trailing)
                .accessibilityHidden(true)
        }
    }
}

/// A line that says why something isn't doing what its switch says.
struct InputNote: View {
    let text: String
    var isWarning = true

    init(_ text: String, isWarning: Bool = true) {
        self.text = text
        self.isWarning = isWarning
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: isWarning ? "exclamationmark.circle.fill" : "info.circle")
                .font(.system(size: 11.5))
                .foregroundStyle(isWarning ? SettingsTheme.caution : SettingsTheme.paper.opacity(0.45))
                .accessibilityHidden(true)
            Text(text)
                .font(SettingsMetrics.rowSubtitleFont)
                .foregroundStyle(SettingsTheme.paper.opacity(isWarning ? 0.8 : 0.55))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }
}

/// The mouse features' one shared list, shown with each of them.
struct MouseAppsRow: View {
    @Bindable var hub: InputHub

    var body: some View {
        AppListRow(title: "Apps to leave alone",
                   subtitle: "The mouse works as usual in these. Shared by all mouse features.",
                   apps: $hub.settings.mouseLeavesAlone, running: { hub.runningApps })
    }
}

/// A list of apps, added from the running ones or from disk.
struct AppListRow: View {
    let title: String
    let subtitle: String
    @Binding var apps: [AppIdentity]
    let running: () -> [RunningApp]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsRow(title, subtitle: subtitle) {
                Menu {
                    ForEach(choices, id: \.identity) { app in
                        Button(app.name ?? "") { add(app.identity) }
                    }
                    Divider()
                    Button("Choose…", action: choose)
                } label: {
                    Text("Add App")
                }
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("Add an app to \(title.lowercased())")
            }
            if !apps.isEmpty {
                VStack(spacing: 2) {
                    ForEach(apps) { AppListItem(app: $0) { app in apps.removeAll { $0 == app } } }
                }
                .padding(.bottom, 12)
            }
        }
    }

    private var choices: [RunningApp] {
        running().filter { $0.isRegular && $0.name != nil && $0.identity != nil && !$0.matches(apps) }
            .sorted { ($0.name ?? "").localizedStandardCompare($1.name ?? "") == .orderedAscending }
    }

    private func add(_ app: AppIdentity?) {
        guard let app, !apps.contains(app) else { return }
        apps.append(app)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.prompt = "Add"
        panel.allowedContentTypes = [.application, .unixExecutable]
        panel.allowsMultipleSelection = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            let bundle = url.pathExtension == "app" ? Bundle(url: url) : nil
            add(AppIdentity(rawValue: bundle?.bundleIdentifier ?? bundle?.executablePath ?? url.path))
        }
    }
}

private struct AppListItem: View {
    let app: AppIdentity
    let onRemove: (AppIdentity) -> Void

    var body: some View {
        let url = app.isPath ? URL(fileURLWithPath: app.rawValue)
            : NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.rawValue)
        let name = url.map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") }
            ?? app.rawValue
        HStack(spacing: 9) {
            Group {
                if let url {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable()
                } else {
                    Image(systemName: "app.dashed").resizable().foregroundStyle(.secondary)
                }
            }
            .frame(width: 20, height: 20)
            .accessibilityHidden(true)
            Text(name)
                .font(SettingsMetrics.rowSubtitleFont)
                .foregroundStyle(SettingsTheme.paper.opacity(0.85))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            Button { onRemove(app) } label: {
                Image(systemName: "xmark.circle.fill")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Remove \(name)")
            .accessibilityLabel("Remove \(name)")
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(SettingsTheme.surfaceFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}
