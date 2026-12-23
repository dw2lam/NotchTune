import SwiftUI

/// Settings → General: release notes from the What's New registry (newest
/// first, this version open), each with a button that walks through it
/// again in the notch. Nothing is fetched.
struct WhatsNewSettingsCard: View {
    let entries: [WhatsNewEntry]
    /// The release this build is (`AppModel.currentWhatsNewEntry`).
    let currentVersion: String?
    let lang: LanguageManager
    var canShowInNotch = true
    var onShowInNotch: (WhatsNewEntry) -> Void = { _ in }

    /// How many releases the list keeps.
    static let releaseLimit = 5

    @State private var expanded: Set<String>

    init(
        entries: [WhatsNewEntry] = WhatsNew.entries,
        currentVersion: String?,
        lang: LanguageManager,
        canShowInNotch: Bool = true,
        onShowInNotch: @escaping (WhatsNewEntry) -> Void = { _ in }
    ) {
        self.entries = entries
        self.currentVersion = currentVersion
        self.lang = lang
        self.canShowInNotch = canShowInNotch
        self.onShowInNotch = onShowInNotch
        _expanded = State(initialValue: Set([currentVersion ?? entries.first?.version].compactMap { $0 }))
    }

    private var releases: [WhatsNewEntry] {
        Array(
            entries
                .sorted { WhatsNew.compare($0.version, $1.version) == .orderedDescending }
                .prefix(Self.releaseLimit)
        )
    }

    var body: some View {
        SettingsCard(
            title: lang.t("settings.general.whatsNew"),
            footer: lang.t("settings.general.whatsNew.footer")
        ) {
            ForEach(Array(releases.enumerated()), id: \.element.id) { index, entry in
                if index > 0 {
                    SettingsRowDivider()
                }
                release(entry)
            }
        }
    }

    private func release(_ entry: WhatsNewEntry) -> some View {
        let isOpen = expanded.contains(entry.version)
        let isCurrent = entry.version == currentVersion
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Button {
                    withAnimation(.smooth(duration: 0.28)) {
                        if isOpen {
                            expanded.remove(entry.version)
                        } else {
                            expanded.insert(entry.version)
                        }
                    }
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(SettingsTheme.paper.opacity(0.5))
                            .rotationEffect(.degrees(isOpen ? 90 : 0))
                            .frame(width: 12)
                        Text(lang.t("settings.general.whatsNew.version", entry.version))
                            .font(SettingsMetrics.rowTitleFont)
                            .foregroundStyle(.primary)
                            .monospacedDigit()
                        if isCurrent {
                            Text(lang.t("settings.general.whatsNew.current"))
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(SettingsTheme.paper.opacity(0.62))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(SettingsTheme.paper.opacity(0.08), in: Capsule())
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(lang.t("settings.general.whatsNew.version", entry.version))
                .accessibilityValue(isOpen ? "Expanded" : "Collapsed")

                Button(lang.t("settings.general.whatsNew.showInNotch")) {
                    onShowInNotch(entry)
                }
                .disabled(!canShowInNotch)
                .fixedSize()
            }
            .padding(.vertical, 12)
            .frame(minHeight: SettingsMetrics.rowMinHeight)

            if isOpen {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(entry.pages) { page in
                        note(page)
                    }
                }
                .padding(.leading, 21)
                .padding(.bottom, 16)
                .transition(.opacity)
            }
        }
    }

    @ViewBuilder
    private func symbol(_ page: WhatsNewPage) -> some View {
        if page.visual == .dotStudio {
            DotStudioIcon(url: DotStudioIcon.app)
                .frame(width: 20, height: 20)
                // On the title's line, as the symbols are.
                .alignmentGuide(.firstTextBaseline) { $0.height * 0.76 }
        } else {
            Image(systemName: page.listSymbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(SettingsTheme.paper.opacity(0.7))
        }
    }

    private func note(_ page: WhatsNewPage) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            symbol(page)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(page.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(SettingsTheme.paper.opacity(0.9))
                Text(page.body)
                    .font(SettingsMetrics.rowSubtitleFont)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}
