import SwiftUI

/// The Vitals page's Figures card: for each widget whose figures can read
/// two ways, Value | Percentage (`VitalsFigureStyle`). Edits the same saved
/// layout as the tiles' context menus ("Show as Percentage"), so the two
/// always agree. Rows follow the tab's order; GPU and Network, which have
/// one form only, are left out (the footer says why).
struct VitalsFiguresSettingsCard: View {
    private let store: VitalsLayoutStore
    private let lang: LanguageManager

    init(model: AppModel) {
        self.init(store: model.vitalsLayout, lang: model.lang)
    }

    init(store: VitalsLayoutStore, lang: LanguageManager = .shared) {
        self.store = store
        self.lang = lang
    }

    private var layout: VitalsLayout { store.layout }

    /// The widgets with the choice, in the tab's order.
    private var widgets: [VitalsWidget] {
        layout.order.filter(\.hasFigureChoice)
    }

    var body: some View {
        SettingsCard(
            title: lang.t("vitals.figures.title"),
            subtitle: lang.t("vitals.figures.subtitle"),
            footer: lang.t("vitals.figures.footer")
        ) {
            if layout.withDefaultFigures != layout {
                Button(lang.t("vitals.figures.reset")) {
                    withAnimation(.smooth(duration: 0.25)) { store.update { $0.resetFigureStyles() } }
                }
                .buttonStyle(SettingsCapsuleButtonStyle())
                .accessibilityIdentifier("vitals-figures-reset")
            }
        } content: {
            ForEach(Array(widgets.enumerated()), id: \.element) { index, widget in
                if index > 0 {
                    SettingsRowDivider(leadingInset: Self.labelInset)
                }
                row(widget)
            }
        }
        .animation(.smooth(duration: 0.25), value: layout)
    }

    /// Where row text starts: past the glyph tile.
    private static let labelInset: CGFloat = 28 + 12

    private func row(_ widget: VitalsWidget) -> some View {
        SettingsRow {
            HStack(spacing: 12) {
                SettingsGlyphTile(systemName: widget.systemImage, size: 28, tint: .graphite)
                SettingsRowLabel(title: lang.t(widget.titleKey), subtitle: lang.t("vitals.figures.\(widget.rawValue).detail"))
                    .accessibilityHidden(true)
            }
        } accessory: {
            SettingsSegmentedControl(
                title: lang.t(widget.titleKey),
                selection: Binding(
                    get: { store.layout.figureStyle(for: widget) },
                    set: { style in store.update { $0.setFigureStyle(style, for: widget) } }
                ),
                segments: VitalsFigureStyle.allCases.map {
                    SettingsSegment($0, lang.t("vitals.figures.\($0.rawValue)"))
                }
            )
            .accessibilityIdentifier("vitals-figures-\(widget.rawValue)")
        }
    }
}
