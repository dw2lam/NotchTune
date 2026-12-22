import Foundation
import Testing
@testable import NotchTuneApp

/// The Network card's speed test: parsing `networkQuality -c`, the run's
/// states, and stopping the process.
struct SpeedTestParserTests {
    /// A real `networkQuality -c -M 5` run (macOS 27.2), latency arrays
    /// shortened. Keys checked against the tool: `dl_throughput` and
    /// `ul_throughput` in bits/s, `responsiveness` in RPM, `base_rtt` in ms.
    static let fixture = #"""

{
  "base_rtt": 32.243099212646484,
  "cli_options": [
    "-c",
    "-M",
    "5"
  ],
  "dl_bytes_transferred": 82718757,
  "dl_flows": 5,
  "dl_phase_duration": 4.871538996696472,
  "dl_phase_end": "2026-12-13 19:28:45.880",
  "dl_phase_start": "2026-12-13 19:28:41.009",
  "dl_throughput": 160239376,
  "draft_version": 8,
  "end_date": "2026-12-13 19:28:45.885",
  "il_h2_req_resp": [
    29.229045867919922,
    26.216983795166016,
    31.846046447753906,
    27.708053588867188
  ],
  "il_tcp_handshake_443": [
    30,
    30,
    30,
    30
  ],
  "il_tls_handshake": [
    35,
    37,
    32,
    37
  ],
  "interface_name": "en0",
  "lud_foreign_h2_req_resp": [
    86,
    99,
    97,
    102
  ],
  "lud_foreign_tcp_handshake_443": [
    14,
    19,
    12,
    15
  ],
  "lud_foreign_tls_handshake": [
    148,
    299,
    225,
    258
  ],
  "lud_self_h2_req_resp": [
    311,
    270,
    239,
    197
  ],
  "os_version": "Version 27.2.1 (Build 26B131)",
  "other": {
    "ecn_values": {
      "ecn_disabled": 59
    },
    "interface-type": {
      "wifi": 59
    },
    "l4s_enablement": {
      "disabled": 59
    },
    "protocols_seen": {
      "h2": 59
    },
    "proxy_state": {
      "not_proxied": 59
    },
    "rat": {
      "unknown": 59
    }
  },
  "responsiveness": 213.29629516601562,
  "start_date": "2026-12-13 19:28:40.748",
  "test_endpoint": "usscz2-edge-bx-028.aaplimg.com",
  "ul_bytes_transferred": 14680064,
  "ul_flows": 5,
  "ul_phase_duration": 4.871538996696472,
  "ul_phase_end": "2026-12-13 19:28:45.880",
  "ul_phase_start": "2026-12-13 19:28:41.009",
  "ul_throughput": 51783108
}
"""#

    @Test
    func aRealRunParses() throws {
        let result = try SpeedTestParser.parse(Data(Self.fixture.utf8))
        #expect(result.downloadBitsPerSecond == 160_239_376)
        #expect(result.uploadBitsPerSecond == 51_783_108)
        #expect(abs((result.responsivenessRPM ?? 0) - 213.296) < 0.01)
        #expect(abs((result.baseRTTMilliseconds ?? 0) - 32.243) < 0.01)
        #expect(result.interfaceName == "en0")
        #expect(result.endpoint == "usscz2-edge-bx-028.aaplimg.com")
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: result.finishedAt)
        #expect(parts.year == 2026 && parts.month == 12 && parts.day == 13)
        #expect(parts.hour == 19 && parts.minute == 28 && parts.second == 45)
    }

    @Test
    func aMissingEndDateFallsBackToNow() throws {
        let now = Date(timeIntervalSince1970: 1_000)
        let result = try SpeedTestParser.parse(Data(#"{"dl_throughput": 1e6}"#.utf8), now: now)
        #expect(result.finishedAt == now)
        #expect(result.uploadBitsPerSecond == nil)
        #expect(result.responsivenessRPM == nil)
    }

    @Test
    func anErrorReportIsAFailure() {
        let json = #"{"error_code": -1009, "error_domain": "NSURLErrorDomain", "os_version": "x"}"#
        #expect(throws: SpeedTestFailure.failed("NSURLErrorDomain -1009")) {
            try SpeedTestParser.parse(Data(json.utf8))
        }
    }

    @Test
    func otherOutputIsUnreadable() {
        #expect(throws: SpeedTestFailure.unreadable) { try SpeedTestParser.parse(Data("Uplink capacity: 50 Mbps".utf8)) }
        #expect(throws: SpeedTestFailure.unreadable) { try SpeedTestParser.parse(Data(#"{"os_version": "x"}"#.utf8)) }
        #expect(throws: SpeedTestFailure.unreadable) { try SpeedTestParser.parse(Data()) }
    }

    @Test
    func figuresFormat() {
        #expect(SpeedTestFormat.bitrate(160_239_376) == "160 Mbps")
        #expect(SpeedTestFormat.bitrate(51_783_108) == "51.8 Mbps")
        #expect(SpeedTestFormat.bitrate(8_400_000) == "8.4 Mbps")
        #expect(SpeedTestFormat.bitrate(1_234_000_000) == "1.2 Gbps")
        #expect(SpeedTestFormat.bitrate(nil) == nil)
        #expect(SpeedTestFormat.bitrate(-1) == nil)
        #expect(SpeedTestFormat.responsiveness(213.3) == "213 RPM")
        #expect(SpeedTestFormat.responsiveness(0) == nil)
        #expect(SpeedTestFormat.latency(32.24) == "32 ms")
    }
}

/// A runner that waits until released, then returns `output` (or throws).
final class FakeNetworkQualityRunner: NetworkQualityRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var _runs = 0
    private var _cancellations = 0
    var output: Result<Data, SpeedTestFailure>
    let delay: Duration

    init(output: Result<Data, SpeedTestFailure> = .success(Data(SpeedTestParserTests.fixture.utf8)), delay: Duration = .milliseconds(30)) {
        self.output = output
        self.delay = delay
    }

    var runs: Int { lock.withLock { _runs } }
    var cancellations: Int { lock.withLock { _cancellations } }

    func run() async throws -> Data {
        lock.withLock { _runs += 1 }
        do {
            try await Task.sleep(for: delay)
        } catch {
            lock.withLock { _cancellations += 1 }
            throw CancellationError()
        }
        return try output.get()
    }
}

@MainActor
struct NetworkSpeedTestTests {
    private func waitUntil(_ condition: () -> Bool) async throws {
        // Only a failure waits this long: it allows for a very busy Mac.
        let end = ContinuousClock.now + .seconds(30)
        while !condition(), .now < end { try await Task.sleep(for: .milliseconds(10)) }
        #expect(condition())
    }

    @Test
    func aRunGoesFromIdleThroughRunningToItsResult() async throws {
        let runner = FakeNetworkQualityRunner()
        let test = NetworkSpeedTest(runner: runner)
        #expect(test.state == .idle)
        test.start()
        #expect(test.isRunning)
        test.start() // a second click while running does nothing
        try await waitUntil { !test.isRunning }
        #expect(runner.runs == 1)
        guard case .finished(let result) = test.state else {
            Issue.record("expected a result, got \(test.state)")
            return
        }
        #expect(result.downloadBitsPerSecond == 160_239_376)
        #expect(test.lastResult == result)
    }

    @Test
    func aFailureKeepsTheLastResult() async throws {
        let runner = FakeNetworkQualityRunner()
        let test = NetworkSpeedTest(runner: runner)
        test.start()
        try await waitUntil { !test.isRunning }
        let first = try #require(test.lastResult)

        runner.output = .failure(.failed(nil))
        test.start()
        try await waitUntil { !test.isRunning }
        #expect(test.state == .failed(.failed(nil)))
        #expect(test.lastResult == first)
        test.dismissFailure()
        #expect(test.state == .finished(first))
    }

    @Test
    func cancelStopsTheRunAndGoesBack() async throws {
        let runner = FakeNetworkQualityRunner(delay: .seconds(30))
        let test = NetworkSpeedTest(runner: runner)
        test.start()
        try await waitUntil { runner.runs == 1 }
        test.cancel()
        #expect(test.state == .idle)
        try await waitUntil { runner.cancellations == 1 }
    }

    @Test
    func closingTheNotchStopsARunAfterTheGrace() async throws {
        let runner = FakeNetworkQualityRunner(delay: .seconds(30))
        let test = NetworkSpeedTest(runner: runner, closeGrace: .milliseconds(40))
        test.start()
        try await waitUntil { runner.runs == 1 }

        // Back within the grace: the run carries on.
        test.viewWentAway()
        test.viewCameBack()
        try await Task.sleep(for: .milliseconds(120))
        #expect(test.isRunning)

        // Gone for good: it stops.
        test.viewWentAway()
        try await waitUntil { !test.isRunning }
        #expect(test.state == .idle)
        try await waitUntil { runner.cancellations == 1 }
    }

    @Test
    func nothingRunsWithoutAClick() async throws {
        let runner = FakeNetworkQualityRunner()
        let test = NetworkSpeedTest(runner: runner)
        test.viewWentAway()
        test.viewCameBack()
        test.cancel()
        try await Task.sleep(for: .milliseconds(60))
        #expect(runner.runs == 0)
        #expect(test.state == .idle)
    }
}

/// The real runner's process handling, with stand-in executables (never
/// networkQuality itself).
struct ProcessNetworkQualityRunnerTests {
    @Test
    func itReturnsWhatTheProcessPrints() async throws {
        let runner = ProcessNetworkQualityRunner(executable: URL(fileURLWithPath: "/bin/echo"), arguments: [#"{"dl_throughput": 5}"#])
        let data = try await runner.run()
        #expect(try SpeedTestParser.parse(data).downloadBitsPerSecond == 5)
    }

    @Test
    func cancellingTerminatesTheProcess() async throws {
        let runner = ProcessNetworkQualityRunner(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"])
        let started = Date()
        let task = Task { try await runner.run() }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(Date().timeIntervalSince(started) < 5)
    }

    @Test
    func aMissingToolIsUnavailable() async {
        let runner = ProcessNetworkQualityRunner(executable: URL(fileURLWithPath: "/nonexistent/networkQuality"))
        await #expect(throws: SpeedTestFailure.unavailable) { try await runner.run() }
    }

    @Test
    func theRealCommandAsksForJSONWithACap() {
        let runner = ProcessNetworkQualityRunner()
        #expect(runner.executable.path == "/usr/bin/networkQuality")
        #expect(runner.arguments == ["-c", "-M", "25"])
    }
}
