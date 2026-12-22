import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// A feature's saved options. A missing or bad value reads as the default.
struct CaptureDefaults {
    let defaults: UserDefaults
    let feature: ToolFeatureID

    private func key(_ name: String) -> String { feature.defaultsPrefix + name }

    func bool(_ name: String, _ fallback: Bool) -> Bool {
        defaults.object(forKey: key(name)) as? Bool ?? fallback
    }

    func text(_ name: String, _ fallback: String) -> String {
        defaults.object(forKey: key(name)) as? String ?? fallback
    }

    func texts(_ name: String) -> [String] {
        defaults.stringArray(forKey: key(name)) ?? []
    }

    /// A number the options offer; anything else is the default.
    func number<N: Equatable>(_ name: String, _ fallback: N, of choices: [N]) -> N {
        guard let value = defaults.object(forKey: key(name)) as? N, choices.contains(value) else { return fallback }
        return value
    }

    func choice<C: RawRepresentable>(_ name: String, _ fallback: C) -> C where C.RawValue == String {
        (defaults.object(forKey: key(name)) as? String).flatMap(C.init(rawValue:)) ?? fallback
    }

    /// A saved folder that still exists, or will once its disk is back; nil
    /// otherwise.
    func folder(_ name: String) -> URL? {
        let path = text(name, "")
        guard !path.isEmpty else { return nil }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        guard CaptureFiles.reachable(url) != nil else { return url }
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && isFolder.boolValue ? url : nil
    }

    func set(_ name: String, _ value: Any?) {
        defaults.set(value, forKey: key(name))
    }
}

/// An image on its way through the capture tools. `scale` is pixels a point.
struct CaptureImage: @unchecked Sendable {
    // A CGImage never changes once made, so it may cross threads.
    let image: CGImage
    let scale: CGFloat

    var pointSize: CGSize {
        CGSize(width: CGFloat(image.width) / max(scale, 1), height: CGFloat(image.height) / max(scale, 1))
    }
}

enum CaptureImageFormat: String, CaseIterable, Sendable {
    case png, jpeg, heic

    var title: String {
        switch self {
        case .png: "PNG"
        case .jpeg: "JPEG"
        case .heic: "HEIC"
        }
    }

    var type: UTType {
        switch self {
        case .png: .png
        case .jpeg: .jpeg
        case .heic: .heic
        }
    }

    var fileExtension: String { self == .jpeg ? "jpg" : rawValue }
}

enum CaptureFiles {
    enum Failure: Error { case encoding, writing }

    static let maxNameBytes = 255

    /// A name safe for a file: no separators or control characters, never
    /// hidden, never too long for the disk. Leaves room for " 999".
    static func cleanName(_ name: String, fileExtension: String) -> String {
        let bad = CharacterSet(charactersIn: "/:\\").union(.newlines).union(.controlCharacters)
        let trim = CharacterSet(charactersIn: ". ").union(.whitespaces)
        var clean = name.components(separatedBy: bad).joined(separator: "-").trimmingCharacters(in: trim)
        let limit = maxNameBytes - fileExtension.utf8.count - 6
        while clean.utf8.count > limit { clean.removeLast() }
        clean = clean.trimmingCharacters(in: trim)
        return clean.isEmpty ? "Untitled" : clean
    }

    /// Nil when it's on a disk that isn't there now.
    static func reachable(_ folder: URL?) -> URL? {
        guard let folder else { return nil }
        let parts = folder.pathComponents
        guard parts.count > 2, parts[1] == "Volumes" else { return folder }
        return FileManager.default.fileExists(atPath: "/Volumes/" + parts[2]) ? folder : nil
    }

    /// "2026-12-21 at 17.26.31", the way macOS names screenshots.
    static func timestamp(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return formatter.string(from: date)
    }

    /// `name.ext`, or `name 2.ext` and up when that's taken.
    static func freeURL(in folder: URL, name: String, fileExtension: String, taken: Set<String> = []) -> URL {
        let base = cleanName(name, fileExtension: fileExtension)
        var number = 1
        while true {
            let candidate = folder.appendingPathComponent(number == 1 ? base : "\(base) \(number)")
                .appendingPathExtension(fileExtension)
            if !taken.contains(candidate.path), !FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            number += 1
        }
    }

    /// Encodes with the right resolution, so a Retina capture opens at the
    /// size it had on screen.
    static func encode(_ capture: CaptureImage, as format: CaptureImageFormat, quality: Double = 0.9) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, format.type.identifier as CFString, 1, nil) else {
            throw Failure.encoding
        }
        // JPEG has no transparency: put a window's rounded corners on white.
        let image = format == .jpeg ? opaque(capture.image) : capture.image
        let dpi = 72 * capture.scale
        CGImageDestinationAddImage(destination, image, [
            kCGImageDestinationLossyCompressionQuality: quality,
            kCGImagePropertyDPIWidth: dpi,
            kCGImagePropertyDPIHeight: dpi,
        ] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw Failure.encoding }
        return data as Data
    }

    /// Writes without ever replacing a file, and returns where it went.
    static func write(_ data: Data, in folder: URL, name: String, fileExtension: String) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for _ in 0..<20 {
            let url = freeURL(in: folder, name: name, fileExtension: fileExtension)
            do {
                try data.write(to: url, options: .withoutOverwriting)
                return url
            } catch CocoaError.fileWriteFileExists {
                continue // Something took the name in between.
            }
        }
        throw Failure.writing
    }

    static func context(width: Int, height: Int) -> CGContext? {
        guard width > 0, height > 0 else { return nil }
        return CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    }

    static func opaque(_ image: CGImage) -> CGImage {
        if [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo) { return image }
        guard let context = context(width: image.width, height: image.height) else { return image }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(rect)
        context.draw(image, in: rect)
        return context.makeImage() ?? image
    }

    static func resized(_ image: CGImage, to size: CGSize) -> CGImage? {
        guard let context = context(width: Int(size.width.rounded()), height: Int(size.height.rounded())) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: context.width, height: context.height))
        return context.makeImage()
    }

    /// The window on a larger clear canvas with the shadow macOS gives the
    /// front window. Drawn here because a captured shadow comes scaled into
    /// the window's own size.
    static func withWindowShadow(_ capture: CaptureImage) -> CaptureImage {
        let scale = capture.scale
        let side = (44 * scale).rounded(), top = (30 * scale).rounded(), bottom = (62 * scale).rounded()
        let size = CGSize(width: CGFloat(capture.image.width) + side * 2, height: CGFloat(capture.image.height) + top + bottom)
        guard let context = context(width: Int(size.width), height: Int(size.height)) else { return capture }
        context.setShadow(offset: CGSize(width: 0, height: -14 * scale), blur: 40 * scale, color: CGColor(gray: 0, alpha: 0.5))
        context.draw(capture.image, in: CGRect(x: side, y: bottom, width: CGFloat(capture.image.width), height: CGFloat(capture.image.height)))
        return CaptureImage(image: context.makeImage() ?? capture.image, scale: scale)
    }

    static func thumbnail(_ url: URL, maxPixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ] as CFDictionary)
    }
}

/// What the capture tools do outside the app, replaceable so tests touch
/// neither the pasteboard nor Finder.
@MainActor
struct CaptureOutlet {
    var copyText: (String) -> Void
    var copyImage: (CaptureImage) -> Void
    var copyFile: (URL) -> Void
    var reveal: ([URL]) -> Void
    var open: (URL) -> Void

    static let live = CaptureOutlet(
        copyText: { text in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        },
        copyImage: { clipboard.copy($0) },
        copyFile: { url in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([url as NSURL])
        },
        reveal: { NSWorkspace.shared.activateFileViewerSelecting($0) },
        open: { NSWorkspace.shared.open($0) }
    )

    private static let clipboard = CaptureClipboard(.general)
}

/// Copies pictures. A PNG of a whole display takes a while to make, so that
/// happens off the main thread.
@MainActor
final class CaptureClipboard {
    private let pasteboard: NSPasteboard
    private var last: Task<Void, Never>?
    /// The pasteboard's count after our last picture.
    private var ownCount = 0

    init(_ pasteboard: NSPasteboard) { self.pasteboard = pasteboard }

    func copy(_ capture: CaptureImage) {
        let previous = last, count = pasteboard.changeCount
        last = Task {
            let png = await Task.detached(priority: .userInitiated) { try? CaptureFiles.encode(capture, as: .png) }.value
            // The last one copied has to end up last.
            await previous?.value
            // Something copied in the meantime is newer than this.
            guard let png, pasteboard.changeCount == max(count, ownCount) else { return }
            let item = NSPasteboardItem()
            item.setData(png, forType: .png)
            pasteboard.clearContents()
            pasteboard.writeObjects([item])
            ownCount = pasteboard.changeCount
        }
    }

    /// Waits for the last picture, for tests.
    func settle() async { await last?.value }
}

// MARK: - Settings rows

/// Where a feature saves, with a button to pick another folder.
struct CaptureFolderRow: View {
    var title = "Save to"
    let folder: URL?
    /// Shown when no folder is chosen.
    let fallback: String
    let onChange: (URL?) -> Void

    var body: some View {
        SettingsRow(title, subtitle: folder.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? fallback) {
            HStack(spacing: 6) {
                if folder != nil {
                    Button("Reset") { onChange(nil) }
                        .accessibilityLabel("Reset \(title)")
                }
                Button("Choose…", action: choose)
                    .accessibilityLabel("Choose a folder for \(title)")
            }
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = folder
        panel.prompt = "Choose"
        NSApp.activate()
        if panel.runModal() == .OK, let url = panel.url { onChange(url) }
    }
}

/// A row with a short text field.
struct CaptureTextRow: View {
    let title: String
    var subtitle: String?
    let prompt: String
    @Binding var text: String

    var body: some View {
        SettingsRow(title, subtitle: subtitle) {
            TextField(prompt, text: $text)
                .textFieldStyle(.roundedBorder)
                .frame(width: 180)
                .accessibilityLabel(title)
        }
    }
}

/// The shortcut rows of one feature: saves a change and tells the module.
struct CaptureShortcutRows: View {
    let feature: ToolFeatureID
    let actions: [(id: String, title: String)]
    let defaults: UserDefaults
    let onChange: () -> Void
    @State private var revision = 0

    var body: some View {
        ForEach(actions, id: \.id) { action in
            if action.id != actions.first?.id { SettingsRowDivider() }
            ToolShortcutRow(
                title: action.title, name: "\(feature.rawValue).\(action.id)",
                shortcut: ToolShortcutCenter.saved(feature, action.id, in: defaults)
            ) { shortcut in
                ToolShortcutCenter.save(shortcut, feature, action.id, in: defaults)
                onChange()
                revision += 1
            }
        }
        .id(revision)
    }
}
