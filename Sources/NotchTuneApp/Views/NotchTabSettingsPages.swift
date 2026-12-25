import SwiftUI

/// A notch tab's page in Settings: the tab's hero, its Show in Notch switch,
/// the features that belong with it, then the tab's own options. Every tab
/// gets a page, so each can be found and turned on or off.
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
            if tab == .dotStudio {
                DotStudioSettingsCard(model: model)
            } else {
                NotchTabVisibilityCard(model: model, tab: tab)
                    .id(SettingsAnchor.notchTabs)
            }

            FeatureSectionCards(model: model, page: page)

            switch page {
            case .agents:
                SessionListSettingsCard(model: model)
                // The meeting heads-up shows above the Agents list, and
                // quiet-during-meetings holds the agents' pop-ups.
                CalendarSettingsCard(model: model)
                    .id(SettingsAnchor.meetings)
            case .music:
                MusicPlayerSettingsCard(model: model)
                    .id(SettingsAnchor.music)
            case .vitals:
                VitalsSettingsContent(model: model)
            case .gadgets:
                GadgetsSettingsContent(feature: model.gadgets, lang: lang)
            default:
                EmptyView()
            }
        }
    }
}

/// "Show in Notch": the tab's on/off switch, over the same state the
/// sidebar dims and the notch's press-and-hold arranging edits. Fixed on for
/// Agents, where approval cards open. The bar as a whole (layout, every
/// tab's order) is behind Arrange, on the sidebar's Your Notch heading.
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
        }
    }
}

/// The Vitals page's sections: the tab's layout, its widgets with everything
/// there is to choose about each, then fan control (what was the Fans pane).
private struct VitalsSettingsContent: View {
    var model: AppModel

    private var lang: LanguageManager { model.lang }

    var body: some View {
        VitalsLookSettingsCard(store: model.vitalsLayout)
            .id(SettingsAnchor.vitalsLook)
        VitalsWidgetsSettingsCard(model: model)
            .background(alignment: .top) { Color.clear.frame(height: 1).id(SettingsAnchor.vitalsFigures) }
            .id(SettingsAnchor.vitalsWidgets)

        VStack(alignment: .leading, spacing: SettingsMetrics.sectionSpacing - 12) {
            SettingsSectionHeading(
                title: lang.t("settings.vitals.fanControl.title"),
                subtitle: lang.t("settings.fans.hero")
            )
            FanSettingsContent(fans: model.fans, lang: lang)
        }
        .id(SettingsAnchor.fanControl)
        .onAppear { Task { await model.fans.refreshHelperStatus() } }
        .readsFansWhileSeen(model.fans)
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
