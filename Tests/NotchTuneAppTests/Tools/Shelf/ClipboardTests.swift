import AppKit
import Testing
@testable import NotchTuneApp

struct ClipboardListTests {
    private func text(_ text: String, _ age: TimeInterval = 0, bytes: Int? = nil) -> ClipboardEntry {
        ClipboardEntry(kind: .text, text: text, byteCount: bytes ?? text.utf8.count, copiedAt: Date(timeIntervalSince1970: 1_000_000 - age))
    }

    private let now = Date(timeIntervalSince1970: 1_000_000)

    @Test
    func copyingAgainMovesItUpAndKeepsItsPin() {
        var list = ClipboardList()
        let first = list.add(text("a", 10))
        list.setPinned(first.id, now)
        list.add(text("b", 5))
        let again = list.add(text("a"))
        #expect(again.id == first.id)
        #expect(again.isPinned)
        #expect(list.entries.map(\.text) == ["a", "b"])
    }

    @Test
    func limitsLetGoOfTheOldestButNeverAPin() {
        var list = ClipboardList()
        let pinned = list.add(text("pinned", 90 * 86400))
        list.setPinned(pinned.id, now)
        list.add(text("old", 40 * 86400))
        for index in 0..<5 { list.add(text("\(index)", TimeInterval(100 - index))) }
        list.trim(to: .init(count: 3, days: 30), now: now)
        #expect(list.entries.map(\.text) == ["4", "3", "2", "pinned"])
        list.clear()
        #expect(list.entries.map(\.text) == ["pinned"])
    }

    @Test
    func sizeLimitsCountTextAndPicturesApart() {
        var list = ClipboardList()
        list.add(text("first", 3, bytes: 60))
        list.add(text("second", 2, bytes: 60))
        list.add(ClipboardEntry(kind: .image, picture: .init(hash: "h", width: 1, height: 1), byteCount: 500, copiedAt: now))
        list.trim(to: .init(count: 10, days: 0, bytes: 1000, textBytes: 100), now: now)
        #expect(list.entries.map(\.kind) == [.image, .text])
        #expect(list.entries.last?.text == "second")
    }

    @Test
    func searchFindsEveryWordAnywhere() async {
        var list = ClipboardList()
        list.add(text("Crème brûlée recipe"))
        list.add(ClipboardEntry(kind: .files, paths: ["/tmp/Budget 2026.xlsx"], byteCount: 1, copiedAt: now, source: "com.apple.finder"))
        list.add(ClipboardEntry(kind: .link, text: "https://example.com", byteCount: 1, copiedAt: now))
        let index = ClipboardSearch(list)
        #expect(await index.search("brulee CREME").count == 1)
        #expect(await index.search("budget finder").first?.kind == .files)
        #expect(await index.search("budget brulee").isEmpty)
        #expect(await index.search("", kind: .link).count == 1)
        #expect(await index.search("link").count == 1)
    }

    @Test
    func searchIncludesLongCopiesAndHonorsPinsAndLimits() async {
        var list = ClipboardList([text("match"), text(String(repeating: "a", count: 25_000) + " ＭＡＴＣＨ Café", 2)])
        let pinned = list.entries[1].id
        list.setPinned(pinned, now)
        let index = ClipboardSearch(list)
        #expect(await index.search("cafe match").map(\.id) == [pinned])
        #expect(await index.search("match", limit: 1).map(\.id) == [pinned])
        #expect(await index.search("match", kind: .image).isEmpty)
        #expect(await index.search("match").count == 2)
    }

    @Test
    func pinnedItemsComeFirst() {
        var list = ClipboardList([text("a", 1), text("b", 2), text("c", 3)])
        list.setPinned(list.entries[2].id, now)
        #expect(list.ordered.map(\.text) == ["c", "a", "b"])
    }

    @Test(arguments: [
        ("#0af", ClipboardEntry.Kind.color), ("#00AAFF80", .color), ("rgb(0, 170, 255)", .color), ("rgba(0,0,0,0.5)", .color),
        ("rgb(0 0 0 / 50%)", .color), ("#12345", .text), ("#hashtag", .text), ("rgb(300, 0, 0)", .text), ("fff", .text),
        ("https://example.com/a?b=c", .link), (" https://example.com \n", .link), ("mailto:me@example.com", .link),
        ("see https://example.com", .text), ("https://a.com https://b.com", .text), ("file:///etc/hosts", .text), ("http:", .text),
    ])
    func kindsAreRecognised(text: String, kind: ClipboardEntry.Kind) {
        #expect(ClipboardText.kind(of: text) == kind)
    }

    @Test
    func coloursAreRead() throws {
        let color = try #require(ClipboardText.color("#ff000080"))
        #expect(color.redComponent == 1 && color.greenComponent == 0)
        #expect(abs(color.alphaComponent - 0.5) < 0.01)
        #expect(ClipboardText.color("#f00") == ClipboardText.color("rgb(255, 0, 0)"))
    }

    @Test
    func secretsLookLikeSecrets() {
        for secret in ["ghp_abcdefghijklmnop1234", "correct-Horse7battery!staple9", "-----BEGIN PRIVATE KEY-----\nabc"] {
            #expect(ClipboardText.looksSecret(secret), "\(secret)")
        }
        for plain in [
            "Hello there, 2 people!", "https://example.com/a-1?b=2&c=3_4", "E621E1F8-C36C-495A-93FC-0C247A3E6E5F", "short1!",
            "/Users/me/project-2/file_name.swift", "someone.long-name42@example.com", "supercalifragilisticexpialidocious",
        ] { #expect(!ClipboardText.looksSecret(plain), "\(plain)") }
    }

    @Test
    func entriesSurviveSaving() throws {
        let entry = text("x")
        let data = try JSONEncoder().encode([entry])
        let read = try JSONDecoder().decode([ClipboardEntry].self, from: data)
        #expect(read == [entry])
    }
}

@MainActor
struct ClipboardReaderTests {
    private func read(_ rig: ShelfRig, _ limits: ClipboardReader.Limits = .init()) -> ClipboardCopy? {
        ClipboardReader.read(rig.pasteboard, limits: limits, source: "app", now: Date())
    }

    @Test(arguments: [
        PasteboardMark.concealed, PasteboardMark.transient, PasteboardMark.autoGenerated, "com.agilebits.onepassword",
    ])
    func privateCopiesAreNeverRead(mark: String) async {
        await withShelfRig { rig in
            rig.copy("hunter2", marks: [mark])
            #expect(read(rig) == nil)
        }
    }

    @Test
    func textKeepsItsFormatting() async throws {
        try await withShelfRig { rig in
            rig.pasteboard.clearContents()
            let item = NSPasteboardItem()
            item.setString("  Bold\n", forType: .string)
            item.setString("<b>Bold</b>", forType: .html)
            rig.pasteboard.writeObjects([item])
            let copy = try #require(read(rig))
            #expect(copy.entry.kind == .text)
            #expect(copy.entry.text == "  Bold\n")
            #expect(copy.entry.hasFormats)
            #expect(copy.formats["public.html"] == Data("<b>Bold</b>".utf8))
            rig.copy(" \n ")
            #expect(read(rig) == nil)
        }
    }

    @Test
    func picturesBecomePNGAndRespectTheLimits() async throws {
        try await withShelfRig { rig in
            let png = testPNG(width: 40, height: 20)
            rig.pasteboard.clearContents()
            rig.pasteboard.setData(NSBitmapImageRep(data: png)!.tiffRepresentation!, forType: .tiff)
            let copy = try #require(read(rig))
            #expect(copy.entry.kind == .image)
            #expect(copy.entry.picture?.width == 40 && copy.entry.picture?.height == 20)
            #expect(NSBitmapImageRep(data: copy.png!)?.pixelsWide == 40)
            #expect(read(rig, .init(maxBytes: 10)) == nil)
            #expect(read(rig, .init(includesImagesAndFiles: false)) == nil)
        }
    }

    @Test
    func aSpreadsheetsPictureLosesToItsText() {
        let text = NSPasteboard.PasteboardType.string.rawValue
        #expect(ClipboardReader.prefersText([text, "public.rtf", "public.tiff"], text: "A\tB"))
        #expect(!ClipboardReader.prefersText([text, "public.tiff"], text: "https://example.com/a.png"))
        #expect(!ClipboardReader.prefersText(["public.tiff", "public.html"], text: nil))
    }

    @Test
    func filesAreRememberedByPath() async throws {
        try await withShelfRig { rig in
            let urls = [try rig.file("a.txt"), try rig.file("b.txt")]
            rig.pasteboard.clearContents()
            rig.pasteboard.writeObjects(urls as [NSURL])
            let copy = try #require(read(rig))
            #expect(copy.entry.paths == urls.map(\.path))
            #expect(copy.entry.title == "a.txt and 1 more")
            #expect(read(rig, .init(includesImagesAndFiles: false)) == nil)
        }
    }

    @Test
    func secretsAreSkippedOnlyWhenAsked() async {
        await withShelfRig { rig in
            rig.copy("ghp_abcdefghijklmnop1234")
            #expect(read(rig) != nil)
            #expect(read(rig, .init(skipsSecrets: true)) == nil)
        }
    }
}

@MainActor
struct ClipboardModuleTests {
    private func module(_ rig: ShelfRig) async -> ClipboardHistoryModule {
        let module = ClipboardHistoryModule(context: rig.context, services: rig.services)
        module.start()
        await module.waitUntilLoaded()
        return module
    }

    private func copy(_ rig: ShelfRig, _ text: String, marks: [String] = []) async {
        rig.copy(text, marks: marks)
        await rig.services.watcher.checkAndWait()
    }

    @Test
    func aRepeatedCopyReplacesItsSearchSourceAndClearingRemovesIt() async {
        await withShelfRig { rig in
            let history = await module(rig)
            defer { history.stop() }
            var entry = ClipboardEntry(kind: .text, text: "hello", byteCount: 5, copiedAt: Date(), source: "com.example.alpha")
            history.add(ClipboardCopy(entry: entry))
            #expect(await history.searchIndex.search("alpha").count == 1)
            entry.id = UUID()
            entry.source = "com.example.beta"
            history.add(ClipboardCopy(entry: entry))
            #expect(await history.searchIndex.search("alpha").isEmpty)
            #expect(await history.searchIndex.search("beta").count == 1)
            history.clear()
            #expect(await history.searchIndex.search("hello").isEmpty)
        }
    }

    @Test
    func copiesAreRecordedSavedPrivatelyAndComeBack() async throws {
        try await withShelfRig { rig in
            rig.copy("before it was on")
            let first = await module(rig)
            await copy(rig, "one")
            await copy(rig, "two")
            await copy(rig, "secret", marks: [PasteboardMark.concealed])
            #expect(first.list.entries.map(\.text) == ["two", "one"])
            first.setPinned(first.list.entries[1], true)
            first.stop()
            #expect(!rig.services.watcher.isWatching)
            #expect(first.list.entries.isEmpty)

            let file = rig.folder.appendingPathComponent("Store/Clipboard/history.json")
            let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
            #expect(mode?.intValue == 0o600)

            let second = await module(rig)
            #expect(second.list.ordered.map(\.text) == ["one", "two"])
            second.stop()
        }
    }

    @Test
    func aCopyMadeWhileTheHistoryLoadsLosesNothing() async throws {
        try await withShelfRig { rig in
            let first = await module(rig)
            await copy(rig, "one")
            rig.pasteboard.clearContents()
            rig.pasteboard.setData(testPNG(), forType: .png)
            await rig.services.watcher.checkAndWait()
            let picture = try #require(first.list.entries.first?.pictureFile)
            first.stop()

            let second = ClipboardHistoryModule(context: rig.context, services: rig.services)
            second.start()
            second.add(ClipboardCopy(entry: ClipboardEntry(kind: .text, text: "early", byteCount: 5, copiedAt: Date())))
            await second.waitUntilLoaded()
            #expect(second.list.entries.compactMap(\.text) == ["early", "one"])
            second.stop()
            #expect(FileManager.default.fileExists(atPath: rig.folder.appendingPathComponent("Store/Clipboard/\(picture)").path))

            let third = await module(rig)
            #expect(third.list.entries.count == 3)
            third.stop()
        }
    }

    @Test
    func pausingAndExcludedAppsRecordNothing() async {
        await withShelfRig { rig in
            let module = await module(rig)
            module.options.isPaused = true
            #expect(!rig.services.watcher.isWatching)
            // Something else still watches, and hasn't looked yet when
            // recording resumes.
            rig.services.watcher.listen(.clipboardAutoClear, order: .expire) { $0 }
            rig.copy("paused")
            module.options.isPaused = false
            await rig.services.watcher.checkAndWait()
            rig.services.watcher.stopListening(.clipboardAutoClear)
            #expect(rig.services.watcher.isWatching)
            #expect(module.list.entries.isEmpty)
            // The app says where the copy came from.
            rig.pasteboard.clearContents()
            let item = NSPasteboardItem()
            item.setString("from a vault", forType: .string)
            item.setString("com.bitwarden.desktop", forType: .init(PasteboardMark.source))
            rig.pasteboard.writeObjects([item])
            await rig.services.watcher.checkAndWait()
            #expect(module.list.entries.isEmpty)
            await copy(rig, "fine")
            #expect(module.list.entries.map(\.text) == ["fine"])
            module.stop()
        }
    }

    @Test
    func appsInFrontSinceTheLastLookCount() async {
        await withShelfRig { rig in
            @MainActor final class Front { var app = "com.apple.Passwords" }
            let front = Front()
            let watcher = PasteboardWatcher(board: rig.board, frontmost: { front.app })
            var sources: [[String]] = []
            watcher.listen(.clipboardHistory, order: .record) {
                sources.append($0.sources)
                return $0
            }
            // Copied in Passwords, then switched away before the next look.
            rig.copy("x")
            front.app = "com.apple.TextEdit"
            await watcher.checkAndWait()
            rig.copy("y")
            await watcher.checkAndWait()
            #expect(sources == [["com.apple.Passwords", "com.apple.TextEdit"], ["com.apple.TextEdit"]])
            watcher.stopListening(.clipboardHistory)
        }
    }

    @Test
    func anAppLeftAWhileAgoDoesntCount() async {
        await withShelfRig { rig in
            @MainActor final class Desk { var app = "com.apple.Passwords", now = Date() }
            let desk = Desk()
            let watcher = PasteboardWatcher(board: rig.board, frontmost: { desk.app }, now: { desk.now })
            var sources: [[String]] = []
            watcher.listen(.clipboardHistory, order: .record) {
                sources.append($0.sources)
                return $0
            }
            // Only looked at; nothing was copied there.
            desk.app = "com.apple.TextEdit"
            await watcher.checkAndWait()
            desk.now += 60
            await watcher.checkAndWait()
            rig.copy("x")
            await watcher.checkAndWait()
            // Copied just after leaving: some apps take a moment.
            desk.app = "com.apple.Passwords"
            await watcher.checkAndWait()
            desk.app = "com.apple.TextEdit"
            await watcher.checkAndWait()
            desk.now += 1
            await watcher.checkAndWait()
            rig.copy("y")
            await watcher.checkAndWait()
            #expect(sources.first == ["com.apple.TextEdit"])
            #expect(sources.last?.contains("com.apple.Passwords") == true)
            watcher.stopListening(.clipboardHistory)
        }
    }

    @Test
    func nothingIsWrittenWhenItIsNotToOutliveQuitting() async {
        await withShelfRig { rig in
            let module = await module(rig)
            await copy(rig, "on disk")
            module.options.survivesQuit = false
            let folder = rig.folder.appendingPathComponent("Store/Clipboard")
            #expect(await rig.wait { !FileManager.default.fileExists(atPath: folder.path) })
            rig.pasteboard.clearContents()
            rig.pasteboard.setData(testPNG(), forType: .png)
            await rig.services.watcher.checkAndWait()
            #expect(module.list.entries.map(\.kind) == [.image, .text])
            #expect(!FileManager.default.fileExists(atPath: folder.path))
            // Still usable from memory.
            rig.pasteboard.clearContents()
            #expect(await module.copy(module.list.entries[0]))
            #expect(rig.pasteboard.data(forType: .png) == testPNG())
            #expect(await module.thumbnail(module.list.entries[0]) != nil)
            module.stop()
        }
    }

    @Test
    func copyingBackRestoresFormattingAndIsNotRecordedAgain() async throws {
        try await withShelfRig { rig in
            let module = await module(rig)
            rig.pasteboard.clearContents()
            let item = NSPasteboardItem()
            item.setString("Bold", forType: .string)
            item.setString("<b>Bold</b>", forType: .html)
            rig.pasteboard.writeObjects([item])
            await rig.services.watcher.checkAndWait()
            await copy(rig, "newer")
            let entry = try #require(module.list.entries.last)
            #expect(await module.copy(entry))
            #expect(rig.pasteboard.string(forType: .html) == "<b>Bold</b>")
            #expect(module.list.entries.map(\.text) == ["Bold", "newer"])
            await rig.services.watcher.checkAndWait()
            #expect(module.list.entries.count == 2)
            #expect(await module.copy(entry, isPlain: true))
            #expect(rig.pasteboard.string(forType: .html) == nil)
            #expect(rig.pasteboard.string(forType: .string) == "Bold")
            module.stop()
        }
    }

    @Test
    func deletedPicturesLeaveTheDisk() async throws {
        try await withShelfRig { rig in
            let module = await module(rig)
            rig.pasteboard.clearContents()
            rig.pasteboard.setData(testPNG(), forType: .png)
            await rig.services.watcher.checkAndWait()
            let entry = try #require(module.list.entries.first)
            let file = rig.folder.appendingPathComponent("Store/Clipboard").appendingPathComponent(entry.pictureFile!)
            #expect(await rig.wait { FileManager.default.fileExists(atPath: file.path) })
            module.delete(entry)
            #expect(await rig.wait { !FileManager.default.fileExists(atPath: file.path) })
            module.stop()
        }
    }

    /// Four bytes a pixel, however small the file was.
    @Test
    func bigPicturesDontPileUpInMemory() async throws {
        try await withShelfRig { rig in
            let module = await module(rig)
            for index in 0..<24 {
                rig.pasteboard.clearContents()
                rig.pasteboard.setData(testPNG(width: 960, height: 960, red: CGFloat(index) / 24), forType: .png)
                await rig.services.watcher.checkAndWait()
            }
            #expect(module.list.entries.count == 24)
            for entry in module.list.entries { #expect(await module.thumbnail(entry) != nil) }
            let held = module.list.entries.compactMap { module.cachedThumbnail($0) }.count
            #expect(held > 4 && held * 960 * 960 * 4 <= 64 << 20)
            module.stop()
        }
    }

    @Test
    func optionsAreSavedAndNonsenseReadsAsTheDefault() async {
        await withShelfRig { rig in
            let module = await module(rig)
            module.options.count = 50
            module.options.click = .paste
            module.options.exclusions = ["a.b"]
            module.stop()
            #expect(ClipboardOptions(ShelfOptions(rig.defaults, .clipboardHistory)) == module.options)
            rig.defaults.set(7, forKey: "tools.clipboardHistory.count")
            rig.defaults.set("dance", forKey: "tools.clipboardHistory.click")
            rig.defaults.set("no list", forKey: "tools.clipboardHistory.exclusions")
            let read = ClipboardOptions(ShelfOptions(rig.defaults, .clipboardHistory))
            #expect(read.count == 100 && read.click == .copy && read.exclusions == ClipboardOptions.defaultExclusions)
        }
    }

    // MARK: Working together

    @Test
    func aCleanedLinkIsRecordedOnceAndClearedLater() async {
        await withShelfRig { rig in
            let history = await module(rig)
            let links = CleanLinksModule(context: rig.context, services: rig.services)
            let clearing = ClipboardAutoClearModule(context: rig.context, services: rig.services)
            links.start()
            clearing.start()
            await copy(rig, "https://example.com/?id=1&utm_source=x")
            #expect(rig.pasteboard.string(forType: .string) == "https://example.com/?id=1")
            #expect(rig.pasteboard.string(forType: .URL) == "https://example.com/?id=1")
            #expect(history.list.entries.map(\.text) == ["https://example.com/?id=1"])
            #expect(links.lastRemoved == ["utm_source"])
            await rig.services.watcher.checkAndWait()
            #expect(history.list.entries.count == 1)

            await clearing.clear(ifStill: rig.board.changeCount)
            #expect(rig.pasteboard.string(forType: .string) == nil)
            await rig.services.watcher.checkAndWait()
            #expect(history.list.entries.count == 1)
            #expect(clearing.timer == nil)
            links.stop()
            clearing.stop()
            history.stop()
            #expect(!rig.services.watcher.isWatching)
        }
    }

    @Test
    func aPlainPasteIsInvisibleToTheHistory() async {
        await withShelfRig { rig in
            let history = await module(rig)
            await copy(rig, "kept")
            #expect(await rig.services.paster.paste("only pasted") == .pasted)
            await rig.services.watcher.checkAndWait()
            await rig.services.paster.finish()
            await rig.services.watcher.checkAndWait()
            #expect(history.list.entries.map(\.text) == ["kept"])
            history.stop()
        }
    }

    @Test
    func aCopyMadeJustBeforeAPlainPasteIsRecorded() async {
        await withShelfRig { rig in
            let history = await module(rig)
            rig.copy("just copied")
            #expect(await rig.services.paster.paste("plain") == .pasted)
            await rig.services.paster.finish()
            await rig.services.watcher.checkAndWait()
            #expect(history.list.entries.map(\.text) == ["just copied"])
            #expect(rig.pasteboard.string(forType: .string) == "just copied")
            history.stop()
        }
    }

    @Test
    func theShortcutIsGivenUpWithTheFeature() async {
        await withShelfRig { rig in
            let module = await module(rig)
            #expect(rig.shortcuts.shortcut("clipboardHistory.open") == nil)
            module.setShortcut(ToolShortcut(keyCode: 9, modifiers: [.command, .control]))
            #expect(rig.shortcuts.shortcut("clipboardHistory.open") != nil)
            module.stop()
            #expect(rig.shortcuts.shortcut("clipboardHistory.open") == nil)
            module.start()
            #expect(rig.shortcuts.shortcut("clipboardHistory.open") != nil)
            module.stop()
        }
    }
}

@MainActor
struct ClipboardHelperTests {
    @Test
    func expiryCountsFromTheLastRealCopy() {
        let start = Date(timeIntervalSince1970: 0)
        var expiry = ClipboardExpiry(startingAt: 1, now: start)
        #expect(expiry.remaining(delay: 60, now: start.addingTimeInterval(10)) == 50)
        expiry.note(2, nil, now: start.addingTimeInterval(20))
        #expect(expiry.remaining(delay: 60, now: start.addingTimeInterval(20)) == 60)
        // A plain paste borrows the clipboard: the clock runs on.
        expiry.note(3, .transient, now: start.addingTimeInterval(30))
        #expect(expiry.changeCount == 2)
        expiry.note(4, .restored, now: start.addingTimeInterval(31))
        #expect(expiry.changeCount == 4)
        #expect(expiry.remaining(delay: 60, now: start.addingTimeInterval(40)) == 40)
        expiry.note(5, .cleared, now: start.addingTimeInterval(80))
        #expect(expiry.remaining(delay: 60, now: start.addingTimeInterval(80)) == nil)
        expiry.note(6, .copied, now: start.addingTimeInterval(90))
        #expect(expiry.remaining(delay: 60, now: start.addingTimeInterval(200)) == 0)
    }

    @Test
    func clearingLeavesANewerCopyAlone() async {
        await withShelfRig { rig in
            let module = ClipboardAutoClearModule(context: rig.context, services: rig.services)
            rig.copy("old")
            module.start()
            #expect(module.timer != nil)
            let count = rig.board.changeCount
            rig.copy("new")
            await module.clear(ifStill: count)
            #expect(rig.pasteboard.string(forType: .string) == "new")
            await module.clear(ifStill: nil)
            #expect(rig.pasteboard.pasteboardItems?.isEmpty ?? true)
            module.clearsAfterDelay = false
            #expect(module.timer == nil)
            module.stop()
            rig.copy("safe")
            await module.clear(ifStill: nil)
            #expect(rig.pasteboard.string(forType: .string) == "safe")
            #expect(rig.defaults.object(forKey: "tools.clipboardAutoClear.afterDelay") as? Bool == false)
        }
    }

    @Test
    func plainTextComesFromTheRichestCopy() async throws {
        try await withShelfRig { rig in
            #expect(PlainText.content(of: rig.pasteboard) == .empty)
            rig.copy("plain")
            #expect(PlainText.content(of: rig.pasteboard) == .plain("plain"))
            rig.pasteboard.clearContents()
            rig.pasteboard.setData(Data("{\\rtf1\\ansi Rich}".utf8), forType: .rtf)
            #expect(PlainText.content(of: rig.pasteboard) == .formatted("Rich"))
            rig.pasteboard.setString("Text", forType: .string)
            #expect(PlainText.content(of: rig.pasteboard) == .formatted("Text"))
            rig.pasteboard.clearContents()
            rig.pasteboard.writeObjects([try rig.file("a.txt") as NSURL])
            #expect(PlainText.content(of: rig.pasteboard) == .asIs)
            rig.pasteboard.clearContents()
            rig.pasteboard.setData(testPNG(), forType: .png)
            #expect(PlainText.content(of: rig.pasteboard) == .asIs)
        }
    }

    @Test
    func thePlainPasteShortcutPastesAndRestores() async {
        await withShelfRig { rig in
            let module = PlainPasteModule(context: rig.context, services: rig.services)
            module.start()
            #expect(rig.shortcuts.shortcut("plainPaste.paste") == PlainPasteModule.defaultShortcut)
            rig.pasteboard.clearContents()
            let item = NSPasteboardItem()
            item.setString(" Hi ", forType: .string)
            item.setString("<b> Hi </b>", forType: .html)
            rig.pasteboard.writeObjects([item])
            module.trimsSpaces = true
            await module.paste()
            #expect(rig.pasteboard.string(forType: .string) == "Hi")
            #expect(rig.pasteboard.string(forType: .html) == nil)
            module.stop()
            #expect(rig.pasteboard.string(forType: .html) == "<b> Hi </b>")
            #expect(rig.shortcuts.shortcut("plainPaste.paste") == nil)
        }
    }

    /// Another app came to the front while the shortcut's keys were still held.
    @Test
    func aPasteNeverFollowsTheUserToAnotherApp() async {
        await withShelfRig { rig in
            let module = PlainPasteModule(context: rig.context, services: rig.services)
            module.start()
            for html in ["<b>Hi</b>", nil] {
                rig.pasteboard.clearContents()
                let item = NSPasteboardItem()
                item.setString("Hi", forType: .string)
                if let html { item.setString(html, forType: .html) }
                rig.pasteboard.writeObjects([item])
                rig.front = .init(1)
                rig.whileWaiting = { rig.front = .init(2) }
                await module.paste()
                #expect(rig.keys.all.isEmpty)
                #expect(rig.pasteboard.string(forType: .html) == html)
                #expect(rig.pasteboard.string(forType: .string) == "Hi")
            }
            // Staying put, a password field gets it as before.
            rig.isSecure.value = true
            await module.paste()
            #expect(rig.keys.all.count == 1)
            module.stop()
        }
    }

    @Test
    func aHistoryItemNeverFollowsTheUserToAnotherApp() async {
        await withShelfRig { rig in
            let module = ClipboardHistoryModule(context: rig.context, services: rig.services)
            module.start()
            rig.front = .init(1)
            rig.whileWaiting = { rig.front = .init(2) }
            let entry = ClipboardEntry(kind: .text, text: "secret", byteCount: 6, copiedAt: Date())
            await module.paste(entry)
            #expect(rig.keys.all.isEmpty)
            await module.paste(entry)
            #expect(rig.keys.all.count == 1)
            module.stop()
        }
    }

    @Test
    func whenItMayNotPasteThePlainTextIsLeftToPasteByHand() async {
        await withShelfRig { rig in
            let module = PlainPasteModule(context: rig.context, services: rig.services)
            module.start()
            rig.isAllowed = false
            rig.pasteboard.clearContents()
            let item = NSPasteboardItem()
            item.setString("Hi", forType: .string)
            item.setString("<b>Hi</b>", forType: .html)
            rig.pasteboard.writeObjects([item])
            await module.paste()
            #expect(rig.keys.all.isEmpty)
            #expect(rig.pasteboard.string(forType: .string) == "Hi")
            #expect(rig.pasteboard.string(forType: .html) == nil)
            module.stop()
            #expect(rig.pasteboard.string(forType: .string) == "Hi")
        }
    }

    @Test
    func aLinkWithARicherCopyIsLeftAlone() async {
        await withShelfRig { rig in
            let links = CleanLinksModule(context: rig.context, services: rig.services)
            links.start()
            let link = "https://example.com/?utm_source=x"
            func put(_ html: String) async {
                rig.pasteboard.clearContents()
                let item = NSPasteboardItem()
                item.setString(link, forType: .string)
                item.setString(html, forType: .html)
                rig.pasteboard.writeObjects([item])
                await rig.services.watcher.checkAndWait()
            }
            await put("<p>Something else</p>")
            #expect(rig.pasteboard.string(forType: .string) == link)
            await put("<a href=\"\(link)\">Example</a>")
            #expect(rig.pasteboard.string(forType: .html) == "<a href=\"https://example.com/\">Example</a>")
            links.isAutomatic = false
            #expect(!rig.services.watcher.isWatching)
            rig.copy(link)
            await rig.services.watcher.checkAndWait()
            #expect(rig.pasteboard.string(forType: .string) == link)
            await links.cleanNow()
            #expect(rig.pasteboard.string(forType: .string) == "https://example.com/")
            links.stop()
        }
    }
}
