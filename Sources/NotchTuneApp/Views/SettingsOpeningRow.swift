import SwiftUI
import UniformTypeIdentifiers

/// One thing in the notch, or one feature, in Settings: its switch, and a
/// click that opens everything there is to choose about it. Rows that stand
/// for something with a place in the notch can be dragged into another.
struct SettingsOpeningRow<Content: View>: View {
    let title: String
    let subtitle: String
    let systemImage: String
    var tint: SettingsTint = .graphite
    /// Said beside the chevron, so a row needn't be opened to tell.
    var detail: String?
    @Binding var isOn: Bool
    /// Its switch can't be turned, and why.
    var lock: String?
    /// Whether there's anything to open.
    var opens: Bool
    @Binding var isOpen: Bool
    /// Picks it up; nil where the order means nothing.
    var drag: (() -> NSItemProvider)?
    var identifier: String
    /// Notes, and the options while it's open.
    @ViewBuilder let content: () -> Content

    /// Where a row's text starts: past the handle and the glyph.
    static func inset(isMovable: Bool) -> CGFloat { (isMovable ? 24 : 0) + 28 + 12 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Only the row itself is picked up or closes: not its options.
            if let drag { header.onDrag(drag) } else { header }
            content()
                .padding(.leading, Self.inset(isMovable: drag != nil))
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
        .accessibilityIdentifier("\(identifier)-row")
    }

    private var header: some View {
        HStack(spacing: 0) {
            if drag != nil {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(SettingsTheme.paper.opacity(0.32))
                    .frame(width: 14)
                    .help("Drag to reorder")
                    .accessibilityHidden(true)
                    .padding(.trailing, 10)
            }
            SettingsGlyphTile(systemName: systemImage, size: 28, tint: isOn ? tint : nil)
                .opacity(isOn ? 1 : 0.55)
                .accessibilityHidden(true)
                .padding(.trailing, 12)
            SettingsRowLabel(title: title, subtitle: subtitle)
                // Still to be read: it's how one that's off gets found.
                .opacity(isOn ? 1 : 0.85)
                .accessibilityHidden(true)
            HStack(spacing: 12) {
                if opens { opener }
                Toggle(title, isOn: $isOn)
                    .labelsHidden()
                    .toggleStyle(SettingsSwitchToggleStyle())
                    .disabled(lock != nil)
                    .help(lock ?? "")
                    .accessibilityHint(subtitle)
                    .accessibilityIdentifier("\(identifier)-toggle")
            }
            .fixedSize()
            .padding(.leading, 12)
        }
        .padding(.vertical, 11)
        .contentShape(Rectangle())
        .onTapGesture { if opens { toggle() } }
    }

    private func toggle() {
        withAnimation(.smooth(duration: 0.2)) { isOpen.toggle() }
    }

    private var opener: some View {
        Button(action: toggle) {
            HStack(spacing: 8) {
                if let detail { Text(detail).font(SettingsMetrics.rowSubtitleFont) }
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
                    .frame(width: 22, height: 22)
            }
            .foregroundStyle(.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Options")
        .accessibilityLabel("\(title) options")
        .accessibilityValue([isOpen ? "Open" : "Closed", detail].compactMap(\.self).joined(separator: ", "))
        .accessibilityIdentifier("\(identifier)-open")
    }
}

/// Moves a dragged row as it passes over another, so the list shows the
/// result before the drop.
struct SettingsRowDrop<Item: Equatable>: DropDelegate {
    let target: Item
    @Binding var dragged: Item?
    let move: @MainActor (Item) -> Void

    @MainActor
    func dropEntered(info: DropInfo) {
        guard let dragged, dragged != target else { return }
        withAnimation(.smooth(duration: 0.25)) { move(dragged) }
    }

    /// Only the list's own rows.
    func validateDrop(info: DropInfo) -> Bool { dragged != nil }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        dragged = nil
        return true
    }
}
