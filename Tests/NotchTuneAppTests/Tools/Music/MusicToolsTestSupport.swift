import AppKit
import Observation
@testable import NotchTuneApp

/// A player that only exists here: nothing plays and nothing is asked.
@MainActor
@Observable
final class FakeMusicToolsPlayer: MusicToolsPlayer {
    var track: MusicToolsTrack?
    var isPlaying = true
    var position = 0.0
    var isScrubbing = false
    var artworkColor: NSColor?
    var showsClosedPill = false
    /// Where the player "really" is, returned when it's asked.
    @ObservationIgnored var actualPosition = 0.0
    @ObservationIgnored var samples = 0

    init(track: MusicToolsTrack? = .sample) { self.track = track }

    func samplePosition() -> Double {
        samples += 1
        position = actualPosition
        return actualPosition
    }
}

/// Timers that fire when the test says so.
@MainActor
final class FakeMusicToolsClock {
    private(set) var time = 1000.0
    private var timers: [Int: (due: Double, action: @MainActor () -> Void)] = [:]
    private var last = 0

    var waiting: Int { timers.count }
    var nextDelay: Double? { timers.values.map(\.due).min().map { $0 - time } }

    var clock: MusicToolsClock {
        MusicToolsClock(now: { self.time }, after: { delay, action in
            self.last += 1
            let id = self.last
            self.timers[id] = (self.time + max(0, delay), action)
            return { self.timers[id] = nil }
        })
    }

    func advance(by seconds: Double) {
        let end = time + seconds
        while let next = timers.filter({ $0.value.due <= end }).min(by: { $0.value.due < $1.value.due }) {
            time = max(time, next.value.due)
            timers[next.key] = nil
            next.value.action()
        }
        time = end
    }
}

extension MusicToolsTrack {
    static let sample = MusicToolsTrack(title: "Paper Harbour", artist: "The Test Fixtures", album: "Made Up", duration: 180, player: .spotify)
    static let other = MusicToolsTrack(title: "Second Fixture", artist: "The Test Fixtures", album: "Made Up", duration: 200, player: .spotify)
}

/// Invented lines. No real song's words belong in this repository.
enum PlaceholderLyrics {
    static let lines = [
        "First placeholder line, soft and slow",
        "Second placeholder, a little longer than the first one was",
        "Third line stands in for the chorus",
        "Fourth line answers it back",
        "",
        "Sixth line after a quiet bar",
        "Seventh line, nearly at the end",
        "Eighth and last, the fixture fades",
    ]

    /// One line every ten seconds, from 0:10.
    static let synced = lines.enumerated().map { index, text in
        String(format: "[%02d:%02d.00] %@", (index + 1) * 10 / 60, (index + 1) * 10 % 60, text)
    }.joined(separator: "\n")

    static let plain = lines.joined(separator: "\n")
}

@MainActor
func withScratchDefaults(_ body: @MainActor (UserDefaults) async throws -> Void) async rethrows {
    let name = scratchSuite("notchtune.tests.\(UUID().uuidString)")
    let defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }
    try await body(defaults)
}

/// Every way out to the system is replaced: the live ones open System
/// Settings or a prompt on the Mac running the tests.
@MainActor
func musicToolsContext(_ defaults: UserDefaults, opened: @escaping @MainActor (URL) -> Void = { _ in }) -> ToolContext {
    let permissions = PermissionCenter(probe: PermissionProbe(
        // What the live probe answers for these two.
        status: { [.audioCapture, .automation].contains($0) ? .whenUsed : .denied }, notifications: { .denied }))
    permissions.requester = PermissionCenter.Requester(
        control: { _, _ in }, screenRecording: {}, inputMonitoring: {}, open: opened)
    return ToolContext(store: ToolFeatureStore(defaults: defaults), permissions: permissions)
}

/// Lets changes followed through Observation arrive.
@MainActor
func musicToolsSettle() async {
    for _ in 0..<12 { await Task.yield() }
}

/// A screen that answers only to its own notices.
@MainActor
func isolatedMusicToolsScreen(_ center: NotificationCenter = NotificationCenter()) -> MusicToolsScreen {
    MusicToolsScreen(workspace: center, session: center)
}

func scratchMusicToolsFolder() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("notchtune-lyrics-\(UUID().uuidString)", isDirectory: true)
}
