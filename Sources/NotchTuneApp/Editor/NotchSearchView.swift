import SwiftUI

/// The search's field, where the tab bar is.
struct NotchSearchField: View {
    @Bindable var search: NotchSearch
    let close: () -> Void

    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(V6Palette.paper.opacity(0.45))
            TextField("Find a feature, tab or setting", text: $search.query)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .foregroundStyle(V6Palette.paper)
                .focused($isFocused)
                .accessibilityIdentifier("notch-search")
            Button(action: close) {
                Text("esc")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(V6Palette.paper.opacity(0.5))
                    .padding(.horizontal, 7)
                    .frame(height: 18)
                    .background(V6Palette.paper.opacity(0.08), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .contentShape(Rectangle())
            }
            .buttonStyle(NotchPlainButtonStyle())
            .accessibilityLabel("Close search")
        }
        .padding(.leading, 11)
        .padding(.trailing, 6)
        .frame(height: 30)
        .background(V6Palette.paper.opacity(0.07), in: Capsule())
        .overlay { Capsule().strokeBorder(V6Palette.paper.opacity(0.12), lineWidth: 0.75).allowsHitTesting(false) }
        .onAppear { isFocused = true }
    }
}

/// What it found, under the field. As tall whatever's typed, so the notch
/// holds still.
struct NotchSearchView: View {
    let search: NotchSearch
    var horizontalPadding: CGFloat = 16

    static let rowHeight: CGFloat = 42
    private static let rows: CGFloat = 5
    private static let footer: CGFloat = 16
    /// The room it takes under the field.
    static let height = 2 + rowHeight * rows + 8 + footer + NotchCardMetrics.edge

    var body: some View {
        VStack(spacing: 8) {
            if search.results.isEmpty {
                Text("Nothing matches. Try another word.")
                    .font(.system(size: 12))
                    .foregroundStyle(V6Palette.paper.opacity(0.5))
                    .frame(maxWidth: .infinity)
                    .frame(height: Self.rowHeight * Self.rows)
            } else {
                list
            }
            keys
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.top, 2)
        .frame(maxWidth: .infinity)
        .frame(height: Self.height, alignment: .top)
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    ForEach(search.results) { item in
                        NotchSearchRow(search: search, item: item, isSelected: item.id == search.selectedID)
                            .id(item.id)
                    }
                }
            }
            .scrollIndicators(.never)
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: Self.rowHeight * Self.rows)
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .onChange(of: search.keySteps) {
                if let id = search.selectedID { proxy.scrollTo(id) }
            }
            .onChange(of: search.query) {
                if let id = search.results.first?.id { proxy.scrollTo(id, anchor: .top) }
            }
        }
    }

    private var keys: some View {
        HStack(spacing: 14) {
            if let selected = search.selected {
                key("↩", search.verb(selected))
                key("⌘↩", "Settings")
            }
            Spacer(minLength: 0)
        }
        .frame(height: Self.footer)
        .padding(.horizontal, 10)
        .accessibilityHidden(true)
    }

    private func key(_ key: String, _ does: String) -> some View {
        HStack(spacing: 5) {
            Text(key).foregroundStyle(V6Palette.paper.opacity(0.6))
            Text(does).foregroundStyle(V6Palette.paper.opacity(0.4))
        }
        .font(.system(size: 10.5, weight: .medium))
    }
}

private struct NotchSearchRow: View {
    let search: NotchSearch
    let item: NotchSearchItem
    let isSelected: Bool

    @State private var isHovered = false

    var body: some View {
        let isOn = search.isOn(item)
        HStack(spacing: 11) {
            Image(systemName: search.symbol(item))
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(V6Palette.paper.opacity(isOn == false ? 0.45 : 0.9))
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)
                .background(V6Palette.paper.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(search.title(item))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(V6Palette.paper.opacity(isOn == false ? 0.75 : 0.95))
                Text(search.detail(item))
                    .font(.system(size: 10.5))
                    .foregroundStyle(search.needsAttention(item)
                        ? IslandDesignPalette.Status.waitingAggregate : V6Palette.paper.opacity(0.5))
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityHint(search.verb(item))
            .accessibilityAction { search.run(item) }
            if let isOn {
                Toggle(search.title(item), isOn: Binding(get: { isOn }, set: { _ in
                    withAnimation(NotchMotion.turns) { search.toggle(item) }
                }))
                .toggleStyle(GadgetsSwitchStyle())
                .labelsHidden()
                .disabled(!search.canToggle(item))
                .opacity(search.canToggle(item) ? 1 : 0.4)
                .accessibilityIdentifier("notch-search-switch-\(item.id)")
            }
        }
        .padding(.horizontal, 8)
        .frame(height: NotchSearchView.rowHeight)
        .background(V6Palette.paper.opacity(isSelected ? 0.1 : isHovered ? 0.05 : 0), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { search.run(item) }
        .onHover { isHovered = $0 }
    }
}
