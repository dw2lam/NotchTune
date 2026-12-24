// Ported from Vorssaint (Services/QuickTools/ScreenshotService.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import SwiftUI

struct ScreenshotOptions: Equatable {
    enum Naming: String, CaseIterable { case date, number }
    enum Corner: String, CaseIterable { case left, right }
    /// Where a screenshot goes by itself. Its thumbnail can still save or
    /// copy it.
    enum Destination: CaseIterable { case folder, clipboard, both, neither }

    var folder: URL?
    var savesFile = true
    var copies = false
    var showsThumbnail = true
    var format = CaptureImageFormat.png
    var quality = 0.9
    var prefix = Self.defaultPrefix
    var naming = Naming.date
    var showsCursor = false
    var windowShadow = true
    var halvesRetina = false
    var hidesNotchTune = true
    var delay = 0
    var corner = Corner.right
    /// Seconds the thumbnail stays; 0 keeps it until it's closed.
    var thumbnailSeconds = 8

    static let defaultPrefix = "Screenshot"
    static let delays = [0, 3, 5, 10]
    static let qualities = [0.6, 0.75, 0.9, 1.0]
    static let thumbnailTimes = [5, 8, 15, 30, 0]
    static var defaultFolder: URL { URL.picturesDirectory.appendingPathComponent("Screenshots", isDirectory: true) }

    init() {}

    init(_ saved: CaptureDefaults) {
        folder = saved.folder("folder")
        savesFile = saved.bool("save", true)
        copies = saved.bool("copy", false)
        showsThumbnail = saved.bool("thumbnail", true)
        format = saved.choice("format", .png)
        quality = saved.number("quality", 0.9, of: Self.qualities)
        prefix = saved.text("prefix", Self.defaultPrefix)
        naming = saved.choice("naming", .date)
        showsCursor = saved.bool("cursor", false)
        windowShadow = saved.bool("shadow", true)
        halvesRetina = saved.bool("halve", false)
        hidesNotchTune = saved.bool("hidesNotchTune", true)
        delay = saved.number("delay", 0, of: Self.delays)
        corner = saved.choice("corner", .right)
        thumbnailSeconds = saved.number("thumbnailSeconds", 8, of: Self.thumbnailTimes)
    }

    func save(_ saved: CaptureDefaults) {
        saved.set("folder", folder?.path)
        saved.set("save", savesFile)
        saved.set("copy", copies)
        saved.set("thumbnail", showsThumbnail)
        saved.set("format", format.rawValue)
        saved.set("quality", quality)
        saved.set("prefix", prefix)
        saved.set("naming", naming.rawValue)
        saved.set("cursor", showsCursor)
        saved.set("shadow", windowShadow)
        saved.set("halve", halvesRetina)
        saved.set("hidesNotchTune", hidesNotchTune)
        saved.set("delay", delay)
        saved.set("corner", corner.rawValue)
        saved.set("thumbnailSeconds", thumbnailSeconds)
    }

    var destination: Destination {
        get {
            switch (savesFile, copies) {
            case (true, false): .folder
            case (false, true): .clipboard
            case (true, true): .both
            case (false, false): .neither
            }
        }
        set {
            savesFile = newValue == .folder || newValue == .both
            copies = newValue == .clipboard || newValue == .both
        }
    }

    /// With saving and copying both off the thumbnail is all there is.
    var needsThumbnail: Bool { showsThumbnail || (!savesFile && !copies) }

    func name(date: Date, number: Int, timeZone: TimeZone = .current) -> String {
        let trimmed = prefix.trimmingCharacters(in: .whitespaces)
        let start = trimmed.isEmpty ? Self.defaultPrefix : trimmed
        switch naming {
        case .date: return "\(start) \(CaptureFiles.timestamp(date, timeZone: timeZone))"
        case .number: return "\(start) \(number)"
        }
    }
}

/// Screenshots of an area, a window or a screen. On but idle it holds its
/// shortcuts and nothing else; pictures are taken one frame at a time.
@MainActor
@Observable
final class ScreenshotModule: ToolModule {
    enum Kind: String { case area, window, screen }

    let id = ToolFeatureID.screenshot
    @ObservationIgnored let context: ToolContext
    @ObservationIgnored private let source: any CaptureStillSource
    @ObservationIgnored let outlet: CaptureOutlet
    @ObservationIgnored private let pick: @MainActor (CaptureSelection.Request, @escaping (CaptureTarget?) -> Void) -> Void
    @ObservationIgnored private let showsWindows: Bool
    @ObservationIgnored private let shortcuts: ToolShortcutCenter
    private var stored: ScreenshotOptions?
    /// When the self-timer goes off.
    private(set) var endsAt: Date?
    /// The last area taken, for "repeat".
    private(set) var lastArea: CaptureArea?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private(set) var thumbnail: CaptureThumbnailController?
    @ObservationIgnored let pins = ScreenshotPins()
    @ObservationIgnored private(set) var editors: [ScreenshotEditorWindow] = []

    static let actions: [(id: String, title: String)] = [
        ("area", "Area shortcut"), ("window", "Window shortcut"), ("screen", "Full screen shortcut"),
        ("repeat", "Same area again shortcut"),
    ]

    init(
        context: ToolContext,
        source: any CaptureStillSource = ScreenStillSource(),
        outlet: CaptureOutlet = .live,
        showsWindows: Bool = true,
        shortcuts: ToolShortcutCenter = .shared,
        pick: @escaping @MainActor (CaptureSelection.Request, @escaping (CaptureTarget?) -> Void) -> Void = CaptureSelection.pick
    ) {
        self.context = context
        self.source = source
        self.outlet = outlet
        self.showsWindows = showsWindows
        self.shortcuts = shortcuts
        self.pick = pick
    }

    private var saved: CaptureDefaults { CaptureDefaults(defaults: context.defaults, feature: id) }

    var options: ScreenshotOptions {
        get { stored ?? ScreenshotOptions(saved) }
        set {
            stored = newValue
            newValue.save(saved)
        }
    }

    // MARK: Module

    func start() {
        stored = ScreenshotOptions(saved)
        registerShortcuts()
    }

    func stop() {
        shortcuts.removeAll(for: id)
        cancel()
        thumbnail?.close()
        thumbnail = nil
        pins.closeAll()
        for editor in editors { editor.closeUnlessEdited() }
        CaptureTemporary.remove(id)
        stored = nil
    }

    func registerShortcuts() {
        for action in Self.actions {
            shortcuts.set("\(id.rawValue).\(action.id)", ToolShortcutCenter.saved(id, action.id, in: context.defaults)) { [weak self] in
                self?.context.closeNotch()
                if action.id == "repeat" { self?.repeatLast() } else if let kind = Kind(rawValue: action.id) { self?.capture(kind) }
            }
        }
    }

    var tiles: [ToolTile] {
        if endsAt != nil {
            return [ToolTile(id: "screenshot.cancel", feature: id, title: "Cancel Timer", symbol: "xmark.circle", isActive: true, closesNotch: false) { [weak self] in self?.cancel() }]
        }
        return [
            ToolTile(id: "screenshot.area", feature: id, title: "Area", symbol: "rectangle.dashed") { [weak self] in self?.capture(.area) },
            ToolTile(id: "screenshot.window", feature: id, title: "Window", symbol: "macwindow") { [weak self] in self?.capture(.window) },
            ToolTile(id: "screenshot.screen", feature: id, title: "Full Screen", symbol: "camera.viewfinder") { [weak self] in self?.capture(.screen) },
        ]
    }

    var closedActivity: ToolClosedActivity? {
        endsAt.map { ToolClosedActivity(feature: id, symbol: "camera.viewfinder", priority: .countdown, endsAt: $0) }
    }

    var settingsView: AnyView? { AnyView(ScreenshotSettings(module: self)) }

    // MARK: Capturing

    /// From a tile or a shortcut.
    func capture(_ kind: Kind) {
        guard context.ensurePermissions(for: id) else { return }
        cancelTimer()
        switch kind {
        case .area, .window:
            let request = CaptureSelection.Request(
                mode: kind == .area ? .area : .window, hidesNotchTune: options.hidesNotchTune, ownTools: ownTools
            )
            pick(request) { [weak self] target in
                if let target { self?.take(target) }
            }
        case .screen:
            if let display = NSScreen.captureUnderPointer?.captureDisplayID { take(.display(display)) }
        }
    }

    func repeatLast() {
        guard let lastArea, CaptureWindows.exists(display: lastArea.display) else { return capture(.area) }
        guard context.ensurePermissions(for: id) else { return }
        cancelTimer()
        take(.area(lastArea))
    }

    func cancel() {
        work?.cancel()
        work = nil
        endsAt = nil
    }

    /// A picture already on its way still arrives.
    private func cancelTimer() {
        if endsAt != nil { cancel() }
    }

    /// The thumbnail and pins stay out of the picture even when NotchTune's
    /// other windows are in it.
    private var ownTools: Set<CGWindowID> {
        let pinned = pins.pins.map(\.windowNumber).filter { $0 > 0 }.map { CGWindowID($0) }
        return Set([thumbnail?.panel.captureID].compactMap { $0 } + pinned)
    }

    func take(_ target: CaptureTarget) {
        if case .area(let area) = target { lastArea = area }
        let options = options
        let stillOptions = CaptureStillOptions(
            showsCursor: options.showsCursor, hidesNotchTune: options.hidesNotchTune, ownTools: ownTools
        )
        let previous = work
        work = Task { [weak self, source] in
            do {
                if options.delay > 0 {
                    self?.endsAt = Date.now.addingTimeInterval(TimeInterval(options.delay))
                    try await Task.sleep(for: .seconds(options.delay), tolerance: .milliseconds(50))
                    self?.endsAt = nil
                }
                let picture = try await source.picture(of: target, options: stillOptions)
                try Task.checkCancellation()
                var isWindow = false
                if case .window = target { isWindow = true }
                let finished = await Self.finish(picture, isWindow: isWindow, options: options)
                // In the order they were taken.
                await previous?.value
                try Task.checkCancellation()
                await self?.deliver(finished, options: options)
            } catch is CancellationError {
                return
            } catch {
                self?.context.notice(CaptureFailure(error).message)
            }
        }
    }

    /// Waits for the picture on its way, for tests.
    func settle() async { await work?.value }

    /// Half size and shadow, off the main actor.
    @concurrent
    private nonisolated static func finish(_ picture: CaptureImage, isWindow: Bool, options: ScreenshotOptions) async -> CaptureImage {
        var result = picture
        if options.halvesRetina, result.scale > 1,
           let small = CaptureFiles.resized(result.image, to: result.pointSize) {
            result = CaptureImage(image: small, scale: 1)
        }
        if isWindow, options.windowShadow { result = CaptureFiles.withWindowShadow(result) }
        return result
    }

    private func deliver(_ picture: CaptureImage, options: ScreenshotOptions) async {
        // Turned off while the picture was on its way.
        guard stored != nil else { return }
        if options.copies { outlet.copyImage(picture) }
        var file: URL?
        if options.savesFile {
            file = await saveOrTell(picture, options: options)
        }
        if options.needsThumbnail {
            showThumbnail(picture, file: file)
        } else if options.savesFile || options.copies, !(options.savesFile && file == nil) {
            context.notice(options.savesFile ? (options.copies ? "Screenshot saved and copied." : "Screenshot saved.") : "Screenshot copied.")
        }
    }

    /// Writes the file and returns where it went.
    func save(_ picture: CaptureImage, options: ScreenshotOptions, to folder: URL? = nil) async -> URL? {
        let number = max(1, context.defaults.integer(forKey: id.defaultsPrefix + "next"))
        let name = options.name(date: .now, number: number)
        let url = await Task.detached(priority: .userInitiated) {
            let folder = folder ?? CaptureFiles.reachable(options.folder) ?? ScreenshotOptions.defaultFolder
            return try? CaptureFiles.write(
                CaptureFiles.encode(picture, as: options.format, quality: options.quality),
                in: folder, name: name, fileExtension: options.format.fileExtension
            )
        }.value
        if url != nil, options.naming == .number { saved.set("next", number + 1) }
        return url
    }

    func saveOrTell(_ picture: CaptureImage, options: ScreenshotOptions) async -> URL? {
        let url = await save(picture, options: options)
        if url == nil { context.notice("The screenshot couldn't be saved. Check the folder in Settings › Capture & Media.") }
        return url
    }

    // MARK: After a capture

    private func showThumbnail(_ picture: CaptureImage, file: URL?) {
        guard showsWindows else { return }
        thumbnail?.close()
        let controller = CaptureThumbnailController(
            size: ScreenshotThumbnailView.panelSize, corner: options.corner, seconds: options.thumbnailSeconds
        )
        controller.show { controller in
            ScreenshotThumbnailView(
                picture: picture, file: file, copied: options.copies, actions: actions(for: picture, controller: controller), onHover: controller.hover
            )
        }
        controller.onClose = { [weak self, weak controller] in
            if self?.thumbnail === controller { self?.thumbnail = nil }
        }
        thumbnail = controller
    }

    private func actions(for picture: CaptureImage, controller: CaptureThumbnailController) -> ScreenshotThumbnailActions {
        ScreenshotThumbnailActions(
            copy: { [weak self] in self?.outlet.copyImage(picture) },
            save: { [weak self] in
                guard let self else { return nil }
                return await saveOrTell(picture, options: options)
            },
            reveal: { [weak self] in self?.outlet.reveal([$0]) },
            annotate: { [weak self, weak controller] in
                controller?.close()
                self?.annotate(picture)
            },
            pin: { [weak self, weak controller] in
                controller?.close()
                self?.pin(picture)
            },
            close: { [weak controller] in controller?.close() },
            dragFile: { [weak self] in self?.temporaryFile(picture) }
        )
    }

    /// A file to drag out when the picture wasn't saved.
    private func temporaryFile(_ picture: CaptureImage) -> URL? {
        let options = options
        return try? CaptureFiles.write(
            CaptureFiles.encode(picture, as: options.format, quality: options.quality), in: CaptureTemporary.folder(id),
            name: options.name(date: .now, number: 1), fileExtension: options.format.fileExtension
        )
    }

    func pin(_ picture: CaptureImage) {
        guard showsWindows else { return }
        pins.pin(picture, copy: outlet.copyImage) { [weak self] picture in
            guard let self else { return }
            Task { await self.saveAndTell(picture) }
        }
    }

    private func saveAndTell(_ picture: CaptureImage) async {
        if await saveOrTell(picture, options: options) != nil { context.notice("Screenshot saved.") }
    }

    func annotate(_ picture: CaptureImage) {
        let editor = ScreenshotEditorWindow(
            picture: picture,
            copy: { [weak self] in self?.outlet.copyImage($0) },
            save: { [weak self] picture in
                guard let self else { return false }
                return await saveOrTell(picture, options: options) != nil
            },
            pin: { [weak self] in self?.pin($0) },
            failed: { [weak self] in self?.context.notice("The annotated screenshot couldn't be made, so it wasn't copied or saved.") }
        )
        editor.onClose = { [weak self, weak editor] in self?.editors.removeAll { $0 === editor } }
        editors.append(editor)
        if showsWindows { editor.show() }
    }
}

/// Files made only to be dragged out; gone when the feature stops.
enum CaptureTemporary {
    static func folder(_ feature: ToolFeatureID) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("NotchTune-\(feature.rawValue)", isDirectory: true)
    }

    static func remove(_ feature: ToolFeatureID) {
        try? FileManager.default.removeItem(at: folder(feature))
    }
}

struct ScreenshotSettings: View {
    @Bindable var module: ScreenshotModule

    private var destinationNote: String {
        switch module.options.destination {
        case .folder: "Each one is saved as a file."
        case .clipboard: "Nothing is saved. Paste it where you need it."
        case .both: "Saved as a file, and ready to paste."
        case .neither: "Save, copy or drag it from the corner of the screen."
        }
    }

    var body: some View {
        CaptureShortcutRows(feature: .screenshot, actions: ScreenshotModule.actions, defaults: module.context.defaults, onChange: module.registerShortcuts)
        SettingsRowDivider()
        SettingsPickerRow(
            "Screenshots go to", subtitle: destinationNote, selection: $module.options.destination, segments: [
                SettingsSegment(.folder, "A folder"), SettingsSegment(.clipboard, "The clipboard"),
                SettingsSegment(.both, "Both"), SettingsSegment(.neither, "Just the thumbnail"),
            ]
        )
        if module.options.savesFile {
            SettingsRowDivider()
            CaptureFolderRow(folder: module.options.folder, fallback: "Pictures › Screenshots") { module.options.folder = $0 }
        }
        SettingsRowDivider()
        SettingsToggleRow("Show a thumbnail", subtitle: "Drag it out, copy, annotate or pin it.", isOn: $module.options.showsThumbnail)
        if module.options.needsThumbnail {
            SettingsRowDivider()
            SettingsPickerRow("Thumbnail stays for", selection: $module.options.thumbnailSeconds, segments: ScreenshotOptions.thumbnailTimes.map {
                SettingsSegment($0, $0 == 0 ? "Until closed" : "\($0) seconds")
            })
            SettingsRowDivider()
            SettingsPickerRow("Thumbnail corner", selection: $module.options.corner, style: .segmented, segments: [
                SettingsSegment(.left, "Left"), SettingsSegment(.right, "Right"),
            ])
        }
        SettingsRowDivider()
        SettingsPickerRow("Format", selection: $module.options.format, style: .segmented, segments: CaptureImageFormat.allCases.map {
            SettingsSegment($0, $0.title)
        })
        if module.options.format != .png {
            SettingsRowDivider()
            SettingsPickerRow("Quality", selection: $module.options.quality, segments: ScreenshotOptions.qualities.map {
                SettingsSegment($0, $0.formatted(.percent))
            })
        }
        SettingsRowDivider()
        CaptureTextRow(title: "File name", prompt: ScreenshotOptions.defaultPrefix, text: $module.options.prefix)
        SettingsRowDivider()
        SettingsPickerRow("After the name", selection: $module.options.naming, style: .segmented, segments: [
            SettingsSegment(.date, "Date and time"), SettingsSegment(.number, "Number"),
        ])
        SettingsRowDivider()
        SettingsPickerRow("Self-timer", selection: $module.options.delay, segments: ScreenshotOptions.delays.map {
            SettingsSegment($0, $0 == 0 ? "Off" : "\($0) seconds")
        })
        SettingsRowDivider()
        SettingsToggleRow("Include the pointer", isOn: $module.options.showsCursor)
        SettingsRowDivider()
        SettingsToggleRow("Window shadow", subtitle: "For pictures of a single window.", isOn: $module.options.windowShadow)
        SettingsRowDivider()
        SettingsToggleRow("Half size on Retina displays", subtitle: "Smaller files, less detail.", isOn: $module.options.halvesRetina)
        SettingsRowDivider()
        SettingsToggleRow("Leave NotchTune out", subtitle: "Hides the notch and NotchTune's windows from the picture.", isOn: $module.options.hidesNotchTune)
    }
}
