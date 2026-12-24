import AppKit
import SwiftUI

struct AgentUsageSettings: View {
    @Bindable var usage: AgentUsageModel
    @State private var folderProblem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { rows }
    }

    @ViewBuilder private var rows: some View {
        let options = usage.options
        SettingsStackedRow("Agents", subtitle: "Whose logs and limits are shown. Everything is read on this Mac and nothing is sent.") {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), alignment: .leading, spacing: 8) {
                ForEach(UsageAgent.allCases) { agent in
                    UsageAgentChip(agent: agent, isOn: Binding(
                        get: { usage.options.agents.contains(agent) },
                        set: { isOn in
                            if isOn { usage.options.agents.insert(agent) } else { usage.options.agents.remove(agent) }
                        }
                    ))
                }
            }
        }
        SettingsRowDivider()
        SettingsPickerRow("In the notch", subtitle: "Force click the usage numbers at the top of the notch to see it. A right click or a long press works too.", selection: $usage.options.content,
                          segments: UsageOptions.Content.allCases.map { SettingsSegment($0, $0.title) })
        if options.showsTotals {
            SettingsRowDivider()
            SettingsPickerRow("Default period", subtitle: "What the chart starts with.", selection: $usage.options.period, style: .segmented,
                              segments: UsagePeriod.allCases.map { SettingsSegment($0, $0.title) })
            SettingsRowDivider()
            SettingsToggleRow("Show API value", subtitle: "What the same tokens would cost at list prices. A plan doesn't bill this.",
                              isOn: $usage.options.showsValue)
        }
        SettingsRowDivider()
        SettingsPickerRow("Show limits as", selection: $usage.options.showsRemaining, style: .segmented,
                          segments: [SettingsSegment(false, "Used"), SettingsSegment(true, "Left")])
        SettingsRowDivider()
        SettingsToggleRow("Weekly limits per model", subtitle: "Claude's separate caps for its largest models, when your plan has them.",
                          isOn: $usage.options.showsModelLimits)
        SettingsRowDivider()
        SettingsPickerRow("Highlight a limit from", selection: $usage.options.warnAt,
                          segments: UsageOptions.warningChoices.map { SettingsSegment($0, $0 == 0 ? "Never" : "\($0)% used") })
        if options.warnAt > 0 {
            SettingsRowDivider()
            SettingsToggleRow("Tell me when a limit passes \(options.warnAt)%", subtitle: "A short notice in the notch.",
                              isOn: $usage.options.notifiesLimits)
        }
        SettingsRowDivider()
        SettingsPickerRow("Tell me when a day's value passes", selection: $usage.options.valueAlert,
                          segments: UsageOptions.valueAlertChoices.map { SettingsSegment($0, $0 == 0 ? "Never" : "$\($0)") })
        SettingsRowDivider()
        SettingsRow("Other Codex folders",
                    subtitle: "For a second account kept with CODEX_HOME. Its use is counted with Codex, and its limits get a row of their own.") {
            Button("Add Folder…", action: addFolder)
                .disabled(options.codexHomes.count >= UsageOptions.maximumCodexHomes)
        }
        ForEach(options.codexHomes, id: \.self) { path in
            HStack(spacing: 8) {
                Image(systemName: "folder").foregroundStyle(.secondary).accessibilityHidden(true)
                Text((path as NSString).abbreviatingWithTildeInPath)
                    .font(SettingsMetrics.rowSubtitleFont)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                SettingsIconButton(systemName: "xmark", help: "Stop following this folder") { usage.removeCodexHome(path) }
            }
            .padding(.bottom, 8)
        }
        if let folderProblem {
            SettingsFooterText(folderProblem).padding(.bottom, 10)
        }
        SettingsRowDivider()
        SettingsRow("Read the logs again", subtitle: status) {
            Button("Read Again") { usage.readAgain() }
                .disabled(!usage.isRunning || usage.progress != nil)
        }
    }

    private var status: String {
        if let progress = usage.progress { return "Reading logs, \(UsageFormat.percent(progress * 100))." }
        return "Counts the last 30 days afresh, if a number looks wrong."
    }

    private func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.showsHiddenFiles = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        panel.prompt = "Follow"
        panel.message = "Choose a CODEX_HOME folder"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try usage.addCodexHome(url)
            folderProblem = nil
        } catch {
            folderProblem = error.message
        }
    }
}

private struct UsageAgentChip: View {
    let agent: UsageAgent
    @Binding var isOn: Bool

    var body: some View {
        Button { isOn.toggle() } label: {
            HStack(spacing: 6) {
                UsageAgentIcon(agent: agent, size: 15).opacity(isOn ? 1 : 0.45)
                Text(agent.title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .foregroundStyle(SettingsTheme.paper.opacity(isOn ? 0.95 : 0.5))
                Spacer(minLength: 0)
                Image(systemName: isOn ? "checkmark" : "plus")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(SettingsTheme.paper.opacity(isOn ? 0.75 : 0.35))
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(Capsule().fill(SettingsTheme.paper.opacity(isOn ? 0.13 : 0.04)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(agent.title)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(isOn ? "On" : "Off")
    }
}
