import AppKit
import Testing
@testable import NotchTuneApp

@MainActor
struct DownloadsTests {
    private func item(_ name: String, bytes: Int64 = 10, number: UInt64 = 1, at date: Date = Date()) -> DownloadItem {
        DownloadItem(
            url: URL(fileURLWithPath: "/tmp/\(name)"), name: DownloadFiles.isPartial(name) ? DownloadFiles.finalName(ofPartial: name) : name,
            bytes: bytes, date: date, fileNumber: number
        )
    }

    @Test(arguments: [
        ("report.pdf.crdownload", "report.pdf"), ("a.zip.part", "a.zip"), ("movie.mov.download", "movie.mov"),
        ("Unconfirmed 123456.crdownload", "Download"),
    ])
    func partialNamesAreTidied(partial: String, name: String) {
        #expect(DownloadFiles.isPartial(partial))
        #expect(DownloadFiles.finalName(ofPartial: partial) == name)
        #expect(!DownloadFiles.isPartial(name))
    }

    @Test
    func aFolderIsSortedIntoInProgressAndDone() async throws {
        try await withShelfRig { rig in
            try rig.file("Downloads/report.pdf.crdownload", "12345")
            // Firefox's placeholder isn't a finished file.
            try rig.file("Downloads/song.mp3", "")
            try rig.file("Downloads/song.mp3.part", "123")
            try rig.file("Downloads/done.txt", "done")
            try rig.file("Downloads/.hidden", "x")
            // Safari's package knows the size to come.
            try rig.file("Downloads/clip.mov.download/clip.mov", "1234567890")
            let note = try PropertyListSerialization.data(
                fromPropertyList: ["DownloadEntryProgressTotalToLoad": 40], format: .xml, options: 0
            )
            try note.write(to: rig.folder.appendingPathComponent("Downloads/clip.mov.download/Info.plist"))
            let old = try rig.file("Downloads/abandoned.zip.crdownload", "x")
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3 * 86400)], ofItemAtPath: old.path)

            let scan = DownloadFiles.scan(rig.folder.appendingPathComponent("Downloads"))
            #expect(Set(scan.active.map(\.name)) == ["report.pdf", "song.mp3", "clip.mov"])
            #expect(scan.finished.map(\.name) == ["done.txt"])
            let clip = try #require(scan.active.first { $0.name == "clip.mov" })
            #expect(clip.bytes == 10 && clip.fraction == 0.25)
            #expect(DownloadFiles.growingFile(of: clip).lastPathComponent == "clip.mov")
            #expect(DownloadFiles.scan(rig.folder.appendingPathComponent("nowhere")).isUnreadable)
        }
    }

    @Test
    func aRenamedPartialIsDoneAndADeletedOneCancelled() {
        let before = [item("a.pdf.crdownload", number: 7), item("b.zip.part", bytes: 50, number: 8), item("c.dmg.crdownload", number: 9)]
        let renamed = item("a (1).pdf", number: 7), copied = item("b.zip", bytes: 60, number: 99)
        let scan = DownloadScan(active: [], finished: [renamed, copied, item("other.txt", number: 3)])
        #expect(DownloadFiles.completed(from: before, in: scan) == [renamed, copied])
        #expect(DownloadFiles.completed(from: before, in: DownloadScan(active: before)).isEmpty)
    }

    @Test
    func speedIsSmoothed() {
        var rate = DownloadRate()
        let start = Date()
        rate.note(0, at: start)
        #expect(rate.bytesPerSecond == 0)
        rate.note(1000, at: start.addingTimeInterval(1))
        #expect(rate.bytesPerSecond == 1000)
        rate.note(1000, at: start.addingTimeInterval(2))
        #expect(rate.bytesPerSecond == 600)
        // Started over.
        rate.note(10, at: start.addingTimeInterval(3))
        #expect(rate.bytesPerSecond == 600)
    }

    private func module(_ rig: ShelfRig) -> DownloadsModule {
        DownloadsModule(context: rig.context, feed: .init(subscribe: { _, _ in nil }, unsubscribe: { _ in }))
    }

    @Test
    func nothingIsWatchedUntilAFolderIsChosen() async {
        await withShelfRig { rig in
            let module = module(rig)
            module.start()
            #expect(module.folder == nil && module.closedActivity == nil)
            module.stop()
        }
    }

    @Test
    func aDownloadIsFollowedFromStartToFinish() async throws {
        try await withShelfRig { rig in
            let folder = rig.folder.appendingPathComponent("Downloads")
            try rig.file("Downloads/old.txt", "old")
            let module = module(rig)
            module.start()
            module.follow(folder)
            #expect(await rig.wait { module.scan.finished.count == 1 })
            #expect(module.justFinished == nil)

            let partial = try rig.file("Downloads/big.iso.crdownload", "12345")
            #expect(await rig.wait { module.scan.active.count == 1 })
            #expect(module.closedActivity?.symbol == "arrow.down.circle")
            // Growth is noticed through the file's own events.
            let handle = try FileHandle(forWritingTo: partial)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(repeating: 1, count: 100))
            try handle.close()
            #expect(await rig.wait { module.scan.active.first?.bytes == 105 })

            try FileManager.default.moveItem(at: partial, to: folder.appendingPathComponent("big.iso"))
            #expect(await rig.wait { module.justFinished?.name == "big.iso" })
            #expect(module.closedActivity?.text == "Done")
            module.showsInNotch = false
            #expect(module.closedActivity == nil)

            module.stop()
            #expect(module.scan == DownloadScan() && module.folder == nil)
            try rig.file("Downloads/later.txt")
            try await Task.sleep(for: .milliseconds(500))
            #expect(module.scan == DownloadScan())

            // The folder is remembered.
            module.start()
            #expect(module.folder?.resolvingSymlinksInPath().path == folder.path)
            #expect(await rig.wait { module.scan.finished.count == 3 })
            module.stop()
        }
    }

    /// Firefox puts its part beside the last file of that name.
    @Test
    func aCancelledDownloadIsntTheFileThatWasThere() async {
        await withShelfRig { rig in
            let module = module(rig)
            let now = Date()
            let there = item("report.pdf", bytes: 100, number: 1, at: now.addingTimeInterval(-3600))
            let part = item("report.pdf.part", bytes: 20, number: 2, at: now)
            for isFirstLook in [false, true] {
                if !isFirstLook { module.apply(DownloadScan(finished: [there]), now: now) }
                module.apply(DownloadScan(active: [part], finished: [there]), now: now)
                module.apply(DownloadScan(active: [part], finished: [there]), now: now)
                module.apply(DownloadScan(finished: [there]), now: now)
                #expect(module.justFinished == nil)
                module.stop()
            }
            // Finished, it takes that file's place.
            let new = item("report.pdf", bytes: 150, number: 3, at: now)
            module.apply(DownloadScan(finished: [there]), now: now)
            module.apply(DownloadScan(active: [part], finished: [there]), now: now)
            module.apply(DownloadScan(finished: [new]), now: now)
            #expect(module.justFinished == new)
            module.stop()
        }
    }

    /// On a disk plugged in after NotchTune started, or ejected and back.
    @Test
    func aFolderOnAnotherDiskIsFollowedOnceItsBack() async throws {
        try await withShelfRig { rig in
            let center = NotificationCenter()
            @MainActor func module() -> DownloadsModule {
                DownloadsModule(context: rig.context, feed: .init(subscribe: { _, _ in nil }, unsubscribe: { _ in }), workspaceCenter: center)
            }
            func mount(_ volume: URL) {
                center.post(name: NSWorkspace.didMountNotification, object: nil, userInfo: [NSWorkspace.volumeURLUserInfoKey: volume])
            }
            let folder = rig.folder.appendingPathComponent("Disk/Downloads")
            try rig.file("Disk/Downloads/old.txt")
            let first = module()
            first.start()
            first.follow(folder)
            #expect(await rig.wait { first.scan.finished.count == 1 })
            // Ejected, and back with another file on it.
            try FileManager.default.removeItem(at: rig.folder.appendingPathComponent("Disk"))
            #expect(await rig.wait { first.scan.finished.isEmpty })
            try rig.file("Disk/Downloads/one.txt")
            try rig.file("Disk/Downloads/two.txt")
            mount(rig.folder.appendingPathComponent("Elsewhere"))
            try await Task.sleep(for: .milliseconds(400))
            #expect(first.scan.finished.isEmpty)
            mount(rig.folder.appendingPathComponent("Disk"))
            #expect(await rig.wait { first.scan.finished.count == 2 })
            first.stop()

            // Not there at launch.
            try FileManager.default.removeItem(at: rig.folder.appendingPathComponent("Disk"))
            let second = module()
            second.start()
            #expect(second.folder == nil)
            try rig.file("Disk/Downloads/three.txt")
            mount(rig.folder.appendingPathComponent("Disk"))
            #expect(await rig.wait { second.scan.finished.count == 1 })
            second.stop()
            mount(rig.folder.appendingPathComponent("Disk"))
            #expect(second.folder == nil)
        }
    }

    @Test
    func progressComesFromTheBrowserWhenItSays() async throws {
        try await withShelfRig { rig in
            nonisolated(unsafe) var report: (@MainActor (String, Double?) -> Void)?
            var isSubscribed = false
            let module = DownloadsModule(context: rig.context, feed: .init(
                subscribe: { _, handler in
                    report = handler
                    isSubscribed = true
                    return 1
                },
                unsubscribe: { _ in isSubscribed = false }
            ))
            try rig.file("Downloads/a.zip.crdownload", "123")
            module.start()
            module.follow(rig.folder.appendingPathComponent("Downloads"))
            #expect(await rig.wait { module.scan.active.count == 1 })
            #expect(module.closedActivity?.progress == nil)
            // Chrome reports the final name, Safari the package.
            report?(module.scan.active[0].url.deletingLastPathComponent().appendingPathComponent("a.zip").path, 0.429)
            #expect(module.closedActivity?.text == "42%")
            module.stop()
            #expect(!isSubscribed)
        }
    }

    @Test
    func aStalledDownloadLeavesTheClosedNotch() async {
        await withShelfRig { rig in
            let module = module(rig)
            let now = Date()
            module.apply(DownloadScan(active: [item("a.zip.part", at: now.addingTimeInterval(-300))]), now: now)
            #expect(module.closedActivity == nil)
            #expect(module.detail(module.scan.active[0]).hasSuffix("Paused"))
        }
    }
}
