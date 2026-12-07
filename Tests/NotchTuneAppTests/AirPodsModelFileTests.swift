import AppKit
import SceneKit
import Testing
@testable import NotchTuneApp

/// Renders a real AirPods model file when `NOTCHTUNE_AIRPODS_MODEL` points
/// at one (none ships in the repo). Writes PNGs to
/// `NOTCHTUNE_GADGETS_RENDER_DIR`.
@MainActor
struct AirPodsModelFileTests {
    private var modelURL: URL? {
        ProcessInfo.processInfo.environment["NOTCHTUNE_AIRPODS_MODEL"].map(URL.init(fileURLWithPath:))
    }

    @Test
    func theModelFileRendersInEachState() throws {
        guard let modelURL else { return }
        let scene = try #require(AirPodsScene(modelURL: modelURL))
        for (name, left, right) in [("model-file-both-in", true, true), ("model-file-left-out", false, true), ("model-file-both-out", false, false)] {
            scene.apply(leftInEar: left, rightInEar: right, animated: false)
            let image = try #require(scene.snapshot(size: CGSize(width: 212, height: 178), scale: 3))
            try write(image, name: name)
        }
    }

    @Test
    func theModelFileMovesBetweenStates() throws {
        guard let modelURL else { return }
        let scene = try #require(AirPodsScene(modelURL: modelURL))
        scene.apply(leftInEar: true, rightInEar: true, animated: false)
        try sheet(scene, name: "model-file-motion-out") { scene.apply(leftInEar: false, rightInEar: true, animated: true) }
        try sheet(scene, name: "model-file-motion-in") { scene.apply(leftInEar: true, rightInEar: true, animated: true) }
    }

    private func sheet(_ scene: AirPodsScene, name: String, start: () -> Void) throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let renderer = SCNRenderer(device: device, options: nil)
        renderer.scene = scene.scene
        renderer.pointOfView = scene.cameraNode
        renderer.isPlaying = true
        let size = CGSize(width: 212, height: 178)
        _ = renderer.snapshot(atTime: 0, with: size, antialiasingMode: .none)
        start()
        let frames = 12
        let columns = 4
        let sheet = NSImage(size: NSSize(width: size.width * CGFloat(columns), height: size.height * 3))
        sheet.lockFocus()
        NSColor(red: 0.06, green: 0.06, blue: 0.065, alpha: 1).setFill()
        NSRect(origin: .zero, size: sheet.size).fill()
        for index in 0..<frames {
            let image = renderer.snapshot(atTime: Double(index + 1) * 0.1, with: CGSize(width: size.width * 2, height: size.height * 2), antialiasingMode: .multisampling4X)
            let x = CGFloat(index % columns) * size.width
            let y = sheet.size.height - CGFloat(index / columns + 1) * size.height
            image.draw(in: NSRect(x: x, y: y, width: size.width, height: size.height))
            ("\(String(format: "%.1f", Double(index + 1) * 0.1))s" as NSString).draw(
                at: NSPoint(x: x + 6, y: y + 6), withAttributes: [.foregroundColor: NSColor.gray, .font: NSFont.systemFont(ofSize: 10)])
        }
        sheet.unlockFocus()
        guard let directory = ProcessInfo.processInfo.environment["NOTCHTUNE_GADGETS_RENDER_DIR"] else { return }
        let png = try #require(sheet.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
    }

    private func write(_ image: NSImage, name: String) throws {
        guard let directory = ProcessInfo.processInfo.environment["NOTCHTUNE_GADGETS_RENDER_DIR"] else { return }
        let size = image.size
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width * 3), pixelsHigh: Int(size.height * 3),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ))
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor(red: 0.06, green: 0.06, blue: 0.065, alpha: 1).setFill()
        NSRect(origin: .zero, size: size).fill()
        image.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
    }
}
