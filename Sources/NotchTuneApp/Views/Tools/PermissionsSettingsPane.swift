import AppKit
import SwiftUI

/// Settings › Permissions: every permission, whether it's allowed, and what
/// uses it.
struct PermissionsSettingsPane: View {
    var model: AppModel

    @Environment(\.settingsWindowIsOnScreen) private var isOnScreen
    /// The permission a feature sent the user here for.
    @Environment(\.settingsScrollAnchor) private var asked

    private var host: ToolHost { model.tools }

    var body: some View {
        SettingsPane(
            title: "Permissions",
            subtitle: "What macOS lets NotchTune do, and what each one is for.",
            systemImage: SettingsTab.permissions.icon
        ) {
            let inUse = PermissionKind.allCases.filter { !$0.builtInUses.isEmpty || !host.store.users(of: $0).isEmpty }
            card("In Use", inUse)
            let unused = PermissionKind.allCases.filter { !inUse.contains($0) }
            if !unused.isEmpty {
                card("Not Needed Now", unused)
            }
        }
        .onDisappear { host.permissions.guideShown = nil }
        .task(id: isOnScreen) {
            guard isOnScreen else { return }
            // Follows a change made in System Settings while this is open.
            while !Task.isCancelled {
                host.permissions.refresh()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func card(_ title: String, _ kinds: [PermissionKind]) -> some View {
        SettingsCard(title: title) {
            ForEach(kinds) { kind in
                if kind != kinds.first { SettingsRowDivider() }
                PermissionRow(host: host, kind: kind, showsSteps: asked == kind.rawValue && host.permissions.guideShown == nil)
                    .id(kind.rawValue)
            }
        }
    }
}

struct PermissionRow: View {
    var host: ToolHost
    let kind: PermissionKind
    /// Until the user presses Allow… on one of the rows.
    var showsSteps = false

    /// "Used by Mirror and Screenshot".
    nonisolated static func usage(builtIn: [String], features: [String]) -> String? {
        let names = builtIn + features
        return names.isEmpty ? nil : "Used by " + names.formatted(.list(type: .and))
    }

    var body: some View {
        let status = host.permissions.status(kind)
        let usage = Self.usage(builtIn: kind.builtInUses, features: host.store.users(of: kind).map(\.title))
        let hasGuide = host.permissions.guide(for: kind) != nil
        VStack(alignment: .leading, spacing: 0) {
        SettingsRow(kind.title, subtitle: [kind.purpose, usage].compactMap { $0 }.joined(separator: "\n")) {
            HStack(spacing: 10) {
                switch status {
                case .allowed:
                    SettingsStatusBadge(text: status.label)
                case .limited:
                    SettingsStatusBadge(
                        text: status.label, systemImage: "circle.lefthalf.filled",
                        color: IslandDesignPalette.Status.waitingAggregate
                    )
                case .denied:
                    SettingsStatusBadge(
                        text: status.label, systemImage: "xmark.circle.fill",
                        color: IslandDesignPalette.Status.waitingForApproval
                    )
                case .notAsked, .whenUsed:
                    SettingsStatusBadge(
                        text: status.label, systemImage: "circle.dashed", color: SettingsTheme.paper.opacity(0.5)
                    )
                }
                switch status {
                case .denied, .notAsked:
                    Button("Allow…") { withAnimation(.smooth(duration: 0.22)) { host.permissions.request(kind) } }
                        .accessibilityLabel("Allow \(kind.title)")
                case .limited:
                    Button("Allow All…") { withAnimation(.smooth(duration: 0.22)) { host.permissions.request(kind) } }
                        .accessibilityLabel("Allow all apps for \(kind.title)")
                case .allowed, .whenUsed:
                    Button("Open…") { host.permissions.openSettings(kind) }
                        .accessibilityLabel("Open \(kind.title) in System Settings")
                }
            }
        }
        if kind == .accessibility, status == .allowed, !host.permissions.stuck.isEmpty {
            StuckNote(permissions: host.permissions).padding(.bottom, 12)
        }
        if hasGuide, showsSteps || host.permissions.guideShown == kind, status != .allowed {
            PermissionGuideView(permissions: host.permissions, kind: kind)
                .padding(.bottom, 12)
                .transition(.opacity)
        }
        }
    }
}
