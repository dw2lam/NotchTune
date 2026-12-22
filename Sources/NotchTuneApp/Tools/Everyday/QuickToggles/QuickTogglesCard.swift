import SwiftUI

/// One row of round buttons, and in its place a question or a problem when
/// there is one.
struct QuickTogglesCard: View {
    var store: QuickTogglesStore
    var isLive: Bool
    var closeNotch: () -> Void = {}
    var openAutomationSettings: () -> Void = {}

    static let rowHeight: CGFloat = 50

    var body: some View {
        let toggles = store.visible
        if !toggles.isEmpty {
            ToolCard {
                Group {
                    if let problem = store.problem {
                        problemRow(problem)
                    } else if store.isAskingAboutTrash {
                        EverydayPrompt(
                            symbol: "trash.fill", title: "Empty the Trash?",
                            detail: "Everything in it is deleted for good.",
                            tint: IslandDesignPalette.Status.waitingForApproval,
                            actionTitle: "Empty Trash", isDestructive: true,
                            onDismiss: { store.answerTrash(false) }, onAction: { store.answerTrash(true) }
                        )
                    } else {
                        buttons(toggles)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: Self.rowHeight)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Quick Toggles")
            .onChange(of: isLive, initial: true) { wasLive, isLive in
                if isLive { store.appear() } else if wasLive { store.disappear() }
            }
            .onDisappear { if isLive { store.disappear() } }
        }
    }

    private func buttons(_ toggles: [QuickToggle]) -> some View {
        HStack(spacing: 0) {
            ForEach(toggles) { toggle in
                QuickToggleButton(store: store, toggle: toggle) {
                    // These take the screen over.
                    if [.lockScreen, .screenOff, .screenSaver].contains(toggle) { closeNotch() }
                    store.press(toggle)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    @ViewBuilder
    private func problemRow(_ problem: QuickTogglesStore.Problem) -> some View {
        switch problem.outcome {
        case .done:
            EmptyView()
        case let .needsPermission(app):
            EverydayPrompt(
                symbol: "lock.fill", title: "NotchTune can't control \(app) yet",
                detail: "\(problem.toggle.title) needs it. Turn it on under \(PermissionKind.automation.title).",
                actionTitle: "Open Settings",
                onDismiss: store.dismissProblem,
                onAction: { store.dismissProblem(); openAutomationSettings() }
            )
        case let .failed(message):
            EverydayPrompt(
                symbol: "exclamationmark.triangle.fill", title: "\(problem.toggle.title) didn't work", detail: message,
                dismissTitle: "Dismiss", actionTitle: "Try Again",
                onDismiss: store.dismissProblem, onAction: { store.press(problem.toggle) }
            )
        }
    }
}

private struct QuickToggleButton: View {
    var store: QuickTogglesStore
    let toggle: QuickToggle
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        let isOn = store.isOn(toggle) ?? false
        let isAvailable = store.isAvailable(toggle)
        Button(action: action) {
            VStack(spacing: 5) {
                ZStack {
                    Circle().fill(isOn ? EverydayStyle.paper(isHovered ? 1 : 0.9) : EverydayStyle.paper(isHovered ? 0.18 : 0.1))
                    if store.running.contains(toggle) {
                        ProgressView().controlSize(.small).environment(\.colorScheme, isOn ? .light : .dark)
                    } else {
                        Image(systemName: toggle.symbol)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(isOn ? V6Palette.ink : EverydayStyle.paper(0.88))
                    }
                }
                .frame(width: 32, height: 32)
                Text(toggle.shortTitle)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(EverydayStyle.paper(isOn || isHovered ? 0.9 : 0.6))
                    .lineLimit(1)
                    .fixedSize()
            }
            .frame(minWidth: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(NotchPlainButtonStyle())
        .disabled(!isAvailable)
        .opacity(isAvailable || store.running.contains(toggle) ? 1 : 0.4)
        .onHover { isHovered = $0 }
        .help(help)
        .accessibilityLabel(toggle.title)
        .accessibilityValue(store.isOn(toggle).map { $0 ? "On" : "Off" } ?? "")
    }

    private var help: String {
        switch toggle {
        case .darkMode: store.isDark ? "Switch to light mode" : "Switch to dark mode"
        case .desktopIcons: store.showsDesktopIcons ? "Hide desktop icons (Finder restarts)" : "Show desktop icons (Finder restarts)"
        case .hiddenFiles: store.showsHiddenFiles ? "Hide hidden files (Finder restarts)" : "Show hidden files (Finder restarts)"
        case .ejectDisks:
            store.ejectable.isEmpty ? "No disks to eject" : "Eject \(store.ejectable.map(\.name).formatted(.list(type: .and)))"
        case .emptyTrash: "Empty the Trash…"
        case .lockScreen: "Lock the screen"
        case .screenOff: "Turn the display off"
        case .screenSaver: "Start the screen saver"
        }
    }
}
