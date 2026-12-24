import AppKit
import SwiftUI
import Testing
@testable import NotchTuneApp

@MainActor
struct ScreenshotTests {
    // MARK: Geometry

    @Test
    func aDragStaysOnItsDisplay() {
        let bounds = CGRect(x: 0, y: 0, width: 100, height: 80)
        #expect(CaptureGeometry.dragRect(from: CGPoint(x: 50, y: 40), to: CGPoint(x: 10, y: 10), square: false, in: bounds) == CGRect(x: 10, y: 10, width: 40, height: 30))
        #expect(CaptureGeometry.dragRect(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 30, y: 15), square: true, in: bounds) == CGRect(x: 10, y: 10, width: 20, height: 20))
        #expect(CaptureGeometry.dragRect(from: CGPoint(x: 90, y: 70), to: CGPoint(x: 400, y: 400), square: false, in: bounds) == CGRect(x: 90, y: 70, width: 10, height: 10))
        #expect(CaptureGeometry.moved(CGRect(x: 10, y: 10, width: 40, height: 30), by: CGSize(width: 900, height: -900), in: bounds) == CGRect(x: 60, y: 0, width: 40, height: 30))
    }

    @Test
    func videosHaveEvenSizesInsideTheDisplay() {
        #expect(CaptureGeometry.evenSize(CGSize(width: 101.7, height: 33)) == CGSize(width: 100, height: 32))
        let rect = CaptureGeometry.videoRect(CGRect(x: 1430, y: 890, width: 30.5, height: 30), scale: 2, display: CGSize(width: 1440, height: 900))
        #expect(rect.width.truncatingRemainder(dividingBy: 2) == 0 && rect.height.truncatingRemainder(dividingBy: 2) == 0)
        #expect(CGRect(x: 0, y: 0, width: 2880, height: 1800).contains(rect))
        #expect(CaptureGeometry.fitted(CGSize(width: 1920, height: 1080), longestSide: 1280) == CGSize(width: 1280, height: 720))
        #expect(CaptureGeometry.fitted(CGSize(width: 640, height: 360), longestSide: 1280) == CGSize(width: 640, height: 360))
    }

    @Test
    func outlineWindowsAreSkipped() {
        let app = CaptureWindow(id: 1, owner: 10, frame: CGRect(x: 100, y: 100, width: 400, height: 300))
        let border = CaptureWindow(id: 2, owner: 20, frame: CGRect(x: 96, y: 96, width: 408, height: 308), isUntitled: true)
        let own = CaptureWindow(id: 3, owner: 10, frame: CGRect(x: 96, y: 96, width: 408, height: 308), isUntitled: true)
        #expect(CaptureGeometry.decorations(frontToBack: [border, app]) == [2])
        #expect(CaptureGeometry.decorations(frontToBack: [own, app]).isEmpty)
        #expect(CaptureGeometry.window(at: CGPoint(x: 150, y: 150), in: [app, border])?.id == 1)
    }

    // MARK: Files

    @Test
    func filesNeverReplaceEachOther() throws {
        let rig = CaptureRig()
        let data = Data("a".utf8)
        for _ in 0..<3 { _ = try CaptureFiles.write(data, in: rig.folder, name: "Shot", fileExtension: "png") }
        #expect(rig.files() == ["Shot 2.png", "Shot 3.png", "Shot.png"])
        #expect(CaptureFiles.cleanName("../a/b:c\n", fileExtension: "png") == "-a-b-c-")
        #expect(CaptureFiles.cleanName("  ", fileExtension: "png") == "Untitled")
        #expect(CaptureFiles.cleanName(String(repeating: "é", count: 400), fileExtension: "png").utf8.count <= 250)
    }

    @Test
    func imagesKeepTheirSizeOnScreen() throws {
        let picture = CaptureImage(image: Drawn.plain(200, 100), scale: 2)
        for format in CaptureImageFormat.allCases {
            let data = try CaptureFiles.encode(picture, as: format)
            let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
            let info = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
            #expect(info[kCGImagePropertyPixelWidth] as? Int == 200)
            #expect((info[kCGImagePropertyDPIWidth] as? Double).map { abs($0 - 144) < 1 } == true, "\(format)")
        }
        let shadowed = CaptureFiles.withWindowShadow(picture)
        #expect(shadowed.image.width == 200 + 176 && shadowed.image.height == 100 + 184)
        #expect(Drawn.pixel(shadowed.image, 2, 2)[3] == 0)
        #expect(Drawn.pixel(shadowed.image, 188, 110)[2] > 200)
        #expect(Drawn.pixel(shadowed.image, 188, 175)[3] > 20, "The shadow falls below")
    }

    @Test
    func badOptionsReadAsDefaults() {
        let rig = CaptureRig()
        #expect(ScreenshotOptions(rig.saved(.screenshot)) == ScreenshotOptions())
        rig.saved(.screenshot).set("format", "bmp")
        rig.saved(.screenshot).set("delay", 7)
        rig.saved(.screenshot).set("folder", "/no/such/folder")
        #expect(ScreenshotOptions(rig.saved(.screenshot)) == ScreenshotOptions())
        var options = ScreenshotOptions()
        options.format = .heic
        options.delay = 5
        options.folder = rig.folder
        options.save(rig.saved(.screenshot))
        #expect(ScreenshotOptions(rig.saved(.screenshot)).format == .heic)
        #expect(ScreenshotOptions(rig.saved(.screenshot)).folder?.path == rig.folder.path)
        let date = Date(timeIntervalSince1970: 0)
        #expect(options.name(date: date, number: 4, timeZone: .gmt) == "Screenshot 1970-01-01 at 00.00.00")
        options.naming = .number
        options.prefix = "Shot"
        #expect(options.name(date: date, number: 4) == "Shot 4")
    }

    /// The chosen folder is on a disk that isn't plugged in when NotchTune
    /// starts. It's used again once the disk is back.
    @Test
    func aFolderOnAnAbsentDiskIsRemembered() {
        let rig = CaptureRig(), path = "/Volumes/Absent \(UUID().uuidString)/Clips"
        rig.saved(.screenshot).set("folder", path)
        rig.saved(.screenRecording).set("folder", path)
        var options = ScreenshotOptions(rig.saved(.screenshot))
        options.delay = 5
        options.save(rig.saved(.screenshot))
        #expect(rig.saved(.screenshot).text("folder", "") == path)
        let recording = RecordingOptions(rig.saved(.screenRecording))
        recording.save(rig.saved(.screenRecording))
        #expect(rig.saved(.screenRecording).text("folder", "") == path)
        // Until then files go to the usual place.
        #expect(CaptureFiles.reachable(options.folder) == nil && CaptureFiles.reachable(recording.folder) == nil)
        #expect(CaptureFiles.reachable(rig.folder) == rig.folder && CaptureFiles.reachable(nil) == nil)
    }

    // MARK: The module

    private func module(
        _ rig: CaptureRig, _ result: Result<CaptureImage, CaptureFailure>? = nil,
        pick: @escaping @MainActor (CaptureSelection.Request, @escaping (CaptureTarget?) -> Void) -> Void = { _, done in
            done(.area(CaptureArea(display: 1, rect: CGRect(x: 0, y: 0, width: 100, height: 50))))
        }
    ) -> ScreenshotModule {
        let module = ScreenshotModule(
            context: rig.context, source: FakeStill(result: result ?? .success(CaptureImage(image: Drawn.plain(200, 100), scale: 2))),
            outlet: rig.outlet, showsWindows: false, shortcuts: rig.shortcuts, pick: pick
        )
        module.start()
        module.options.folder = rig.folder
        return module
    }

    @Test
    func aCaptureIsSavedAndCopied() async {
        let rig = CaptureRig()
        let module = module(rig)
        module.options.copies = true
        module.options.naming = .number
        module.capture(.area)
        await module.settle()
        module.capture(.area)
        await module.settle()
        #expect(rig.files() == ["Screenshot 1.png", "Screenshot 2.png"])
        #expect(rig.copiedImages.count == 2)
        #expect(module.lastArea?.rect.width == 100)
    }

    /// To the clipboard alone: nothing lands in the folder, or anywhere else.
    @Test
    func aCaptureCanGoToTheClipboardAlone() async {
        let rig = CaptureRig()
        let module = module(rig)
        #expect(module.options.destination == .folder, "a file, until it's changed")
        module.options.destination = .clipboard
        module.capture(.area)
        await module.settle()
        #expect(rig.files().isEmpty && rig.copiedImages.count == 1)
        // Kept for the next launch, and read back as the same choice.
        #expect(ScreenshotOptions(CaptureDefaults(defaults: rig.context.defaults, feature: .screenshot)).destination == .clipboard)
        for destination in ScreenshotOptions.Destination.allCases {
            module.options.destination = destination
            #expect(module.options.destination == destination)
            #expect(module.options.needsThumbnail)
        }
    }

    /// The second must not take the place of a picture on its way.
    @Test
    func twoQuickCapturesBothArrive() async throws {
        struct Slow: CaptureStillSource {
            func picture(of target: CaptureTarget, options: CaptureStillOptions) async throws -> CaptureImage {
                try await Task.sleep(for: .milliseconds(100))
                return CaptureImage(image: Drawn.plain(200, 100), scale: 2)
            }
        }
        let rig = CaptureRig()
        let module = ScreenshotModule(context: rig.context, source: Slow(), outlet: rig.outlet, showsWindows: false, shortcuts: rig.shortcuts) { _, done in
            done(.area(CaptureArea(display: 1, rect: CGRect(x: 0, y: 0, width: 100, height: 50))))
        }
        module.start()
        module.options.folder = rig.folder
        module.options.naming = .number
        module.capture(.area)
        try await Task.sleep(for: .milliseconds(20))
        module.capture(.area)
        await module.settle()
        #expect(rig.files() == ["Screenshot 1.png", "Screenshot 2.png"])
        module.capture(.area)
        try await Task.sleep(for: .milliseconds(20))
        module.capture(.area)
        module.stop()
        try await Task.sleep(for: .milliseconds(300))
        #expect(rig.files().count == 2, "Nothing arrives once it's off")
    }

    @Test
    func aFailedSaveIsSaid() async throws {
        let rig = CaptureRig(), model = rig.listen()
        let module = module(rig)
        let picture = CaptureImage(image: Drawn.plain(20, 20), scale: 1)
        #expect(await module.saveOrTell(picture, options: module.options) != nil)
        #expect(model.notice == nil)
        let file = rig.folder.appendingPathComponent("file")
        try Data().write(to: file)
        module.options.folder = file.appendingPathComponent("inside")
        #expect(await module.saveOrTell(picture, options: module.options) == nil)
        #expect(model.notice?.message.contains("couldn't be saved") == true)
    }

    /// On a pasteboard of its own, never the real one.
    @Test
    func theLastPictureCopiedWins() async throws {
        let pasteboard = NSPasteboard(name: .init("notchtune.tests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        func width() -> Int? {
            pasteboard.data(forType: .png).flatMap { NSBitmapImageRep(data: $0)?.pixelsWide }
        }
        let clipboard = CaptureClipboard(pasteboard)
        // The large one takes longer to encode.
        clipboard.copy(CaptureImage(image: Drawn.plain(3000, 2000), scale: 2))
        clipboard.copy(CaptureImage(image: Drawn.plain(20, 10), scale: 1))
        await clipboard.settle()
        #expect(width() == 20)
        clipboard.copy(CaptureImage(image: Drawn.plain(30, 10), scale: 1))
        await clipboard.settle()
        #expect(width() == 30)
        // Text copied while the picture is made is newer.
        clipboard.copy(CaptureImage(image: Drawn.plain(40, 10), scale: 1))
        pasteboard.clearContents()
        pasteboard.setString("newer", forType: .string)
        await clipboard.settle()
        #expect(pasteboard.string(forType: .string) == "newer" && width() == nil)
    }

    /// Clicking Copy doesn't end typing, so the text has to be asked for.
    @Test
    func copyingTakesTheTextBeingTyped() async throws {
        var copied: [CaptureImage] = []
        let editor = ScreenshotEditorWindow(picture: CaptureImage(image: Drawn.plain(400, 300), scale: 1), copy: { copied.append($0) }, save: { _ in true }, pin: { _ in })
        let canvas = ScreenshotCanvasView(model: editor.model)
        canvas.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
        editor.model.tool = .draw(.text)
        func type(_ text: String) throws {
            let click = try #require(NSEvent.mouseEvent(
                with: .leftMouseDown, location: CGPoint(x: 50, y: 100), modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1
            ))
            canvas.mouseDown(with: click)
            let field = try #require(canvas.subviews.compactMap { $0 as? NSTextField }.first)
            field.stringValue = text
        }
        try type("Hello")
        #expect(editor.actions.copy())
        #expect(copied.count == 1 && editor.model.annotations.map(\.text) == ["Hello"] && !editor.model.hasChanges)
        try type("there")
        #expect(await editor.actions.save())
        #expect(editor.model.annotations.map(\.text) == ["Hello", "there"])
        #expect(editor.actions.copy())
        #expect(editor.model.annotations.count == 2, "Once each")
    }

    @Test
    func optionsShapeThePicture() async {
        let rig = CaptureRig()
        let module = module(rig, pick: { _, done in done(.window(7, frame: .zero)) })
        module.options.copies = true
        module.options.savesFile = false
        module.options.halvesRetina = true
        module.options.windowShadow = false
        module.capture(.window)
        await module.settle()
        #expect(rig.files().isEmpty)
        #expect(rig.copiedImages.first?.image.width == 100)
        #expect(rig.copiedImages.first?.scale == 1)
    }

    @Test
    func withoutPermissionNothingIsPickedOrCaptured() async {
        let rig = CaptureRig(screen: .denied)
        var picks = 0
        let module = module(rig, pick: { _, _ in picks += 1 })
        module.capture(.area)
        await module.settle()
        #expect(picks == 0)
        #expect(rig.files().isEmpty)
        #expect(rig.context.permissions.guideShown == .screenRecording || rig.asked == ["screen"])
    }

    @Test
    func aFailureOrACancelLeavesNothing() async {
        let rig = CaptureRig()
        let failing = module(rig, .failure(.gone))
        failing.capture(.area)
        await failing.settle()
        #expect(rig.files().isEmpty)

        let waiting = module(rig)
        waiting.options.delay = 10
        waiting.capture(.area)
        while waiting.endsAt == nil { await Task.yield() }
        #expect(waiting.closedActivity?.priority == .countdown)
        #expect(waiting.tiles.map(\.id) == ["screenshot.cancel"])
        waiting.stop()
        #expect(waiting.endsAt == nil && waiting.closedActivity == nil)
        #expect(rig.files().isEmpty)
    }

    @Test
    func shortcutsLiveOnlyWhileOn() throws {
        let rig = CaptureRig()
        var picks = 0
        ToolShortcutCenter.save(ToolShortcut(keyCode: 21, modifiers: [.command, .control]), .screenshot, "area", in: rig.defaults)
        let module = module(rig, pick: { _, done in
            picks += 1
            done(nil)
        })
        rig.shortcuts.fire(number: 1)
        #expect(picks == 1)
        module.stop()
        rig.shortcuts.fire(number: 1)
        #expect(picks == 1)
    }

    // MARK: Picking

    @Test
    func draggingPicksAnAreaAndClickingAWindow() {
        var picked: [CaptureTarget?] = []
        let window = CaptureWindow(id: 9, owner: 1, frame: CGRect(x: 1100, y: 100, width: 200, height: 200))
        func view(_ mode: CaptureSelection.Mode) -> (CaptureSelection, CaptureOverlayView) {
            let selection = CaptureSelection(request: .init(mode: mode), windows: [window]) { picked.append($0) }
            // A second display, to the right of the first.
            return (selection, CaptureOverlayView(
                selection: selection, display: 5, origin: CGPoint(x: 1000, y: 0), size: CGSize(width: 800, height: 600), topInset: 0, scale: 2
            ))
        }
        let (first, area) = view(.area)
        area.beginDrag(at: CGPoint(x: 10, y: 20))
        area.drag(to: CGPoint(x: 110, y: 70))
        area.endDrag(at: CGPoint(x: 110, y: 70))
        #expect(picked == [.area(CaptureArea(display: 5, rect: CGRect(x: 10, y: 20, width: 100, height: 50)))])
        first.finish(nil)
        #expect(picked.count == 1, "It answers once")

        let (second, windows) = view(.window)
        windows.highlight(at: CGPoint(x: 150, y: 150))
        windows.beginDrag(at: CGPoint(x: 150, y: 150))
        windows.endDrag(at: CGPoint(x: 150, y: 150))
        #expect(picked.last == .window(9, frame: window.frame))
        _ = second
    }

    // MARK: Annotating

    @Test
    func drawingUndoingAndRestyling() {
        let model = ScreenshotEditorModel(picture: CaptureImage(image: Drawn.plain(400, 300), scale: 2))
        model.begin(at: CGPoint(x: 10, y: 10))
        model.end()
        #expect(model.annotations.isEmpty && !model.hasChanges, "A click draws nothing")
        model.begin(at: CGPoint(x: 10, y: 10))
        model.drag(to: CGPoint(x: 200, y: 14), straight: true)
        model.end()
        #expect(model.annotations.first?.end.y == 10)
        #expect(model.annotations.first?.width == 8, "Drawn at the picture's scale")
        model.tool = .select
        model.begin(at: CGPoint(x: 100, y: 12))
        model.drag(to: CGPoint(x: 100, y: 112))
        model.end()
        #expect(model.annotations.first?.start == CGPoint(x: 10, y: 110))
        model.ink = .blue
        #expect(model.annotations.first?.ink == .blue)
        model.undo()
        model.undo()
        #expect(model.annotations.first?.start == CGPoint(x: 10, y: 10))
        model.redo()
        #expect(model.annotations.first?.start == CGPoint(x: 10, y: 110))
        model.begin(at: CGPoint(x: 100, y: 112))
        model.end()
        model.deleteSelected()
        #expect(model.annotations.isEmpty)
        model.addText("  ", at: .zero)
        #expect(model.annotations.isEmpty)
    }

    /// Undone after copying, what's shown isn't what was copied.
    @Test
    func undoingAfterACopyIsAChange() {
        let model = ScreenshotEditorModel(picture: CaptureImage(image: Drawn.plain(400, 300), scale: 1))
        model.addText("One", at: .zero)
        model.addText("Two", at: CGPoint(x: 0, y: 100))
        model.markSaved()
        #expect(!model.hasChanges)
        model.undo()
        #expect(model.hasChanges)
        model.redo()
        #expect(!model.hasChanges)
    }

    @Test
    func theResultHidesWhatWasCovered() throws {
        // Fine stripes stand in for text.
        let stripes = Drawn.image(400, 300) { context in
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            for x in stride(from: 0, to: 400, by: 4) { context.fill(CGRect(x: x, y: 0, width: 2, height: 300)) }
        }
        let result = try #require(ScreenshotRenderer.flatten(CaptureImage(image: stripes, scale: 1), [
            ScreenshotAnnotation(kind: .blur, points: [CGPoint(x: 0, y: 0), CGPoint(x: 200, y: 100)]),
            ScreenshotAnnotation(kind: .cover, points: [CGPoint(x: 0, y: 200), CGPoint(x: 100, y: 300)], ink: .black),
        ]))
        let blurred = (50..<58).map { Int(Drawn.pixel(result.image, $0, 50)[0]) }
        #expect(blurred.max()! - blurred.min()! < 40 && blurred[0] > 80 && blurred[0] < 180)
        #expect(Drawn.pixel(result.image, 50, 250)[0] < 20)
        let kept = (300..<304).map { Int(Drawn.pixel(result.image, $0, 150)[0]) }
        #expect(kept.max()! > 240 && kept.min()! < 20, "The rest is untouched")
        #expect(result.image.width == 400 && result.scale == 1)
    }

    /// With no memory for the finished picture, the bare one went out instead,
    /// showing what was covered.
    @Test
    func aPictureThatCantBeFinishedGoesNowhere() async {
        var out = 0, failures = 0
        let editor = ScreenshotEditorWindow(
            picture: CaptureImage(image: Drawn.plain(400, 300), scale: 1), copy: { _ in out += 1 },
            save: { _ in out += 1; return true }, pin: { _ in out += 1 }, failed: { failures += 1 }
        )
        let model = editor.model
        model.tool = .draw(.cover)
        model.begin(at: .zero)
        model.drag(to: CGPoint(x: 100, y: 100))
        model.end()
        model.render = { _, _ in nil }
        #expect(!editor.actions.copy())
        #expect(await !editor.actions.save())
        editor.actions.pin()
        #expect(out == 0 && failures == 3 && model.hasChanges)
    }

    /// The file didn't have it, and the editor closed on it without a word.
    @Test
    func whatIsDrawnWhileSavingKeepsTheEditorOpen() async {
        var saves = 0
        var meanwhile: (ScreenshotEditorWindow) async -> Void = { _ in }
        var editor: ScreenshotEditorWindow!
        editor = ScreenshotEditorWindow(
            picture: CaptureImage(image: Drawn.plain(400, 300), scale: 1), copy: { _ in },
            save: { _ in
                saves += 1
                await meanwhile(editor)
                return true
            }, pin: { _ in }
        )
        editor.model.addText("One", at: .zero)
        meanwhile = { editor in
            #expect(await !editor.actions.save(), "One at a time")
            editor.model.addText("Two", at: CGPoint(x: 0, y: 100))
        }
        #expect(await !editor.actions.save())
        #expect(saves == 1 && editor.model.hasChanges && !editor.model.isSaving)
        // Half a line drawn counts too.
        meanwhile = { $0.model.begin(at: .zero) }
        #expect(await !editor.actions.save())
        editor.model.cancelDraft()
        meanwhile = { _ in }
        #expect(await editor.actions.save())
        #expect(saves == 3 && !editor.model.hasChanges)
    }

    @Test
    func turningItOffKeepsUnsavedAnnotations() async throws {
        let rig = CaptureRig()
        let module = module(rig)
        for _ in 0..<2 { module.annotate(CaptureImage(image: Drawn.plain(40, 30), scale: 1)) }
        let edited = try #require(module.editors.last)
        edited.model.addText("Mine", at: .zero)
        module.stop()
        #expect(module.editors.count == 1 && module.editors.first === edited)
        // They can still be saved.
        #expect(await edited.actions.save())
        #expect(rig.files().count == 1)
        edited.actions.close()
        #expect(module.editors.isEmpty)
    }

    @Test
    func hitsFollowTheShape() {
        let box = ScreenshotAnnotation(kind: .box, points: [.zero, CGPoint(x: 100, y: 100)], width: 4)
        #expect(box.isHit(CGPoint(x: 0, y: 50), slack: 3))
        #expect(!box.isHit(CGPoint(x: 50, y: 50), slack: 3))
        let line = ScreenshotAnnotation(kind: .line, points: [.zero, CGPoint(x: 100, y: 0)], width: 4)
        #expect(line.isHit(CGPoint(x: 50, y: 4), slack: 3) && !line.isHit(CGPoint(x: 50, y: 20), slack: 3))
    }

    @Test
    func pinsFitTheScreen() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = ScreenshotPins.frame(for: CGSize(width: 4000, height: 1000), in: screen, index: 0)
        #expect(screen.contains(frame))
        #expect(abs(frame.width / frame.height - 4) < 0.05)
    }

    // MARK: Renders

    @Test
    func screenshotViewsRender() throws {
        let picture = CaptureImage(image: Drawn.document(), scale: 2)
        try renderToolView(HStack(spacing: 10) {
            ScreenshotThumbnailView(picture: picture, file: nil, actions: .init())
            ScreenshotThumbnailView(picture: picture, file: URL(fileURLWithPath: "/x.png"), actions: .init(), showsButtons: true)
        }, name: "screenshot-thumbnail", width: 560)

        let model = ScreenshotEditorModel(picture: picture)
        func draw(_ kind: ScreenshotAnnotation.Kind, _ points: [CGPoint], _ ink: ScreenshotAnnotation.Ink = .red) {
            model.tool = .draw(kind)
            model.ink = ink
            model.begin(at: points[0])
            for point in points.dropFirst() { model.drag(to: point) }
            model.end()
        }
        draw(.blur, [CGPoint(x: 340, y: 145), CGPoint(x: 720, y: 200)])
        draw(.arrow, [CGPoint(x: 1000, y: 420), CGPoint(x: 800, y: 270)])
        draw(.box, [CGPoint(x: 335, y: 320), CGPoint(x: 740, y: 390)], .blue)
        draw(.highlighter, [CGPoint(x: 350, y: 90), CGPoint(x: 680, y: 90)], .yellow)
        model.ink = .red
        model.addText("Move this up", at: CGPoint(x: 930, y: 430))
        model.tool = .select
        model.selected = model.annotations[2].id
        let size = CGSize(width: ScreenshotEditorView.minWidth, height: 520)
        try renderLayers(NSHostingView(rootView: ScreenshotEditorView(model: model, actions: .init())), size: size, name: "screenshot-editor")

        let window = CaptureWindow(id: 1, owner: 1, frame: CGRect(x: 160, y: 130, width: 420, height: 270))
        for mode in [CaptureSelection.Mode.area, .window] {
            let selection = CaptureSelection(request: .init(mode: mode), windows: [window]) { _ in }
            let view = CaptureOverlayView(selection: selection, display: 1, origin: .zero, size: CGSize(width: 900, height: 560), topInset: 0, scale: 2)
            if mode == .area {
                view.beginDrag(at: CGPoint(x: 220, y: 90))
                view.drag(to: CGPoint(x: 700, y: 420))
            } else {
                view.highlight(at: CGPoint(x: 300, y: 300))
            }
            try renderLayers(view, size: CGSize(width: 900, height: 560), name: "selection-\(mode)", backdrop: Drawn.document())
        }

        let module = module(CaptureRig())
        try renderToolView(SettingsCard(title: "Screenshots") { ScreenshotSettings(module: module) }.settingsTheme(), name: "settings-screenshot", width: 620)
    }
}
