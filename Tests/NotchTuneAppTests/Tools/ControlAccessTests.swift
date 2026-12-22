import SwiftUI
import Testing
@testable import NotchTuneApp

/// Control of other apps across macOS versions: "Accessibility" through
/// macOS 26, "Device Control and Data Access" in 27.0–27.2, and "System &
/// App Protection Override" (all apps, or chosen ones) from 27.3.
@MainActor
struct ControlAccessTests {
    private func era(_ major: Int, _ minor: Int, _ patch: Int = 0) -> ControlPermissionEra {
        .era(for: OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: patch))
    }

    /// A center that reads fixed answers and records what it would ask macOS.
    private final class Asked {
        var control: [Bool] = []
        var screen = 0, input = 0
        var opened: [URL] = []
    }

    private func center(
        _ era: ControlPermissionEra, control: PermissionStatus = .denied, needsAllApps: Bool = false
    ) -> (PermissionCenter, Asked) {
        let center = PermissionCenter(
            probe: PermissionProbe(
                status: { $0 == .accessibility ? control : .denied },
                notifications: { .notAsked }
            ),
            era: era
        )
        let asked = Asked()
        center.requester = .init(
            control: { allApps, _ in asked.control.append(allApps) },
            screenRecording: { asked.screen += 1 },
            inputMonitoring: { asked.input += 1 },
            open: { asked.opened.append($0) }
        )
        center.needsAllApps = { needsAllApps }
        center.refresh()
        return (center, asked)
    }

    @Test
    func theEraFollowsTheMacOSVersion() {
        #expect(era(14, 0) == .accessibility)
        #expect(era(15, 6, 1) == .accessibility)
        #expect(era(26, 4) == .accessibility)
        #expect(era(27, 0) == .deviceControl)
        #expect(era(27, 2, 1) == .deviceControl)
        #expect(era(27, 3) == .protectionOverride)
        #expect(era(27, 4) == .protectionOverride)
        #expect(era(28, 0) == .protectionOverride)
        // This Mac.
        #expect(ControlPermissionEra.current == .era(for: ProcessInfo.processInfo.operatingSystemVersion))
    }

    @Test
    func thePermissionIsCalledWhatSystemSettingsCallsIt() {
        #expect(PermissionKind.accessibility.title(era: .accessibility) == "Accessibility")
        #expect(PermissionKind.accessibility.title(era: .deviceControl) == "Device Control and Data Access")
        #expect(PermissionKind.accessibility.title(era: .protectionOverride) == "System & App Protection Override")
        #expect(PermissionKind.screenRecording.systemName(macOS: 14) == "Screen Recording")
        #expect(PermissionKind.screenRecording.systemName(macOS: 15) == "Screen & System Audio Recording")
        #expect(PermissionKind.audioCapture.systemName(macOS: 27) == "Screen & System Audio Recording")
        // Only the one permission was renamed.
        for kind in PermissionKind.allCases where kind != .accessibility {
            #expect(kind.title(era: .accessibility) == kind.title(era: .protectionOverride))
        }
        // The same anchor opens the right list on every version.
        #expect(PermissionKind.accessibility.settingsURL?.absoluteString.hasSuffix("?Privacy_Accessibility") == true)
    }

    @Test
    func theStepsMatchEachVersion() throws {
        let old = try #require(PermissionGuide.guide(for: .accessibility, era: .accessibility))
        #expect(old.steps.count == 3)
        #expect(old.steps[0].contains("Privacy & Security › Accessibility"))
        #expect(old.steps[1].contains("Turn on NotchTune"))
        #expect(!old.steps.joined().contains("Override"))

        let renamed = try #require(PermissionGuide.guide(for: .accessibility, era: .deviceControl))
        #expect(renamed.steps[0].contains("Device Control and Data Access"))
        #expect(renamed.steps.dropFirst() == old.steps.dropFirst())

        let everything = try #require(PermissionGuide.guide(for: .accessibility, era: .protectionOverride, needsAllApps: true))
        #expect(everything.steps.count == 4)
        #expect(everything.steps[0].contains("System & App Protection Override"))
        #expect(everything.steps[1].contains("Recently Requested"))
        #expect(everything.steps[2].contains("Override System Protections"))
        #expect(everything.note?.contains("Choose Apps") == true)

        let terminals = try #require(PermissionGuide.guide(for: .accessibility, era: .protectionOverride, needsAllApps: false))
        #expect(terminals.steps[2].contains("Choose Apps") && terminals.steps[2].contains("Always"))
        #expect(!terminals.steps.joined().contains("Override System Protections"))

        // Choose Folders exists only from 27.3.
        #expect(PermissionGuide.guide(for: .fullDiskAccess, era: .accessibility)?.note == nil)
        #expect(PermissionGuide.guide(for: .fullDiskAccess, era: .protectionOverride)?.note?.contains("Choose Folders") == true)
        // macOS asks for these itself.
        for kind in [PermissionKind.camera, .microphone, .notifications, .calendars, .bluetooth, .automation] {
            #expect(PermissionGuide.guide(for: kind, era: .protectionOverride) == nil)
        }
        // Every step is a sentence, and none is long enough to wrap badly.
        for era in [ControlPermissionEra.accessibility, .deviceControl, .protectionOverride] {
            for kind in PermissionKind.allCases {
                for step in PermissionGuide.guide(for: kind, era: era)?.steps ?? [] {
                    #expect(step.hasSuffix(".") || step.hasSuffix("…"), "\(step)")
                    #expect(step.count < 130, "\(step)")
                }
            }
        }
    }

    @Test
    func askingShowsTheStepsAndNeverOpensSettingsByItself() {
        for era in [ControlPermissionEra.accessibility, .deviceControl, .protectionOverride] {
            let (center, asked) = center(era)
            center.request(.accessibility)
            #expect(asked.control == [false])
            #expect(center.guideShown == .accessibility)
            #expect(asked.opened.isEmpty)
            center.request(.screenRecording)
            center.request(.inputMonitoring)
            center.request(.fullDiskAccess)
            #expect(asked.screen == 1 && asked.input == 1)
            #expect(center.guideShown == .fullDiskAccess)
            #expect(asked.opened.isEmpty)
            // The guide's own button is what opens System Settings.
            center.openSettings(.accessibility)
            #expect(asked.opened.map(\.absoluteString) == ["x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"])
        }
    }

    /// System Settings lists NotchTune for these only once it has asked.
    @Test(arguments: [PermissionKind.calendars, .bluetooth])
    func calendarsAndBluetoothAreAskedForBeforeSettingsOpens(kind: PermissionKind) async {
        let answer = LockedBox(PermissionStatus.notAsked)
        let center = PermissionCenter(probe: PermissionProbe(
            status: { _ in answer.withLock { $0 } }, notifications: { .allowed }
        ))
        var asked: [PermissionKind] = []
        var opened: [URL] = []
        center.requester = .init(control: { _, _ in }, screenRecording: {}, inputMonitoring: {}, open: { opened.append($0) })
        center.requester.calendars = { asked.append(.calendars); answer.withLock { $0 = .denied } }
        center.requester.bluetooth = { asked.append(.bluetooth); answer.withLock { $0 = .denied } }
        center.refresh()
        #expect(asked.isEmpty)

        center.request(kind)
        for _ in 0..<200 where center.status(kind) != .denied { await Task.yield() }
        #expect(asked == [kind] && opened.isEmpty)
        #expect(center.status(kind) == .denied, "the answer shows at once")

        // Refused: only System Settings can change that.
        center.request(kind)
        await Task.yield()
        #expect(asked == [kind] && opened == [kind.settingsURL])
    }

    @Test
    func aFeatureThatWorksEverywhereAsksForAllApps() {
        let (terminalsOnly, askedTerminals) = center(.protectionOverride, needsAllApps: false)
        terminalsOnly.request(.accessibility)
        #expect(askedTerminals.control == [false])
        #expect(terminalsOnly.guide(for: .accessibility)?.steps[2].contains("Choose Apps") == true)

        let (everywhere, askedEverywhere) = center(.protectionOverride, needsAllApps: true)
        everywhere.request(.accessibility)
        #expect(askedEverywhere.control == [true])
        #expect(everywhere.guide(for: .accessibility)?.steps[2].contains("Override System Protections") == true)
    }

    @Test
    func chosenAppsIsUsableButSaidPlainly() {
        let (center, _) = center(.protectionOverride, control: .limited)
        #expect(center.status(.accessibility) == .limited)
        #expect(center.isUsable(.accessibility))
        #expect(PermissionStatus.limited.label == "Chosen apps only")

        let notes = ToolFeatureRow.permissionNotes(for: .windowLayout) { center.status($0) }
        #expect(notes.map(\.kind) == [.accessibility])
        #expect(notes.first?.isBlocking == false)
        #expect(notes.first?.text.contains("apps you chose") == true)

        let (denied, _) = self.center(.protectionOverride, control: .denied)
        let blocking = ToolFeatureRow.permissionNotes(for: .windowLayout) { denied.status($0) }
        #expect(blocking.first?.isBlocking == true)
        #expect(blocking.first?.text == "Needs System & App Protection Override"
            || ControlPermissionEra.current != .protectionOverride)

        let (allowed, _) = self.center(.protectionOverride, control: .allowed)
        #expect(ToolFeatureRow.permissionNotes(for: .windowLayout) { allowed.status($0) }.isEmpty)
        #expect(notes.first?.isForAllApps == true && blocking.first?.isForAllApps == false)
    }

    /// The ones that refuse to run with chosen apps only say so, rather than
    /// claim to work there.
    @Test
    func chosenAppsIsNotEnoughForWhatFiltersEveryApp() async {
        let needing = Set(ToolFeatureID.allCases.filter(\.needsAllApps))
        #expect(needing == Set(InputTools.features).subtracting([.pointerAcceleration]).union([.cleaningMode, .musicBlocker]))
        for id in needing {
            #expect(id.permissions == [.accessibility], "\(id)")
            let note = ToolFeatureRow.permissionNotes(for: id) { _ in .limited }.first
            #expect(note?.isBlocking == true && note?.isForAllApps == true, "\(id)")
            #expect(note?.text == "Needs \(PermissionKind.accessibility.title) for all apps", "\(id)")
            #expect(ToolFeatureRow.permissionNotes(for: id) { _ in .denied }.first?.isForAllApps == false)
            #expect(ToolFeatureRow.permissionNotes(for: id) { _ in .allowed }.isEmpty)
        }

        // What the mouse and keyboard features really do with it.
        let name = scratchSuite("notchtune.tests.\(UUID().uuidString)")
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let rig = InputRig(defaults)
        rig.permission.value = .limited
        rig.hub.settings.assign(ToolShortcut(keyCode: 0, modifiers: .command), to: 3)
        for id in needing.intersection(InputTools.features) { rig.hub.start(id) }
        await rig.settle()
        #expect(rig.hub.activeTaps.isEmpty)
        for id in needing.intersection(InputTools.features) { rig.hub.stop(id) }
        await rig.settle()
    }

    /// Pictures in the switcher are a bonus: without Screen Recording it
    /// still runs, and says so only once it has what it needs.
    @Test
    func anOptionalPermissionNeverBlocks() {
        #expect(ToolFeatureID.appSwitcher.permissions == [.accessibility])
        let ready = ToolFeatureRow.permissionNotes(for: .appSwitcher) { $0 == .accessibility ? .allowed : .denied }
        #expect(ready.map(\.kind) == [.screenRecording] && ready.allSatisfy { !$0.isBlocking && !$0.isForAllApps })
        #expect(ready.first?.text.hasSuffix("adds window pictures") == true)
        let missing = ToolFeatureRow.permissionNotes(for: .appSwitcher) { _ in .denied }
        #expect(missing.map(\.kind) == [.accessibility], "one thing at a time")
        #expect(ToolFeatureRow.permissionNotes(for: .appSwitcher) { _ in .allowed }.isEmpty)
        withScratchDefaults { defaults in
            let store = ToolFeatureStore(defaults: defaults)
            store.setEnabled(.appSwitcher, true)
            #expect(store.users(of: .screenRecording) == [.appSwitcher], "Permissions still lists it")
        }
    }

    @Test
    func turningOnAFeatureThatWorksEverywhereChangesWhatIsAskedFor() {
        withScratchDefaults { defaults in
            let (center, asked) = center(.protectionOverride)
            let host = ToolHost(defaults: defaults, permissions: center) { _ in [FakeToolModule(.windowLayout)] }
            center.request(.accessibility)
            host.store.setEnabled(.windowLayout, true)
            center.request(.accessibility)
            #expect(asked.control == [false, true])
        }
    }

    @Test
    func aFeatureThisMacCantRunNeverStarts() {
        withScratchDefaults { defaults in
            let module = FakeToolModule(.volumeMixer)
            module.unavailableReason = "Needs macOS 14.4 or later"
            let host = ToolHost(defaults: defaults, permissions: nil) { _ in [module] }
            host.store.setEnabled(.volumeMixer, true)
            host.activate(model: AppModel())
            #expect(module.starts == 0)
            module.unavailableReason = nil
            host.store.setEnabled(.volumeMixer, false)
            host.store.setEnabled(.volumeMixer, true)
            #expect(module.starts == 1)
        }
    }

    /// The live checks never prompt, on any macOS, and agree with each other.
    @Test
    func readingAccessNeverAsks() {
        let access = ControlAccess.current()
        #expect(access == ControlAccess.current())
        if !AXIsProcessTrusted() { #expect(access == .none) }
        if ControlPermissionEra.current.grantsPerApp {
            #expect(ControlAccess.canControl(bundleIdentifiers: ["com.apple.finder"]) != nil)
        } else {
            #expect(access != .chosenApps)
        }
        #expect(ControlAccess.canControl(bundleIdentifiers: []) == nil)
    }

    /// Onboarding's permissions page as each macOS shows it, before and after
    /// the user asks to allow control.
    @Test
    func onboardingGuidesEachVersion() throws {
        for (name, era, status) in [
            ("macos26", ControlPermissionEra.accessibility, PermissionStatus.denied),
            ("macos27-0", .deviceControl, .denied),
            ("macos27-3", .protectionOverride, .denied),
            ("macos27-3-chosen", .protectionOverride, .limited),
            ("macos27-3-allowed", .protectionOverride, .allowed),
        ] {
            let (center, _) = center(era, control: status)
            func page() -> some View {
                OnboardingPermissionsStep(
                    permissions: center,
                    notificationAuthorization: .constant("Allow"),
                    requestNotifications: {}
                )
                .settingsTheme()
            }
            let before = try renderToolView(page(), name: "onboarding-permissions-\(name)", width: 680)
            guard status == .denied else { continue }
            center.request(.accessibility)
            let after = try renderToolView(page(), name: "onboarding-permissions-\(name)-steps", width: 680)
            #expect(after.height > before.height + 60, "\(name): the steps show")
            // With its footer the wizard is 600pt tall; the page scrolls
            // past that, so nothing is cut off, but it should stay close.
            #expect(after.height < 760, "\(name): \(after.height)")
        }
    }

    @Test
    func thePermissionsPageShowsTheStepsForEachVersion() throws {
        try withScratchDefaults { defaults in
            for (name, era) in [("macos26", ControlPermissionEra.accessibility), ("macos27-3", .protectionOverride)] {
                let (center, _) = center(era, control: era == .accessibility ? .denied : .limited, needsAllApps: true)
                let host = ToolHost(defaults: defaults, permissions: center) { _ in [FakeToolModule(.windowLayout)] }
                host.store.setEnabled(.windowLayout, true)
                center.request(.accessibility)
                let row = SettingsCard(title: "In Use") { PermissionRow(host: host, kind: .accessibility) }.settingsTheme()
                let size = try renderToolView(row, name: "permission-row-\(name)", width: 640)
                #expect(size.height > 200)
            }
        }
    }
}
