import SwiftUI

/// Settings › Features: what's on, to turn off or go to, then every area
/// with how much of it is in use. The features themselves, with their
/// options, are on the areas' pages (`SettingsTab.featureSections`).
struct FeaturesSettingsPane: View {
    var model: AppModel
    /// On when the page opened: turned off here, a feature keeps its row, so
    /// it can go straight back on.
    @State private var listed: [ToolFeatureID] = []
    @Environment(\.settingsNavigate) private var navigate

    private var host: ToolHost { model.tools }
    private static let areas = SettingsTab.allCases.filter { !$0.featureSections.isEmpty }

    /// Every feature that's on and works on this Mac, in page order.
    static func turnedOn(_ host: ToolHost) -> [ToolFeatureID] {
        areas.flatMap { $0.features(in: host) }
            .filter { host.store.isEnabled($0) && host.module($0)?.unavailableReason == nil }
    }

    /// "Window Layout, App Switcher, Dock Preview and 6 more".
    static func preview(_ features: [ToolFeatureID]) -> String {
        let shown = features.count > 4 ? 3 : features.count
        let names = features.prefix(shown).map(\.title)
        return features.count > shown
            ? names.joined(separator: ", ") + " and \(features.count - shown) more"
            : names.formatted(.list(type: .and))
    }

    var body: some View {
        SettingsPane(
            title: SettingsTab.features.label(model.lang),
            subtitle: "Turn on only what you use. A feature that's off runs nothing and asks for nothing.",
            systemImage: SettingsTab.features.icon
        ) {
            let on = Self.turnedOn(host)
            let shown = Self.areas.flatMap { $0.features(in: host) }.filter { on.contains($0) || listed.contains($0) }
            if !shown.isEmpty {
                SettingsCard(title: "Turned On") {
                    ForEach(shown) { id in
                        if id != shown.first { SettingsRowDivider() }
                        TurnedOnRow(model: model, id: id)
                    }
                }
            }
            SettingsCard(title: "Browse") {
                ForEach(Self.areas) { page in
                    if page != Self.areas.first { SettingsRowDivider() }
                    let features = page.features(in: host)
                    SettingsLinkRow(
                        title: page.label(model.lang), subtitle: Self.preview(features),
                        detail: "\(features.count(where: on.contains)) of \(features.count) on",
                        systemImage: page.icon, tint: page.tint
                    ) { navigate(page, nil) }
                }
            }
        }
        .onAppear {
            host.permissions.refresh()
            listed = Self.turnedOn(host)
        }
    }
}

/// A feature in use: its name goes to its options, its switch turns it off.
private struct TurnedOnRow: View {
    var model: AppModel
    let id: ToolFeatureID

    @Environment(\.settingsNavigate) private var navigate
    @State private var isHovered = false

    private var host: ToolHost { model.tools }

    var body: some View {
        let page = id.settingsPage
        let isOn = host.store.isEnabled(id)
        let needs = isOn ? ToolFeatureRow.permissionNotes(for: id, status: host.permissions.status).first(where: \.isBlocking)?.text
            ?? (host.permissions.stuck.contains(id) ? host.permissions.remedy.short : nil) : nil
        HStack(spacing: 12) {
            Button { navigate(page, id.rawValue) } label: {
                HStack(spacing: 12) {
                    SettingsGlyphTile(systemName: id.info.symbol, size: 24, tint: page.tint)
                        .saturation(isOn ? 1 : 0)
                        .opacity(isOn ? 1 : 0.5)
                    Text(id.title)
                        .font(SettingsMetrics.rowTitleFont)
                        .opacity(isOn ? 1 : 0.5)
                    Spacer(minLength: 8)
                    if let needs {
                        Label(needs, systemImage: "exclamationmark.circle.fill")
                            .font(SettingsMetrics.rowSubtitleFont)
                            .foregroundStyle(IslandDesignPalette.Status.waitingAggregate)
                    } else {
                        Text(page.label(model.lang))
                            .font(SettingsMetrics.rowSubtitleFont)
                            .foregroundStyle(.secondary)
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(SettingsTheme.paper.opacity(isHovered ? 0.7 : 0.3))
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { isHovered = $0 }
            .accessibilityLabel("\(id.title) options")

            Toggle(id.title, isOn: Binding(get: { isOn }, set: { host.store.setEnabled(id, $0) }))
                .labelsHidden()
                .toggleStyle(SettingsSwitchToggleStyle())
        }
    }
}

struct ToolFeatureRows: View {
    var host: ToolHost
    let features: [ToolFeatureID]
    /// Their cards can be put in another order: the notch's.
    var isMovable = false
    @State private var dragged: ToolFeatureID?

    var body: some View {
        let shown = isMovable ? host.store.arranged(ToolFeatureID.allCases.filter(features.contains)) : features
        ForEach(shown) { id in
            if id != shown.first {
                SettingsRowDivider(leadingInset: SettingsOpeningRow<EmptyView>.inset(isMovable: isMovable))
            }
            if isMovable { movable(id, among: shown) } else { ToolFeatureRow(host: host, id: id).id(id.rawValue) }
        }
        .animation(.smooth(duration: 0.25), value: shown)
        .onAppear { host.lookForSimilarApps() }
        // Allowed in System Settings, or the other app closed, meanwhile.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            host.lookForSimilarApps()
        }
    }

    private func movable(_ id: ToolFeatureID, among shown: [ToolFeatureID]) -> some View {
        let index = shown.firstIndex(of: id) ?? 0
        let up = index > 0 ? shown[index - 1] : nil, down = index + 1 < shown.count ? shown[index + 1] : nil
        return ToolFeatureRow(host: host, id: id) {
            dragged = id
            return NSItemProvider(object: id.rawValue as NSString)
        }
        .onDrop(of: [.text], delegate: SettingsRowDrop(target: id, dragged: $dragged) { host.store.moveCard($0, toPlaceOf: id) })
        .contextMenu {
            Button("Move Up") { if let up { host.store.moveCard(id, toPlaceOf: up) } }.disabled(up == nil)
            Button("Move Down") { if let down { host.store.moveCard(id, toPlaceOf: down) } }.disabled(down == nil)
        }
        .accessibilityAction(named: "Move Up") { if let up { host.store.moveCard(id, toPlaceOf: up) } }
        .accessibilityAction(named: "Move Down") { if let down { host.store.moveCard(id, toPlaceOf: down) } }
        .id(id.rawValue)
    }
}

/// One feature: its switch, what it still needs to work, and its options
/// once it's on.
struct ToolFeatureRow: View {
    var host: ToolHost
    let id: ToolFeatureID
    /// Picks its card up, where cards have an order.
    var drag: (() -> NSItemProvider)?
    @State private var showsOptions = false
    @Environment(\.settingsScrollAnchor) private var scrollAnchor

    init(host: ToolHost, id: ToolFeatureID, drag: (() -> NSItemProvider)? = nil) {
        (self.host, self.id, self.drag) = (host, id, drag)
    }

    var body: some View {
        let unavailable = host.module(id)?.unavailableReason
        let isOn = host.store.isEnabled(id) && unavailable == nil
        let options = isOn ? host.module(id)?.settingsView : nil
        SettingsOpeningRow(
            title: id.title, subtitle: id.info.summary, systemImage: id.info.symbol, tint: id.settingsPage.tint,
            isOn: Binding(get: { isOn }, set: { host.store.setEnabled(id, $0) }),
            lock: unavailable, opens: options != nil, isOpen: $showsOptions, drag: drag, identifier: "feature-\(id.rawValue)"
        ) {
            VStack(alignment: .leading, spacing: 0) {
                if let unavailable {
                    Label(unavailable, systemImage: "info.circle")
                        .font(SettingsMetrics.rowSubtitleFont)
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 10)
                } else {
                    TakeoverNote(host: host, id: id)
                    if isOn { needs }
                }
                if let options, showsOptions {
                    VStack(alignment: .leading, spacing: 0) { options }
                        .padding(.bottom, 8)
                        .transition(.opacity)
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

    /// Shown without opening it: until these are answered, it doesn't work.
    @ViewBuilder private var needs: some View {
        if host.permissions.stuck.contains(id) { StuckNote(permissions: host.permissions).padding(.bottom, 10) }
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
    }
}

extension PermissionCenter.Remedy {
    var short: String { self == .restart ? "Needs a restart" : "Needs allowing again" }
}

/// macOS allows it, but doesn't let it work: what puts that right.
struct StuckNote: View {
    var permissions: PermissionCenter

    var body: some View {
        let restarts = permissions.remedy == .restart
        HStack(spacing: 8) {
            Image(systemName: restarts ? "arrow.clockwise.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(IslandDesignPalette.Status.waitingAggregate)
                .accessibilityHidden(true)
            Text(restarts
                ? "Allowed, and starts working once NotchTune restarts."
                : "Allowed, but macOS isn't acting on it. \(PermissionGuide.allowAgain(era: permissions.era))")
                .font(SettingsMetrics.rowSubtitleFont)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if restarts {
                Button("Restart NotchTune") { AppRestart.run() }
            } else {
                Button("Open System Settings") { permissions.openSettings(.accessibility) }
            }
        }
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
            case .limited where id.needsAllApps:
                PermissionNote(kind: kind, text: "Needs \(kind.title) for all apps", isBlocking: true, isForAllApps: true)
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
            guard let adds = id.optionalPermissions[kind] else { return nil }
            switch status(kind) {
            case .denied, .notAsked:
                return PermissionNote(kind: kind, text: "\(kind.title) adds \(adds)", isBlocking: false)
            case .limited where id.extrasNeedAllApps:
                return PermissionNote(kind: kind, text: "\(kind.title) for all apps adds \(adds)", isBlocking: false, isForAllApps: true)
            case .limited, .allowed, .whenUsed:
                return nil
            }
        }
    }
}
