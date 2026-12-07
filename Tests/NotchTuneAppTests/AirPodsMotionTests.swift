import AppKit
import SceneKit
import Testing
@testable import NotchTuneApp

/// Plays the AirPods model's moves offscreen and lays the frames out as a
/// contact sheet. Set `NOTCHTUNE_GADGETS_RENDER_DIR` to write the sheets.
@MainActor
struct AirPodsMotionTests {
    @Test
    func aBudLiftsClearAndDropsIntoTheOpenCase() throws {
        let scene = AirPodsScene()
        scene.apply(leftInEar: true, rightInEar: true, animated: false)
        try sheet(scene, name: "motion-one-out", frames: 12, every: 0.1) {
            scene.apply(leftInEar: true, rightInEar: false, animated: true)
        }
        #expect(scene.isCaseOpen)
    }

    @Test
    func budsLeaveTheCaseBeforeTheLidCloses() throws {
        let scene = AirPodsScene()
        scene.apply(leftInEar: false, rightInEar: false, animated: false)
        try sheet(scene, name: "motion-both-in", frames: 12, every: 0.1) {
            scene.apply(leftInEar: true, rightInEar: true, animated: true)
        }
        #expect(!scene.isCaseOpen)
    }

    @Test
    func theModelTurnsInWhenTheCardAppears() throws {
        let scene = AirPodsScene()
        try sheet(scene, name: "motion-intro", frames: 8, every: 0.2) {
            scene.playIntro()
        }
    }

    private func sheet(_ scene: AirPodsScene, name: String, frames: Int, every step: TimeInterval, start: () -> Void) throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let renderer = SCNRenderer(device: device, options: nil)
        renderer.scene = scene.scene
        renderer.pointOfView = scene.cameraNode
        renderer.autoenablesDefaultLighting = false
        renderer.isPlaying = true
        let size = CGSize(width: 212, height: 178)
        _ = renderer.snapshot(atTime: 0, with: size, antialiasingMode: .none)
        start()
        var images: [NSImage] = []
        for frame in 0..<frames {
            images.append(renderer.snapshot(atTime: Double(frame + 1) * step, with: CGSize(width: size.width * 2, height: size.height * 2), antialiasingMode: .multisampling4X))
        }
        guard let directory = ProcessInfo.processInfo.environment["NOTCHTUNE_GADGETS_RENDER_DIR"] else { return }
        let columns = 4
        let rows = (frames + columns - 1) / columns
        let sheet = NSImage(size: NSSize(width: size.width * CGFloat(columns), height: size.height * CGFloat(rows)))
        sheet.lockFocus()
        NSColor(red: 0.07, green: 0.07, blue: 0.08, alpha: 1).setFill()
        NSRect(origin: .zero, size: sheet.size).fill()
        for (index, image) in images.enumerated() {
            let x = CGFloat(index % columns) * size.width
            let y = sheet.size.height - CGFloat(index / columns + 1) * size.height
            image.draw(in: NSRect(x: x, y: y, width: size.width, height: size.height))
            ("\(String(format: "%.1f", Double(index + 1) * step))s" as NSString).draw(
                at: NSPoint(x: x + 6, y: y + 6),
                withAttributes: [.foregroundColor: NSColor.gray, .font: NSFont.systemFont(ofSize: 10)]
            )
        }
        sheet.unlockFocus()
        let png = try #require(sheet.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
    }
}
