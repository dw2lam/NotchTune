import SwiftUI
import UniformTypeIdentifiers

/// The Settings window's sidebar: a search over everything, General and
/// Features, then three parts. Your Notch has a row per notch tab in the
/// notch's own order (drag one to move the tab, off ones are dimmed) and
/// its Arrange button; More Features has a page per area; App has the rest.
/// Rows and notch edit the same `islandTabOrder` / `islandHiddenTabs`.
struct SettingsSidebar: View {
    var model: AppModel
    /// `nil` while search results are up.
    @Binding var selection: SettingsTab?
    @Binding var query: String

    static let width: CGFloat = 212

    @State private var dragged: IslandTab?

    private var lang: LanguageManager { model.lang }

    /// The notch tab pages, in the notch's order.
    static func notchTabPages(order: [IslandTab]) -> [SettingsTab] {
        order.map(SettingsTab.init(islandTab:))
    }

    /// Whether Reset has anything to put back.
    static func isArrangementCustomized(order: [IslandTab], hidden: Set<IslandTab>) -> Bool {
        order != IslandTab.allCases || !hidden.filter(\.canBeTurnedOff).subtracting(IslandTab.optIn).isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            SettingsSearchField(query: $query)
                .padding(.horizontal, 12)
                .padding(.top, 2)
                .padding(.bottom, 10)

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 1) {
                    rows(SettingsTab.topPages)

                    heading(lang.t("settings.sidebar.notch")) {
                        SettingsSidebarHeadingButton(
                            title: lang.t("settings.sidebar.arrange"), isSelected: selection == .tabBar
                        ) { selection = .tabBar }
                            .help(lang.t("settings.hero.tabBar"))
                    }
                    ForEach(Self.notchTabPages(order: model.islandListedTabs)) { page in
                        notchTabRow(page)
                    }

                    heading(lang.t("settings.sidebar.more")) { EmptyView() }
                    rows(SettingsTab.areaPages)

                    heading(lang.t("settings.sidebar.app")) { EmptyView() }
                    rows(SettingsTab.appPages)
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 16)
            }
            .scrollIndicators(.never)
        }
        .background {
            // A shade darker than the pane, up under the traffic lights.
            Rectangle()
                .fill(Color.black.opacity(0.16))
                .overlay(alignment: .trailing) {
                    Rectangle()
                        .fill(SettingsTheme.hairline)
                        .frame(width: 1)
                }
                .ignoresSafeArea()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(lang.t("settings.sidebar.label"))
    }

    // MARK: Rows

    private func heading(_ title: String, @ViewBuilder accessory: () -> some View) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(SettingsTheme.paper.opacity(0.45))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 4)
            accessory()
        }
        .padding(.leading, 7)
        .frame(height: 20)
        .padding(.top, 9)
    }

    private func rows(_ pages: [SettingsTab]) -> some View {
        ForEach(pages) { page in
            SettingsSidebarRow(
                title: page.label(lang), systemImage: page.icon, tint: page.tint, isSelected: selection == page
            )
            .onTapGesture { selection = page }
            .accessibilityAction { selection = page }
        }
    }

    private func notchTabRow(_ page: SettingsTab) -> some View {
        let tab = page.islandTab ?? .agents
        let isOff = !model.isTabVisible(tab)
        return SettingsSidebarRow(
            title: page.label(lang),
            systemImage: page.icon,
            tint: page.tint,
            isSelected: selection == page,
            offLabel: isOff ? lang.t("settings.sidebar.off") : nil,
            isDraggable: true
        )
        .onTapGesture { selection = page }
        .onDrag {
            dragged = tab
            return NSItemProvider(object: tab.rawValue as NSString)
        }
        .onDrop(
            of: [.text],
            delegate: SidebarTabDropDelegate(target: tab, model: model, dragged: $dragged)
        )
        .contextMenu {
            Button(lang.t("settings.sidebar.moveUp")) { move(tab, by: -1) }
                .disabled(tab == model.islandListedTabs.first)
            Button(lang.t("settings.sidebar.moveDown")) { move(tab, by: 1) }
                .disabled(tab == model.islandListedTabs.last)
            if tab.canBeTurnedOff {
                Divider()
                Button(lang.t(isOff ? "settings.notchTab.show" : "settings.notchTab.hide")) {
                    NotchTabSettings.setShown(tab, !isOff, in: model)
                }
            }
        }
        .accessibilityAction { selection = page }
        .accessibilityAction(named: lang.t("settings.sidebar.moveUp")) { move(tab, by: -1) }
        .accessibilityAction(named: lang.t("settings.sidebar.moveDown")) { move(tab, by: 1) }
    }

    private func move(_ tab: IslandTab, by offset: Int) {
        withAnimation(.smooth(duration: 0.25)) {
            model.islandTabOrder = IslandTab.order(model.islandTabOrder, moving: tab, by: offset, among: model.islandListedTabs)
        }
    }
}

/// One sidebar row: the page's coloured tile and name on a soft highlight
/// when selected. A notch tab that's off is dimmed and says so; a notch
/// tab's row shows a grip on hover, since it can be dragged.
private struct SettingsSidebarRow: View {
    let title: String
    let systemImage: String
    let tint: SettingsTint
    let isSelected: Bool
    /// "Off", for a notch tab that is.
    var offLabel: String?
    var isDraggable = false

    @State private var isHovered = false

    private var isOff: Bool { offLabel != nil }

    var body: some View {
        HStack(spacing: 9) {
            SettingsGlyphTile(systemName: systemImage, size: 20, tint: tint)
                .saturation(isOff ? 0 : 1)
                .opacity(isOff ? 0.5 : 1)
            Text(title)
                .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(SettingsTheme.paper.opacity(isOff ? 0.42 : (isSelected ? 1 : 0.86)))
                .lineLimit(1)
            Spacer(minLength: 4)
            if let offLabel {
                Text(offLabel)
                    .font(.system(size: 11))
                    .foregroundStyle(SettingsTheme.paper.opacity(0.36))
            } else if isDraggable && isHovered {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(SettingsTheme.paper.opacity(0.35))
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 7)
        .frame(height: 27)
        .background {
            let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
            if isSelected {
                shape.fill(SettingsTheme.paper.opacity(0.12))
                    .overlay(shape.strokeBorder(SettingsTheme.paper.opacity(0.06), lineWidth: 0.5))
            } else if isHovered {
                shape.fill(SettingsTheme.paper.opacity(0.05))
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(offLabel ?? "")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

/// A small button on a sidebar heading's line, for the part as a whole.
private struct SettingsSidebarHeadingButton: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(SettingsTheme.paper.opacity(isSelected ? 1 : isHovered ? 0.9 : 0.62))
                .padding(.horizontal, 8)
                .frame(height: 19)
                .background(Capsule().fill(SettingsTheme.paper.opacity(isSelected ? 0.18 : isHovered ? 0.12 : 0.07)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The search at the top of the sidebar. ⌘F puts the cursor in it, Escape
/// clears it.
struct SettingsSearchField: View {
    @Binding var query: String
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(SettingsTheme.paper.opacity(0.45))
                .accessibilityHidden(true)
            TextField("Search", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($isFocused)
                .onExitCommand { query = "" }
                .accessibilityLabel("Search settings and features")
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(SettingsTheme.paper.opacity(0.45))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background {
            let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
            shape.fill(SettingsTheme.paper.opacity(0.07))
                .overlay(shape.strokeBorder(SettingsTheme.paper.opacity(isFocused ? 0.28 : 0.08), lineWidth: 1))
        }
        .contentShape(Rectangle())
        .onTapGesture { isFocused = true }
        .background {
            Button("") { isFocused = true }
                .keyboardShortcut("f", modifiers: .command)
                .opacity(0)
                .accessibilityHidden(true)
        }
    }
}

/// Reorders as the drag passes over each row, so the sidebar (and the
/// notch) show the result before the drop.
struct SidebarTabDropDelegate: DropDelegate {
    let target: IslandTab
    let model: AppModel
    @Binding var dragged: IslandTab?

    func dropEntered(info: DropInfo) {
        guard let dragged, dragged != target else { return }
        withAnimation(.smooth(duration: 0.25)) {
            model.islandTabOrder = IslandTab.order(model.islandTabOrder, moving: dragged, onto: target)
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        dragged = nil
        return true
    }
}

/// The notch tab switches Settings offers, over the notch's own state.
@MainActor
enum NotchTabSettings {
    /// Turns `tab` on or off in the notch. Agents always stays on.
    static func setShown(_ tab: IslandTab, _ shown: Bool, in model: AppModel) {
        guard tab.canBeTurnedOff else { return }
        withAnimation(.smooth(duration: 0.2)) {
            if shown {
                model.islandHiddenTabs.remove(tab)
            } else {
                model.islandHiddenTabs.insert(tab)
            }
        }
    }

    /// A page's Show in Notch switch: fixed on for Agents.
    static func showInNotch(_ tab: IslandTab, model: AppModel) -> Binding<Bool> {
        Binding(
            get: { model.isTabVisible(tab) },
            set: { setShown(tab, $0, in: model) }
        )
    }
}
