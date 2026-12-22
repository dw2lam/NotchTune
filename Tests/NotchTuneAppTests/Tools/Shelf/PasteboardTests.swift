import AppKit
import Carbon.HIToolbox
import Testing
@testable import NotchTuneApp

@MainActor
struct PasteboardTests {
    /// Two items with formatting, a private type and an empty mark.
    private func fill(_ board: NSPasteboard) {
        board.clearContents()
        let first = NSPasteboardItem()
        first.setString("Hello", forType: .string)
        first.setData(Data("{\\rtf1 Hello}".utf8), forType: .rtf)
        first.setString("<b>Hello</b>", forType: .html)
        first.setData(Data([1, 2, 3]), forType: .init("com.example.private"))
        first.setData(testPNG(), forType: .png)
        let second = NSPasteboardItem()
        second.setString("World", forType: .string)
        second.setString("https://example.com/", forType: .URL)
        board.writeObjects([first, second])
    }

    @Test
    func aPlainPastePutsBackEveryTypeOfEveryItem() async throws {
        try await withShelfRig { rig in
            fill(rig.pasteboard)
            let before = try #require(rig.pasteboard.snapshot())
            #expect(before.items.count == 2)
            nonisolated(unsafe) var pasted: String?
            nonisolated(unsafe) let board = rig.pasteboard
            rig.keys.react { _ in pasted = board.string(forType: .string) }

            let paster = TransientPaster(
                board: rig.board, keyboard: rig.services.keyboard, holdTime: .milliseconds(30), settleTime: .zero
            )
            #expect(await paster.paste("plain") == .pasted)
            #expect(pasted == "plain")
            #expect(rig.keys.all.count == 1)
            guard case let .press(_, flags) = rig.keys.all.first else { return #expect(Bool(false)) }
            #expect(CGEventFlags(rawValue: flags) == .maskCommand)

            #expect(await rig.wait { !paster.isHoldingContents })
            let after = try #require(rig.pasteboard.snapshot())
            #expect(after.items == before.items)
            #expect(rig.board.ownWrite(at: rig.board.changeCount) == .restored)
        }
    }

    @Test
    func pastesInARowPutBackTheFirstOnesOriginals() async throws {
        try await withShelfRig { rig in
            fill(rig.pasteboard)
            let before = try #require(rig.pasteboard.snapshot())
            let paster = TransientPaster(
                board: rig.board, keyboard: rig.services.keyboard, holdTime: .seconds(20), settleTime: .zero
            )
            #expect(await paster.paste("one") == .pasted)
            #expect(await paster.paste("two") == .pasted)
            await paster.finish()
            #expect(rig.pasteboard.snapshot()?.items == before.items)
        }
    }

    @Test
    func aNewCopyDuringAPasteIsNeverOverwritten() async {
        await withShelfRig { rig in
            rig.copy("old")
            let paster = TransientPaster(
                board: rig.board, keyboard: rig.services.keyboard, holdTime: .seconds(20), settleTime: .zero
            )
            #expect(await paster.paste("plain") == .pasted)
            rig.copy("new")
            await paster.finish()
            #expect(rig.pasteboard.string(forType: .string) == "new")
            // And the next paste starts from it.
            #expect(await paster.paste("again") == .pasted)
            await paster.finish()
            #expect(rig.pasteboard.string(forType: .string) == "new")
        }
    }

    /// Copies something else while its own contents are being read.
    private final class SlowCopy: NSObject, NSPasteboardItemDataProvider {
        func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
            item.setString("old", forType: type)
            guard let pasteboard else { return }
            pasteboard.clearContents()
            pasteboard.setString("new", forType: .string)
        }
    }

    @Test
    func aCopyMadeWhileTheOldOneIsReadIsNeverOverwritten() async {
        await withShelfRig { rig in
            let slow = SlowCopy()
            let item = NSPasteboardItem()
            item.setDataProvider(slow, forTypes: [.string])
            rig.pasteboard.clearContents()
            rig.pasteboard.writeObjects([item])
            let paster = TransientPaster(
                board: rig.board, keyboard: rig.services.keyboard, holdTime: .seconds(20), settleTime: .zero
            )
            #expect(await paster.paste("plain") == .interrupted)
            #expect(rig.keys.all.isEmpty)
            #expect(rig.pasteboard.string(forType: .string) == "new")
        }
    }

    @Test
    func quittingDuringAPastePutsTheOriginalsBack() async {
        await withShelfRig { rig in
            rig.copy("mine")
            #expect(await rig.services.paster.paste("plain") == .pasted)
            rig.services.paster.restoreBeforeQuitting()
            #expect(rig.pasteboard.string(forType: .string) == "mine")
        }
    }

    @Test
    func withoutPermissionNothingIsTouched() async {
        await withShelfRig { rig in
            rig.copy("mine")
            let count = rig.pasteboard.changeCount
            rig.isAllowed = false
            #expect(await rig.services.paster.paste("x") == .notAllowed)
            #expect(rig.pasteboard.changeCount == count)
            #expect(rig.keys.all.isEmpty)
            rig.isAllowed = true
            #expect(await rig.services.paster.paste("x") == .pasted)
            await rig.services.paster.finish()
        }
    }

    @Test
    func typedTextIsCutBetweenCharacters() {
        let text = String(repeating: "a", count: 19) + "👩‍👩‍👧‍👦é" + String(repeating: "b", count: 30)
        let chunks = ShelfKeyboard.chunks(of: text)
        #expect(chunks.allSatisfy { $0.count <= 20 && !$0.isEmpty })
        #expect(String(utf16CodeUnits: chunks.flatMap { $0 }, count: text.utf16.count) == text)
        for chunk in chunks { #expect(!UTF16.isTrailSurrogate(chunk[0])) }
        #expect(ShelfKeyboard.chunks(of: "").isEmpty)
    }

    // MARK: The watcher

    @Test
    func listenersHearNewCopiesInOrderAndOnlyNames() async {
        await withShelfRig { rig in
            let watcher = PasteboardWatcher(board: rig.board, frontmost: { "com.example.editor" })
            rig.copy("already there")
            var heard: [String] = []
            watcher.listen(.clipboardAutoClear, order: .expire) { change in
                heard.append("expire \(change.sources)")
                return change
            }
            watcher.listen(.cleanURL, order: .clean) { change in
                heard.append("clean")
                return change
            }
            #expect(watcher.isWatching)
            await watcher.checkAndWait()
            #expect(heard.isEmpty)
            rig.copy("new")
            await watcher.checkAndWait()
            #expect(heard == ["clean", "expire [\"com.example.editor\"]"])
            await watcher.checkAndWait()
            #expect(heard.count == 2)

            watcher.stopListening(.cleanURL)
            #expect(watcher.isWatching)
            watcher.stopListening(.clipboardAutoClear)
            #expect(!watcher.isWatching)
            rig.copy("unheard")
            await watcher.checkAndWait()
            #expect(heard.count == 2)
        }
    }

    @Test
    func aRewriteReachesLaterListenersOnce() async {
        await withShelfRig { rig in
            let watcher = PasteboardWatcher(board: rig.board, frontmost: { nil })
            var counts: [Int] = []
            watcher.listen(.cleanURL, order: .clean) { [board = rig.board] change in
                var change = change
                change.changeCount = await board.write(as: .copied) { $0.setString("clean", forType: .string) }!
                return change
            }
            watcher.listen(.clipboardHistory, order: .record) { change in
                counts.append(change.changeCount)
                return change
            }
            rig.copy("dirty")
            await watcher.checkAndWait()
            #expect(counts == [rig.board.changeCount])
            await watcher.checkAndWait()
            #expect(counts.count == 1)
            watcher.stopListening(.cleanURL)
            watcher.stopListening(.clipboardHistory)
        }
    }

    @Test
    func watchingSlowsDownWhenQuietAndStopsWhilePaused() async {
        await withShelfRig { rig in
            var now = Date()
            let watcher = PasteboardWatcher(board: rig.board, frontmost: { nil }, now: { now })
            var heard = 0
            watcher.listen(.clipboardHistory, order: .record) { change in
                heard += 1
                return change
            }
            #expect(watcher.currentInterval == 1)
            now.addTimeInterval(61)
            await watcher.checkAndWait()
            #expect(watcher.currentInterval == 2)
            now.addTimeInterval(600)
            await watcher.checkAndWait()
            #expect(watcher.currentInterval == 4)
            rig.copy("a")
            await watcher.checkAndWait()
            #expect(watcher.currentInterval == 1)

            watcher.pause("sleep")
            watcher.pause("lock")
            #expect(!watcher.isWatching)
            rig.copy("b")
            await watcher.checkAndWait()
            #expect(heard == 1)
            watcher.resume("sleep")
            #expect(!watcher.isWatching)
            watcher.resume("lock")
            #expect(watcher.isWatching)
            await watcher.checkAndWait()
            #expect(heard == 2)
            watcher.stopListening(.clipboardHistory)
        }
    }

    /// The Mac is locked while a new copy is still being read.
    @Test
    func pausingWhileACopyIsReadStaysPaused() async {
        await withShelfRig { rig in
            let watcher = PasteboardWatcher(board: rig.board, frontmost: { nil })
            watcher.listen(.clipboardHistory, order: .record) { $0 }
            rig.copy("a")
            watcher.check()
            watcher.pause("lock")
            await watcher.checkAndWait()
            try? await Task.sleep(for: .milliseconds(100))
            #expect(!watcher.isWatching)
            watcher.resume("lock")
            #expect(watcher.isWatching)
            watcher.stopListening(.clipboardHistory)
        }
    }

    // MARK: Private files

    /// What was copied is passing through; what someone wrote or parked may
    /// be the only one there is.
    @Test
    func onlyClipboardHistoryIsLeftOutOfBackups() async throws {
        try await withShelfRig { rig in
            func isLeftOut(_ url: URL) throws -> Bool {
                let values = try URL(fileURLWithPath: url.path).resourceValues(forKeys: [.isExcludedFromBackupKey])
                return try #require(values.isExcludedFromBackup)
            }
            let passing = ShelfPrivateStore(folder: rig.folder.appendingPathComponent("Passing"), isBackedUp: false)
            passing.save(["a"], as: "list.json")
            passing.flush()
            let copied = try isLeftOut(passing.folder)
            #expect(copied)

            // A folder an earlier build had left out is put right. Marked by
            // hand: macOS finishes setting the flag in the background, so
            // turning it on and straight off again can end either way.
            let old = rig.folder.appendingPathComponent("Kept", isDirectory: true)
            try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
            let mark = try PropertyListSerialization.data(fromPropertyList: "com.apple.backupd", format: .binary, options: 0)
            _ = mark.withUnsafeBytes { setxattr(old.path, "com.apple.metadata:com_apple_backup_excludeItem", $0.baseAddress, $0.count, 0, 0) }
            let before = try isLeftOut(old)
            let kept = ShelfPrivateStore(folder: old, isBackedUp: true)
            kept.save(["a"], as: "list.json")
            kept.flush()
            let after = try isLeftOut(old)
            #expect(before)
            #expect(!after)
        }
    }

    @Test
    func savedFilesArePrivateAndDamagedOnesSetAside() async throws {
        try await withShelfRig { rig in
            let store = ShelfPrivateStore(folder: rig.folder.appendingPathComponent("Private"), isBackedUp: false)
            store.save(["a"], as: "list.json")
            store.save(Data([1]), as: "image-1.png")
            store.flush()
            func mode(_ url: URL) throws -> Int {
                try #require(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber).intValue
            }
            let modes = try [store.folder, store.url("list.json"), store.url("image-1.png")].map(mode)
            #expect(modes == [0o700, 0o600, 0o600])
            guard case .value(["a"]) = await store.load([String].self, from: "list.json") else { return #expect(Bool(false)) }

            store.prune(prefix: "image-", keep: [])
            store.flush()
            #expect(!FileManager.default.fileExists(atPath: store.url("image-1.png").path))
            #expect(FileManager.default.fileExists(atPath: store.url("list.json").path))

            store.save(Data("nonsense".utf8), as: "list.json")
            guard case .damaged = await store.load([String].self, from: "list.json") else { return #expect(Bool(false)) }
            #expect(FileManager.default.fileExists(atPath: store.url("list.json.damaged").path))
            guard case .missing = await store.load([String].self, from: "list.json") else { return #expect(Bool(false)) }
        }
    }

    /// There but refused, as after a restore from a backup: the next save
    /// would replace what it holds.
    @Test
    func aFileThatCantBeReadIsSetAsideNotReplaced() async throws {
        try await withShelfRig { rig in
            let store = ShelfPrivateStore(folder: rig.folder.appendingPathComponent("Private"), isBackedUp: true)
            store.save(["mine"], as: "list.json")
            store.flush()
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: store.url("list.json").path)
            guard case .damaged = await store.load([String].self, from: "list.json") else { return #expect(Bool(false)) }
            store.save(["new"], as: "list.json")
            store.flush()
            let aside = store.url("list.json.damaged")
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: aside.path)
            #expect(try JSONDecoder().decode([String].self, from: Data(contentsOf: aside)) == ["mine"])
        }
    }
}
