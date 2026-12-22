import AppKit
import Testing
@testable import NotchTuneApp

@MainActor
struct FileShelfTests {
    final class Discarded: @unchecked Sendable {
        private let lock = NSLock()
        private var urls: [URL] = []
        func add(_ url: URL) { lock.withLock { urls.append(url) } }
        var all: [URL] { lock.withLock { urls } }
    }

    private func module(_ rig: ShelfRig, _ discarded: Discarded = Discarded()) async -> FileShelfModule {
        let module = FileShelfModule(
            context: rig.context, services: rig.services, thumbnailer: { _ in nil }, discard: { discarded.add($0) }
        )
        module.start()
        await module.waitUntilLoaded()
        return module
    }

    private let day: TimeInterval = 86400

    private func text(_ text: String, _ stack: UUID? = nil, pinned: Bool = false, at date: Date = Date()) -> ShelfItem {
        ShelfItem(content: .text(text), addedAt: date, isPinned: pinned, stack: stack)
    }

    @Test
    func newItemsLeadAndRepeatsMoveUp() {
        let old = [text("a", pinned: true), text("b"), text("c")]
        let result = ShelfList.adding([text("a"), text("d"), text("d")], to: old)
        #expect(result.map(\.title) == ["a", "d", "b", "c"])
        #expect(result[0].id == old[0].id && result[0].isPinned)
    }

    @Test
    func theLimitDropsTheOldestUnpinned() {
        var old = (0..<ShelfList.maxItems).map { text("\($0)") }
        old[old.count - 1].isPinned = true
        let result = ShelfList.adding([text("new")], to: old)
        #expect(result.count == ShelfList.maxItems)
        #expect(result.first?.title == "new")
        #expect(result.last?.isPinned == true)
        #expect(!result.contains { $0.title == "\(ShelfList.maxItems - 2)" })
    }

    @Test
    func droppedTogetherMeansOneStackAndPinsLead() {
        let stack = UUID()
        let stacks = ShelfList.stacks([text("a"), text("b", stack), text("c", stack), text("d", pinned: true)])
        #expect(stacks.map(\.items.count) == [1, 1, 2])
        #expect(stacks[0].title == "d")
        #expect(stacks[2].title == "2 items")
    }

    @Test
    func onlyUnpinnedItemsExpire() {
        let now = Date()
        let old = now.addingTimeInterval(-3 * 86400)
        let items = [text("new", at: now), text("old", at: old), text("kept", pinned: true, at: old)]
        #expect(ShelfList.expired(items, days: 1, now: now).map(\.title) == ["old"])
        #expect(ShelfList.expired(items, days: 0, now: now).isEmpty)
    }

    @Test
    func aDropIsFilesOrLinksOrText() async throws {
        try await withShelfRig { rig in
            let files = [try rig.file("a.txt"), try rig.file("b.txt")]
            rig.pasteboard.clearContents()
            rig.pasteboard.writeObjects(files as [NSURL])
            #expect(ShelfList.contents(of: rig.pasteboard).count == 2)
            rig.pasteboard.clearContents()
            rig.pasteboard.writeObjects([NSURL(string: "https://example.com/a")!])
            #expect(ShelfList.contents(of: rig.pasteboard) == [.link("https://example.com/a")])
            rig.copy("https://example.com/b")
            #expect(ShelfList.contents(of: rig.pasteboard) == [.link("https://example.com/b")])
            rig.copy("some text")
            #expect(ShelfList.contents(of: rig.pasteboard) == [.text("some text")])
            rig.copy("hunter2", marks: [PasteboardMark.concealed])
            #expect(ShelfList.contents(of: rig.pasteboard).isEmpty)
            rig.copy("  \n")
            #expect(ShelfList.contents(of: rig.pasteboard).isEmpty)
        }
    }

    @Test
    func theShelfComesBackAndFollowsRenamedFiles() async throws {
        try await withShelfRig { rig in
            let first = await module(rig)
            let url = try rig.file("draft.txt")
            let doomed = try rig.file("doomed.txt")
            rig.pasteboard.clearContents()
            rig.pasteboard.writeObjects([url, doomed] as [NSURL])
            #expect(first.accept(rig.pasteboard))
            #expect(first.stacks.count == 1)
            first.stop()
            #expect(first.items.isEmpty)

            let renamed = rig.folder.appendingPathComponent("final.txt")
            try FileManager.default.moveItem(at: url, to: renamed)
            try FileManager.default.removeItem(at: doomed)

            let second = await module(rig)
            await second.refresh()
            #expect(second.items.first?.path == renamed.path)
            #expect(second.missing == [second.items[1].id])
            #expect(second.writers(second.items).count == 1)
            second.stop()
        }
    }

    @Test
    func draggingOutRemovesWhatWasTaken() async {
        await withShelfRig { rig in
            let module = await module(rig)
            module.add([.text("one")])
            module.add([.text("two")])
            module.dragFinished(module.stacks[0], [])
            #expect(module.items.count == 2)
            module.dragFinished(module.stacks[0], .copy)
            #expect(module.items.map(\.title) == ["one"])
            module.setPinned(module.stacks[0], true)
            module.dragFinished(module.stacks[0], .copy)
            #expect(module.items.count == 1)
            module.clear()
            #expect(module.items.count == 1)
            module.setPinned(module.stacks[0], false)
            module.removesAfterDrag = false
            module.dragFinished(module.stacks[0], .move)
            #expect(module.items.count == 1)
            #expect(module.dragOperations.contains(.move))
            module.dragsCopies = true
            #expect(module.dragOperations == .copy)
            module.stop()
        }
    }

    /// Its disk was ejected, so it never went along with the rest.
    @Test
    func draggingOutKeepsWhatWasntThereToTake() async throws {
        try await withShelfRig { rig in
            let module = await module(rig)
            let here = try rig.file("here.txt"), away = try rig.file("away.txt")
            module.add(urls: [here, away])
            try FileManager.default.removeItem(at: away)
            await module.refresh()
            #expect(module.stacks.count == 1 && module.missing.count == 1)
            module.dragFinished(module.stacks[0], .copy)
            #expect(module.items.map(\.title) == ["away.txt"])
            module.stop()
        }
    }

    @Test
    func copyingAMissingFileLeavesTheClipboardAlone() async throws {
        try await withShelfRig { rig in
            let module = await module(rig)
            let file = try rig.file("gone.txt")
            module.add(urls: [file])
            try FileManager.default.removeItem(at: file)
            await module.refresh()
            rig.copy("mine")
            await module.copy(module.stacks[0].items)
            #expect(rig.pasteboard.string(forType: .string) == "mine")
            #expect(!ShelfMenuItem.items(for: module.stacks[0], module: module).contains { $0.title == "Copy" })
            module.stop()
        }
    }

    /// Other disks have a Trash of their own, by another name.
    @Test(arguments: [".Trash", ".Trashes/501"])
    func aFileInTheTrashIsGone(trash: String) async throws {
        try await withShelfRig { rig in
            let file = try rig.file("note.txt")
            let content = ShelfList.file(file)
            #expect(ShelfList.locate(content).exists)
            let bin = rig.folder.appendingPathComponent(trash, isDirectory: true)
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: file, to: bin.appendingPathComponent("note.txt"))
            #expect(!ShelfList.locate(content).exists)
        }
    }

    @Test
    func removingForgetsFilesButDiscardsTheShelfsOwn() async throws {
        try await withShelfRig { rig in
            let discarded = Discarded()
            let module = await module(rig, discarded)
            let mine = try rig.file("mine.txt")
            let received = try rig.file("Store/Files/Received/x/photo.txt")
            module.add(urls: [mine])
            #expect(!module.clearsOwnFiles)
            module.add(urls: [received])
            #expect(module.clearsOwnFiles)
            module.clear()
            #expect(await rig.wait { discarded.all.count == 1 })
            #expect(discarded.all == [received])
            #expect(FileManager.default.fileExists(atPath: mine.path))
            module.stop()
        }
    }

    /// The app it was dropped on may only have the path: a terminal, a mail
    /// being written.
    @Test
    func aReceivedFileOutlivesBeingDraggedOut() async throws {
        try await withShelfRig { rig in
            let discarded = Discarded(), start = Date()
            let module = await module(rig, discarded)
            let first = try rig.file("Store/Files/Received/a/photo.txt")
            let second = try rig.file("Store/Files/Received/b/scan.txt")
            module.add(urls: [first])
            module.dragFinished(module.stacks[0], .copy, now: start)
            #expect(module.items.isEmpty)
            await module.refresh(now: start.addingTimeInterval(6 * day))
            module.add(urls: [second])
            module.dragFinished(module.stacks[0], .copy, now: start.addingTimeInterval(6 * day))
            await module.refresh(now: start.addingTimeInterval(6.5 * day))
            #expect(discarded.all.isEmpty)
            await module.refresh(now: start.addingTimeInterval(7.1 * day))
            #expect(discarded.all == [first])
            try FileManager.default.removeItem(at: first)
            await module.refresh(now: start.addingTimeInterval(13.1 * day))
            #expect(discarded.all == [first, second])
            module.stop()
        }
    }

    /// Cleared by age, with nobody there to choose.
    @Test
    func aReceivedFileThatTimesOutWaitsToo() async throws {
        try await withShelfRig { rig in
            let discarded = Discarded(), start = Date()
            let module = await module(rig, discarded)
            let file = try rig.file("Store/Files/Received/a/photo.txt")
            module.add([.file(bookmark: nil, path: file.path)], now: start)
            module.days = 1
            await module.refresh(now: start.addingTimeInterval(2 * day))
            #expect(module.items.isEmpty)
            await module.refresh(now: start.addingTimeInterval(8 * day))
            #expect(discarded.all.isEmpty)
            await module.refresh(now: start.addingTimeInterval(9.1 * day))
            #expect(discarded.all == [file])
            module.stop()
        }
    }

    @Test
    func aDraggedOutFileThatComesBackIsKept() async throws {
        try await withShelfRig { rig in
            let discarded = Discarded(), start = Date()
            let module = await module(rig, discarded)
            let file = try rig.file("Store/Files/Received/a/photo.txt")
            module.add(urls: [file])
            module.dragFinished(module.stacks[0], .copy, now: start)
            module.add(urls: [file])
            await module.refresh(now: start.addingTimeInterval(20 * day))
            #expect(discarded.all.isEmpty && module.items.count == 1)
            // Out again: the wait starts over.
            module.dragFinished(module.stacks[0], .copy, now: start.addingTimeInterval(20 * day))
            await module.refresh(now: start.addingTimeInterval(21 * day))
            #expect(discarded.all.isEmpty)
            await module.refresh(now: start.addingTimeInterval(28 * day))
            #expect(discarded.all == [file])
            module.stop()
        }
    }

    @Test
    func strandedFilesGoAfterAWeekAndNothingElseDoes() async throws {
        try await withShelfRig { rig in
            let discarded = Discarded(), start = Date()
            let module = await module(rig, discarded)
            let received = "Store/Files/Received/"
            let stranded = try rig.file(received + "a/lost.txt")
            // Two of one name, as Myspace's files were carried over.
            let twin = try rig.file(received + "\(UUID().uuidString)/\(UUID().uuidString)/photo.jpg")
            let folder = try rig.file(received + "b/Album/one.jpg").deletingLastPathComponent()
            let listed = try rig.file(received + "c/kept.txt")
            let inside = try rig.file(received + "d/Folder/inside.txt")
            _ = try rig.file(received + "d/.DS_Store")
            let loose = try rig.file(received + "loose.txt")
            let outside = try rig.file("Elsewhere/mine.txt")
            try FileManager.default.createSymbolicLink(
                at: rig.folder.appendingPathComponent(received + "link"), withDestinationURL: outside.deletingLastPathComponent()
            )
            let beside = try rig.file("Store/Files/other/file.txt")
            module.add(urls: [inside])
            // Listed under other letters: the disk doesn't tell them apart.
            module.add([.file(bookmark: nil, path: listed.path.replacingOccurrences(of: "kept", with: "KEPT"))])

            await module.refresh(now: start)
            await module.refresh(now: start.addingTimeInterval(6 * day))
            #expect(discarded.all.isEmpty)
            await module.refresh(now: start.addingTimeInterval(8 * day))
            #expect(Set(discarded.all.map(\.path)) == Set([stranded, twin, folder].map(\.path)))
            for file in [listed, inside, loose, outside, beside] { #expect(FileManager.default.fileExists(atPath: file.path)) }
            module.stop()
        }
    }

    /// With the list unreadable, nobody knows which files are strays.
    @Test
    func nothingIsSweptWhenTheListWasDamaged() async throws {
        try await withShelfRig { rig in
            _ = try rig.file("Store/Files/Received/a/photo.txt")
            _ = try rig.file("Store/Files/shelf.json", "{ nonsense")
            let discarded = Discarded(), start = Date()
            let module = await module(rig, discarded)
            await module.refresh(now: start)
            await module.refresh(now: start.addingTimeInterval(30 * day))
            #expect(discarded.all.isEmpty)
            module.stop()
        }
    }

    /// What Myspace held came without a bookmark.
    @Test
    func aFileWithoutABookmarkGetsOne() async throws {
        try await withShelfRig { rig in
            let module = await module(rig)
            let file = try rig.file("draft.txt")
            module.add([.file(bookmark: nil, path: file.path)])
            await module.refresh()
            let renamed = rig.folder.appendingPathComponent("final.txt")
            try FileManager.default.moveItem(at: file, to: renamed)
            await module.refresh()
            #expect(module.items.first?.path == renamed.path && module.missing.isEmpty)
            module.stop()
        }
    }

    @Test
    func copyingAnItemAndUnstacking() async {
        await withShelfRig { rig in
            let module = await module(rig)
            module.add([.text("one"), .link("https://example.com/")])
            #expect(module.stacks.count == 1)
            await module.copy([module.items[1]])
            #expect(rig.pasteboard.string(forType: .URL) == "https://example.com/")
            module.unstack(module.stacks[0])
            #expect(module.stacks.count == 2)
            module.stacksDrops = false
            module.add([.text("three"), .text("four")])
            #expect(module.stacks.count == 4)
            rig.copy("from the clipboard")
            await module.addClipboard()
            #expect(module.items.first?.title == "from the clipboard")
            module.stop()
            #expect(!module.accept(rig.pasteboard) || module.items.isEmpty)
        }
    }
}
