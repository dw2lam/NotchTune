import SwiftUI
import UniformTypeIdentifiers

/// The Settings window's sidebar, laid out like System Settings': the
/// app-wide pages, then a Notch Tabs section: Tab Bar first (the whole
/// row's layout and order, with Reset), then one row per notch tab in the
/// notch's own order. Drag a tab's row to move the tab; a tab that's
/// off is dimmed. Both edit `islandTabOrder` / `islandHiddenTabs`, the
/// state the notch's press-and-hold arranging edits, so the two agree.
struct SettingsSidebar: View {
    var model: AppModel
    @Binding var selection: SettingsTab

    static let width: CGFloat = 212
    /// Under the centre of the Tab Bar row's tile (row inset 7 + half of
    /// the 22pt tile), where the guide line to its tabs runs.
    static let guideX: CGFloat = 17.5
    /// How far a notch tab's row sits in from Tab Bar's.
    static let childIndent: CGFloat = 26

    @State private var dragged: IslandTab?

    private var lang: LanguageManager { model.lang }

    /// The notch tab pages, in the notch's order.
    static func notchTabPages(order: [IslandTab]) -> [SettingsTab] {
        order.map(SettingsTab.init(islandTab:))
    }

    /// Whether Reset has anything to put back.
    static func isArrangementCustomized(order: [IslandTab], hidden: Set<IslandTab>) -> Bool {
        order != IslandTab.allCases || !hidden.filter(\.canBeTurnedOff).isEmpty
    }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(SettingsTab.appPages) { page in
                    row(page)
                }

                // Tab Bar wraps the notch's tabs: its row, then each tab
                // indented under it on a guide line, in the notch's order.
                row(.tabBar)
                    .padding(.top, 14)

                HStack(alignment: .top, spacing: 0) {
                    RoundedRectangle(cornerRadius: 0.5)
                        .fill(SettingsTheme.paper.opacity(0.14))
                        .frame(width: 1)
                        .padding(.leading, Self.guideX)
                        .padding(.trailing, Self.childIndent - Self.guideX - 1)
                        .padding(.vertical, 4)
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(Self.notchTabPages(order: model.islandTabOrder)) { page in
                            notchTabRow(page)
                        }
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(lang.t("settings.sidebar.notchTabs"))
            }
            .padding(.horizontal, 10)
            .padding(.top, 6)
            .padding(.bottom, 16)
        }
        .scrollIndicators(.never)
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

    private func row(_ page: SettingsTab) -> some View {
        SettingsSidebarRow(
            title: page.label(lang),
            systemImage: page.icon,
            tint: page.tint,
            isSelected: selection == page,
            isOff: false,
            isDraggable: false,
            offLabel: ""
        )
        .onTapGesture { selection = page }
        .accessibilityAction { selection = page }
    }

    private func notchTabRow(_ page: SettingsTab) -> some View {
        let tab = page.islandTab ?? .agents
        let isOff = !model.isTabVisible(tab)
        return SettingsSidebarRow(
            title: page.label(lang),
            systemImage: page.icon,
            tint: page.tint,
            isSelected: selection == page,
            isOff: isOff,
            isDraggable: true,
            offLabel: lang.t("settings.sidebar.off"),
            isChild: true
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
                .disabled(tab == model.islandTabOrder.first)
            Button(lang.t("settings.sidebar.moveDown")) { move(tab, by: 1) }
                .disabled(tab == model.islandTabOrder.last)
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
            model.islandTabOrder = IslandTab.order(model.islandTabOrder, moving: tab, by: offset)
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
    let isOff: Bool
    let isDraggable: Bool
    let offLabel: String
    /// A notch tab under Tab Bar: a smaller tile and type.
    var isChild = false

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 9) {
            SettingsGlyphTile(systemName: systemImage, size: isChild ? 18 : 22, tint: tint)
                .saturation(isOff ? 0 : 1)
                .opacity(isOff ? 0.5 : 1)
            Text(title)
                .font(.system(size: isChild ? 12.5 : 13, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(SettingsTheme.paper.opacity(isOff ? 0.42 : (isSelected ? 1 : 0.86)))
                .lineLimit(1)
            Spacer(minLength: 4)
            if isOff {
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
        .frame(height: isChild ? 28 : 32)
        .background {
            let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
            if isSelected {
                shape.fill(SettingsTheme.paper.opacity(0.12))
                    .overlay(shape.strokeBorder(SettingsTheme.paper.opacity(0.06), lineWidth: 0.5))
            } else if isHovered {
                shape.fill(SettingsTheme.paper.opacity(0.05))
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(isOff ? offLabel : "")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

/// Reorders as the drag passes over each row, so the sidebar (and the
/// notch) show the result before the drop.
private struct SidebarTabDropDelegate: DropDelegate {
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
