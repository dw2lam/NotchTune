import NotchTuneHighStereo
import SwiftUI

/// The Gadgets page's options under its Show in Notch switch: Better mic
/// audio (ported from Airband) and the 3D model's head tracking.
struct GadgetsSettingsContent: View {
    var feature: GadgetsFeature
    var lang: LanguageManager

    private var controller: HighStereoController { feature.highStereo }
    private var supported: Bool { HighStereoController.isPlatformSupported }

    var body: some View {
        SettingsCard(
            title: lang.t("settings.gadgets.mic.title"),
            subtitle: lang.t("settings.gadgets.mic.subtitle"),
            footer: lang.t(supported ? "settings.gadgets.mic.footer" : "settings.gadgets.mic.unsupported")
        ) {
            SettingsToggleRow(
                lang.t("settings.gadgets.mic.enable"),
                subtitle: lang.t("settings.gadgets.mic.enable.note"),
                isOn: Binding(get: { controller.isEnabled }, set: { controller.isEnabled = $0 })
            )
            SettingsRowDivider()
            SettingsToggleRow(
                lang.t("settings.gadgets.mic.instant"),
                subtitle: lang.t(instantMicNoteKey),
                isOn: Binding(get: { controller.prewarmMic }, set: { controller.prewarmMic = $0 })
            )
            SettingsRowDivider()
            SettingsPickerRow(
                lang.t("settings.gadgets.mic.idle"),
                subtitle: lang.t("settings.gadgets.mic.idle.note"),
                selection: Binding(get: { controller.idleTimeout }, set: { controller.idleTimeout = $0 }),
                segments: HighStereoIdleTimeout.allCases.map {
                    SettingsSegment($0, $0 == .never
                        ? lang.t("settings.gadgets.mic.idle.never")
                        : lang.t("settings.gadgets.mic.idle.minutes", $0.rawValue))
                }
            )
            SettingsRowDivider()
            SettingsToggleRow(
                lang.t("settings.gadgets.mic.sleep"),
                isOn: Binding(get: { controller.pauseOnSleep }, set: { controller.pauseOnSleep = $0 })
            )
            SettingsRowDivider()
            SettingsToggleRow(
                lang.t("settings.gadgets.mic.lock"),
                isOn: Binding(get: { controller.pauseOnScreenLock }, set: { controller.pauseOnScreenLock = $0 })
            )
        }
        .disabled(!supported)

        SettingsCard(
            title: lang.t("settings.gadgets.model.title"),
            footer: lang.t("settings.gadgets.model.footer")
        ) {
            SettingsToggleRow(
                lang.t("settings.gadgets.followHead"),
                subtitle: lang.t("settings.gadgets.followHead.note"),
                isOn: Binding(get: { feature.followHead }, set: { feature.followHead = $0 })
            )
        }
    }

    private var instantMicNoteKey: String {
        switch controller.micAuthStatus {
        case .denied, .restricted: "settings.gadgets.mic.instant.denied"
        default: "settings.gadgets.mic.instant.note"
        }
    }
}
