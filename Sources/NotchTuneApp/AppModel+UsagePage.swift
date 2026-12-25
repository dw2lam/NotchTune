import SwiftUI

/// Usage & Limits as a page of its own in the open notch, behind the usage
/// numbers in the header: a force click on them opens it over the tabs.
extension AppModel {
    /// What the page shows; nil while the feature is off.
    var agentUsage: AgentUsageModel? {
        guard let usage = (tools.module(.agentUsage) as? AgentUsageModule)?.usage, usage.isRunning else { return nil }
        return usage
    }

    /// The page, while it's what the notch shows.
    var shownUsagePage: AgentUsageModel? { overlay.isShowingUsage ? agentUsage : nil }

    /// From the numbers: opens the page, and the same again closes it.
    func toggleUsagePage() {
        guard notchStatus == .opened, overlay.isShowingUsage || agentUsage != nil else { return }
        withAnimation(.smooth(duration: 0.3)) {
            endEditingNotch()
            overlay.search = nil
            overlay.isShowingUsage.toggle()
        }
    }

    func closeUsagePage() {
        withAnimation(.smooth(duration: 0.3)) { overlay.isShowingUsage = false }
    }
}
