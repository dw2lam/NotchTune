import SwiftUI

/// Every layout as a picture with its keys under it; a click records new
/// ones.
struct LayoutShortcutGrid: View {
    var module: WindowLayoutModule
    @State var showsAll = false

    static let common: [LayoutAction] = [
        .leftHalf, .rightHalf, .topHalf, .bottomHalf, .maximize, .topLeft, .topRight, .bottomLeft, .bottomRight, .center,
        .leftThird, .centerThird, .rightThird, .leftTwoThirds, .rightTwoThirds,
        .firstFourth, .secondFourth, .thirdFourth, .lastFourth, .centerHalf,
    ]
    static var others: [LayoutAction] { LayoutAction.allCases.filter { !common.contains($0) } }

    private var center: ToolShortcutCenter { .shared }

    var body: some View {
        let hasAny = LayoutAction.allCases.contains { module.shortcuts[$0.rawValue] != nil }
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                SettingsRowLabel(
                    title: "Shortcuts",
                    subtitle: hasAny ? "Click a layout to give it other keys." : "Click a layout and press its keys, or start with the usual set."
                )
                Spacer(minLength: 8)
                if hasAny {
                    Button("Clear All", action: module.clearShortcuts)
                }
                Button("Use ⌃⌥ Set", action: module.useSuggestedShortcuts)
                    .help("⌃⌥ with the arrows, U I J K, D F G, Return and more. Keys you've set stay.")
                    .disabled(!LayoutAction.allCases.contains { $0.suggestedShortcut != nil && module.shortcuts[$0.rawValue] == nil })
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5), spacing: 8) {
                ForEach(Self.common + (showsAll ? Self.others : [])) { action in
                    LayoutShortcutCell(module: module, action: action)
                }
            }
            Button(showsAll ? "Show Fewer" : "\(Self.others.count) More Layouts") {
                withAnimation(.smooth(duration: 0.22)) { showsAll.toggle() }
            }
            if let note {
                Label(note, systemImage: "exclamationmark.circle.fill")
                    .font(SettingsMetrics.rowSubtitleFont)
                    .foregroundStyle(IslandDesignPalette.Status.waitingAggregate)
            }
        }
        .padding(.vertical, 16)
    }

    /// Why a combination can't be used.
    private var note: String? {
        if center.recording?.hasPrefix("windowLayout.") == true, let refused = center.refusedForSystem {
            return "macOS uses \(refused.label). Pick another."
        }
        let taken = LayoutAction.allCases.filter { center.conflicts.contains("windowLayout.\($0.rawValue)") }
        guard let first = taken.first else { return nil }
        return taken.count == 1
            ? "Another app already uses the keys for \(first.title.lowercased())."
            : "Another app already uses the keys for \(taken.count) of these."
    }
}

private struct LayoutShortcutCell: View {
    var module: WindowLayoutModule
    let action: LayoutAction
    @State private var isHovered = false

    private var center: ToolShortcutCenter { .shared }
    private var name: String { "windowLayout.\(action.rawValue)" }

    var body: some View {
        let shortcut = module.shortcuts[action.rawValue]
        let isRecording = center.recording == name
        let isTaken = center.conflicts.contains(name)
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        Button {
            if isRecording { center.stopRecording(name) } else { center.record(name) { module.setShortcut($0, for: action.rawValue) } }
        } label: {
            VStack(spacing: 7) {
                LayoutGlyph(action: action, width: 36)
                    .foregroundStyle(SettingsTheme.paper.opacity(shortcut == nil && !isRecording ? 0.55 : 1))
                Text(isRecording ? "Press keys…" : shortcut?.label ?? (isHovered ? "Record…" : action.title))
                    .font(.system(size: 11, weight: shortcut == nil ? .regular : .semibold))
                    .foregroundStyle(isTaken ? AnyShapeStyle(IslandDesignPalette.Status.waitingAggregate)
                        : AnyShapeStyle(.primary.opacity(shortcut == nil ? 0.5 : 0.9)))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity)
            .frame(height: 66)
            .background(shape.fill(SettingsTheme.paper.opacity(isRecording ? 0.16 : isHovered ? 0.1 : 0.05)))
            .overlay(shape.strokeBorder(isRecording ? SettingsTheme.accent : SettingsTheme.paper.opacity(0.08), lineWidth: isRecording ? 1.5 : 0.75))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topTrailing) {
            if shortcut != nil, isHovered, !isRecording {
                Button { module.setShortcut(nil, for: action.rawValue) } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 12)).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .padding(5)
                .accessibilityLabel("Clear \(action.title) shortcut")
            }
        }
        .onHover { isHovered = $0 }
        .help(action.title)
        .accessibilityLabel("\(action.title) shortcut")
        .accessibilityValue(shortcut?.label ?? "None")
        .onDisappear { center.stopRecording(name) }
    }
}
