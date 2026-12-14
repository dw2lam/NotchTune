import SwiftUI

/// A notch tab's page in Settings: the tab's hero, its Show in Notch switch,
/// then whatever options belong to that tab alone. A tab with no options
/// still gets its page, so every tab can be found and turned on or off.
struct NotchTabSettingsPage: View {
    var model: AppModel
    /// One of the notch tab pages (`SettingsTab.islandTab != nil`).
    let page: SettingsTab

    private var lang: LanguageManager { model.lang }
    private var tab: IslandTab { page.islandTab ?? .agents }

    var body: some View {
        SettingsPane(
            title: page.label(lang),
            subtitle: lang.t("settings.notchTab.\(page.rawValue).hero"),
            systemImage: page.icon
        ) {
            NotchTabVisibilityCard(model: model, tab: tab)
                .id(SettingsAnchor.notchTabs)

            switch page {
            case .agents:
                SessionListSettingsCard(model: model)
                // The meeting heads-up shows above the Agents list, and
                // quiet-during-meetings holds the agents' pop-ups.
                CalendarSettingsCard(model: model)
            case .music:
                MusicPlayerSettingsCard(model: model)
                    .id(SettingsAnchor.music)
            case .vitals:
                VitalsSettingsContent(model: model)
            case .gadgets:
                GadgetsSettingsContent(feature: model.gadgets, lang: lang)
            case .mirror, .myspace,
                 .general, .setup, .appearance, .display, .sound:
                EmptyView()
            }
        }
    }
}

/// "Show in Notch": the tab's on/off switch, over the same state the
/// sidebar dims and the notch's press-and-hold arranging edits. Fixed on for
/// Agents, where approval cards open. Under it, Tab Layout: how the whole
/// tab bar sits (leading, centred or full width).
struct NotchTabVisibilityCard: View {
    var model: AppModel
    let tab: IslandTab

    private var lang: LanguageManager { model.lang }

    var body: some View {
        SettingsCard(footer: lang.t("settings.notchTab.order.footer")) {
            SettingsToggleRow(
                lang.t("settings.notchTab.showInNotch"),
                subtitle: tab.canBeTurnedOff
                    ? lang.t("settings.notchTab.showInNotch.note")
                    : lang.t("settings.appearance.tabs.alwaysOn"),
                isOn: NotchTabSettings.showInNotch(tab, model: model)
            )
            .disabled(!tab.canBeTurnedOff)

            SettingsRowDivider()

            // How the whole bar sits, shared by every tab's page.
            SettingsPickerRow(
                lang.t("settings.notchTab.layout"),
                subtitle: lang.t("settings.notchTab.layout.note"),
                selection: Binding(
                    get: { model.islandTabBarLayout },
                    set: { model.islandTabBarLayout = $0 }
                ),
                style: .segmented,
                segments: IslandTabBarLayout.allCases.map {
                    SettingsSegment($0, lang.t("settings.notchTab.layout.\($0.rawValue)"))
                }
            )
        }
    }
}

/// The Vitals page's sections: the notch's widgets, then fan control (what
/// was the Fans pane).
private struct VitalsSettingsContent: View {
    var model: AppModel

    @State private var observer = UUID()

    private var lang: LanguageManager { model.lang }

    var body: some View {
        VitalsWidgetsSettingsCard(model: model)

        VStack(alignment: .leading, spacing: SettingsMetrics.sectionSpacing - 12) {
            SettingsSectionHeading(
                title: lang.t("settings.vitals.fanControl.title"),
                subtitle: lang.t("settings.fans.hero")
            )
            FanSettingsContent(fans: model.fans, lang: lang)
        }
        .id(SettingsAnchor.fanControl)
        .onAppear {
            // Readings only flow while someone is looking (`FanController`).
            model.fans.observe(observer)
            Task { await model.fans.refreshHelperStatus() }
        }
        .onDisappear { model.fans.stopObserving(observer) }
    }
}

/// A heading over a run of cards: a page's section, a size up from a
/// card's own title.
struct SettingsSectionHeading: View {
    let title: String
    var subtitle: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(SettingsTheme.paper)
                .accessibilityAddTraits(.isHeader)
            if let subtitle {
                Text(subtitle)
                    .font(SettingsMetrics.rowSubtitleFont)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 4)
        .padding(.top, 6)
    }
}
