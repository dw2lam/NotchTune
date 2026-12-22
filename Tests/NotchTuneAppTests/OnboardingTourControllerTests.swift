import Foundation
import Testing
@testable import NotchTuneApp
@testable import NotchTuneCore

@MainActor
struct OnboardingTourControllerTests {
    private typealias Phase = OnboardingTourController.TourPhase
    private typealias Context = OnboardingTourController.TourContext

    private func context(
        notch: NotchStatus = .closed,
        demoPhase: SessionPhase? = .waitingForApproval,
        tab: IslandTab = .agents,
        lastFile: TimeInterval = 0,
        music: Bool = true,
        catches: Bool = true
    ) -> Context {
        Context(
            notchStatus: notch,
            demoPhase: demoPhase,
            activeTab: tab,
            isMusicEnabled: music,
            lastFile: Date(timeIntervalSince1970: lastFile),
            catchesFiles: catches
        )
    }

    // MARK: - Pure phase machine

    @Test
    func hoverPhaseAdvancesOnlyWhenIslandOpens() {
        #expect(OnboardingTourController.nextPhase(
            from: .waitHoverOpen, given: context(notch: .closed), baselineFile: Date(timeIntervalSince1970: 0)
        ) == nil)
        #expect(OnboardingTourController.nextPhase(
            from: .waitHoverOpen, given: context(notch: .popping), baselineFile: Date(timeIntervalSince1970: 0)
        ) == nil)
        #expect(OnboardingTourController.nextPhase(
            from: .waitHoverOpen, given: context(notch: .opened), baselineFile: Date(timeIntervalSince1970: 0)
        ) == .waitApprovalResolved)
    }

    @Test
    func approvalPhaseAdvancesOnAnyResolutionAndSkipsMusicWhenDisabled() {
        #expect(OnboardingTourController.nextPhase(
            from: .waitApprovalResolved,
            given: context(notch: .opened, demoPhase: .waitingForApproval),
            baselineFile: Date(timeIntervalSince1970: 0)
        ) == nil)
        // Approved → running
        #expect(OnboardingTourController.nextPhase(
            from: .waitApprovalResolved,
            given: context(notch: .opened, demoPhase: .running),
            baselineFile: Date(timeIntervalSince1970: 0)
        ) == .promptMusicTab)
        // Demo removed entirely still advances
        #expect(OnboardingTourController.nextPhase(
            from: .waitApprovalResolved,
            given: context(notch: .opened, demoPhase: nil),
            baselineFile: Date(timeIntervalSince1970: 0)
        ) == .promptMusicTab)
        // Music off → straight to the file drop
        #expect(OnboardingTourController.nextPhase(
            from: .waitApprovalResolved,
            given: context(notch: .opened, demoPhase: .completed, music: false),
            baselineFile: Date(timeIntervalSince1970: 0)
        ) == .waitFileDrop)
    }

    @Test
    func musicPromptAdvancesOnTabSwitchOrEarlyFileDrop() {
        #expect(OnboardingTourController.nextPhase(
            from: .promptMusicTab,
            given: context(notch: .opened, tab: .agents),
            baselineFile: Date(timeIntervalSince1970: 0)
        ) == nil)
        #expect(OnboardingTourController.nextPhase(
            from: .promptMusicTab,
            given: context(notch: .opened, tab: .music),
            baselineFile: Date(timeIntervalSince1970: 0)
        ) == .waitFileDrop)
        // Skipping ahead by dropping a file wins outright.
        #expect(OnboardingTourController.nextPhase(
            from: .promptMusicTab,
            given: context(notch: .opened, tab: .agents, lastFile: 3),
            baselineFile: Date(timeIntervalSince1970: 2)
        ) == .celebrate)
    }

    @Test
    func fileDropAdvancesOnlyWhenANewFileLands() {
        #expect(OnboardingTourController.nextPhase(
            from: .waitFileDrop,
            given: context(lastFile: 2),
            baselineFile: Date(timeIntervalSince1970: 2)
        ) == nil)
        #expect(OnboardingTourController.nextPhase(
            from: .waitFileDrop,
            given: context(lastFile: 3),
            baselineFile: Date(timeIntervalSince1970: 2)
        ) == .celebrate)
    }

    /// With the Shelf or its Files off, a drop would go nowhere.
    @Test
    func theFileStepIsSkippedWhenNothingCatchesFiles() {
        for (phase, tab) in [(Phase.waitApprovalResolved, IslandTab.agents), (.promptMusicTab, .music), (.waitFileDrop, .agents)] {
            #expect(OnboardingTourController.nextPhase(
                from: phase, given: context(notch: .opened, demoPhase: nil, tab: tab, music: phase != .waitApprovalResolved, catches: false),
                baselineFile: Date(timeIntervalSince1970: 0)
            ) == .celebrate)
        }
    }

    @Test
    func terminalAndIdlePhasesNeverAdvanceFromContext() {
        for phase in [Phase.idle, .celebrate, .done] {
            #expect(OnboardingTourController.nextPhase(
                from: phase,
                given: context(notch: .opened, demoPhase: nil, tab: .music, lastFile: 99),
                baselineFile: Date(timeIntervalSince1970: 0)
            ) == nil)
        }
    }

    // MARK: - Integration with AppModel

    @Test
    func startSeedsDemoAndSkipCleansUpPreservingRealSessions() {
        let model = AppModel()
        model.state.insertSession(
            AgentSession(
                id: "real",
                title: "Real session",
                tool: .codex,
                phase: .running,
                summary: "Working",
                updatedAt: .now
            )
        )

        model.startOnboardingTour()
        #expect(model.tour.phase == .waitHoverOpen)
        #expect(model.state.session(id: OnboardingTourController.demoSessionID)?.origin == .demo)
        #expect(model.state.session(id: "real") != nil)

        model.tour.skip()
        #expect(model.tour.phase == .done)
        #expect(model.state.session(id: OnboardingTourController.demoSessionID) == nil)
        #expect(model.state.session(id: "real") != nil)
        #expect(model.hooks.intentStore.onboardingTourOutcome == .skipped)
    }

    @Test
    func demoApprovalResolvesLocallyAndRewritesTheCard() {
        let model = AppModel()
        model.startOnboardingTour()
        let before = model.lastActionMessage

        model.approvePermission(for: OnboardingTourController.demoSessionID, action: .allowOnce)

        // Local resolution only: no bridge send, so no user message churn.
        #expect(model.lastActionMessage == before)
        let demo = model.state.session(id: OnboardingTourController.demoSessionID)
        #expect(demo?.phase != .waitingForApproval)
        #expect(demo?.permissionRequest == nil)

        model.tour.skip()
    }

    @Test
    func observationLoopDrivesTwoConsecutiveTransitions() async {
        let model = AppModel()
        model.startOnboardingTour()
        #expect(model.tour.phase == .waitHoverOpen)

        model.overlay.notchOpen(reason: .hover)
        await pumpMainActor()
        #expect(model.tour.phase == .waitApprovalResolved)

        model.approvePermission(for: OnboardingTourController.demoSessionID, action: .allowOnce)
        await pumpMainActor()
        // Music defaults to none in a fresh test environment unless the suite
        // machine has a player configured, and no feature runs in tests, so
        // nothing catches a file — accept any follow-up phase.
        #expect([.promptMusicTab, .waitFileDrop, .celebrate].contains(model.tour.phase))
        // The demo card was rewritten into the completed win on the way out.
        #expect(model.state.session(id: OnboardingTourController.demoSessionID)?.phase == .completed)

        model.tour.skip()
    }

    private func pumpMainActor() async {
        for _ in 0..<8 {
            await Task.yield()
        }
    }
}
