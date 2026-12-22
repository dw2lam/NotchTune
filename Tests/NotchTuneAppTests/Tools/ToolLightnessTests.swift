import Foundation
import Testing

/// Keeps the optional features cheap by reading their source. A feature
/// that's on but idle should cost about nothing, so the patterns that have
/// burned CPU here before are not allowed in `Tools/`:
/// - per-frame SwiftUI (`TimelineView(.animation)`), which re-lays-out the
///   whole notch every frame;
/// - repeating timers with no tolerance, which stop macOS coalescing wake-ups;
/// - dispatch timers with no leeway, for the same reason;
/// - display links that are never stopped.
struct ToolLightnessTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private static func sources() throws -> [(path: String, text: String)] {
        try ["Sources/NotchTuneApp/Tools", "Sources/NotchTuneApp/Views/Tools"].flatMap { folder -> [(String, String)] in
            let base = root.appendingPathComponent(folder)
            let files = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil)?
                .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
            return try files.map { ($0.path.replacingOccurrences(of: root.path + "/", with: ""), try String(contentsOf: $0, encoding: .utf8)) }
        }
    }

    /// The text without comments, so a rule can be explained beside the code.
    private static func code(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { line in line.range(of: "//").map { String(line[..<$0.lowerBound]) } ?? String(line) }
            .joined(separator: "\n")
    }

    private static func count(_ needle: String, in text: String) -> Int {
        text.components(separatedBy: needle).count - 1
    }

    @Test
    func theSourcesAreFound() throws {
        #expect(try Self.sources().count > 10)
    }

    @Test
    func nothingRedrawsEveryFrame() throws {
        for (path, text) in try Self.sources() {
            let code = Self.code(text)
            #expect(!code.contains("TimelineView(.animation"), "\(path): per-frame SwiftUI; use Core Animation or a 1s schedule")
        }
    }

    @Test
    func repeatingTimersLetMacOSCoalesceThem() throws {
        for (path, text) in try Self.sources() {
            let code = Self.code(text)
            let repeating = Self.count("repeats: true", in: code)
            #expect(Self.count(".tolerance", in: code) >= repeating, "\(path): a repeating Timer without a tolerance")
            let dispatchTimers = Self.count("makeTimerSource", in: code)
            #expect(Self.count("leeway:", in: code) >= dispatchTimers, "\(path): a dispatch timer without leeway")
        }
    }

    @Test
    func displayLinksAreStopped() throws {
        for (path, text) in try Self.sources() {
            let code = Self.code(text)
            if code.contains("CVDisplayLinkStart") {
                #expect(code.contains("CVDisplayLinkStop"), "\(path): a display link that never stops")
            }
            if code.contains("CADisplayLink") || code.contains(".displayLink(") {
                #expect(code.contains("invalidate()") || code.contains("isPaused"), "\(path): a display link that never stops")
            }
        }
    }

    /// Mouse-moved events arrive hundreds of times a second; a tap on them
    /// wakes the app that often for as long as the feature is on.
    @Test
    func noTapListensToEveryMouseMove() throws {
        // Off by default, and about where the pointer is. Both listen only,
        // and drop nearly every move on the tap's thread, without waking the
        // main one: Dock Preview unless it's near the Dock, Focus Follows
        // Mouse while a check is already due.
        let allowed: Set<String> = [
            "Sources/NotchTuneApp/Tools/Window/DockPreview/DockPreviewModule.swift",
            "Sources/NotchTuneApp/Tools/Window/FocusFollowsMouse/FocusFollowsMouseModule.swift",
            // Not a tap: macOS's count of them, read a few times after a
            // change of the permission.
            "Sources/NotchTuneApp/Tools/ToolKit/AccessWatch.swift",
            // Not a tap: the crosshair's own window, up only while picking.
            "Sources/NotchTuneApp/Tools/Capture/CaptureSelection.swift",
        ]
        var found: Set<String> = []
        for (path, text) in try Self.sources() where Self.code(text).contains(".mouseMoved") {
            found.insert(path)
            #expect(allowed.contains(path), "\(path): listens to every pointer move; explain and allow it here if it's truly needed")
        }
        #expect(found == allowed, "one that no longer does can leave the list")
    }
}
