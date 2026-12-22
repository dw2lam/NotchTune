import AppKit
import Testing
@testable import NotchTuneApp

struct QuitGuardMachineTests {
    private let q: Int64 = 12
    private func down(_ key: QuitGuardKey? = .quit, _ flags: CGEventFlags = .maskCommand, isRepeat: Bool = false) -> QuitGuardMachine.Input {
        .down(key: key, keyCode: key == .close ? 13 : 12, flags: flags, isRepeat: isRepeat)
    }

    @Test
    func aFullHoldSendsAndAShortOneDoesNot() {
        var machine = QuitGuardMachine()
        let rule = QuitGuardRule(isOn: true)
        func handle(_ input: QuitGuardMachine.Input) -> (swallow: Bool, effect: QuitGuardMachine.Effect) { machine.handle(input, at: 0) { _ in rule } }

        #expect(handle(down()) == (true, .ask(.quit, rule, ticket: 1)))
        #expect(handle(down(isRepeat: true)) == (true, .none))
        #expect(handle(.up(keyCode: q)) == (true, .hide))
        // The first hold's timer must not finish a second one.
        #expect(handle(down()) == (true, .ask(.quit, rule, ticket: 2)))
        #expect(handle(.holdElapsed(ticket: 1)) == (false, .none))
        #expect(handle(.holdElapsed(ticket: 2)) == (false, .send(.quit)))
        // Still held: the repeats must not quit the next app.
        #expect(handle(down(isRepeat: true)) == (true, .none))
        #expect(handle(.up(keyCode: q)) == (true, .none))
        #expect(handle(.up(keyCode: q)) == (false, .none))
    }

    @Test
    func lettingGoOfCommandOrPressingEscapeCancelsAHold() {
        var machine = QuitGuardMachine()
        let rule = QuitGuardRule(isOn: true)
        func handle(_ input: QuitGuardMachine.Input) -> (swallow: Bool, effect: QuitGuardMachine.Effect) { machine.handle(input, at: 0) { _ in rule } }
        _ = handle(down())
        #expect(handle(.flags([])) == (false, .hide))
        #expect(handle(.holdElapsed(ticket: 1)) == (false, .none))
        _ = handle(.up(keyCode: q))
        _ = handle(down())
        #expect(handle(.down(key: nil, keyCode: 53, flags: .maskCommand, isRepeat: false)) == (true, .hide))
        #expect(handle(.down(key: nil, keyCode: 53, flags: [], isRepeat: false)) == (false, .none))
    }

    @Test
    func aSecondPressCountsOnlyInTime() {
        var machine = QuitGuardMachine()
        let rule = QuitGuardRule(isOn: true, method: .doublePress, pressTime: 500)
        func press(_ time: TimeInterval) -> QuitGuardMachine.Effect {
            defer { _ = machine.handle(.up(keyCode: q), at: time) { _ in rule } }
            return machine.handle(down(), at: time) { _ in rule }.effect
        }
        #expect(press(1) == .ask(.quit, rule, ticket: 1))
        #expect(press(1.4) == .send(.quit))
        #expect(press(2) == .ask(.quit, rule, ticket: 2))
        #expect(press(3) == .ask(.quit, rule, ticket: 3))
        // Long after, Esc is an ordinary key again.
        #expect(machine.handle(.down(key: nil, keyCode: 53, flags: [], isRepeat: false), at: 9) { _ in rule } == (false, .none))
    }

    @Test
    func theExtraModifierSendsAndOtherCombinationsPass() {
        var machine = QuitGuardMachine()
        let rule = QuitGuardRule(isOn: true, method: .extraModifier, modifier: .shift)
        func handle(_ input: QuitGuardMachine.Input) -> (swallow: Bool, effect: QuitGuardMachine.Effect) { machine.handle(input, at: 0) { $0 == .quit ? rule : nil } }
        #expect(handle(down()).effect == .ask(.quit, rule, ticket: 1))
        #expect(handle(down(.quit, [.maskCommand, .maskShift])) == (true, .send(.quit)))
        #expect(handle(down(.quit, [.maskCommand, .maskAlternate])) == (false, .none))
        #expect(handle(down(.quit, [.maskCommand, .maskControl])) == (false, .none))
        #expect(handle(down(.close)) == (false, .none))
        #expect(handle(.down(key: nil, keyCode: 12, flags: [], isRepeat: false)) == (false, .none))
    }

    @Test
    func keysGoByWhatTheyType() {
        #expect(QuitGuardKey(keyCode: 12, characters: "q") == .quit)
        #expect(QuitGuardKey(keyCode: 7, characters: "Q") == .quit)
        // AZERTY types "a" on the Q key.
        #expect(QuitGuardKey(keyCode: 12, characters: "a") == nil)
        #expect(QuitGuardKey(keyCode: 13, characters: "ц") == .close)
        #expect(QuitGuardKey(keyCode: 12, characters: "") == .quit)
        #expect(QuitGuardKey(keyCode: 14, characters: "é") == nil)
    }
}

@MainActor
struct QuitProtectionModuleTests {
    private final class FakePrompt: QuitPromptPresenting {
        var shown: [QuitPrompt] = []
        var isShowing = false
        func show(_ prompt: QuitPrompt) { shown.append(prompt); isShowing = true }
        func hide() { isShowing = false }
    }

    @Test
    func holdingLetsTheKeyThroughToTheSameApp() async {
        await withFakeDesktop { desktop, context in
            desktop.addApp(20, "Safari")
            let prompt = FakePrompt()
            let module = QuitProtectionModule(context: context, hub: desktop.hub(), presenter: prompt)
            #expect(desktop.taps.isEmpty)
            module.start()
            module.options.value.quit.holdTime = 250
            #expect(desktop.send(.keyDown, flags: .maskCommand, key: 12))
            await eventually { prompt.isShowing }
            #expect(prompt.shown.first?.title == "Hold ⌘Q to quit Safari")
            await eventually { desktop.posted.count == 2 }
            #expect(desktop.posted.map(\.type) == [.keyDown, .keyUp])
            #expect(desktop.posted.allSatisfy { $0.flags.contains(.maskCommand) })
            #expect(!prompt.isShowing)
            #expect(desktop.send(.keyUp, key: 12))
            // ⌘W isn't protected until asked.
            #expect(!desktop.send(.keyDown, flags: .maskCommand, key: 13))
            module.stop()
            #expect(desktop.runningTaps.isEmpty)
            #expect(!desktop.send(.keyDown, flags: .maskCommand, key: 12))
        }
    }

    /// Letting go would go unseen, so the hold must not run out by itself.
    @Test
    func aHoldEndsWithTheTap() async {
        await withFakeDesktop { desktop, context in
            desktop.addApp(20, "Safari")
            let prompt = FakePrompt()
            let module = QuitProtectionModule(context: context, hub: desktop.hub(), presenter: prompt)
            module.start()
            module.options.value.quit.holdTime = 250
            #expect(desktop.send(.keyDown, flags: .maskCommand, key: 12))
            await eventually { prompt.isShowing }
            desktop.taps.last?.lose()
            await eventually { !prompt.isShowing }
            try? await Task.sleep(for: .milliseconds(400))
            #expect(desktop.posted.isEmpty)
            module.stop()
        }
    }

    @Test
    func theScopeDecidesWhichApps() {
        var options = QuitProtectionOptions()
        #expect(options.protects("a") && options.protects(nil))
        options.apps = ["a"]
        options.scope = .only
        #expect(options.protects("a") && !options.protects("b") && !options.protects(nil))
        options.scope = .except
        #expect(!options.protects("a") && options.protects("b") && options.protects(nil))
    }

    @Test
    func neverGuardsNotchTuneItselfAndStopsWithNothingToGuard() async {
        await withFakeDesktop { desktop, context in
            desktop.addApp(FakeDesktop.ownPID, "NotchTune")
            let module = QuitProtectionModule(context: context, hub: desktop.hub(), presenter: FakePrompt())
            module.start()
            #expect(!desktop.send(.keyDown, flags: .maskCommand, key: 12))
            module.options.value.quit.isOn = false
            #expect(desktop.runningTaps.isEmpty)
            module.stop()
        }
    }

    @Test
    func badSavedOptionsFallBack() async {
        await withFakeDesktop { _, context in
            let store = OptionStore(.quitProtection, in: context.defaults)
            store.set("quit.method", "telepathy")
            store.set("quit.holdTime", 99999)
            store.set("quit.on", "maybe")
            store.set("scope", 3)
            store.set("apps", ["", " a ", "a", "b"])
            var expected = QuitProtectionOptions()
            expected.quit.holdTime = 2000
            expected.apps = ["a", "b"]
            #expect(QuitProtectionOptions(from: store) == expected)

            var changed = expected
            changed.close = QuitGuardRule(isOn: true, method: .extraModifier, modifier: .option)
            changed.scope = .except
            changed.showsPrompt = false
            changed.save(to: store)
            #expect(QuitProtectionOptions(from: store) == changed)
        }
    }
}
