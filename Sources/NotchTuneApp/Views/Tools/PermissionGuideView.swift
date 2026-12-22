import SwiftUI

/// Numbered steps for allowing a permission in System Settings on this
/// macOS, with a button that opens the right pane.
struct PermissionGuideView: View {
    var permissions: PermissionCenter
    let kind: PermissionKind
    /// Tighter, for onboarding and rows inside a feature.
    var isCompact = false

    var body: some View {
        if let guide = permissions.guide(for: kind) {
            VStack(alignment: .leading, spacing: isCompact ? 6 : 8) {
                ForEach(Array(guide.steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(index + 1)")
                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(SettingsTheme.paper.opacity(0.7))
                            .frame(width: 17, height: 17)
                            .background(SettingsTheme.paper.opacity(0.1), in: Circle())
                            .accessibilityHidden(true)
                        Text(step)
                            .font(SettingsMetrics.rowSubtitleFont)
                            .foregroundStyle(SettingsTheme.paper.opacity(0.82))
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel("Step \(index + 1). \(step)")
                    }
                }
                if let note = guide.note {
                    Text(note)
                        .font(SettingsMetrics.rowSubtitleFont)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                }
                if let ifListed = guide.ifListed {
                    Text(ifListed)
                        .font(SettingsMetrics.rowSubtitleFont.weight(.medium))
                        .foregroundStyle(SettingsTheme.paper.opacity(0.82))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button("Open System Settings") { permissions.openSettings(kind) }
                    .padding(.top, 2)
            }
            .padding(isCompact ? 10 : 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(SettingsTheme.paper.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("How to allow \(kind.title)")
        }
    }
}
