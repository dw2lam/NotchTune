import AppKit
import SwiftUI
import Testing
@testable import NotchTuneApp

/// Every notch section and options card, drawn offscreen.
@MainActor
struct ShelfRenderTests {
    private func fillHistory(_ module: ClipboardHistoryModule) {
        func entry(_ kind: ClipboardEntry.Kind, _ text: String?, _ age: TimeInterval, _ source: String?, paths: [String] = []) -> ClipboardEntry {
            ClipboardEntry(kind: kind, text: text, paths: paths, byteCount: 10, copiedAt: Date(timeIntervalSinceNow: -age), source: source)
        }
        module.add(.init(entry: entry(.text, "npm run build -- --watch", 90000, "com.apple.Terminal")))
        module.add(.init(entry: entry(.files, nil, 9000, "com.apple.finder", paths: ["/Users/Shared/Quarterly report.pdf"])))
        module.add(.init(entry: entry(.color, "#d99f2b", 4000, "com.apple.TextEdit")))
        var picture = entry(.image, nil, 700, "com.apple.Preview")
        picture.picture = .init(hash: "abc", width: 1280, height: 720)
        module.add(.init(entry: picture, png: testPNG(width: 320, height: 180)))
        module.add(.init(entry: entry(.link, "https://developer.apple.com/documentation/swiftui", 300, "com.apple.Safari")))
        module.add(.init(entry: entry(.text, "Thanks for the notes!\nI’ll have a new version for you by Thursday,\nwith the changes we talked about.", 20, "com.apple.mail")))
        module.setPinned(module.list.entries[4], true)
    }

    private func fillShelf(_ module: FileShelfModule, _ rig: ShelfRig) throws {
        module.add(urls: [try rig.file("Contract.pdf"), try rig.file("Photo.png"), try rig.file("Notes.md")])
        module.add(urls: [try rig.file("Presentation final v2.key")])
        module.add([.link("https://www.example.com/article")])
        module.add([.text("Pick up the parcel before six, and ask about the second one that never arrived.")])
        module.setPinned(module.stacks[1], true)
    }

    private func fillDownloads(_ module: DownloadsModule) {
        func item(_ name: String, _ bytes: Int64, _ total: Int64? = nil, _ age: TimeInterval) -> DownloadItem {
            DownloadItem(
                url: URL(fileURLWithPath: "/tmp/Downloads/\(name)"), name: name.replacingOccurrences(of: ".crdownload", with: ""),
                bytes: bytes, totalBytes: total, date: Date(timeIntervalSinceNow: -age), fileNumber: 0
            )
        }
        let done = [item("invoice-2026-12.pdf", 184_000, nil, 700), item("Icons.zip", 5_400_000, nil, 9000), item("talk.mp4", 912_000_000, nil, 90000), item("a.txt", 5, nil, 100_000), item("b.txt", 5, nil, 100_000)]
        module.apply(.init(active: [item("Xcode_27.3.xip.crdownload", 1_200_000_000, 3_100_000_000, 2)], finished: done), now: Date(timeIntervalSinceNow: -2))
        module.apply(.init(active: [item("Xcode_27.3.xip.crdownload", 1_240_000_000, 3_100_000_000, 0)], finished: done), now: Date())
    }

    private func fillSnippets(_ module: SnippetsModule) {
        module.save(Snippet(name: "Address", trigger: ";addr", text: "100 Example Street, Toronto", folder: "Personal"))
        module.save(Snippet(name: "Signature", trigger: ";sig", text: "Best,\nSam", folder: "Mail"))
        module.save(Snippet(name: "Meeting notes", trigger: ";mtg", text: "Notes, {{date}}\n{{cursor}}"))
        module.save(Snippet(name: "", trigger: "omw", text: "On my way!", isOn: false, waitsForSpace: true))
        module.save(Snippet(name: "Bug report", trigger: ";bug", text: "What happened:\nWhat I expected:"))
    }

    private func fillNotes(_ module: NotesModule) {
        let hour: TimeInterval = 3600
        module.add("Send the invoice", isReminder: true, now: Date(timeIntervalSinceNow: -50 * hour))
        module.setDone(module.due[0], true)
        module.add("Dentist", isReminder: true, at: Date(timeIntervalSinceNow: -hour), now: Date(timeIntervalSinceNow: -5 * hour))
        module.add("Check the staging deploy before standup", isReminder: true, at: Date(timeIntervalSinceNow: 20 * hour))
        module.add("Ask about the lease", isReminder: true)
        module.add("Packing list\nPassport, charger, the blue jacket", now: Date(timeIntervalSinceNow: -30 * hour))
        module.add("Checkout feels fast now. Try lazy images on the product grid too, and measure it on a slow connection.", now: Date(timeIntervalSinceNow: -hour))
        module.add("To delete")
        module.delete([module.plain[0].id])
    }

    private struct Page: View {
        let sections: [AnyView]
        var body: some View {
            VStack(spacing: 10) { ForEach(sections.indices, id: \.self) { sections[$0] } }
        }
    }

    private func settings(_ view: some View) -> some View {
        VStack(alignment: .leading, spacing: 0) { view }
            .padding(.horizontal, 16)
            .background(RoundedRectangle(cornerRadius: 14).fill(SettingsTheme.surfaceFill))
            .settingsTheme()
    }

    @Test
    func theShelfReadsAsOnePage() async throws {
        try await withShelfRig { rig in
            let history = ClipboardHistoryModule(context: rig.context, services: rig.services)
            let files = FileShelfModule(context: rig.context, services: rig.services, thumbnailer: { _ in nil }, discard: { _ in })
            let downloads = DownloadsModule(context: rig.context, feed: .init(subscribe: { _, _ in nil }, unsubscribe: { _ in }))
            let snippets = SnippetsModule(context: rig.context, services: rig.services, replay: { _ in })
            let modules: [any ToolModule] = [history, files, downloads, snippets]

            // Off: nothing to say yet.
            history.start()
            files.start()
            snippets.start()
            await history.waitUntilLoaded()
            await files.waitUntilLoaded()
            await snippets.waitUntilLoaded()
            let empty = try renderToolView(Page(sections: modules.compactMap { $0.notchSection(isLive: false) }), name: "shelf-empty")
            #expect(empty.height > 200 && empty.height < 520)

            fillHistory(history)
            _ = await history.thumbnail(history.list.entries[2])
            try fillShelf(files, rig)
            downloads.start()
            downloads.follow(rig.folder.appendingPathComponent("Nothing here"))
            fillDownloads(downloads)
            fillSnippets(snippets)
            for (name, module) in zip(["clipboard", "files", "downloads", "snippets"], modules) {
                let section = try #require(module.notchSection(isLive: false))
                let size = try renderToolView(section, name: "shelf-\(name)")
                #expect(size.height > 60 && size.height < 480, "\(name) \(size)")
                try renderToolView(section.environment(\.shelfRevealsActions, true), name: "shelf-\(name)-hover")
            }
            try renderToolView(Page(sections: modules.compactMap { $0.notchSection(isLive: false) }), name: "shelf-page")
            try renderToolView(ClipboardSection(module: history, isLive: false, previewed: history.list.entries[0].id), name: "shelf-clipboard-preview")
            let stack = try #require(files.stacks.first { $0.items.count > 1 })
            try renderToolView(FileShelfSection(module: files, isLive: false, opened: stack.id), name: "shelf-files-stack")
            for module in modules { module.stop() }
        }
    }

    @Test
    func notesReadAsPartOfThePage() async throws {
        try await withShelfRig { rig in
            let notes = NotesModule(context: rig.context, services: rig.services, alerts: NoteAlerts(schedule: { _ in }, cancel: { _ in }))
            notes.start()
            await notes.waitUntilLoaded()
            #expect(try renderToolView(NotesSection(module: notes, isLive: false), name: "shelf-notes-empty").height < 125)
            fillNotes(notes)
            let short = try renderToolView(NotesSection(module: notes, isLive: false), name: "shelf-notes")
            #expect(short.height > 200 && short.height < 420)
            let long = notes.plain[0]
            let all = try renderToolView(
                NotesSection(module: notes, isLive: false, draft: "Water the plants", isReminder: true, showsDone: true, opened: long.id)
                    .environment(\.shelfRevealsActions, true),
                name: "shelf-notes-all"
            )
            #expect(all.height > short.height)
            notes.stop()
        }
    }

    @Test
    func optionsFitTheirCard() async throws {
        try await withShelfRig { rig in
            let snippets = SnippetsModule(context: rig.context, services: rig.services, replay: { _ in })
            let modules: [any ToolModule] = [
                NotesModule(context: rig.context, services: rig.services, alerts: NoteAlerts(schedule: { _ in }, cancel: { _ in })),
                ClipboardHistoryModule(context: rig.context, services: rig.services),
                FileShelfModule(context: rig.context, services: rig.services, thumbnailer: { _ in nil }, discard: { _ in }),
                DownloadsModule(context: rig.context, feed: .init(subscribe: { _, _ in nil }, unsubscribe: { _ in })),
                snippets,
                ClipboardAutoClearModule(context: rig.context, services: rig.services),
                PlainPasteModule(context: rig.context, services: rig.services),
                CleanLinksModule(context: rig.context, services: rig.services),
                FinderShortcutsModule(
                    context: rig.context, services: rig.services, focus: { _ in .elsewhere }, currentFolder: { nil }
                ),
            ]
            for module in modules { module.start() }
            await snippets.waitUntilLoaded()
            fillSnippets(snippets)
            for module in modules {
                let view = try #require(module.settingsView, "\(module.id)")
                let size = try renderToolView(settings(view), name: "settings-\(module.id.rawValue)", width: 560)
                #expect(size.height > 60, "\(module.id)")
            }
            try renderToolView(
                settings(SnippetsSettings(module: snippets, editing: snippets.library.snippets[1])),
                name: "settings-snippets-editing", width: 560
            )
            for module in modules { module.stop() }
            #expect(!rig.services.watcher.isWatching)
            #expect(rig.taps.allSatisfy { !$0.isRunning })
        }
    }

    @Test
    func namesAreShort() {
        #expect(ShelfText.link("https://www.example.com/a/") == "example.com/a")
        #expect(ShelfText.link("HTTP://Example.com") == "Example.com")
        #expect(ShelfText.link("mailto:a@example.com") == "mailto:a@example.com")
        #expect(ShelfText.link("https://") == "https://")
        #expect(ShelfText.firstLine("\n  a\tb\nc") == "a b")
        #expect(ShelfMoreButton.rows(4, of: 5) == 5)
        #expect(ShelfMoreButton.rows(4, of: 6) == 4)
        #expect(ShelfMoreButton.rows(4, of: 2) == 4)
    }

    /// Every feature can be turned on and off repeatedly, and leaves
    /// nothing running.
    @Test
    func turningEverythingOffLeavesNothingBehind() async {
        await withShelfRig { rig in
            let modules = ShelfTools.modules(rig.context, services: rig.services)
            #expect(Set(modules.map(\.id)) == [
                .notes, .clipboardHistory, .fileShelf, .downloads, .snippets, .clipboardAutoClear, .plainPaste, .cleanURL, .finderShortcuts,
            ])
            #expect(!FileManager.default.fileExists(atPath: rig.services.storage.path))
            for _ in 0..<2 {
                for module in modules {
                    module.start()
                    module.start()
                }
                #expect(rig.services.watcher.isWatching)
                for module in modules {
                    module.stop()
                    module.stop()
                }
                #expect(!rig.services.watcher.isWatching)
                #expect(rig.taps.allSatisfy { !$0.isRunning })
                #expect(rig.shortcuts.shortcut("plainPaste.paste") == nil)
                #expect(modules.allSatisfy { $0.closedActivity == nil })
            }
        }
    }
}
