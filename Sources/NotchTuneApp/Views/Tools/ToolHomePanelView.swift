import SwiftUI

struct ToolHomeContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// The Tools and Shelf tabs: each feature that lives there and is on, in the
/// order they were arranged, then (Tools) the launcher grid.
struct ToolHomePanelView: View {
    var host: ToolHost
    let home: ToolHome
    /// The notch is open on this tab.
    var isLive: Bool
    var horizontalPadding: CGFloat = 16

    @Environment(\.toolCardEditing) private var editing

    private var tiles: [ToolTile] { home == .tools ? host.tiles : [] }

    var body: some View {
        let modules = host.enabledModules(in: home)
        VStack(alignment: .leading, spacing: NotchCardMetrics.spacing) {
            EditableToolCards(host: host, modules: modules, isLive: isLive)
            if !tiles.isEmpty {
                ToolTileGrid(tiles: tiles) { tile in
                    if tile.closesNotch { host.context.closeNotch() }
                    tile.action()
                }
                .stepsBackWhileEditing()
            }
            if editing?.isActive == true {
                AddToTabSlot(home: home)
            } else if modules.isEmpty && tiles.isEmpty {
                ToolHomeEmptyState(host: host, home: home)
            } else if home == .shelf {
                ShelfSuggestions(host: host)
            }
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.top, 2)
        .padding(.bottom, NotchCardMetrics.edge)
        .fixedSize(horizontal: false, vertical: true)
        .clickEndsEditing()
        .background {
            GeometryReader { geometry in
                Color.clear.preference(key: ToolHomeContentHeightKey.self, value: geometry.size.height)
            }
        }
    }
}

/// What features add to the Agents, Music and Audio tabs. Takes no room
/// while none of them has anything to show.
struct ToolSlot: View {
    var host: ToolHost
    let home: ToolHome
    var isLive: Bool

    @Environment(\.toolCardEditing) private var editing

    var body: some View {
        let modules = host.enabledModules(in: home)
        let isEditing = editing?.isActive == true
        if !modules.isEmpty || isEditing {
            VStack(alignment: .leading, spacing: NotchCardMetrics.spacing) {
                EditableToolCards(host: host, modules: modules, isLive: isLive)
                if isEditing { AddToTabSlot(home: home) }
            }
        }
    }
}

/// The card features draw their notch sections in, matching the Vitals and
/// Audio tabs' cards.
struct ToolCard<Accessory: View, Content: View>: View {
    var title: String?
    var symbol: String?
    @ViewBuilder var accessory: () -> Accessory
    @ViewBuilder var content: () -> Content

    init(
        _ title: String? = nil,
        symbol: String? = nil,
        @ViewBuilder accessory: @escaping () -> Accessory,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.symbol = symbol
        self.accessory = accessory
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let title {
                HStack(spacing: 6) {
                    if let symbol {
                        Image(systemName: symbol)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(V6Palette.paper.opacity(0.55))
                    }
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(V6Palette.paper.opacity(0.85))
                    Spacer(minLength: 8)
                    accessory()
                }
            }
            content()
        }
        .padding(NotchCardMetrics.padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
            shape.fill(V6Palette.paper.opacity(0.055))
                .overlay(shape.strokeBorder(V6Palette.paper.opacity(0.07), lineWidth: 0.5))
        }
    }
}

extension ToolCard where Accessory == EmptyView {
    init(_ title: String? = nil, symbol: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.init(title, symbol: symbol, accessory: { EmptyView() }, content: content)
    }
}

struct ToolTileGrid: View {
    let tiles: [ToolTile]
    var run: (ToolTile) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 8)], spacing: 8) {
            ForEach(tiles) { tile in
                ToolTileButton(tile: tile) { run(tile) }
            }
        }
    }
}

private struct ToolTileButton: View {
    let tile: ToolTile
    var run: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: run) {
            VStack(spacing: 5) {
                Image(systemName: tile.symbol)
                    .font(.system(size: 16, weight: .medium))
                    .frame(height: 20)
                Text(tile.title)
                    .font(.system(size: 10.5, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(tile.isActive ? V6Palette.ink : V6Palette.paper.opacity(isHovered ? 1 : 0.8))
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: 54)
            .background {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(V6Palette.paper.opacity(tile.isActive ? 0.9 : (isHovered ? 0.12 : 0.055)))
            }
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(NotchPlainButtonStyle())
        .onHover { isHovered = $0 }
        .help(tile.title)
        .accessibilityAddTraits(tile.isActive ? .isSelected : [])
    }
}

/// What else the Shelf can hold, until one of them is on or the row is
/// dismissed.
struct ShelfSuggestions: View {
    static let dismissedKey = "tools.shelf.suggestionsDismissed"

    var host: ToolHost
    @State private var isDismissed: Bool

    init(host: ToolHost) {
        self.host = host
        _isDismissed = State(initialValue: host.store.defaults.bool(forKey: Self.dismissedKey))
    }

    static func features(_ host: ToolHost) -> [ToolFeatureID] {
        let extras = host.available.filter { [.clipboardHistory, .downloads, .snippets].contains($0) }
        guard !extras.contains(where: host.store.isEnabled) else { return [] }
        return extras.filter { host.module($0)?.unavailableReason == nil }
    }

    var body: some View {
        let features = Self.features(host)
        if !isDismissed, !features.isEmpty {
            HStack(spacing: 6) {
                Text("Add")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(V6Palette.paper.opacity(0.5))
                ForEach(features) { id in
                    ShelfPillButton(title: id.title, symbol: "plus") {
                        withAnimation(.smooth(duration: 0.2)) { host.store.setEnabled(id, true) }
                    }
                    .help(id.info.summary)
                    .accessibilityLabel("Turn on \(id.title)")
                }
                Spacer(minLength: 4)
                ShelfIconButton(symbol: "xmark", label: "Hide suggestions") {
                    host.store.defaults.set(true, forKey: Self.dismissedKey)
                    withAnimation(.smooth(duration: 0.2)) { isDismissed = true }
                }
            }
            .padding(.horizontal, 12)
        }
    }
}

/// Nothing on yet: the features that could live here, one click to turn on.
private struct ToolHomeEmptyState: View {
    var host: ToolHost
    let home: ToolHome

    var body: some View {
        let choices = host.available.filter { $0.home == home && host.module($0)?.unavailableReason == nil }
        ToolCard(home == .shelf ? "Your Shelf" : "Your Tools", symbol: home == .shelf ? "tray.full" : "wrench.and.screwdriver") {
            Text(choices.isEmpty ? "Turn on features in Settings." : "Turn on what you'd like here.")
                .font(.system(size: 12))
                .foregroundStyle(V6Palette.paper.opacity(0.6))
            ForEach(choices) { id in
                HStack(spacing: 10) {
                    Image(systemName: id.info.symbol)
                        .frame(width: 20)
                        .foregroundStyle(V6Palette.paper.opacity(0.7))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(id.title).font(.system(size: 12, weight: .medium))
                        Text(id.info.summary)
                            .font(.system(size: 10.5))
                            .foregroundStyle(V6Palette.paper.opacity(0.5))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Button("Turn On") { host.store.setEnabled(id, true) }
                        .buttonStyle(NotchPlainButtonStyle())
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(V6Palette.paper.opacity(0.14)))
                        .accessibilityLabel("Turn on \(id.title)")
                }
                .foregroundStyle(V6Palette.paper)
            }
        }
    }
}
