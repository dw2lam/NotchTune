import SwiftUI

/// Settings › Notch Tabs › Tab Bar, the section's head page: everything
/// about the notch's row of tabs as a whole. How the row sits (leading, centred, full width), then every tab
/// in the notch's order with its switch, arrows to move it, and a link
/// down to its own page. The same
/// state the sidebar's Notch Tabs rows and the notch's press-and-hold
/// arranging edit, so all three agree.
struct TabBarSettingsPane: View {
    var model: AppModel

    private var lang: LanguageManager { model.lang }

    var body: some View {
        SettingsPane(
            title: SettingsTab.tabBar.label(lang),
            subtitle: lang.t("settings.hero.tabBar"),
            systemImage: SettingsTab.tabBar.icon
        ) {
            layoutCard
                .id(SettingsAnchor.tabLayout)
            tabsCard
                .id(SettingsAnchor.notchTabs)
        }
    }

    // MARK: Layout

    private var layoutCard: some View {
        SettingsCard(title: lang.t("settings.tabBar.layout.title")) {
            SettingsTileRow(
                title: lang.t("settings.notchTab.layout"),
                detail: lang.t("settings.notchTab.layout.note")
            ) {
                ForEach(IslandTabBarLayout.allCases) { layout in
                    SettingsTile(
                        title: lang.t("settings.notchTab.layout.\(layout.rawValue)"),
                        isSelected: model.islandTabBarLayout == layout,
                        thumbnailHeight: 64,
                        background: .island
                    ) {
                        withAnimation(.smooth(duration: 0.2)) { model.islandTabBarLayout = layout }
                    } thumbnail: {
                        TabBarLayoutPreview(layout: layout)
                    }
                }
            }
        }
    }

    // MARK: Tabs

    private var tabsCard: some View {
        let order = model.islandTabOrder
        let customized = SettingsSidebar.isArrangementCustomized(order: order, hidden: model.islandHiddenTabs)
        return SettingsCard(
            title: lang.t("settings.tabBar.tabs.title"),
            subtitle: lang.t("settings.tabBar.tabs.note"),
            footer: lang.t("settings.notchTab.order.footer")
        ) {
            if customized {
                Button(lang.t("settings.sidebar.resetOrder")) {
                    withAnimation(.smooth(duration: 0.25)) {
                        model.islandTabOrder = IslandTab.allCases
                        model.islandHiddenTabs = []
                    }
                }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(SettingsTheme.accent)
                .help(lang.t("settings.sidebar.resetOrder.help"))
            }
        } content: {
            ForEach(Array(order.enumerated()), id: \.element) { index, tab in
                if index > 0 { SettingsRowDivider() }
                tabRow(tab, index: index, count: order.count)
            }
        }
    }

    private func tabRow(_ tab: IslandTab, index: Int, count: Int) -> some View {
        let page = SettingsTab(islandTab: tab)
        let isOn = model.isTabVisible(tab)
        return SettingsRow {
            Button { open(page) } label: {
            HStack(spacing: 10) {
                SettingsGlyphTile(systemName: page.icon, size: 24, tint: page.tint)
                    .saturation(isOn ? 1 : 0)
                    .opacity(isOn ? 1 : 0.5)
                VStack(alignment: .leading, spacing: 2) {
                    Text(page.label(lang))
                        .font(SettingsMetrics.rowTitleFont)
                        .foregroundStyle(SettingsTheme.paper.opacity(isOn ? 0.92 : 0.5))
                    if !tab.canBeTurnedOff {
                        Text(lang.t("settings.appearance.tabs.alwaysOn"))
                            .font(SettingsMetrics.rowSubtitleFont)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
            }
            .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(lang.t("settings.tabBar.openPage", page.label(lang)))
        } accessory: {
            HStack(spacing: 6) {
                arrow("chevron.up", help: lang.t("settings.sidebar.moveUp"), enabled: index > 0) {
                    move(tab, by: -1)
                }
                arrow("chevron.down", help: lang.t("settings.sidebar.moveDown"), enabled: index < count - 1) {
                    move(tab, by: 1)
                }
                Toggle(page.label(lang), isOn: NotchTabSettings.showInNotch(tab, model: model))
                    .labelsHidden()
                    .toggleStyle(SettingsSwitchToggleStyle())
                    .disabled(!tab.canBeTurnedOff)
                    .padding(.leading, 8)
                Button { open(page) } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(SettingsTheme.paper.opacity(0.4))
                        .frame(width: 20, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(lang.t("settings.tabBar.openPage", page.label(lang)))
                .accessibilityLabel(lang.t("settings.tabBar.openPage", page.label(lang)))
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func arrow(_ symbol: String, help: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .bold))
                .frame(width: 24, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(SettingsTheme.paper.opacity(enabled ? 0.08 : 0.03))
                )
                .foregroundStyle(SettingsTheme.paper.opacity(enabled ? 0.8 : 0.25))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(help)
        .accessibilityLabel(help)
    }

    /// Down to the tab's own page (the sidebar follows).
    private func open(_ page: SettingsTab) {
        NotificationCenter.default.post(name: .notchTuneSelectSettingsTab, object: page.rawValue)
    }

    private func move(_ tab: IslandTab, by offset: Int) {
        withAnimation(.smooth(duration: 0.25)) {
            model.islandTabOrder = IslandTab.order(model.islandTabOrder, moving: tab, by: offset)
        }
    }
}

/// A tiny opened notch: the tab row in the given layout (the first tab
/// selected) over a few faint content lines.
struct TabBarLayoutPreview: View {
    let layout: IslandTabBarLayout

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            tabRow
            VStack(alignment: .leading, spacing: 4) {
                line(0.9)
                line(0.65)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder
    private var tabRow: some View {
        let chips = ForEach(0..<4, id: \.self) { index in
            Capsule()
                .fill(.white.opacity(index == 0 ? 0.42 : 0.14))
                .frame(height: 8)
                .frame(width: layout == .fullWidth ? nil : 18)
                .frame(maxWidth: layout == .fullWidth ? .infinity : nil)
        }
        HStack(spacing: 4) {
            if layout == .centered { Spacer(minLength: 0) }
            chips
            if layout != .fullWidth { Spacer(minLength: 0) }
        }
        .frame(maxWidth: .infinity)
    }

    private func line(_ fraction: CGFloat) -> some View {
        GeometryReader { proxy in
            Capsule()
                .fill(.white.opacity(0.07))
                .frame(width: proxy.size.width * fraction, height: 5)
        }
        .frame(height: 5)
    }
}
