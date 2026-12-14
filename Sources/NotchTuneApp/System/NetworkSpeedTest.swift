import Foundation

/// One finished run of macOS's `networkQuality`.
struct SpeedTestResult: Equatable, Sendable {
    /// Bits per second (`dl_throughput`, `ul_throughput`).
    var downloadBitsPerSecond: Double?
    var uploadBitsPerSecond: Double?
    /// Round trips per minute under load (`responsiveness`): higher is better.
    var responsivenessRPM: Double?
    /// Idle round-trip time in milliseconds (`base_rtt`).
    var baseRTTMilliseconds: Double?
    /// The interface the test ran over (`interface_name`).
    var interfaceName: String?
    /// The Apple server it measured against (`test_endpoint`).
    var endpoint: String?
    /// When the run ended (`end_date`, else when NotchTune read the result).
    var finishedAt: Date
}

/// Why a speed test produced no result.
enum SpeedTestFailure: Error, Equatable, Sendable {
    /// `/usr/bin/networkQuality` is missing or wouldn't launch.
    case unavailable
    /// The tool ran but reported an error (offline, server unreachable).
    case failed(String?)
    /// Output that isn't the JSON `networkQuality -c` writes.
    case unreadable
}

/// Reads the JSON `networkQuality -c` prints. Pure, so it is unit tested
/// against a captured run.
enum SpeedTestParser {
    private struct Output: Decodable {
        var dl_throughput: Double?
        var ul_throughput: Double?
        var responsiveness: Double?
        var base_rtt: Double?
        var interface_name: String?
        var test_endpoint: String?
        var end_date: String?
        var error_code: Int?
        var error_domain: String?
    }

    /// `end_date` as networkQuality writes it: local time, milliseconds.
    private static func date(_ text: String?) -> Date? {
        guard let text else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter.date(from: text)
    }

    /// The result, or why there isn't one. `now` stands in for a missing
    /// or unreadable `end_date`.
    static func parse(_ data: Data, now: Date = Date()) throws(SpeedTestFailure) -> SpeedTestResult {
        let output: Output
        do {
            output = try JSONDecoder().decode(Output.self, from: data)
        } catch {
            throw .unreadable
        }
        guard output.dl_throughput != nil || output.ul_throughput != nil else {
            if output.error_code != nil || output.error_domain != nil {
                throw .failed(output.error_code.map { "\(output.error_domain ?? "error") \($0)" })
            }
            throw .unreadable
        }
        return SpeedTestResult(
            downloadBitsPerSecond: output.dl_throughput,
            uploadBitsPerSecond: output.ul_throughput,
            responsivenessRPM: output.responsiveness,
            baseRTTMilliseconds: output.base_rtt,
            interfaceName: output.interface_name,
            endpoint: output.test_endpoint,
            finishedAt: date(output.end_date) ?? now
        )
    }
}

enum SpeedTestFormat {
    /// "160 Mbps", "51.8 Mbps", "8.4 Mbps", "1.2 Gbps"; nil for no figure.
    static func bitrate(_ bitsPerSecond: Double?) -> String? {
        guard let bitsPerSecond, bitsPerSecond.isFinite, bitsPerSecond >= 0 else { return nil }
        let mbps = bitsPerSecond / 1_000_000
        if mbps >= 1_000 {
            return String(format: "%.1f Gbps", mbps / 1_000)
        }
        if mbps >= 100 {
            return "\(Int(mbps.rounded())) Mbps"
        }
        return String(format: "%.1f Mbps", mbps)
    }

    /// "213 RPM".
    static func responsiveness(_ rpm: Double?) -> String? {
        guard let rpm, rpm.isFinite, rpm > 0 else { return nil }
        return "\(Int(rpm.rounded())) RPM"
    }

    /// "32 ms".
    static func latency(_ milliseconds: Double?) -> String? {
        guard let milliseconds, milliseconds.isFinite, milliseconds > 0 else { return nil }
        return "\(Int(milliseconds.rounded())) ms"
    }
}

/// Runs `networkQuality` once and hands back its standard output. A
/// protocol so tests and renders use a fake instead of real bandwidth.
protocol NetworkQualityRunning: Sendable {
    /// Cancelling the calling task stops the run (the process is
    /// terminated) and throws `CancellationError`.
    func run() async throws -> Data
}

/// The real `/usr/bin/networkQuality -c`: download and upload in parallel,
/// computer-readable output, capped at 25 s.
struct ProcessNetworkQualityRunner: NetworkQualityRunning {
    var executable = URL(fileURLWithPath: "/usr/bin/networkQuality")
    /// `-c`: JSON on stdout; `-M`: stop after this many seconds at most.
    var arguments = ["-c", "-M", "25"]

    func run() async throws -> Data {
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw SpeedTestFailure.unavailable
        }
        let control = ProcessControl()
        let executable = executable
        let arguments = arguments
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, any Error>) in
                // A thread of its own: reading to EOF blocks for the whole run.
                DispatchQueue.global(qos: .utility).async {
                    let process = Process()
                    process.executableURL = executable
                    process.arguments = arguments
                    let output = Pipe()
                    process.standardOutput = output
                    process.standardError = FileHandle.nullDevice
                    process.standardInput = FileHandle.nullDevice
                    guard control.adopt(process) else {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    do {
                        try process.run()
                    } catch {
                        continuation.resume(throwing: SpeedTestFailure.unavailable)
                        return
                    }
                    // A cancel that landed between adopt and run.
                    if control.isCancelled { process.terminate() }
                    let data = output.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    if control.isCancelled {
                        continuation.resume(throwing: CancellationError())
                    } else if process.terminationStatus != 0, data.isEmpty {
                        continuation.resume(throwing: SpeedTestFailure.failed("exit \(process.terminationStatus)"))
                    } else {
                        continuation.resume(returning: data)
                    }
                }
            }
        } onCancel: {
            control.cancel()
        }
    }

    /// The running process, shared with the cancellation handler.
    private final class ProcessControl: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var cancelled = false

        var isCancelled: Bool {
            lock.withLock { cancelled }
        }

        /// False when the run was cancelled before it started.
        func adopt(_ process: Process) -> Bool {
            lock.withLock {
                self.process = process
                return !cancelled
            }
        }

        func cancel() {
            let process = lock.withLock {
                cancelled = true
                return self.process
            }
            if let process, process.isRunning {
                process.terminate()
            }
        }
    }
}

/// The Network card's speed test. Runs only when the user clicks (it uses
/// real bandwidth for up to 25 s),
/// keeps the last result for the session, and stops the process on
/// Cancel, when the notch stays closed past `closeGrace`, or at quit.
@MainActor
@Observable
final class NetworkSpeedTest {
    enum State: Equatable {
        case idle
        case running(startedAt: Date)
        case finished(SpeedTestResult)
        case failed(SpeedTestFailure)
    }

    private(set) var state: State = .idle
    /// The newest result this session; a later failed or cancelled run
    /// leaves it in place.
    private(set) var lastResult: SpeedTestResult?

    /// How long a run usually takes, for the progress bar.
    nonisolated static let expectedDuration: TimeInterval = 20

    @ObservationIgnored private let runner: any NetworkQualityRunning
    @ObservationIgnored private let closeGrace: Duration
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private var run: Task<Void, Never>?
    @ObservationIgnored private var pendingStop: Task<Void, Never>?
    /// Tells a run's late completion from the current one's.
    @ObservationIgnored private var generation = 0

    init(
        runner: any NetworkQualityRunning = ProcessNetworkQualityRunner(),
        closeGrace: Duration = .seconds(5),
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.runner = runner
        self.closeGrace = closeGrace
        self.now = now
    }

    var isRunning: Bool {
        if case .running = state { true } else { false }
    }

    /// Starts a run unless one is going.
    func start() {
        guard !isRunning else { return }
        pendingStop?.cancel()
        pendingStop = nil
        generation += 1
        let generation = generation
        state = .running(startedAt: now())
        let runner = runner
        let now = now
        run = Task { [weak self] in
            let outcome: Result<SpeedTestResult, SpeedTestFailure>
            do {
                let data = try await runner.run()
                outcome = Result { () throws(SpeedTestFailure) in try SpeedTestParser.parse(data, now: now()) }
            } catch is CancellationError {
                return
            } catch let failure as SpeedTestFailure {
                outcome = .failure(failure)
            } catch {
                outcome = .failure(.failed(nil))
            }
            guard !Task.isCancelled, let self, self.generation == generation else { return }
            self.finish(outcome)
        }
    }

    private func finish(_ outcome: Result<SpeedTestResult, SpeedTestFailure>) {
        run = nil
        switch outcome {
        case .success(let result):
            lastResult = result
            state = .finished(result)
        case .failure(let failure):
            state = .failed(failure)
        }
    }

    /// Stops a run (terminating the process) and goes back to the last
    /// result, or to idle.
    func cancel() {
        pendingStop?.cancel()
        pendingStop = nil
        guard isRunning else { return }
        generation += 1
        run?.cancel()
        run = nil
        state = lastResult.map(State.finished) ?? .idle
    }

    /// Clears a failure back to the last result (or idle).
    func dismissFailure() {
        guard case .failed = state else { return }
        state = lastResult.map(State.finished) ?? .idle
    }

    /// The notch closed (or left the Vitals tab): a run stops unless it
    /// comes back within `closeGrace`, so a quick close and reopen doesn't
    /// throw the test away.
    func viewWentAway() {
        guard isRunning, pendingStop == nil else { return }
        let grace = closeGrace
        pendingStop = Task { [weak self] in
            try? await Task.sleep(for: grace)
            guard !Task.isCancelled, let self else { return }
            self.pendingStop = nil
            self.cancel()
        }
    }

    /// Back on screen before the grace ran out.
    func viewCameBack() {
        pendingStop?.cancel()
        pendingStop = nil
    }

    // MARK: Previews and tests

    /// Puts the test in `state` without running anything (renders).
    func load(_ state: State, lastResult: SpeedTestResult? = nil) {
        self.state = state
        if case .finished(let result) = state {
            self.lastResult = result
        } else if let lastResult {
            self.lastResult = lastResult
        }
    }
}
