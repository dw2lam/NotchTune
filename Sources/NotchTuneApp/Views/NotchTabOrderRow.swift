import SwiftUI
import UniformTypeIdentifiers

/// The notch's tabs as a row of chips, in order: drag one to move it, click
/// one to turn it off or on (Agents always stays on). Moving and hiding are
/// also in each chip's context menu and its VoiceOver actions, since a drag
/// is the only way otherwise.
struct NotchTabOrderRow: View {
    @Binding var order: [IslandTab]
    @Binding var hidden: Set<IslandTab>
    let lang: LanguageManager

    @State private var dragged: IslandTab?

    var body: some View {
        HStack(spacing: 6) {
            ForEach(order) { tab in
                chip(tab)
                    .onTapGesture { toggle(tab) }
                    .help(tab.canBeTurnedOff ? "" : lang.t("settings.appearance.tabs.alwaysOn"))
                    .onDrag {
                        dragged = tab
                        return NSItemProvider(object: tab.rawValue as NSString)
                    }
                    .onDrop(
                        of: [.text],
                        delegate: TabDropDelegate(target: tab, order: $order, dragged: $dragged)
                    )
                    .contextMenu {
                        Button(lang.t("settings.appearance.tabs.moveLeft")) { move(tab, by: -1) }
                            .disabled(tab == order.first)
                        Button(lang.t("settings.appearance.tabs.moveRight")) { move(tab, by: 1) }
                            .disabled(tab == order.last)
                        if tab.canBeTurnedOff {
                            Divider()
                            Button(toggleTitle(tab)) { toggle(tab) }
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(tab.title)
                    .accessibilityValue(isHidden(tab) ? lang.t("settings.appearance.tabs.off") : "")
                    .accessibilityAction(named: lang.t("settings.appearance.tabs.moveLeft")) { move(tab, by: -1) }
                    .accessibilityAction(named: lang.t("settings.appearance.tabs.moveRight")) { move(tab, by: 1) }
                    .accessibilityActions {
                        if tab.canBeTurnedOff {
                            Button(toggleTitle(tab)) { toggle(tab) }
                        }
                    }
            }
            Spacer(minLength: 0)
        }
    }

    private func chip(_ tab: IslandTab) -> some View {
        let isOff = isHidden(tab)
        return HStack(spacing: 5) {
            Image(systemName: isOff ? "eye.slash" : tab.systemImage)
                .font(.system(size: 11, weight: .semibold))
            Text(tab.title)
                .font(.system(size: 12, weight: .medium))
        }
        .foregroundStyle(SettingsTheme.paper.opacity(dragged == tab || isOff ? 0.4 : 0.9))
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background(SettingsTheme.paper.opacity(isOff ? 0.03 : 0.08), in: Capsule())
        .overlay { Capsule().stroke(SettingsTheme.paper.opacity(0.1), lineWidth: 0.5) }
        .contentShape(Capsule())
    }

    private func isHidden(_ tab: IslandTab) -> Bool {
        tab.canBeTurnedOff && hidden.contains(tab)
    }

    private func toggleTitle(_ tab: IslandTab) -> String {
        lang.t(isHidden(tab) ? "settings.appearance.tabs.show" : "settings.appearance.tabs.hide")
    }

    private func toggle(_ tab: IslandTab) {
        guard tab.canBeTurnedOff else { return }
        withAnimation(.smooth(duration: 0.2)) {
            if hidden.contains(tab) {
                hidden.remove(tab)
            } else {
                hidden.insert(tab)
            }
        }
    }

    private func move(_ tab: IslandTab, by offset: Int) {
        withAnimation(.smooth(duration: 0.25)) {
            order = IslandTab.order(order, moving: tab, by: offset)
        }
    }
}

/// Reorders as the drag passes over each chip, so the row shows the result
/// before the drop.
private struct TabDropDelegate: DropDelegate {
    let target: IslandTab
    @Binding var order: [IslandTab]
    @Binding var dragged: IslandTab?

    func dropEntered(info: DropInfo) {
        guard let dragged, dragged != target else { return }
        withAnimation(.smooth(duration: 0.25)) {
            order = IslandTab.order(order, moving: dragged, onto: target)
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
