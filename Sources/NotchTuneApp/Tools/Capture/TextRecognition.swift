// Ported from Vorssaint (Services/QuickTools/ScreenTextService.swift, BarcodeDetector.swift, QuickToolsSupport.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import SwiftUI
import Vision

/// Text and codes in a picture, read on this Mac.
enum TextRecognizer {
    struct Options: Equatable, Sendable {
        /// Tried first; empty lets Vision work it out.
        var language = ""
        var keepsLineBreaks = true
        var readsCodes = true
        /// Striped barcodes too. Off: they're seen in any striped area.
        var readsBarcodes = false
    }

    enum Outcome: Equatable, Sendable {
        case code(String)
        case text(String)
        case nothing
    }

    /// A piece of text and where it is: 0…1 from the bottom left.
    struct Piece: Equatable, Sendable {
        let text: String
        let x: Double
        let y: Double
    }

    static let codes: [VNBarcodeSymbology] = [.qr, .microQR, .aztec, .dataMatrix, .pdf417]
    static let barcodes: [VNBarcodeSymbology] = [.ean8, .ean13, .upce, .code39, .code93, .code128, .itf14, .codabar]
    /// Past this, more pixels only cost time.
    static let maxPixels = 24_000_000.0

    /// A code wins over text: it's what was pointed at.
    static func read(_ image: CGImage, options: Options) -> Outcome {
        let image = bounded(image)
        if options.readsCodes || options.readsBarcodes {
            let found = codes(in: image, (options.readsCodes ? codes : []) + (options.readsBarcodes ? barcodes : []))
            let joined = inReadingOrder(found).map(\.text).joined(separator: "\n")
            if !joined.isEmpty { return .code(joined) }
        }
        var lines = lines(in: image, level: .accurate, language: options.language)
        // The fast one is another model: a second chance on odd lettering.
        if lines.isEmpty { lines = Self.lines(in: image, level: .fast, language: options.language) }
        let text = join(lines, keepsLineBreaks: options.keepsLineBreaks)
        return text.isEmpty ? .nothing : .text(text)
    }

    private static func bounded(_ image: CGImage) -> CGImage {
        let pixels = Double(image.width) * Double(image.height)
        guard pixels > maxPixels else { return image }
        let factor = (maxPixels / pixels).squareRoot()
        return CaptureFiles.resized(image, to: CGSize(width: Double(image.width) * factor, height: Double(image.height) * factor)) ?? image
    }

    private static func codes(in image: CGImage, _ symbologies: [VNBarcodeSymbology]) -> [Piece] {
        let request = VNDetectBarcodesRequest()
        request.symbologies = symbologies
        try? VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { found in
            found.payloadStringValue.map { Piece(text: $0, x: found.boundingBox.minX, y: found.boundingBox.midY) }
        }
    }

    private static func lines(in image: CGImage, level: VNRequestTextRecognitionLevel, language: String) -> [Piece] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = language.isEmpty
        if let supported = try? request.supportedRecognitionLanguages() {
            // A language nobody chose is only a hint: the Mac's own.
            let wanted = (language.isEmpty ? Locale.preferredLanguages : [language]) + ["en-US"]
            var chosen: [String] = []
            for name in wanted {
                if let match = supported.first(where: { $0 == name }) ?? supported.first(where: { sameLanguage($0, name) }), !chosen.contains(match) {
                    chosen.append(match)
                }
            }
            if !chosen.isEmpty { request.recognitionLanguages = chosen }
        }
        guard (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil else { return [] }
        return (request.results ?? []).compactMap { found in
            found.topCandidates(1).first.map { Piece(text: $0.string, x: found.boundingBox.minX, y: found.boundingBox.midY) }
        }
    }

    static func sameLanguage(_ a: String, _ b: String) -> Bool {
        let first = Locale.Language(identifier: a), second = Locale.Language(identifier: b)
        return first.languageCode == second.languageCode && first.maximalIdentifier.split(separator: "-").dropFirst().first
            == second.maximalIdentifier.split(separator: "-").dropFirst().first
    }

    static func supportedLanguages() -> [String] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        return (try? request.supportedRecognitionLanguages()) ?? []
    }

    /// Top to bottom, then left to right. Rows are rounded, so words of one
    /// line that sit a hair apart stay in order.
    static func inReadingOrder(_ pieces: [Piece]) -> [Piece] {
        func row(_ piece: Piece) -> Int { Int(((1 - piece.y) * 100).rounded()) }
        return pieces.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { row($0) != row($1) ? row($0) < row($1) : $0.x < $1.x }
    }

    static func join(_ pieces: [Piece], keepsLineBreaks: Bool) -> String {
        let lines = inReadingOrder(pieces).map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
        if keepsLineBreaks { return lines.joined(separator: "\n") }
        return lines.reduce(into: "") { result, line in
            // Chinese and Japanese lines join without a space.
            let isTight = result.unicodeScalars.last.map(isTightScript) == true && line.unicodeScalars.first.map(isTightScript) == true
            result += (result.isEmpty || isTight ? "" : " ") + line
        }
    }

    /// Punctuation, kana and Han. Not Hangul: Korean keeps its spaces.
    private static func isTightScript(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3000...0x312F, 0x3190...0x9FFF, 0xF900...0xFAFF, 0xFF01...0xFF9F, 0x20000...0x2FA1F: true
        default: false
        }
    }

    /// The code's link, if it's one plain web address. Never another scheme:
    /// a scanned code must not start a call or open an app.
    static func link(in code: String) -> URL? {
        let text = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.contains(where: \.isWhitespace), let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased()),
              url.host()?.isEmpty == false else { return nil }
        return url
    }

    /// The start of what was copied, for a one-line notice.
    static func excerpt(_ text: String, limit: Int = 60) -> String {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count <= limit ? line : line.prefix(limit).trimmingCharacters(in: .whitespaces) + "…"
    }
}

/// Copy text or a QR code from part of the screen. On but idle it holds one
/// shortcut; Vision runs once for each picture.
@MainActor
@Observable
final class TextRecognitionModule: ToolModule {
    static let actions: [(id: String, title: String)] = [("capture", "Shortcut")]

    let id = ToolFeatureID.textRecognition
    @ObservationIgnored let context: ToolContext
    @ObservationIgnored private let source: any CaptureStillSource
    @ObservationIgnored private let outlet: CaptureOutlet
    @ObservationIgnored private let shortcuts: ToolShortcutCenter
    @ObservationIgnored private let pick: @MainActor (CaptureSelection.Request, @escaping (CaptureTarget?) -> Void) -> Void
    @ObservationIgnored private let read: @Sendable (CGImage, TextRecognizer.Options) -> TextRecognizer.Outcome
    @ObservationIgnored private var work: Task<Void, Never>?
    private var stored: Options?
    private(set) var isReading = false

    struct Options: Equatable {
        var recognition = TextRecognizer.Options()
        var opensLinks = false
        var tells = true

        init() {}

        init(_ saved: CaptureDefaults) {
            recognition.language = saved.text("language", "")
            recognition.keepsLineBreaks = saved.bool("lineBreaks", true)
            recognition.readsCodes = saved.bool("codes", true)
            recognition.readsBarcodes = saved.bool("barcodes", false)
            opensLinks = saved.bool("opensLinks", false)
            tells = saved.bool("notice", true)
        }

        func save(_ saved: CaptureDefaults) {
            saved.set("language", recognition.language)
            saved.set("lineBreaks", recognition.keepsLineBreaks)
            saved.set("codes", recognition.readsCodes)
            saved.set("barcodes", recognition.readsBarcodes)
            saved.set("opensLinks", opensLinks)
            saved.set("notice", tells)
        }
    }

    init(
        context: ToolContext,
        source: any CaptureStillSource = ScreenStillSource(),
        outlet: CaptureOutlet = .live,
        shortcuts: ToolShortcutCenter = .shared,
        read: @escaping @Sendable (CGImage, TextRecognizer.Options) -> TextRecognizer.Outcome = { TextRecognizer.read($0, options: $1) },
        pick: @escaping @MainActor (CaptureSelection.Request, @escaping (CaptureTarget?) -> Void) -> Void = CaptureSelection.pick
    ) {
        self.context = context
        self.source = source
        self.outlet = outlet
        self.shortcuts = shortcuts
        self.read = read
        self.pick = pick
    }

    private var saved: CaptureDefaults { CaptureDefaults(defaults: context.defaults, feature: id) }

    var options: Options {
        get { stored ?? Options(saved) }
        set {
            stored = newValue
            newValue.save(saved)
        }
    }

    func start() {
        stored = Options(saved)
        registerShortcuts()
    }

    func stop() {
        shortcuts.removeAll(for: id)
        work?.cancel()
        work = nil
        isReading = false
        stored = nil
    }

    func registerShortcuts() {
        shortcuts.set("\(id.rawValue).capture", ToolShortcutCenter.saved(id, "capture", in: context.defaults)) { [weak self] in
            self?.context.closeNotch()
            self?.capture()
        }
    }

    var tiles: [ToolTile] {
        [ToolTile(id: "text.capture", feature: id, title: "Copy Text", symbol: "text.viewfinder") { [weak self] in self?.capture() }]
    }

    var closedActivity: ToolClosedActivity? {
        isReading ? ToolClosedActivity(feature: id, symbol: "text.viewfinder", text: "Reading", priority: .progress) : nil
    }

    var settingsView: AnyView? { AnyView(TextRecognitionSettings(module: self)) }

    func capture() {
        guard context.ensurePermissions(for: id) else { return }
        pick(CaptureSelection.Request(mode: .area, verb: "read")) { [weak self] target in
            if let target { self?.take(target) }
        }
    }

    private func take(_ target: CaptureTarget) {
        work?.cancel()
        let options = options
        isReading = true
        work = Task { [weak self, source, read] in
            do {
                let picture = try await source.picture(of: target, options: CaptureStillOptions(hidesNotchTune: true))
                let outcome = await Task.detached(priority: .userInitiated) { read(picture.image, options.recognition) }.value
                // Something newer started, or the feature was turned off.
                try Task.checkCancellation()
                self?.isReading = false
                self?.deliver(outcome, options: options)
            } catch is CancellationError {
                return
            } catch {
                self?.isReading = false
                self?.context.notice(CaptureFailure(error).message)
            }
        }
    }

    func settle() async { await work?.value }

    private(set) var lastNotice: String?

    private func deliver(_ outcome: TextRecognizer.Outcome, options: Options) {
        switch outcome {
        case .nothing: tell("No text found there.")
        case .text(let text):
            outlet.copyText(text)
            if options.tells { tell("Copied “\(TextRecognizer.excerpt(text))”") }
        case .code(let code):
            outlet.copyText(code)
            if options.opensLinks, let url = TextRecognizer.link(in: code) { outlet.open(url) }
            if options.tells { tell("Copied from code: \(TextRecognizer.excerpt(code))") }
        }
    }

    private func tell(_ message: String) {
        lastNotice = message
        context.notice(message)
    }
}

struct TextRecognitionSettings: View {
    @Bindable var module: TextRecognitionModule
    @State var languages: [String] = []

    private static func name(_ code: String) -> String {
        Locale.current.localizedString(forIdentifier: code) ?? code
    }

    var body: some View {
        CaptureShortcutRows(feature: .textRecognition, actions: TextRecognitionModule.actions, defaults: module.context.defaults, onChange: module.registerShortcuts)
        SettingsRowDivider()
        SettingsPickerRow("Language", subtitle: "Pick one if text comes out wrong.", selection: $module.options.recognition.language, segments: segments)
            .task {
                guard languages.isEmpty else { return }
                languages = await Task.detached(priority: .utility) { TextRecognizer.supportedLanguages() }.value
            }
        SettingsRowDivider()
        SettingsToggleRow("Keep line breaks", subtitle: "Off joins the lines into one paragraph.", isOn: $module.options.recognition.keepsLineBreaks)
        SettingsRowDivider()
        SettingsToggleRow("Read QR codes", isOn: $module.options.recognition.readsCodes)
        SettingsRowDivider()
        SettingsToggleRow("Read barcodes", subtitle: "The striped kind, like on products.", isOn: $module.options.recognition.readsBarcodes)
        SettingsRowDivider()
        SettingsToggleRow("Open web links from codes", isOn: $module.options.opensLinks)
        SettingsRowDivider()
        SettingsToggleRow("Show what was copied", isOn: $module.options.tells)
    }

    private var segments: [SettingsSegment<String>] {
        let chosen = module.options.recognition.language
        var codes = languages
        if !chosen.isEmpty, !codes.contains(chosen) { codes.append(chosen) }
        return [SettingsSegment("", "Automatic")]
            + codes.map { SettingsSegment($0, Self.name($0)) }.sorted { $0.title.localizedCompare($1.title) == .orderedAscending }
    }
}
