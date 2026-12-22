// Ported from Vorssaint (Services/Media/MediaService.swift, UI/Media), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum MediaOperation: String, CaseIterable, Sendable {
    case image, text, video, gif, sound

    var title: String {
        switch self {
        case .image: "Convert"
        case .text: "Read Text"
        case .video: "Convert"
        case .gif: "Make GIF"
        case .sound: "Get Sound"
        }
    }

    func takes(_ kind: MediaKind) -> Bool {
        switch self {
        case .image, .text: kind == .image
        case .video, .gif: kind == .video
        case .sound: kind == .video || kind == .sound
        }
    }
}

enum MediaKind: Sendable {
    case image, video, sound

    init?(_ url: URL) {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return nil }
        if type.conforms(to: .image) { self = .image }
        else if type.conforms(to: .movie) { self = .video }
        else if type.conforms(to: .audio) { self = .sound }
        else { return nil }
    }

    var symbol: String {
        switch self {
        case .image: "photo"
        case .video: "film"
        case .sound: "waveform"
        }
    }
}

struct MediaItem: Identifiable, Equatable {
    enum State: Equatable {
        case waiting
        case working(Double)
        case done(URL, Int64)
        case failed(String)
    }

    let id = UUID()
    let url: URL
    let kind: MediaKind
    let size: Int64
    var trim: MediaTrim?
    var state = State.waiting
}

/// The files, the options and the work of the media window.
@MainActor
@Observable
final class MediaToolsModel {
    private(set) var items: [MediaItem] = []
    var operation = MediaOperation.image
    var image: MediaImageOptions { didSet { save() } }
    var video: MediaVideoOptions { didSet { save() } }
    var gif: MediaGIFOptions { didSet { save() } }
    var soundFormat: MediaSoundFormat { didSet { save() } }
    var folder: URL? { didSet { save() } }
    var revealsWhenDone: Bool { didSet { save() } }
    private(set) var isRunning = false
    @ObservationIgnored private let saved: CaptureDefaults
    @ObservationIgnored let outlet: CaptureOutlet
    @ObservationIgnored private var cancelled = CaptureFlag()
    @ObservationIgnored private var work: Task<Void, Never>?

    init(saved: CaptureDefaults, outlet: CaptureOutlet = .live) {
        self.saved = saved
        self.outlet = outlet
        var image = MediaImageOptions()
        image.format = saved.choice("imageFormat", .jpeg)
        image.quality = saved.number("imageQuality", 0.75, of: MediaImageOptions.qualities)
        image.resize = saved.choice("imageResize", .none)
        image.side = saved.number("imageSide", 1920, of: MediaImageOptions.sides)
        image.stripsMetadata = saved.bool("stripsMetadata", false)
        image.watermark = saved.text("watermark", "")
        image.place = saved.choice("watermarkPlace", .bottomRight)
        image.opacity = saved.number("watermarkOpacity", 0.5, of: MediaImageOptions.opacities)
        self.image = image
        var video = MediaVideoOptions()
        video.container = saved.choice("videoContainer", .mp4)
        video.codec = saved.choice("videoCodec", .h264)
        video.quality = saved.choice("videoQuality", .balanced)
        video.maxSide = saved.number("videoSide", 0, of: MediaVideoOptions.sides)
        video.maxFrameRate = saved.number("videoFrameRate", 0, of: MediaVideoOptions.frameRates)
        video.targetMB = saved.number("videoTarget", 25, of: MediaVideoOptions.targets)
        video.keepsSound = saved.bool("videoSound", true)
        self.video = video
        var gif = MediaGIFOptions()
        gif.width = saved.number("gifWidth", 640, of: MediaGIFOptions.widths)
        gif.frameRate = saved.number("gifFrameRate", 12, of: MediaGIFOptions.frameRates)
        gif.loops = saved.bool("gifLoops", true)
        self.gif = gif
        soundFormat = saved.choice("soundFormat", .m4a)
        folder = saved.folder("folder")
        revealsWhenDone = saved.bool("reveals", true)
    }

    private func save() {
        saved.set("imageFormat", image.format.rawValue)
        saved.set("imageQuality", image.quality)
        saved.set("imageResize", image.resize.rawValue)
        saved.set("imageSide", image.side)
        saved.set("stripsMetadata", image.stripsMetadata)
        saved.set("watermark", image.watermark)
        saved.set("watermarkPlace", image.place.rawValue)
        saved.set("watermarkOpacity", image.opacity)
        saved.set("videoContainer", video.container.rawValue)
        saved.set("videoCodec", video.codec.rawValue)
        saved.set("videoQuality", video.quality.rawValue)
        saved.set("videoSide", video.maxSide)
        saved.set("videoFrameRate", video.maxFrameRate)
        saved.set("videoTarget", video.targetMB)
        saved.set("videoSound", video.keepsSound)
        saved.set("gifWidth", gif.width)
        saved.set("gifFrameRate", gif.frameRate)
        saved.set("gifLoops", gif.loops)
        saved.set("soundFormat", soundFormat.rawValue)
        saved.set("folder", folder?.path)
        saved.set("reveals", revealsWhenDone)
    }

    // MARK: Files

    /// What can be done with the files that are here.
    var operations: [MediaOperation] {
        MediaOperation.allCases.filter { operation in items.contains { operation.takes($0.kind) } }
    }

    var ready: [MediaItem] { items.filter { operation.takes($0.kind) } }

    /// Adds the files it can read; false when there were none.
    @discardableResult
    func add(_ urls: [URL]) -> Bool {
        guard !isRunning else { return false }
        let before = items.count
        for url in urls where url.isFileURL && !items.contains(where: { $0.url == url }) {
            if let kind = MediaKind(url) { items.append(MediaItem(url: url, kind: kind, size: MediaFiles.size(url))) }
        }
        fixOperation()
        return items.count > before
    }

    func remove(_ id: MediaItem.ID) {
        guard !isRunning else { return }
        items.removeAll { $0.id == id }
        fixOperation()
    }

    func clear() {
        guard !isRunning else { return }
        items = []
    }

    func setTrim(_ trim: MediaTrim?, for id: MediaItem.ID) {
        update(id) {
            $0.trim = trim
            $0.state = .waiting
        }
    }

    private func fixOperation() {
        if let first = operations.first, !operations.contains(operation) { operation = first }
    }

    private func update(_ id: MediaItem.ID, _ change: (inout MediaItem) -> Void) {
        if let index = items.firstIndex(where: { $0.id == id }) { change(&items[index]) }
    }

    // MARK: Work

    /// 0…1 over every file of this run.
    var progress: Double {
        let files = ready
        guard !files.isEmpty else { return 0 }
        return files.reduce(0) { total, item in
            switch item.state {
            case .waiting: total
            case .working(let part): total + part
            case .done, .failed: total + 1
            }
        } / Double(files.count)
    }

    /// One file at a time: the encoders already use the whole Mac.
    func run() {
        guard !isRunning, !ready.isEmpty else { return }
        isRunning = true
        cancelled = CaptureFlag()
        let files = ready
        for file in files { update(file.id) { $0.state = .waiting } }
        let job = job, cancelled = cancelled
        work = Task { [weak self] in
            var made: [URL] = []
            for file in files where !cancelled.isRaised {
                self?.update(file.id) { $0.state = .working(0) }
                let progress = MediaProgress(
                    isCancelled: { cancelled.isRaised }, report: Self.throttled { [weak self] part in self?.show(part, for: file.id) }
                )
                let result = await Task.detached(priority: .utility) { () -> Result<URL, any Error> in
                    do { return .success(try await job(file, progress)) } catch { return .failure(error) }
                }.value
                switch result {
                case .success(let url):
                    made.append(url)
                    self?.update(file.id) { $0.state = .done(url, MediaFiles.size(url)) }
                case .failure(MediaFailure.cancelled):
                    self?.update(file.id) { $0.state = .waiting }
                case .failure(let error):
                    self?.update(file.id) { $0.state = .failed((error as? MediaFailure)?.message ?? "The file couldn't be converted") }
                }
            }
            guard let self else { return }
            isRunning = false
            if revealsWhenDone, !made.isEmpty, !cancelled.isRaised { outlet.reveal(made) }
            onFinish?(made.count, files.count)
        }
    }

    @ObservationIgnored var onFinish: ((_ made: Int, _ of: Int) -> Void)?

    func cancel() { cancelled.raise() }

    func settle() async { await work?.value }

    private func show(_ part: Double, for id: MediaItem.ID) {
        // A late report mustn't undo the result.
        update(id) { if case .working = $0.state { $0.state = .working(part) } }
    }

    /// A hundred updates a file at most, however many frames it has.
    private nonisolated static func throttled(_ show: @escaping @MainActor (Double) -> Void) -> @Sendable (Double) -> Void {
        let last = MediaPercent()
        return { part in
            guard last.advance(to: Int(part * 100)) else { return }
            Task { @MainActor in show(part) }
        }
    }

    /// The chosen operation with its options as they are now.
    private var job: @Sendable (MediaItem, MediaProgress) async throws -> URL {
        let operation = operation, image = image, video = video, gif = gif, format = soundFormat, folder = CaptureFiles.reachable(folder)
        return { item, progress in
            switch operation {
            case .image: try await MediaImages.convert(item.url, to: folder, options: image, progress: progress)
            case .text: try await Self.text(item.url, to: folder, progress: progress)
            case .video: try await MediaVideos.convert(item.url, to: folder, options: video, trim: item.trim, progress: progress)
            case .gif: try await MediaVideos.gif(item.url, to: folder, options: gif, trim: item.trim, progress: progress)
            case .sound: try await MediaVideos.sound(item.url, to: folder, format: format, trim: item.trim, progress: progress)
            }
        }
    }

    private nonisolated static func text(_ url: URL, to folder: URL?, progress: MediaProgress) async throws -> URL {
        guard let image = CaptureFiles.thumbnail(url, maxPixels: 6000) else { throw MediaFailure.unreadable }
        try progress.check()
        let text: String
        switch TextRecognizer.read(image, options: .init(readsCodes: false)) {
        case .text(let found), .code(let found): text = found
        case .nothing: throw MediaFailure.noText
        }
        try progress.check()
        return try await MediaFiles.make(from: url, in: folder, fileExtension: "txt") { output in
            try Data((text + "\n").utf8).write(to: output)
        }
    }
}

private final class MediaPercent: @unchecked Sendable {
    private let lock = NSLock()
    private var last = -1

    func advance(to value: Int) -> Bool {
        lock.withLock {
            guard value != last else { return false }
            last = value
            return true
        }
    }
}

/// Converts images, video and sound in a window of its own. On but idle it
/// holds one shortcut; the window and its model exist only while open.
@MainActor
@Observable
final class MediaToolsModule: ToolModule {
    static let actions: [(id: String, title: String)] = [("open", "Shortcut")]

    let id = ToolFeatureID.mediaTools
    @ObservationIgnored let context: ToolContext
    @ObservationIgnored private let outlet: CaptureOutlet
    @ObservationIgnored private let shortcuts: ToolShortcutCenter
    private(set) var model: MediaToolsModel?
    @ObservationIgnored private var window: MediaToolsWindow?

    init(context: ToolContext, outlet: CaptureOutlet = .live, shortcuts: ToolShortcutCenter = .shared) {
        self.context = context
        self.outlet = outlet
        self.shortcuts = shortcuts
    }

    func start() { registerShortcuts() }

    func stop() {
        shortcuts.removeAll(for: id)
        model?.cancel()
        window?.close()
        window = nil
        model = nil
    }

    func registerShortcuts() {
        shortcuts.set("\(id.rawValue).open", ToolShortcutCenter.saved(id, "open", in: context.defaults)) { [weak self] in
            self?.context.closeNotch()
            self?.open()
        }
    }

    var tiles: [ToolTile] {
        [ToolTile(id: "media.open", feature: id, title: "Convert Media", symbol: "photo.stack") { [weak self] in self?.open() }]
    }

    var closedActivity: ToolClosedActivity? {
        guard let model, model.isRunning else { return nil }
        return ToolClosedActivity(
            feature: id, symbol: "photo.stack", text: "\(Int(model.progress * 100))%", progress: model.progress, priority: .progress
        )
    }

    var settingsView: AnyView? { AnyView(MediaToolsSettings(module: self)) }

    static func summary(made: Int, of count: Int) -> String {
        if made == 0 { return count == 1 ? "The file couldn't be converted." : "The files couldn't be converted." }
        if made < count { return "Converted \(made) of \(count) files." }
        return made == 1 ? "Converted 1 file." : "Converted \(made) files."
    }

    /// The model, made on first use. It outlives the window while it works.
    func prepare() -> MediaToolsModel {
        if let model { return model }
        let model = MediaToolsModel(saved: CaptureDefaults(defaults: context.defaults, feature: id), outlet: outlet)
        model.onFinish = { [weak self] made, count in
            guard let self, window == nil else { return }
            // Finished behind a closed window: say so, then let go.
            if count > 0 { context.notice(Self.summary(made: made, of: count)) }
            self.model = nil
        }
        self.model = model
        return model
    }

    func open() {
        if let window { return window.show() }
        let window = MediaToolsWindow(model: prepare())
        window.onClose = { [weak self] in
            self?.window = nil
            if self?.model?.isRunning == false { self?.model = nil }
        }
        self.window = window
        window.show()
    }
}

struct MediaToolsSettings: View {
    let module: MediaToolsModule

    var body: some View {
        CaptureShortcutRows(feature: .mediaTools, actions: MediaToolsModule.actions, defaults: module.context.defaults, onChange: module.registerShortcuts)
        SettingsRowDivider()
        SettingsRow("Convert files", subtitle: "Images, video and sound, on this Mac. Your originals are never changed.") {
            Button("Open…", action: module.open)
                .accessibilityLabel("Open Media Tools")
        }
    }
}
