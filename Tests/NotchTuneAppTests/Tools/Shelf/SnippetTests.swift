import AppKit
import Carbon.HIToolbox
import Testing
@testable import NotchTuneApp

struct SnippetMatcherTests {
    private func type(_ text: String, _ snippets: [Snippet], _ matcher: inout SnippetMatcher) -> SnippetMatcher.Match? {
        var match: SnippetMatcher.Match?
        for character in text { match = matcher.type(String(character), in: snippets) }
        return match
    }

    @Test
    func aTriggerMatchesAsItsLastCharacterIsTyped() {
        var matcher = SnippetMatcher()
        let snippets = [Snippet(trigger: ";sig", text: "x")]
        #expect(type(";si", snippets, &matcher) == nil)
        let match = matcher.type("g", in: snippets)
        #expect(match?.typed == 3 && match?.isFollowedByKey == false)
        #expect(matcher.buffer.isEmpty)
        #expect(type("a;sig", snippets, &matcher) != nil)
    }

    @Test
    func theLongestTriggerWins() {
        var matcher = SnippetMatcher()
        // Both end at the same key.
        let snippets = [Snippet(trigger: "sig", text: "short"), Snippet(trigger: ";;sig", text: "long")]
        #expect(type(";;sig", snippets, &matcher)?.snippet.text == "long")
    }

    @Test
    func wordsMustStartAWord() {
        var matcher = SnippetMatcher()
        let snippets = [Snippet(trigger: "btw", text: "x")]
        #expect(type("subtw", snippets, &matcher) == nil)
        matcher.reset()
        #expect(type("(btw", snippets, &matcher) != nil)
        #expect(type(" btw", snippets, &matcher) != nil)
    }

    @Test
    func waitingTriggersNeedASpace() {
        var matcher = SnippetMatcher()
        let snippets = [Snippet(trigger: "omw", text: "x", waitsForSpace: true)]
        #expect(type("omw", snippets, &matcher) == nil)
        let match = matcher.type(" ", in: snippets)
        #expect(match?.typed == 3 && match?.isFollowedByKey == true)
        #expect(type("omwa\t", snippets, &matcher) == nil)
        #expect(type("omw\r", snippets, &matcher) != nil)
    }

    @Test
    func caseCountsOnlyWhenAsked() {
        var matcher = SnippetMatcher()
        #expect(type(";SIG", [Snippet(trigger: ";sig", text: "x")], &matcher) != nil)
        #expect(type(";SIG", [Snippet(trigger: ";sig", text: "x", matchesCase: true)], &matcher) == nil)
    }

    @Test
    func correctionsAreFollowedAndTheMemoryIsShort() {
        var matcher = SnippetMatcher()
        let snippets = [Snippet(trigger: ";sig", text: "x")]
        _ = type(";six", snippets, &matcher)
        matcher.deleteBackward()
        #expect(matcher.type("g", in: snippets) != nil)
        _ = type(String(repeating: "a", count: 500), snippets, &matcher)
        #expect(matcher.buffer.count == SnippetMatcher.bufferLength)
        // An arrow key arrives as a private-use character.
        #expect(matcher.type("\u{F702}", in: snippets) == nil)
        #expect(matcher.buffer.isEmpty)
        #expect(type(";sig", [Snippet(trigger: ";sig", text: "x", isOn: false)], &matcher) == nil)
    }
}

struct SnippetTemplateTests {
    private var values: SnippetTemplate.Values {
        .init(
            now: Date(timeIntervalSince1970: 1_767_225_600), clipboard: "{{date}} copied",
            locale: Locale(identifier: "en_US_POSIX"), timeZone: TimeZone(identifier: "UTC")!
        )
    }

    @Test(arguments: [
        ("{{date:yyyy-MM-dd}}", "2026-01-01"), ("{{date+7d:yyyy-MM-dd}}", "2026-01-08"), ("{{date-1m:MMM}}", "Dec"),
        ("{{time:HH:mm}}", "00:00"), ("{{time+90h:EEE HH}}", "Sun 18"), ("{{date-tz(Asia/Tokyo):yyyy-MM-dd HH}}", "2026-01-01 09"),
        ("{{date-tz(Nowhere/None)}}", "{{date-tz(Nowhere/None)}}"), ("{{nonsense}} {{date", "{{nonsense}} {{date"),
        ("{ {{ }} }", "{ {{ }} }"), ("no variables", "no variables"),
        // What's pasted in is never filled in again.
        ("<{{clipboard}}>", "<{{date}} copied>"),
    ])
    func variablesAreFilledInOnce(template: String, expected: String) {
        #expect(SnippetTemplate.fill(template, values).text == expected)
    }

    @Test
    func theCursorIsCountedFromTheEnd() {
        #expect(SnippetTemplate.fill("<b>{{cursor}}</b>", values) == .init(text: "<b></b>", charactersAfterCursor: 4))
        #expect(SnippetTemplate.fill("a{{cursor}}👩‍👩‍👧b{{cursor}}", values) == .init(text: "a👩‍👩‍👧b", charactersAfterCursor: 2))
        #expect(SnippetTemplate.fill("end{{cursor}}", values).charactersAfterCursor == 0)
        #expect(SnippetTemplate.fill("{{uuid}}", values).text.count == 36)
    }
}

struct SnippetLibraryTests {
    @Test
    func anExportComesBackTheSame() throws {
        var library = SnippetLibrary(snippets: [
            Snippet(name: "Signature", trigger: ";sig", text: "Me\n{{date}}", folder: "Mail", waitsForSpace: true),
            Snippet(trigger: "", text: "loose", isOn: false),
        ])
        var other = SnippetLibrary()
        let data = try library.exported()
        #expect(try other.importing(data) == .init(added: 2))
        #expect(other == library)
        #expect(try library.importing(data) == .init(skipped: 2))
        other.snippets[0].text = "Changed"
        #expect(try library.importing(other.exported()) == .init(updated: 1, skipped: 1))
        #expect(library.snippets[0].text == "Changed")
    }

    @Test
    func anotherAppsListIsUnderstoodAndClashesAreSwitchedOff() throws {
        var library = SnippetLibrary(snippets: [Snippet(trigger: ";sig", text: "mine")])
        let raycast = Data(#"[{"name":"Sig","text":"theirs","keyword":";SIG"},{"name":"No keyword","text":"x"}]"#.utf8)
        #expect(try library.importing(raycast) == .init(added: 2, switchedOff: 1))
        #expect(library.snippets.map(\.isOn) == [true, false, true])
        #expect(throws: (any Error).self) { try library.importing(Data("nope".utf8)) }
        #expect(throws: (any Error).self) { try library.importing(Data(#"[{"name":"no text"}]"#.utf8)) }
        #expect(library.snippets.count == 3)
    }

    @Test
    func triggersAreOneShortWord() {
        #expect(Snippet.cleanTrigger(" ;a ") == ";a")
        #expect(Snippet.cleanTrigger("") == "")
        #expect(Snippet.cleanTrigger("two words") == nil)
        #expect(Snippet.cleanTrigger(String(repeating: "a", count: 41)) == nil)
    }

    @Test
    func searchLooksAtEverything() {
        let library = SnippetLibrary(snippets: [
            Snippet(name: "Address", trigger: ";addr", text: "1 King St", folder: "Home"), Snippet(trigger: ";x", text: "Other"),
        ])
        #expect(library.search("king home").count == 1)
        #expect(library.search(";addr").count == 1)
        #expect(library.search("").count == 2)
        #expect(library.folders.map(\.name) == ["", "Home"])
    }
}

@MainActor
struct SnippetTypingTests {
    private let names = Array("abcdefghijklmnopqrstuvwxyz;")

    private func type(_ text: String, into tap: ShelfRig.Tap) -> [Bool] {
        text.map { tap.handler(.keyDown, keyEvent(0, String($0))) != nil }
    }

    private func module(_ rig: ShelfRig, replayed: @escaping @MainActor ([CGEvent]) -> Void = { _ in }) async -> SnippetsModule {
        let module = SnippetsModule(
            context: rig.context, services: rig.services,
            inserter: SnippetInserter(services: rig.services, hasSelection: { false }),
            isSecureInput: { false }, replay: replayed
        )
        module.start()
        await module.waitUntilLoaded()
        return module
    }

    private func presses(_ rig: ShelfRig, _ key: Int) -> Int {
        rig.keys.all.count { if case .press(key, _) = $0 { true } else { false } }
    }

    @Test
    func aTypedTriggerBecomesItsText() async {
        await withShelfRig { rig in
            let module = await module(rig)
            #expect(rig.taps.allSatisfy { !$0.isRunning })
            module.save(Snippet(trigger: ";hi", text: "Hello <{{cursor}}>"))
            guard let tap = rig.taps.last else { return #expect(Bool(false)) }
            #expect(module.isListening && tap.isRunning)
            // The last key is held back.
            #expect(type(";hi", into: tap) == [true, true, false])
            #expect(await rig.wait { rig.keys.all.contains(.type("Hello <>")) && presses(rig, kVK_LeftArrow) == 1 })
            #expect(presses(rig, kVK_Delete) == 2)
            module.stop()
            #expect(!tap.isRunning)
        }
    }

    @Test
    func longTextIsPastedAndTheClipboardComesBack() async {
        await withShelfRig { rig in
            rig.copy("mine")
            nonisolated(unsafe) let board = rig.pasteboard
            nonisolated(unsafe) var pasted: String?
            rig.keys.react { if case .press(_, CGEventFlags.maskCommand.rawValue) = $0 { pasted = board.string(forType: .string) } }
            let module = await module(rig)
            module.save(Snippet(trigger: ";two", text: "one\n{{clipboard}}", waitsForSpace: true))
            guard let tap = rig.taps.last else { return #expect(Bool(false)) }
            #expect(type(";two", into: tap) == [true, true, true, true])
            #expect(tap.handler(.keyDown, keyEvent(kVK_Space, " ")) == nil)
            // The space that set it off is typed after the text.
            #expect(await rig.wait { presses(rig, kVK_Space) == 1 })
            #expect(pasted == "one\nmine")
            #expect(presses(rig, kVK_Delete) == 4)
            #expect(await rig.wait { rig.pasteboard.string(forType: .string) == "mine" })
            module.stop()
        }
    }

    /// Something new was copied as it was about to paste.
    @Test
    func aTriggerStaysWhenItsTextCantBePasted() async {
        await withShelfRig { rig in
            rig.copy("mine")
            rig.whileWaiting = { rig.pasteboard.clearContents() }
            let inserter = SnippetInserter(services: rig.services, hasSelection: { false })
            let snippet = Snippet(trigger: ";two", text: "one\ntwo")
            let target = await rig.services.target()
            // The space that set it off was held back.
            #expect(await inserter.insert(snippet, replacing: 4, thenPressing: CGKeyCode(kVK_Space), into: target))
            #expect(rig.keys.all == [.press(kVK_Space, 0)])
            // Or the trigger's own last key.
            rig.keys.clear()
            rig.whileWaiting = { rig.pasteboard.clearContents() }
            #expect(await inserter.insert(snippet, replacing: 3, into: target))
            #expect(rig.keys.all == [.type("o")])
            // Chosen from the list, there's nothing to put back.
            rig.keys.clear()
            rig.whileWaiting = { rig.pasteboard.clearContents() }
            await inserter.insert(snippet, into: target)
            #expect(rig.keys.all.isEmpty)
        }
    }

    /// Clicked into another app, or a password field, while the text was
    /// getting ready.
    @Test(arguments: [false, true])
    func aSnippetNeverFollowsTheUserSomewhereElse(isPassword: Bool) async {
        await withShelfRig { rig in
            rig.copy("mine")
            rig.front = .init(1)
            var replayed: [Int64]?
            var isHeld = false
            let module = await module(rig) { replayed = $0.map { $0.getIntegerValueField(.keyboardEventKeycode) } }
            module.save(Snippet(trigger: ";two", text: "one\ntwo"))
            guard let tap = rig.taps.last else { return #expect(Bool(false)) }
            rig.whileWaiting = {
                _ = tap.handler(.keyDown, keyEvent(kVK_ANSI_B, "b"))
                _ = tap.handler(.leftMouseDown, keyEvent(0))
                if isPassword { rig.isSecure.value = true } else { rig.front = .init(2) }
                // On a very busy Mac keys are no longer held by now.
                isHeld = tap.handler(.keyDown, keyEvent(kVK_ANSI_C, "c")) == nil
            }
            #expect(type(";two", into: tap) == [true, true, true, false])
            #expect(await rig.wait { replayed != nil })
            // The trigger is still there, and only what was typed since the click goes on.
            #expect(rig.keys.all.isEmpty)
            #expect(replayed == (isHeld ? [Int64(kVK_ANSI_C)] : []))
            #expect(rig.pasteboard.string(forType: .string) == "mine")
            module.stop()
        }
    }

    @Test
    func aShortSnippetNeverFollowsTheUserEither() async {
        await withShelfRig { rig in
            rig.front = .init(1)
            let inserter = SnippetInserter(services: rig.services, hasSelection: {
                DispatchQueue.main.sync { MainActor.assumeIsolated { rig.front = .init(2) } }
                return false
            })
            let target = await rig.services.target()
            #expect(await !inserter.insert(Snippet(trigger: ";a", text: "secret"), replacing: 1, into: target))
            #expect(rig.keys.all.isEmpty)
        }
    }

    @Test
    func keysTypedMeanwhileAreHeldAndHandedBack() async {
        await withShelfRig { rig in
            var replayed: [Int64] = []
            let module = await module(rig) { replayed += $0.map { $0.getIntegerValueField(.keyboardEventKeycode) } }
            module.save(Snippet(trigger: ";a", text: "text"))
            guard let tap = rig.taps.last else { return #expect(Bool(false)) }
            _ = type(";a", into: tap)
            #expect(tap.handler(.keyDown, keyEvent(kVK_ANSI_B, "b")) == nil)
            #expect(tap.handler(.keyDown, keyEvent(kVK_ANSI_C, "c")) == nil)
            #expect(await rig.wait { replayed.count == 2 })
            #expect(replayed == [Int64(kVK_ANSI_B), Int64(kVK_ANSI_C)])
            #expect(tap.handler(.keyDown, keyEvent(kVK_ANSI_D, "d")) != nil)
            module.stop()
        }
    }

    @Test
    func movingTheCursorForgetsWhatWasTyped() {
        let typer = SnippetTyper(isSecureInput: { false }) { _, _ in }
        typer.setSnippets([Snippet(trigger: ";a", text: "x")])
        func types(_ events: [CGEvent]) -> Bool { events.map { typer.handle(.keyDown, $0) != nil }.last! }
        for key in [
            keyEvent(kVK_LeftArrow, "\u{F702}"), keyEvent(kVK_ANSI_Z, "z", .maskCommand), keyEvent(kVK_Escape, "\u{1B}"),
            keyEvent(kVK_Delete, "\u{7F}", .maskAlternate), keyEvent(kVK_Delete, "\u{7F}"),
        ] {
            #expect(types([keyEvent(0, ";"), key, keyEvent(0, "a")]))
        }
        _ = typer.handle(.keyDown, keyEvent(0, ";"))
        _ = typer.handle(.leftMouseDown, keyEvent(0))
        #expect(types([keyEvent(0, "a")]))
        #expect(!types([keyEvent(0, ";"), keyEvent(0, "a")]))
    }

    @Test
    func passwordFieldsAndExcludedAppsAreLeftAlone() {
        let isSecure = ShelfRig.Allowance()
        let typer = SnippetTyper(isSecureInput: { isSecure.value }) { _, _ in }
        typer.setSnippets([Snippet(trigger: ";a", text: "x")])
        func triggers() -> Bool {
            _ = typer.handle(.keyDown, keyEvent(0, ";"))
            let isHeld = typer.handle(.keyDown, keyEvent(0, "a")) == nil
            _ = typer.finished()
            return isHeld
        }
        #expect(!triggers())
        isSecure.value = false
        #expect(triggers())
        typer.setSuspended(true, for: "app")
        #expect(!triggers())
        typer.setSuspended(true, for: "window")
        typer.setSuspended(false, for: "app")
        #expect(!triggers())
        typer.setSuspended(false, for: "window")
        #expect(triggers())
    }

    @Test
    func withoutPermissionItWaitsAndTriesAgain() async {
        await withShelfRig { rig in
            rig.isAllowed = false
            let module = await module(rig)
            module.save(Snippet(trigger: ";a", text: "x"))
            #expect(!module.isListening)
            rig.isAllowed = true
            module.save(Snippet(trigger: ";b", text: "y"))
            #expect(module.isListening)
            module.library.snippets.forEach(module.delete)
            #expect(!module.isListening)
            module.stop()
        }
    }

    @Test
    func aSnippetMadeWhileTheyLoadLosesNothing() async {
        await withShelfRig { rig in
            let first = await module(rig)
            first.save(Snippet(trigger: ";a", text: "x"))
            first.stop()
            first.start()
            first.save(Snippet(trigger: ";b", text: "y"))
            await first.waitUntilLoaded()
            #expect(first.library.snippets.map(\.trigger) == [";a", ";b"])
            first.stop()
            let second = await module(rig)
            #expect(second.library.snippets.map(\.trigger) == [";a", ";b"])
            second.stop()
        }
    }

    @Test
    func snippetsAreSavedPrivately() async throws {
        try await withShelfRig { rig in
            let first = await module(rig)
            first.save(Snippet(trigger: ";a", text: "x"))
            first.stop()
            let file = rig.folder.appendingPathComponent("Store/Snippets/snippets.json")
            let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
            #expect(mode?.intValue == 0o600)
            let second = await module(rig)
            #expect(second.library.snippets.map(\.trigger) == [";a"])
            #expect(second.importSnippets(Data("[]".utf8)) == "There were no snippets in that file.")
            #expect(second.importSnippets(Data("?".utf8)) == "That file isn’t a list of snippets.")
            await second.copy(Snippet(text: "{{date:yyyy}}!"))
            #expect(rig.pasteboard.string(forType: .string)?.hasSuffix("!") == true)
            second.stop()
        }
    }
}

@MainActor
struct ShelfKeyTapTests {
    @Test
    func aTapThatMacOSTakesAwayIsMadeAgain() async {
        await withShelfRig { rig in
            let tap = ShelfKeyTap(rig.services.makeTap, events: [.keyDown], workspace: NotificationCenter()) { _, event in event }
            tap.start()
            #expect(tap.isRunning && rig.taps.count == 1)
            rig.isAllowed = false
            rig.taps[0].isRunning = false
            #expect(!tap.isRunning)
            tap.retry()
            #expect(!tap.isRunning)
            rig.isAllowed = true
            tap.retry()
            #expect(tap.isRunning && rig.taps.last?.isRunning == true)
            tap.stop()
            #expect(rig.taps.allSatisfy { !$0.isRunning })
        }
    }

    @Test
    func anotherUsersSessionIsLeftAlone() async {
        await withShelfRig { rig in
            let workspace = NotificationCenter()
            let tap = ShelfKeyTap(rig.services.makeTap, events: [.keyDown], workspace: workspace) { _, event in event }
            tap.start()
            workspace.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
            #expect(rig.taps.allSatisfy { !$0.isRunning })
            workspace.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
            #expect(await rig.wait { tap.isRunning })
            tap.stop()
        }
    }
}
