import AppKit
import SwiftUI
import Testing
@testable import NotchTuneApp

/// Settings › Permissions, drawn offscreen with made-up answers.
@MainActor
struct PermissionsSettingsPaneTests {
    /// Runs `body` with the pane in a window far off every screen, and the
    /// number of times macOS was asked for Accessibility's state so far.
    private func withPane(
        anchor: String? = nil, isOnScreen: Bool = true, _ body: @MainActor (NSView, @MainActor () -> Int) async throws -> Void
    ) async throws {
        let name = scratchSuite("notchtune.tests.\(UUID().uuidString)")
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let reads = LockedBox(0)
        let model = AppModel()
        model.tools = ToolHost(defaults: defaults, permissions: PermissionCenter(probe: PermissionProbe(
            status: { kind in
                if kind == .accessibility { reads.withLock { $0 += 1 } }
                return .denied
            },
            notifications: { .allowed }
        ))) { _ in [] }
        model.tools.permissions.refresh()
        reads.withLock { $0 = 0 }

        let hosting = NSHostingView(rootView: PermissionsSettingsPane(model: model)
            .environment(\.settingsScrollAnchor, anchor)
            .environment(\.settingsWindowIsOnScreen, isOnScreen))
        let window = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: 700, height: 700),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.orderFrontRegardless()
        defer { window.close() }
        await settle(seconds: 0.3)
        try await body(hosting) { reads.withLock { $0 } }
    }

    private func contentHeight(anchor: String?) async throws -> CGFloat {
        func scrollView(in view: NSView) -> NSScrollView? {
            (view as? NSScrollView) ?? view.subviews.lazy.compactMap(scrollView).first
        }
        var height: CGFloat = 0
        try await withPane(anchor: anchor) { view, _ in
            height = try #require(scrollView(in: view)?.documentView).frame.height
        }
        return height
    }

    /// A feature that needs one sends the user here for the steps.
    @Test
    func aLinkToAPermissionShowsItsSteps() async throws {
        #expect(SettingsTab.route("permissions#screenRecording")?.anchor == "screenRecording")
        let plain = try await contentHeight(anchor: nil)
        #expect(try await contentHeight(anchor: PermissionKind.screenRecording.rawValue) > plain + 60)
        // Asked for by macOS itself: no steps to show.
        #expect(try await contentHeight(anchor: PermissionKind.camera.rawValue) == plain)
    }

    @Test
    func permissionsAreReadOnlyWhileThePageCanBeSeen() async throws {
        try await withPane(isOnScreen: false) { _, reads in
            #expect(reads() == 0)
        }
        try await withPane { _, reads in
            #expect(reads() > 0)
        }
    }

    /// System Settings' answer can reach this process a moment late.
    @Test
    func comingBackReadsPermissionsNowAndAMomentLater() async {
        let answer = LockedBox(PermissionStatus.denied)
        let center = PermissionCenter(probe: PermissionProbe(
            status: { _ in answer.withLock { $0 } }, notifications: { .allowed }
        ))
        let later = center.refreshAfterReturning()
        #expect(center.status(.accessibility) == .denied)
        answer.withLock { $0 = .allowed }
        await later.value
        #expect(center.status(.accessibility) == .allowed)
    }
}
