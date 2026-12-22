import AppKit
import Carbon.HIToolbox
import Testing
@testable import NotchTuneApp

@MainActor
struct FinderShortcutsTests {
    private final class State: @unchecked Sendable {
        var count = 10
        var types: [String] = []
        var focus = FinderFocus.files
        var actions: [FinderKeys.Action] = []
    }

    private func keys(_ state: State) -> FinderKeys {
        FinderKeys(
            changeCount: { state.count }, types: { state.types }, focus: { state.focus },
            perform: { state.actions.append($0) }
        )
    }

    private let cut = { keyEvent(kVK_ANSI_X, "x", .maskCommand) }
    private let paste = { keyEvent(kVK_ANSI_V, "v", .maskCommand) }
    private let rename = { keyEvent(kVK_F2, "\u{F705}", .maskSecondaryFn) }

    @Test
    func keysActOnFilesOnly() {
        let state = State()
        let keys = keys(state)
        #expect(keys.handle(.keyDown, cut()) == nil)
        #expect(keys.handle(.keyDown, rename()) == nil)
        #expect(state.actions == [.cut, .rename])
        // A name being edited, the search field, a dialog.
        state.focus = .elsewhere
        #expect(keys.handle(.keyDown, cut()) != nil)
        #expect(keys.handle(.keyDown, rename()) != nil)
        state.types = ["public.png"]
        #expect(keys.handle(.keyDown, paste()) != nil)
        #expect(state.actions.count == 2)
    }

    @Test
    func otherCombinationsPassThrough() {
        let state = State()
        let keys = keys(state)
        for event in [
            keyEvent(kVK_ANSI_X, "x"), keyEvent(kVK_ANSI_X, "x", [.maskCommand, .maskShift]),
            keyEvent(kVK_F2, "\u{F705}", .maskCommand), keyEvent(kVK_ANSI_C, "c", .maskCommand), paste(),
            keyEvent(kVK_ANSI_V, "v", [.maskCommand, .maskAlternate]),
        ] { #expect(keys.handle(.keyDown, event) != nil) }
        #expect(state.actions.isEmpty)
    }

    @Test
    func aPasteMovesOnlyWhatWasCut() {
        let state = State()
        let keys = keys(state)
        state.types = ["public.file-url"]
        #expect(keys.action(for: paste()) == nil)
        keys.cutBegan(from: 10)
        #expect(keys.action(for: paste()) == nil)
        // Finder has copied, though it isn't confirmed yet.
        state.count = 11
        #expect(keys.action(for: paste()) == .move)
        keys.cutFinished(at: 11)
        #expect(keys.action(for: paste()) == .move)
        // Something else was copied: an ordinary paste again.
        state.count = 12
        #expect(keys.action(for: paste()) == nil)
        keys.cutFinished(at: 12)
        keys.setOptions(.init(cutsAndPastes: false))
        #expect(keys.action(for: paste()) == nil && keys.action(for: cut()) == nil)
    }

    @Test
    func holdingAKeyActsOnce() {
        let state = State()
        let keys = keys(state)
        let event = cut()
        _ = keys.handle(.keyDown, event)
        event.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        #expect(keys.handle(.keyDown, event) == nil)
        #expect(state.actions == [.cut])
    }

    @Test
    func onlyAPictureItselfBecomesAFile() {
        let state = State()
        let keys = keys(state)
        for types in [["public.png"], ["public.tiff", "public.html"]] {
            state.types = types
            #expect(keys.action(for: paste()) == .pasteImage)
        }
        for types in [["public.file-url", "public.png"], ["public.utf8-plain-text"], [], ["public.png", PasteboardMark.concealed]] {
            state.types = types
            #expect(keys.action(for: paste()) == nil)
        }
        state.types = ["public.png"]
        keys.setOptions(.init(pastesImages: false))
        #expect(keys.action(for: paste()) == nil)
    }

    @Test
    func rolesWithACursorAreText() {
        for role in ["AXOutline", "AXTable", "AXList", "AXBrowser", "AXGroup", "AXScrollArea"] {
            #expect(FinderFocus.isFileView(role: role, hasTextCursor: false))
            #expect(!FinderFocus.isFileView(role: role, hasTextCursor: true))
        }
        for role in ["AXTextField", "AXTextArea", "AXComboBox", "AXSheet", "AXButton"] {
            #expect(!FinderFocus.isFileView(role: role, hasTextCursor: false))
        }
    }

    @Test
    func aTakenNameGetsANumberAndNothingIsReplaced() async throws {
        try await withShelfRig { rig in
            let png = testPNG()
            let first = try PastedImage.write(Data([1]), to: rig.folder, name: "Pasted")
            let second = try PastedImage.write(png, to: rig.folder, name: "Pasted")
            let third = try PastedImage.write(png, to: rig.folder, name: "Pasted")
            #expect([first, second, third].map(\.lastPathComponent) == ["Pasted.png", "Pasted 2.png", "Pasted 3.png"])
            #expect(try Data(contentsOf: first) == Data([1]))
            #expect(throws: (any Error).self) { try PastedImage.write(png, to: rig.folder.appendingPathComponent("no"), name: "x") }
            #expect(PastedImage.fileName(Date(timeIntervalSince1970: 0), timeZone: TimeZone(identifier: "UTC")!)
                == "Pasted Image 1970-01-01 at 00.00.00")
        }
    }

    private func module(_ rig: ShelfRig, folder: URL? = nil) -> FinderShortcutsModule {
        FinderShortcutsModule(context: rig.context, services: rig.services, focus: { _ in .files }, currentFolder: { folder })
    }

    @Test
    func cuttingAsksFinderToCopyAndRemembersIt() async throws {
        try await withShelfRig { rig in
            let module = module(rig)
            module.start()
            let file = try rig.file("a.txt")
            nonisolated(unsafe) let board = rig.pasteboard
            // Finder answering ⌘C.
            rig.keys.react { _ in
                board.clearContents()
                board.writeObjects([file as NSURL])
            }
            await module.cut()
            #expect(rig.keys.all == [.press(Int(ShelfKeyboard.keyCode(typing: "c", fallback: kVK_ANSI_C)), CGEventFlags.maskCommand.rawValue)])
            #expect(module.keys?.hasCut == true)
            #expect(module.closedActivity?.text == "1")
            // Finder isn't in front here, so ⌘V stays the other app's.
            #expect(module.keys?.action(for: paste()) == nil)
            module.stop()
            #expect(module.closedActivity == nil && module.keys == nil)
        }
    }

    @Test
    func aCutWaitsUntilFinderHasWrittenTheFiles() async throws {
        try await withShelfRig { rig in
            let module = module(rig)
            module.start()
            let file = try rig.file("a.txt")
            nonisolated(unsafe) let board = rig.pasteboard
            rig.keys.react { _ in
                board.clearContents()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { board.writeObjects([file as NSURL]) }
            }
            await module.cut()
            #expect(module.keys?.hasCut == true)
            #expect(module.closedActivity?.text == "1")
            module.stop()
        }
    }

    @Test
    func cuttingNothingChangesNothing() async {
        await withShelfRig { rig in
            let module = module(rig)
            module.start()
            await module.cut()
            #expect(module.keys?.hasCut == false)
            #expect(module.closedActivity == nil)
            module.stop()
        }
    }

    @Test
    func aCopiedPictureIsSavedInTheFolder() async throws {
        try await withShelfRig { rig in
            let folder = rig.folder.appendingPathComponent("Folder")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let module = module(rig, folder: folder)
            module.start()
            rig.pasteboard.clearContents()
            rig.pasteboard.setData(NSBitmapImageRep(data: testPNG())!.tiffRepresentation!, forType: .tiff)
            await module.pasteImage()
            let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            #expect(files.count == 1 && files[0].hasPrefix("Pasted Image"))
            module.stop()
        }
    }

    @Test
    func itListensOnlyWhileFinderIsInFront() async {
        await withShelfRig { rig in
            let module = module(rig)
            module.start()
            // The test's app in front is nobody.
            #expect(!module.isListening)
            module.stop()
            #expect(rig.taps.allSatisfy { !$0.isRunning })
        }
    }
}
