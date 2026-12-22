import AppKit
import SwiftUI
import Testing
@testable import NotchTuneApp

/// What the lock lets through, with no keyboard touched.
struct CleaningGateTests {
    private final class Rig: @unchecked Sendable {
        let uptime = EverydayBox<TimeInterval>(1000)
        let endings = EverydayBox<[CleaningGate.Ending]>([])
        let progress = EverydayBox<[Int]>([])
        let gate: CleaningGate

        init(timeout: TimeInterval = 60, held: CGEventFlags = []) {
            gate = CleaningGate(
                deadline: 1000 + timeout, heldModifiers: held.rawValue,
                clock: { [uptime] in uptime.value },
                onProgress: { [progress] in progress.value.append($0) },
                onEnd: { [endings] in endings.value.append($0) }
            )
        }

        func escape(repeating: Bool = false) -> Bool { gate.swallows(.keyDown(53, isRepeat: repeating)) }
        /// Whether typing reaches the Mac.
        var types: Bool { !gate.swallows(.keyDown(0, isRepeat: false)) }
    }

    @Test
    func everythingIsLocked() {
        let rig = Rig()
        for input in [
            .keyDown(0, isRepeat: false), .keyDown(0, isRepeat: true), .keyUp(0), .systemKey, .scrollOrGesture,
            .modifiers(CGEventFlags.maskShift.rawValue), .modifiers(0),
        ] as [CleaningInput] { #expect(rig.gate.swallows(input), "\(input)") }
        #expect(rig.endings.value.isEmpty)
    }

    @Test
    func fiveEscapesUnlock() {
        let rig = Rig()
        for _ in 0..<4 {
            #expect(rig.escape())
            #expect(rig.gate.swallows(.keyUp(53)))
            rig.uptime.value += 5
        }
        #expect(!rig.gate.isLetting)
        #expect(rig.escape(), "the last one doesn't reach the app behind")
        #expect(rig.endings.value == [.escape])
        #expect(rig.progress.value == [1, 2, 3, 4, 5])
        #expect(rig.types, "the keyboard works from that moment, whatever the app does")
    }

    @Test
    func aClothCannotUnlock() {
        let rig = Rig(timeout: 10_000)
        for _ in 0..<50 { _ = rig.escape(repeating: true) }
        for _ in 0..<3 {
            for _ in 0..<4 { _ = rig.escape() }
            #expect(!rig.types)
            for _ in 0..<4 { _ = rig.escape() }
            _ = rig.gate.swallows(.modifiers(CGEventFlags.maskShift.rawValue))
            for _ in 0..<4 { _ = rig.escape() }
            _ = rig.gate.swallows(.systemKey)
        }
        for _ in 0..<20 {
            _ = rig.escape()
            rig.uptime.value += 7
        }
        #expect(!rig.gate.isLetting && rig.endings.value.isEmpty)
    }

    @Test
    func theDeadlineNeedsNoOneElse() {
        let rig = Rig(timeout: 60)
        rig.uptime.value = 1059.9
        #expect(!rig.types)
        rig.uptime.value = 1060
        #expect(rig.types, "a key past the deadline goes straight through")
        #expect(rig.endings.value == [.timeout])
        rig.gate.expire()
        #expect(rig.endings.value.count == 1, "it ends once")
        let quiet = Rig()
        quiet.gate.expire()
        #expect(quiet.types && quiet.endings.value == [.timeout])
        let opened = Rig()
        opened.gate.open()
        #expect(opened.types && opened.endings.value.isEmpty)
    }

    /// Started with a shortcut, its keys are still down.
    @Test
    func keysHeldAtTheStartAreLetGo() {
        let rig = Rig(held: [.maskCommand, .maskAlternate])
        #expect(!rig.gate.swallows(.keyUp(40)), "pressed before the lock")
        #expect(rig.gate.swallows(.keyDown(40, isRepeat: false)))
        #expect(rig.gate.swallows(.keyUp(40)), "pressed during it")
        #expect(!rig.gate.swallows(.modifiers(CGEventFlags.maskCommand.rawValue)))
        #expect(rig.gate.swallows(.modifiers(CGEventFlags([.maskCommand, .maskShift]).rawValue)))
        #expect(!rig.gate.swallows(.modifiers(0)))
        #expect(rig.gate.swallows(.modifiers(CGEventFlags.maskCommand.rawValue)))
    }

    @Test
    func realEventsAreReadRight() throws {
        let down = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true))
        #expect(CleaningInput(.keyDown, down) == .keyDown(53, isRepeat: false))
        down.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        #expect(CleaningInput(.keyDown, down) == .keyDown(53, isRepeat: true))
        let up = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 7, keyDown: false))
        #expect(CleaningInput(.keyUp, up) == .keyUp(7))
        up.flags = [.maskShift, .maskNonCoalesced]
        #expect(CleaningInput(.flagsChanged, up) == .modifiers(CGEventFlags.maskShift.rawValue))
        let click = try #require(CGEvent(
            mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: .zero, mouseButton: .left
        ))
        #expect(CleaningInput(.leftMouseDown, click) == nil, "clicks are never looked at")
    }
}

@MainActor
struct CleaningModeTests {
    @MainActor
    final class Rig {
        let clock = EverydayTestClock()
        let uptime = EverydayBox<TimeInterval>(500)
        let abandoned = EverydayBox(0)
        var canLock = true
        var isSecure = false
        var changeApp: (@MainActor () -> Void)?
        var gate: CleaningGate?
        var lose: (@Sendable () -> Void)?
        var locksGestures: Bool?
        var isLocked = false, isShown = false
        var watchers = 0
        var leave: (@MainActor () -> Void)?
        /// Runs away from the main thread; here, when told.
        var offMain: [(delay: TimeInterval, action: @Sendable () -> Void)?] = []
        private(set) var controller: CleaningController!

        init(_ defaults: UserDefaults) { controller = CleaningController(defaults: defaults, system: system) }

        var system: CleaningSystem {
            CleaningSystem(
                now: { self.clock.now }, uptime: { [uptime] in uptime.value }, heldModifiers: { 0 },
                isSecureInputOn: { self.isSecure },
                lock: { gate, gestures, onLost in
                    guard self.canLock else { return nil }
                    self.gate = gate
                    self.lose = onLost
                    self.locksGestures = gestures
                    self.isLocked = true
                    return { self.isLocked = false }
                },
                afterOffMain: { delay, action in
                    let index = self.offMain.count
                    self.offMain.append((delay, action))
                    return { self.offMain[index] = nil }
                },
                schedule: { self.clock.schedule($0, $1) },
                showScreen: { _ in self.isShown = true },
                hideScreen: { self.isShown = false },
                observeLeaving: {
                    self.watchers += 1
                    self.leave = $0
                    return { self.watchers -= 1 }
                },
                observeFrontApp: {
                    self.watchers += 1
                    self.changeApp = $0
                    return { self.watchers -= 1 }
                },
                abandon: { [abandoned] in abandoned.value += 1 }
            )
        }

        var isFree: Bool {
            controller.phase == .off && !isLocked && !isShown && watchers == 0 && clock.pending == 0
                && !offMain.contains { $0 != nil } && (gate?.isLetting ?? true)
        }

        func fireOffMain(_ index: Int) { offMain[index]?.action() }
    }

    private func withRig(_ body: @MainActor (Rig, UserDefaults) async throws -> Void) async throws {
        let name = "notchtune.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: scratchSuite(name))!
        defer { defaults.removePersistentDomain(forName: scratchSuite(name)) }
        try await body(Rig(defaults), defaults)
    }

    @Test
    func nothingShowsIfTheKeyboardCannotBeLocked() async throws {
        try await withRig { rig, _ in
            rig.canLock = false
            #expect(!rig.controller.start())
            #expect(rig.isFree)
        }
    }

    @Test
    func holdingTheButtonUnlocks() async throws {
        try await withRig { rig, _ in
            #expect(rig.controller.start())
            #expect(rig.isLocked && rig.isShown)
            rig.controller.press()
            rig.clock.advance(1)
            rig.controller.release()
            rig.clock.advance(5)
            #expect(rig.controller.phase == .locked, "a short press isn't a hold")
            rig.controller.press()
            rig.controller.press()
            rig.clock.advance(CleaningController.holdDuration)
            #expect(rig.controller.phase == .leaving && !rig.isLocked, "the keyboard is back at once")
            #expect(rig.isShown, "but the screen waits for the button")
            rig.controller.release()
            #expect(rig.isFree)
        }
    }

    @Test
    func aReleaseThatNeverComesDoesNotMatter() async throws {
        try await withRig { rig, _ in
            rig.controller.start()
            rig.controller.press()
            rig.clock.advance(CleaningController.holdDuration + CleaningController.releaseLimit)
            #expect(rig.isFree)
        }
    }

    @Test
    func escapeUnlocks() async throws {
        try await withRig { rig, _ in
            rig.controller.start()
            let gate = try #require(rig.gate)
            // From the lock's own thread, as in real life.
            await Task.detached {
                for _ in 0..<5 { _ = gate.swallows(.keyDown(53, isRepeat: false)) }
            }.value
            await settleTasks { rig.controller.phase == .off }
            #expect(rig.isFree)
        }
    }

    @Test
    func escapesShowAsTheyCount() async throws {
        try await withRig { rig, _ in
            rig.controller.start()
            let gate = try #require(rig.gate)
            for _ in 0..<3 { _ = gate.swallows(.keyDown(53, isRepeat: false)) }
            await settleTasks { rig.controller.escapes == 3 }
            #expect(rig.controller.escapes == 3)
            _ = gate.swallows(.keyDown(1, isRepeat: false))
            await settleTasks { rig.controller.escapes == 0 }
            #expect(rig.controller.escapes == 0)
            rig.controller.end()
        }
    }

    @Test(arguments: CleaningOptions.timeouts)
    func itAlwaysEndsByItself(_ timeout: Int) async throws {
        try await withRig { rig, _ in
            rig.controller.options.timeout = timeout
            rig.controller.start()
            #expect(rig.offMain[0]?.delay == TimeInterval(timeout))
            #expect(rig.controller.endsAt == rig.clock.now + TimeInterval(timeout))
            rig.fireOffMain(0)
            #expect(rig.gate?.isLetting == true, "before the main thread hears of it")
            await settleTasks { rig.controller.phase == .off }
            #expect(rig.isFree)
        }
    }

    @Test
    func aStuckAppGivesTheScreenBack() async throws {
        try await withRig { rig, _ in
            rig.controller.start()
            let last = rig.offMain[1]
            #expect(last?.delay == TimeInterval(rig.controller.options.timeout) + CleaningController.hangLimit)
            last?.action()
            #expect(rig.abandoned.value == 1)
            rig.controller.end()
            #expect(rig.offMain[1] == nil, "ended in time, it never fires")
        }
    }

    @Test
    func leavingEndsIt() async throws {
        try await withRig { rig, _ in
            rig.controller.start()
            rig.leave?()
            #expect(rig.isFree)
        }
    }

    /// Keys typed with a password field open still reach it, and Escape
    /// wouldn't be counted.
    @Test
    func aPasswordFieldKeepsItFromStarting() async throws {
        try await withRig { rig, defaults in
            rig.isSecure = true
            #expect(!rig.controller.start())
            #expect(rig.isFree && rig.gate == nil)
            let module = CleaningModule(everydayContext(defaults), shortcuts: quietShortcuts(taken: EverydayBox(0))) { rig.system }
            module.toggle()
            #expect(rig.isFree && rig.gate == nil)
            rig.isSecure = false
            module.toggle()
            #expect(rig.isLocked)
            rig.isSecure = true
            module.toggle()
            #expect(!rig.isLocked, "ending it always works")
        }
    }

    @Test
    func anAppThatOpensAPasswordFieldEndsIt() async throws {
        try await withRig { rig, _ in
            rig.controller.start()
            rig.changeApp?()
            #expect(rig.controller.phase == .locked)
            rig.isSecure = true
            rig.changeApp?()
            #expect(rig.isFree)
        }
    }

    /// Permission withdrawn, or a tap macOS wouldn't keep on.
    @Test
    func aLockThatMacOSTakesAwayEndsIt() async throws {
        try await withRig { rig, _ in
            rig.controller.start()
            let lose = try #require(rig.lose)
            await Task.detached { lose() }.value
            await settleTasks { rig.controller.phase == .off }
            #expect(rig.isFree)
        }
    }

    @Test
    func turningOffAndQuittingEndIt() async throws {
        try await withRig { rig, defaults in
            let taken = EverydayBox(0)
            ToolShortcutCenter.save(
                ToolShortcut(keyCode: 40, modifiers: [.command, .option]), .cleaningMode, "toggle", in: defaults
            )
            let context = everydayContext(defaults)
            for quits in [false, true] {
                let module = CleaningModule(context, shortcuts: quietShortcuts(taken: taken)) { rig.system }
                module.start()
                #expect(taken.value == 1 && !rig.isLocked)
                #expect(module.tiles.map(\.isActive) == [false])
                module.tiles[0].action()
                #expect(rig.isLocked && module.tiles[0].isActive)
                if quits { module.prepareForQuit() } else { module.stop() }
                #expect(!rig.isLocked && !rig.isShown && taken.value == 0 && rig.watchers == 0)
                module.toggle()
                module.toggle()
                #expect(!rig.isLocked && !rig.isShown, "the tile also ends it")
            }
        }
    }

    /// Allowed for chosen apps only, it would claim a lock it doesn't have.
    @Test
    func anythingLessThanAllAppsDoesNotLock() async throws {
        try await withRig { rig, defaults in
            let context = everydayContext(defaults, permission: .whenUsed)
            let module = CleaningModule(context, shortcuts: quietShortcuts(taken: EverydayBox(0))) { rig.system }
            module.toggle()
            #expect(rig.isFree && rig.gate == nil)
        }
    }

    @Test
    func optionsReachTheLock() async throws {
        try await withRig { rig, defaults in
            defaults.set(7, forKey: "tools.cleaningMode.timeout")
            defaults.set("mirror", forKey: "tools.cleaningMode.screen")
            let options = CleaningOptions(defaults)
            #expect(options.timeout == 120 && options.screen == .black && options.locksGestures)
            rig.controller.options.locksGestures = false
            rig.controller.start()
            #expect(rig.locksGestures == false)
            rig.controller.end()
        }
    }

    /// The real window, never put on screen.
    @Test
    func theScreenTakesTheFirstClickAndNoFocus() async throws {
        try await withRig { rig, _ in
            let screen = CGRect(x: 100, y: 200, width: 1512, height: 982)
            #expect(CleaningOverlay.frame(.black, on: screen) == screen)
            let note = CleaningOverlay.frame(.note, on: screen)
            #expect(screen.contains(note) && note.midX == screen.midX)
            let panel = CleaningOverlay.makePanel(frame: screen, controller: rig.controller)
            defer { panel.close() }
            #expect(!panel.isVisible && !panel.canBecomeKey && !panel.ignoresMouseEvents)
            #expect(panel.frame == screen)
            #expect(panel.level.rawValue == Int(CGShieldingWindowLevel()))
            #expect(panel.contentView?.acceptsFirstMouse(for: nil) == true)
        }
    }

    @Test
    func rendersBothScreens() async throws {
        try await withRig { rig, defaults in
            rig.controller.start()
            try renderForReview(
                CleaningScreenView(controller: rig.controller).frame(height: 420), name: "clean-black", width: 700
            )
            let gate = try #require(rig.gate)
            for _ in 0..<2 { _ = gate.swallows(.keyDown(53, isRepeat: false)) }
            await settleTasks { rig.controller.escapes == 2 }
            rig.controller.options.screen = .note
            try renderForReview(CleaningScreenView(controller: rig.controller), name: "clean-note", width: 460)
            rig.controller.end()
            try renderForReview(
                CleaningSettings(options: rig.controller.options, defaults: defaults) {}, name: "clean-settings", width: 560
            )
        }
    }
}
