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
            let unavailable = host.module(id)?.unavailableReason
            SettingsToggleRow(id.title, subtitle: id.info.summary, isOn: Binding(
                get: { isOn && unavailable == nil },
                set: { host.store.setEnabled(id, $0) }
            ))
            .disabled(unavailable != nil)
            if let unavailable {
                Label(unavailable, systemImage: "info.circle")
                    .font(SettingsMetrics.rowSubtitleFont)
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 10)
            } else if isOn {
                ForEach(Self.permissionNotes(for: id, status: host.permissions.status)) { note in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Image(systemName: note.isBlocking ? "exclamationmark.circle.fill" : "info.circle.fill")
                                .foregroundStyle(
                                    note.isBlocking ? IslandDesignPalette.Status.waitingAggregate : SettingsTheme.paper.opacity(0.5)
                                )
                                .accessibilityHidden(true)
                            Text(note.text).font(SettingsMetrics.rowSubtitleFont)
                            Spacer()
                            Button(note.isForAllApps ? "Allow All…" : "Allow…") { host.permissions.request(note.kind) }
                                .accessibilityLabel("\(note.isForAllApps ? "Allow all apps for" : "Allow") \(note.kind.title)")
                        }
                        if host.permissions.guideShown == note.kind {
                            PermissionGuideView(permissions: host.permissions, kind: note.kind, isCompact: true)
                        }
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
        .onDisappear {
            if let shown = host.permissions.guideShown, id.permissions.contains(shown) || id.optionalPermissions[shown] != nil {
                host.permissions.guideShown = nil
            }
        }
        .onChange(of: scrollAnchor) { _, anchor in if anchor == id.rawValue { showsOptions = true } }
    }
}

extension ToolFeatureRow {
    /// A line under a feature that's on but can't fully work yet.
    struct PermissionNote: Identifiable, Equatable {
        let kind: PermissionKind
        let text: String
        /// False when the feature works, but not everywhere or not fully.
        let isBlocking: Bool
        /// Allowed for some apps; the button asks for the rest.
        var isForAllApps = false
        var id: String { kind.rawValue }
    }

    nonisolated static func permissionNotes(
        for id: ToolFeatureID, status: (PermissionKind) -> PermissionStatus
    ) -> [PermissionNote] {
        let needed = id.permissions.compactMap { kind -> PermissionNote? in
            switch status(kind) {
            case .denied, .notAsked: PermissionNote(kind: kind, text: "Needs \(kind.title)", isBlocking: true)
            case .limited:
                PermissionNote(
                    kind: kind, text: "Works only in the apps you chose in System Settings", isBlocking: false, isForAllApps: true
                )
            case .allowed, .whenUsed: nil
            }
        }
        // What it could also do, once what it needs is there.
        guard !needed.contains(where: \.isBlocking) else { return needed }
        return needed + PermissionKind.allCases.compactMap { kind in
            guard let adds = id.optionalPermissions[kind], [.denied, .notAsked].contains(status(kind)) else { return nil }
            return PermissionNote(kind: kind, text: "\(kind.title) adds \(adds)", isBlocking: false)
        }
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
