import SwiftUI
import Foundation
import Testing
@testable import NotchTuneApp

@MainActor
struct MessagingDownloadsTests {
    private func mark(_ app: String, daysAgo: Double = 20) -> String {
        "0083;\(String(Int(Date().timeIntervalSince1970 - daysAgo * 86_400), radix: 16));\(app);\(UUID().uuidString)"
    }

    @discardableResult
    func chatFile(_ lab: AppToolLab, _ name: String, app: String = "WhatsApp", daysAgo: Double = 20, text: String? = nil) throws -> String {
        let path = try lab.file("home/Downloads/" + name, text: text ?? name)
        lab.quarantine(path, mark(app, daysAgo: daysAgo))
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-daysAgo * 86_400)], ofItemAtPath: path)
        return path
    }

    @Test func onlyChatAppsByTheirExactName() {
        #expect(ChatFiles.origin(Data("0083;65a1b2c3;\u{200E}WhatsApp;X".utf8))?.app == "WhatsApp")
        #expect(ChatFiles.origin(Data("0083;65a1b2c3;Telegram Desktop;".utf8))?.app == "Telegram")
        for other in ["0083;65a1b2c3;Safari;X", "0083;65a1b2c3;WhatsApp Cleaner;X", "0083", "", "a;b;;c"] {
            #expect(ChatFiles.origin(Data(other.utf8)) == nil)
        }
        #expect(ChatFiles.kind("a.HEIC") == .image && ChatFiles.kind("a.mp4") == .video && ChatFiles.kind("a.opus") != .image)
        #expect(ChatFiles.kind("a.pdf") == .document && ChatFiles.kind("a.zip") == .archive && ChatFiles.kind("noext") == .other)
    }

    @Test func listsOnlyPlainFilesInDownloads() throws {
        let lab = try AppToolLab()
        try chatFile(lab, "photo.jpg")
        try chatFile(lab, "half.part")
        try chatFile(lab, ".hidden.jpg")
        try chatFile(lab, "sub/deep.jpg")
        try chatFile(lab, "web.jpg", app: "Safari")
        try lab.file("home/Downloads/mine.jpg")
        try lab.link("home/Downloads/link.jpg", to: lab.home + "/Downloads/photo.jpg")
        #expect(ChatFiles.scan(home: lab.home).map(\.name) == ["photo.jpg"])
        #expect(ChatFiles.read(lab.home + "/Downloads/../Downloads/photo.jpg", home: lab.home) == nil)
    }

    @Test func suggestsOldMediaAndMovesOnConfirmation() async throws {
        let lab = try AppToolLab()
        let old = try chatFile(lab, "old.jpg")
        try chatFile(lab, "new.jpg", daysAgo: 1)
        try chatFile(lab, "contract.pdf")
        let pinned = try chatFile(lab, "pinned.jpg")
        let model = MessagingDownloadsModel(services: lab.services, options: lab.options(.messagingDownloads))
        model.load()
        await waitUntil("listed") { model.hasLoaded }
        #expect(model.selected == [old, pinned])
        model.toggleKept(try #require(model.files.first { $0.path == pinned }))
        #expect(model.selected == [old])
        model.confirm()
        #expect(lab.events("trash").isEmpty)
        model.confirming = .trash
        model.confirm()
        await waitUntil("moved") { model.outcome != nil && !model.files.contains { $0.path == old } }
        #expect(lab.events("trash") == ["home/Downloads/old.jpg"])
        model.undo()
        await waitUntil("back") { model.files.contains { $0.path == old } }
        #expect(MessagingDownloadsModel(services: lab.services, options: lab.options(.messagingDownloads)).kept.count == 1)
    }

    /// macOS may number the disk differently after a restart.
    @Test func whatYouKeepStaysKeptAfterARestart() async throws {
        let lab = try AppToolLab()
        let photo = try chatFile(lab, "photo.jpg")
        let identity = try #require(SafePath.identity(photo))
        lab.options(.messagingDownloads).set("kept", ["\(identity.device + 1):\(identity.inode)"])
        let model = MessagingDownloadsModel(services: lab.services, options: lab.options(.messagingDownloads))
        model.load()
        await waitUntil("listed") { model.hasLoaded }
        let file = try #require(model.files.first)
        #expect(model.isKept(file) && model.selected.isEmpty)
        model.toggleKept(file)
        #expect(!model.isKept(file) && model.kept.isEmpty)
    }

    @Test func organizingNeverOverwrites() throws {
        let lab = try AppToolLab()
        try lab.file("home/Downloads/WhatsApp/photo.jpg", text: "another photo")
        try chatFile(lab, "photo.jpg", text: "a photo")
        try chatFile(lab, "copy.jpg", text: "another photo")
        let worker = ChatFileWorker(services: lab.services)
        let outcome = worker.organize(ChatFiles.scan(home: lab.home))
        #expect(outcome.organized == 1 && outcome.trashed == 1 && outcome.kept.isEmpty)
        #expect(try String(contentsOfFile: lab.home + "/Downloads/WhatsApp/photo.jpg", encoding: .utf8) == "another photo")
        #expect(try String(contentsOfFile: lab.home + "/Downloads/WhatsApp/photo 2.jpg", encoding: .utf8) == "a photo")
        #expect(lab.events("trash") == ["home/Downloads/copy.jpg"])
        #expect(worker.undo(outcome.moves) == 0)
        #expect(lab.exists("home/Downloads/photo.jpg") && lab.exists("home/Downloads/copy.jpg"))
    }

    @Test func aChangedFileOrALinkedFolderIsLeftAlone() throws {
        let lab = try AppToolLab()
        let path = try chatFile(lab, "photo.jpg")
        let files = ChatFiles.scan(home: lab.home)
        try lab.file("elsewhere/x")
        try lab.link("home/Downloads/WhatsApp", to: lab.root + "/elsewhere")
        let worker = ChatFileWorker(services: lab.services)
        #expect(worker.organize(files).kept == ["photo.jpg"])
        try Data("edited just now".utf8).write(to: URL(fileURLWithPath: path))
        #expect(worker.trash(files).kept == ["photo.jpg"])
        #expect(SafePath.exists(path))
    }

    @Test func itDraws() async throws {
        let lab = try AppToolLab()
        let model = MessagingDownloadsModel(services: lab.services, options: lab.options(.messagingDownloads))
        model.load()
        await waitUntil("listed") { model.hasLoaded }
        try renderWindow(AnyView(MessagingDownloadsView(model: model)), name: "messaging-empty")
        for (name, app, days) in [("WhatsApp Image 2026-11-02.jpeg", "WhatsApp", 40.0), ("Clip from Sunday.mp4", "Telegram", 21), ("Voice note.m4a", "WhatsApp", 12),
                                  ("Lease agreement.pdf", "Signal", 9), ("Whiteboard.heic", "Slack", 1)] {
            try chatFile(lab, name, app: app, daysAgo: days, text: String(repeating: "x", count: 1_200_000))
        }
        model.load()
        await waitUntil("listed again") { model.files.count == 5 }
        model.toggleKept(model.files[4])
        try renderWindow(AnyView(MessagingDownloadsView(model: model)), name: "messaging-list")
        model.confirming = .organize
        try renderWindow(AnyView(MessagingDownloadsView(model: model)), name: "messaging-organize")
        try renderSettings(AnyView(MessagingDownloadsSettings(model: model)), name: "messaging")
    }
}
