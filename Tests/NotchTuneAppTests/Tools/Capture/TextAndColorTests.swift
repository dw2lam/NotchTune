import AppKit
import CoreImage
import SwiftUI
import Testing
@testable import NotchTuneApp

@MainActor
struct TextRecognitionTests {
    private func qr(_ text: String) -> CGImage {
        let filter = CIFilter(name: "CIQRCodeGenerator")!
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        let code = filter.outputImage!.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let image = CIContext().createCGImage(code, from: code.extent)!
        return Drawn.image(image.width + 80, image.height + 80) { context in
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 5000, height: 5000))
            context.translateBy(x: 0, y: CGFloat(image.height + 80))
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: CGRect(x: 40, y: 40, width: image.width, height: image.height))
        }
    }

    @Test
    func textIsReadInOrder() {
        let image = Drawn.text(["The quick brown fox", "jumps over the lazy dog"])
        #expect(TextRecognizer.read(image, options: .init(language: "en-US")) == .text("The quick brown fox\njumps over the lazy dog"))
        #expect(TextRecognizer.read(image, options: .init(language: "en-US", keepsLineBreaks: false)) == .text("The quick brown fox jumps over the lazy dog"))
        #expect(TextRecognizer.read(Drawn.plain(300, 200), options: .init()) == .nothing)
    }

    @Test
    func codesWinOverText() {
        let image = qr("https://example.com/a")
        #expect(TextRecognizer.read(image, options: .init()) == .code("https://example.com/a"))
        if case .code = TextRecognizer.read(image, options: .init(readsCodes: false)) { Issue.record("Codes were off") }
    }

    @Test
    func linesJoinTheWayTheyreWritten() {
        func piece(_ text: String, _ x: Double, _ y: Double) -> TextRecognizer.Piece { .init(text: text, x: x, y: y) }
        #expect(TextRecognizer.join([piece("b", 0.5, 0.9), piece("c", 0, 0.5), piece("a", 0, 0.901)], keepsLineBreaks: true) == "a\nb\nc")
        #expect(TextRecognizer.join([piece("你好", 0, 0.9), piece("世界", 0, 0.5)], keepsLineBreaks: false) == "你好世界")
        #expect(TextRecognizer.join([piece("안녕", 0, 0.9), piece("세계", 0, 0.5)], keepsLineBreaks: false) == "안녕 세계")
        #expect(TextRecognizer.sameLanguage("en-GB", "en-US"))
        #expect(!TextRecognizer.sameLanguage("zh-Hans", "zh-Hant"))
    }

    @Test
    func onlyWebLinksOpen() {
        #expect(TextRecognizer.link(in: " https://example.com/a?b=1 ")?.host() == "example.com")
        for code in ["tel:+15550100", "file:///etc/hosts", "javascript:alert(1)", "https://", "WIFI:S:x;;", "https://a.com b"] {
            #expect(TextRecognizer.link(in: code) == nil, "\(code)")
        }
    }

    private func module(_ rig: CaptureRig, _ outcome: TextRecognizer.Outcome) -> TextRecognitionModule {
        let module = TextRecognitionModule(
            context: rig.context, source: FakeStill(result: .success(CaptureImage(image: Drawn.plain(20, 20), scale: 1))),
            outlet: rig.outlet, shortcuts: rig.shortcuts, read: { _, _ in outcome },
            pick: { _, done in done(.area(CaptureArea(display: 1, rect: CGRect(x: 0, y: 0, width: 20, height: 20)))) }
        )
        module.start()
        return module
    }

    @Test
    func theResultIsCopiedAndSaid() async {
        let rig = CaptureRig()
        let text = module(rig, .text("Hello\nthere"))
        text.capture()
        #expect(text.closedActivity?.priority == .progress)
        await text.settle()
        #expect(text.closedActivity == nil)
        #expect(rig.copiedTexts == ["Hello\nthere"] && text.lastNotice == "Copied “Hello there”")

        let nothing = module(rig, .nothing)
        nothing.capture()
        await nothing.settle()
        #expect(rig.copiedTexts.count == 1 && nothing.lastNotice == "No text found there.")

        let code = module(rig, .code("https://example.com"))
        code.capture()
        await code.settle()
        #expect(rig.opened.isEmpty, "Links open only when asked to")
        code.options.opensLinks = true
        code.capture()
        await code.settle()
        #expect(rig.opened.map(\.absoluteString) == ["https://example.com"])

        let blocked = CaptureRig(screen: .denied)
        let denied = module(blocked, .text("x"))
        denied.capture()
        await denied.settle()
        #expect(blocked.copiedTexts.isEmpty && blocked.asked == ["screen"])
    }

    @Test
    func settingsRender() throws {
        let module = module(CaptureRig(), .nothing)
        try renderToolView(SettingsCard(title: "Copy Text") {
            TextRecognitionSettings(module: module, languages: ["en-US", "fr-FR"])
        }.settingsTheme(), name: "settings-text", width: 620)
        try renderToolView(ToolClosedActivityView(activity: ToolClosedActivity(feature: .screenRecording, symbol: "record.circle.fill", text: "1:24", priority: .alert)), name: "recording-closed", width: 120)
    }
}

@MainActor
struct ColorPickerTests {
    @Test
    func everyFormat() {
        let color = PickedColor(red: 0.2, green: 0.4, blue: 0.6)
        #expect(color.text(.hex) == "#336699")
        #expect(color.text(.bareHex) == "336699")
        #expect(color.text(.rgb) == "rgb(51, 102, 153)")
        #expect(color.text(.hsl) == "hsl(210, 50%, 40%)")
        #expect(color.text(.swiftUI) == "Color(red: 0.200, green: 0.400, blue: 0.600)")
        #expect(color.text(.nsColor) == "NSColor(srgbRed: 0.200, green: 0.400, blue: 0.600, alpha: 1)")
        #expect(PickedColor(red: 1, green: 0, blue: 0.002).text(.hsl) == "hsl(0, 100%, 50%)")
        #expect(PickedColor(red: -0.2, green: 1.4, blue: .nan).hex == "00FF00")
        #expect(PickedColor(hex: "336699") == color && PickedColor(hex: "nope") == nil)
        #expect(PickedColor(NSColor(white: 1, alpha: 1))?.hex == "FFFFFF")
    }

    private func module(_ rig: CaptureRig, _ colors: [NSColor?]) -> ColorPickerModule {
        var next = colors[...]
        rig.context.store.setEnabled(.colorPicker, true)
        let module = ColorPickerModule(context: rig.context, outlet: rig.outlet, shortcuts: rig.shortcuts) { done in done(next.popFirst() ?? nil) }
        module.start()
        return module
    }

    @Test
    func pickedColorsAreCopiedAndRemembered() {
        let rig = CaptureRig(screen: .denied)
        let module = module(rig, [.red, .blue, nil, .red] + (0..<20).map { NSColor(srgbRed: Double($0) / 20, green: 0, blue: 0, alpha: 1) })
        for _ in 0..<4 { module.pick() }
        #expect(rig.copiedTexts == ["#FF0000", "#0000FF", "#FF0000"])
        #expect(module.recent.map(\.hex) == ["FF0000", "0000FF"], "No repeats, newest first")
        #expect(rig.asked.isEmpty, "macOS's loupe needs no permission")
        module.format = .rgb
        module.copy(module.recent[1])
        #expect(rig.copiedTexts.last == "rgb(0, 0, 255)")
        for _ in 0..<20 { module.pick() }
        #expect(module.recent.count == ColorPickerModule.maxRecent)
        module.stop()
        #expect(ColorPickerModule(context: rig.context, shortcuts: rig.shortcuts).recent.count == ColorPickerModule.maxRecent)
        #expect(ColorPickerModule(context: rig.context, shortcuts: rig.shortcuts).format == .rgb)
        module.clearRecent()
        #expect(module.recent.isEmpty && module.notchSection(isLive: true) == nil)
    }

    @Test
    func viewsRender() throws {
        let colors: [NSColor] = [.systemPink, .systemTeal, .systemYellow, .systemIndigo, .systemOrange, .white, .black, .systemGreen]
        let module = module(CaptureRig(), colors)
        for _ in colors { module.pick() }
        try renderToolView(try #require(module.notchSection(isLive: true)), name: "color-strip")
        try renderToolView(SettingsCard(title: "Color Picker") { ColorPickerSettings(module: module) }.settingsTheme(), name: "settings-color", width: 620)
    }
}
