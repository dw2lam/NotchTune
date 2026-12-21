import SwiftUI

/// Settings › Features: every optional feature by group, with its switch,
/// the permissions it needs, and its options.
struct FeaturesSettingsPane: View {
    var model: AppModel
    @State private var query = ""

    private var host: ToolHost { model.tools }

    nonisolated static func matches(_ id: ToolFeatureID, _ query: String) -> Bool {
        let words = query.lowercased().split(separator: " ")
        let text = "\(id.title) \(id.info.summary) \(id.group.title)".lowercased()
        return words.allSatisfy { text.contains($0) }
    }

    var body: some View {
        SettingsPane(
            title: "Features",
            subtitle: "Turn on only what you use. A feature that's off runs nothing and asks for nothing.",
            systemImage: SettingsTab.features.icon
        ) {
            TextField("Search features", text: $query)
                .textFieldStyle(.roundedBorder)

            let shown = host.available.filter { Self.matches($0, query) }
            ForEach(ToolGroup.allCases) { group in
                let features = shown.filter { $0.group == group }
                if !features.isEmpty {
                    SettingsCard(title: group.title) {
                        ToolFeatureRows(host: host, features: features)
                    }
                }
            }
            if shown.isEmpty {
                SettingsFooterText("No features match “\(query)”.")
            }
        }
        .onAppear { host.permissions.refresh() }
    }
}

struct ToolFeatureRows: View {
    var host: ToolHost
    let features: [ToolFeatureID]

    var body: some View {
        ForEach(features) { id in
            if id != features.first { SettingsRowDivider() }
            ToolFeatureRow(host: host, id: id)
                .id(id.rawValue)
        }
    }
}

/// One feature: switch, missing permissions, and its options once it's on.
struct ToolFeatureRow: View {
    var host: ToolHost
    let id: ToolFeatureID
    @State private var showsOptions = false
    @Environment(\.settingsScrollAnchor) private var scrollAnchor

    private var isOn: Bool { host.store.isEnabled(id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsToggleRow(id.title, subtitle: id.info.summary, isOn: Binding(
                get: { isOn },
                set: { host.store.setEnabled(id, $0) }
            ))
            if isOn {
                let missing = id.permissions.filter {
                    [.denied, .notAsked].contains(host.permissions.status($0))
                }
                ForEach(missing) { kind in
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.circle.fill")
                            .foregroundStyle(IslandDesignPalette.Status.waitingAggregate)
                        Text("Needs \(kind.title)").font(SettingsMetrics.rowSubtitleFont)
                        Spacer()
                        Button("Allow…") { host.permissions.request(kind) }
                    }
                    .padding(.bottom, 10)
                }
                if let options = host.module(id)?.settingsView {
                    Button {
                        withAnimation(.smooth(duration: 0.22)) { showsOptions.toggle() }
                    } label: {
                        Label("Options", systemImage: showsOptions ? "chevron.down" : "chevron.right")
                            .font(SettingsMetrics.rowSubtitleFont.weight(.medium))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 12)
                    if showsOptions {
                        VStack(alignment: .leading, spacing: 0) { options }
                            .padding(.leading, 16)
                            .padding(.bottom, 8)
                    }
                }
            }
        }
        .onAppear { if scrollAnchor == id.rawValue { showsOptions = true } }
        .onChange(of: scrollAnchor) { _, anchor in if anchor == id.rawValue { showsOptions = true } }
    }
}

/// The features that live in one notch tab, on that tab's Settings page.
struct ToolHomeSettingsCard: View {
    var host: ToolHost
    let tab: IslandTab

    var body: some View {
        let features = host.available.filter { $0.home.islandTab == tab }
        if !features.isEmpty {
            SettingsCard(title: "Features") {
                ToolFeatureRows(host: host, features: features)
            }
            .onAppear { host.permissions.refresh() }
        }
    }
}
