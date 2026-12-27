import SwiftUI

/// In the Agents tab, while Claude Code is set up and its plan limits
/// aren't: why there are none, and the way to them.
struct ClaudeUsageOffer: View {
    let setup: HookInstallationCoordinator.ClaudeUsageSetup
    var problem: String?
    var isBusy = false
    let onSetUp: () -> Void
    let onClose: () -> Void

    /// The Usage & Limits page says the same.
    static func text(_ setup: HookInstallationCoordinator.ClaudeUsageSetup) -> String {
        switch setup {
        case .missing: "Claude's 5-hour and 7-day limits aren't set up."
        case .waiting: "Claude's limits show here after its next reply."
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: ToolFeatureID.agentUsage.info.symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.6))
                .accessibilityHidden(true)
            Text(problem ?? Self.text(setup))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if setup == .missing {
                Button(problem == nil ? "Set Up" : "Try Again", action: onSetUp)
                    .buttonStyle(NotchPlainButtonStyle())
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(isBusy ? 0.4 : 0.95))
                    .disabled(isBusy)
                    .help("Adds NotchTune to Claude Code's status line. Yours stays, if you have one.")
            }
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white.opacity(0.4))
                    .frame(width: 20, height: 20)
                    .contentShape(Circle())
            }
            .buttonStyle(NotchPlainButtonStyle())
            .help(setup == .missing ? "Not now. It's in Settings, under Setup." : "Dismiss")
            .accessibilityLabel("Dismiss")
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .padding(.vertical, 6)
        .background {
            RoundedRectangle(cornerRadius: IslandRadius.inner, style: .continuous)
                .fill(.white.opacity(0.055))
                .strokeBorder(.white.opacity(0.08), lineWidth: 0.5)
        }
        .accessibilityElement(children: .contain)
    }
}
