import SwiftUI

/// Settings › Arrange Tabs, behind the Arrange button on the sidebar's Your
/// Notch heading: the tab bar as a whole. Its layout (tiles), and a live
/// copy of it in the user's order and layout, where dragging a tab reorders
/// it. Turning a tab on or off, and everything else about a tab, is on that
/// tab's own page, so each control has one home.
struct TabBarSettingsPane: View {
    var model: AppModel

    @State private var dragged: IslandTab?

    private var lang: LanguageManager { model.lang }

    var body: some View {
        SettingsPane(
            title: SettingsTab.tabBar.label(lang),
            subtitle: lang.t("settings.hero.tabBar"),
            systemImage: SettingsTab.tabBar.icon
        ) {
            layoutCard
                .id(SettingsAnchor.tabLayout)
            orderCard
                .id(SettingsAnchor.notchTabs)
        }
    }

    // MARK: Layout

    private var layoutCard: some View {
        SettingsCard(title: lang.t("settings.tabBar.layout.title")) {
            HStack(alignment: .top, spacing: 12) {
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
            .padding(.vertical, SettingsMetrics.rowVerticalPadding)
        }
    }

    // MARK: Order

    /// The bar itself, as it will look: drag a tab to move it.
    private var orderCard: some View {
        let customized = SettingsSidebar.isArrangementCustomized(order: model.islandTabOrder, hidden: model.islandHiddenTabs)
        return SettingsCard(
            title: lang.t("settings.tabBar.order.title"),
            subtitle: lang.t("settings.tabBar.order.note"),
            footer: lang.t("settings.tabBar.order.footer")
        ) {
            if customized {
                Button(lang.t("settings.sidebar.resetOrder")) {
                    withAnimation(.smooth(duration: 0.25)) {
                        model.islandTabOrder = IslandTab.allCases
                        // What was never on by default stays as it is.
                        model.islandHiddenTabs.formIntersection(IslandTab.optIn)
                    }
                }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(SettingsTheme.accent)
                .help(lang.t("settings.sidebar.resetOrder.help"))
            }
        } content: {
            ViewThatFits(in: .horizontal) {
                bar(showsTitles: true)
                bar(showsTitles: false)
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(SettingsTileBackground.islandInk)
            )
        }
    }

    private func bar(showsTitles: Bool) -> some View {
        let layout = model.islandTabBarLayout
        return HStack(spacing: 6) {
            if layout == .centered { Spacer(minLength: 0) }
            ForEach(model.islandListedTabs, id: \.self) { tab in
                chip(tab, showsTitles: showsTitles, stretches: layout == .fullWidth)
            }
            if layout != .fullWidth { Spacer(minLength: 0) }
        }
        .frame(maxWidth: .infinity)
    }

    private func chip(_ tab: IslandTab, showsTitles: Bool, stretches: Bool) -> some View {
        let isOn = model.isTabVisible(tab)
        let isFirst = tab == model.islandListedTabs.first
        let isLast = tab == model.islandListedTabs.last
        let shape = Capsule()
        return HStack(spacing: 6) {
            Image(systemName: tab.systemImage)
                .font(.system(size: 11, weight: .semibold))
            if showsTitles {
                Text(tab.title)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize()
            }
            if !isOn {
                Text(lang.t("settings.sidebar.off"))
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.45))
                    .fixedSize()
            }
        }
        .foregroundStyle(.white.opacity(isOn ? 0.9 : 0.4))
        .padding(.horizontal, 11)
        .frame(height: 28)
        .frame(maxWidth: stretches ? .infinity : nil)
        .background(shape.fill(.white.opacity(isOn ? (dragged == tab ? 0.2 : 0.1) : 0.02)))
        .overlay(
            shape.strokeBorder(
                .white.opacity(isOn ? 0 : 0.22),
                style: StrokeStyle(lineWidth: 1, dash: [3, 3])
            )
        )
        .contentShape(shape)
        .onDrag {
            dragged = tab
            return NSItemProvider(object: tab.rawValue as NSString)
        }
        .onDrop(of: [.text], delegate: SidebarTabDropDelegate(target: tab, model: model, dragged: $dragged))
        .help(lang.t("settings.tabBar.chipHelp", tab.title))
        .contextMenu {
            Button(lang.t("settings.appearance.tabs.moveLeft")) { move(tab, by: -1) }
                .disabled(isFirst)
            Button(lang.t("settings.appearance.tabs.moveRight")) { move(tab, by: 1) }
                .disabled(isLast)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: lang.t("settings.appearance.tabs.moveLeft")) { move(tab, by: -1) }
        .accessibilityAction(named: lang.t("settings.appearance.tabs.moveRight")) { move(tab, by: 1) }
    }

    private func move(_ tab: IslandTab, by offset: Int) {
        withAnimation(.smooth(duration: 0.25)) {
            model.islandTabOrder = IslandTab.order(model.islandTabOrder, moving: tab, by: offset, among: model.islandListedTabs)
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
