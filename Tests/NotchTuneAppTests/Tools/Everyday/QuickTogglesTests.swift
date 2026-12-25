import AppKit
import SwiftUI
import Testing
@testable import NotchTuneApp

@MainActor
struct QuickTogglesTests {
    @MainActor
    final class Rig {
        var isDark = false
        var flags: [String: Bool] = [:]
        var volumes = [
            QuickVolume(id: "A", name: "Backup", url: URL(fileURLWithPath: "/Volumes/Backup")),
            QuickVolume(id: "B", name: "Photos", url: URL(fileURLWithPath: "/Volumes/Photos")),
        ]
        var calls: [String] = []
        var outcome = QuickToggleOutcome.done
        var watchers = 0
        private(set) var store: QuickTogglesStore!

        init(_ defaults: UserDefaults) { store = QuickTogglesStore(defaults: defaults, system: system) }

        /// Holds on to the rig: a look at the disks can outlast its test.
        var system: QuickTogglesSystem {
            QuickTogglesSystem(
                isDark: { [self] in isDark },
                finderFlag: { [self] in flags[$0] ?? $1 },
                volumes: { [self] in volumes },
                setDark: { [self] in
                    calls.append("dark \($0)")
                    if outcome == .done { isDark = $0 }
                    return outcome
                },
                setFinderFlag: { [self] in
                    calls.append("\($0) \($1)")
                    if outcome == .done { flags[$0] = $1 }
                    return outcome
                },
                eject: { [self] disks in
                    calls.append("eject \(disks.map(\.name).joined(separator: "+"))")
                    volumes.removeAll { disks.contains($0) }
                    return outcome
                },
                emptyTrash: { [self] in calls.append("trash"); return outcome },
                lockScreen: { [self] in calls.append("lock") },
                screenOff: { [self] in calls.append("off"); return outcome },
                screenSaver: { [self] in calls.append("saver") },
                observe: { [self] _ in
                    watchers += 1
                    return { self.watchers -= 1 }
                }
            )
        }

        func press(_ toggle: QuickToggle) async {
            store.press(toggle)
            await settleTasks { self.store.running.isEmpty }
        }
    }

    /// `withScratchDefaults` for tests that wait.
    private func withRig(_ body: @MainActor (Rig, UserDefaults) async throws -> Void) async throws {
        let name = "notchtune.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: scratchSuite(name))!
        defer { defaults.removePersistentDomain(forName: scratchSuite(name)) }
        try await body(Rig(defaults), defaults)
    }

    @Test
    func finderFlagsReadEveryWayTheyAreWritten() {
        for on in [true, 1, "YES", "true", "1"] as [Any] { #expect(QuickTogglesMath.flag(on, default: false)) }
        for off in [false, 0, "NO", "False", "0"] as [Any] { #expect(!QuickTogglesMath.flag(off, default: true)) }
        for odd in [nil, "maybe", Data()] as [Any?] {
            #expect(QuickTogglesMath.flag(odd, default: true) && !QuickTogglesMath.flag(odd, default: false))
        }
    }

    @Test
    func onlyExternalDisksAreOffered() {
        func offers(_ isInternal: Bool, removable: Bool = false, ejectable: Bool = false, local: Bool = true, root: Bool = false) -> Bool {
            QuickTogglesMath.shouldOfferEject(
                isInternal: isInternal, isRemovable: removable, isEjectable: ejectable, isLocal: local, isRootFileSystem: root
            )
        }
        #expect(offers(false), "a desk drive says neither removable nor ejectable")
        #expect(offers(true, removable: true), "a card in the built-in reader")
        #expect(!offers(true) && !offers(false, local: false) && !offers(false, ejectable: true, root: true))
    }

    @Test
    func scriptErrorsAreToldApart() {
        func read(_ status: Int32, _ error: String) -> QuickToggleOutcome {
            QuickTogglesMath.outcome(status: status, error: error, app: "Finder", failure: "No.")
        }
        #expect(read(0, "") == .done)
        #expect(read(1, "execution error: Not authorized to send Apple events to Finder. (-1743)") == .needsPermission(app: "Finder"))
        #expect(read(1, "execution error: The Trash is in use. (-10010)") == .failed("No."))
        #expect(read(1, "execution error: User canceled. (-128)") == .done)
        #expect(QuickTogglesMath.ejectFailure([]) == .done)
    }

    /// Compiled, never run.
    @Test
    func theTrashScriptCompiles() {
        var error: NSDictionary?
        #expect(NSAppleScript(source: QuickTogglesSystem.emptyTrashSource)?.compileAndReturnError(&error) == true, "\(String(describing: error))")
    }

    @Test
    func orderSurvivesUpdatesAndDamage() {
        #expect(QuickTogglesMath.order(nil) == QuickToggle.allCases)
        let order = QuickTogglesMath.order(["screenSaver", "gone", "darkMode", "screenSaver"])
        #expect(order.prefix(2) == [.screenSaver, .darkMode])
        #expect(Set(order) == Set(QuickToggle.allCases) && order.count == QuickToggle.allCases.count)
    }

    @Test
    func togglesFlipWhatIsThereNow() async throws {
        try await withRig { rig, _ in
            rig.store.appear()
            #expect(rig.store.isOn(.darkMode) == false && rig.store.isOn(.desktopIcons) == true)
            #expect(rig.store.isOn(.lockScreen) == nil)
            // Changed elsewhere since it was drawn.
            rig.isDark = true
            await rig.press(.darkMode)
            #expect(rig.calls == ["dark false"])
            await rig.press(.desktopIcons)
            await rig.press(.hiddenFiles)
            #expect(rig.calls.suffix(2) == ["CreateDesktop false", "AppleShowAllFiles true"])
            #expect(rig.store.isOn(.desktopIcons) == false && rig.store.isOn(.hiddenFiles) == true)
        }
    }

    @Test
    func theTrashNeedsAYes() async throws {
        try await withRig { rig, _ in
            await rig.press(.emptyTrash)
            #expect(rig.store.isAskingAboutTrash && rig.calls.isEmpty)
            rig.store.answerTrash(false)
            rig.store.answerTrash(true)
            #expect(!rig.store.isAskingAboutTrash && rig.calls.isEmpty, "a no is final")
            await rig.press(.emptyTrash)
            rig.store.answerTrash(true)
            await settleTasks { rig.store.running.isEmpty }
            #expect(rig.calls == ["trash"])
        }
    }

    @Test
    func keptDisksStay() async throws {
        try await withRig { rig, defaults in
            rig.store.refresh()
            await settleTasks { !rig.store.volumes.isEmpty }
            rig.store.setKept(true, id: "A", name: "Backup")
            #expect(QuickTogglesStore(defaults: defaults, system: rig.system).kept.map(\.name) == ["Backup"])
            await rig.press(.ejectDisks)
            #expect(rig.calls == ["eject Photos"])
            await settleTasks { rig.store.volumes.count == 1 }
            #expect(!rig.store.isAvailable(.ejectDisks), "only the kept one is left")
            await rig.press(.ejectDisks)
            #expect(rig.calls.count == 1)
            rig.volumes = []
            rig.store.refresh()
            await settleTasks { rig.store.volumes.isEmpty }
            #expect(rig.store.keepable.map(\.id) == ["A"], "a kept disk can be let go while it's away")
        }
    }

    @Test
    func problemsShowAndClear() async throws {
        try await withRig { rig, _ in
            rig.outcome = .needsPermission(app: "System Events")
            await rig.press(.darkMode)
            #expect(rig.store.problem?.toggle == .darkMode && rig.store.isOn(.darkMode) == false)
            rig.outcome = .done
            await rig.press(.darkMode)
            #expect(rig.store.problem == nil && rig.isDark)
        }
    }

    @Test
    func watchesOnlyWhileOnScreen() async throws {
        try await withRig { rig, _ in
            #expect(rig.watchers == 0)
            rig.store.appear()
            rig.store.appear()
            rig.store.disappear()
            #expect(rig.watchers == 1, "Settings and the notch can both look")
            rig.store.disappear()
            rig.store.disappear()
            #expect(rig.watchers == 0)
            rig.store.appear()
            rig.store.stop()
            #expect(rig.watchers == 0)
        }
    }

    @Test
    func rendersEveryState() async throws {
        try await withRig { rig, defaults in
            @MainActor func render(_ name: String) throws -> CGSize {
                try renderToolView(QuickTogglesCard(store: rig.store, isLive: true), name: "toggles-\(name)")
            }
            rig.isDark = true
            rig.store.refresh()
            await settleTasks { !rig.store.volumes.isEmpty }
            let row = try render("row")
            rig.store.press(.emptyTrash)
            let asks = try render("trash")
            #expect(asks.height == row.height)
            rig.store.answerTrash(false)
            rig.outcome = .needsPermission(app: "System Events")
            await rig.press(.darkMode)
            let denied = try render("permission")
            #expect(denied.height == row.height)
            rig.outcome = .failed("Backup is in use, so it wasn't ejected.")
            await rig.press(.ejectDisks)
            if isReviewingRenders { _ = try render("failed") }
            rig.store.dismissProblem()
            rig.store.hidden = [.hiddenFiles, .screenSaver, .ejectDisks, .desktopIcons]
            if isReviewingRenders { _ = try render("fewer") }
            rig.store.hidden = []
            rig.store.setKept(true, id: "A", name: "Backup")
            try renderForReview(QuickTogglesSettings(store: rig.store), name: "toggles-settings", width: 560)
        }
    }

    /// Run from the search, there may be no card to say it on.
    @Test
    func whatWentWrongIsSaidSomewhere() async throws {
        try await withRig { rig, _ in
            var told: [QuickToggle] = []
            rig.store.onUnseenProblem = { told.append($0.toggle) }
            rig.outcome = .needsPermission(app: "System Events")
            await rig.press(.darkMode)
            #expect(told == [.darkMode] && rig.store.problem == nil)
            rig.store.appear()
            await rig.press(.darkMode)
            #expect(told.count == 1 && rig.store.problem?.toggle == .darkMode, "on the card, once it's there")
        }
    }

    @Test
    func ejectingLooksForTheDisksFirst() async throws {
        try await withRig { rig, _ in
            #expect(rig.store.volumes.isEmpty, "nobody has looked yet")
            #expect(await rig.store.ejectWhatIsThere())
            await settleTasks { rig.store.running.isEmpty }
            #expect(rig.calls == ["eject Backup+Photos"])
            #expect(await !rig.store.ejectWhatIsThere() && rig.calls.count == 1)
        }
    }

}
