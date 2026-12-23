import Darwin
import Foundation

/// Runs a helper with a hard deadline. Hooks sit on the agent's critical path
/// and the app's main actor can't wait either, so nothing here may block on a
/// child that never exits (a pending Automation prompt holds `osascript`
/// open indefinitely).
public enum BoundedProcess {
    public struct Output: Equatable, Sendable {
        public var status: Int32
        public var stdout: Data
        /// Empty unless the run asked for it.
        public var stderr: Data

        public init(status: Int32, stdout: Data, stderr: Data = Data()) {
            self.status = status
            self.stdout = stdout
            self.stderr = stderr
        }

        public var text: String? {
            String(data: stdout, encoding: .utf8)
        }
    }

    public enum Failure: Error, Equatable {
        case timedOut
    }

    /// `nil` when the helper couldn't start or missed the deadline; a late
    /// child is killed, never waited for.
    public static func run(
        executablePath: String,
        arguments: [String],
        deadline: TimeInterval,
        environment: [String: String]? = nil,
        input: Data? = nil
    ) -> Output? {
        try? runThrowing(
            executablePath: executablePath,
            arguments: arguments,
            deadline: deadline,
            environment: environment,
            input: input
        )
    }

    /// `run`, for callers that need to tell a launch failure from
    /// `Failure.timedOut`, or want what the helper said on stderr.
    public static func runThrowing(
        executablePath: String,
        arguments: [String],
        deadline: TimeInterval,
        environment: [String: String]? = nil,
        input: Data? = nil,
        capturesStandardError: Bool = false
    ) throws -> Output {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        if let environment {
            process.environment = environment
        }

        let stdout = Pipe()
        let stderr = capturesStandardError ? Pipe() : nil
        let stdin = input.map { _ in Pipe() }
        process.standardOutput = stdout
        process.standardError = stderr ?? FileHandle.nullDevice
        if let stdin {
            process.standardInput = stdin
        }

        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }

        try process.run()

        // Drain while it runs: a child that fills a pipe buffer can't exit.
        let output = PipeReader(stdout)
        let errors = stderr.map(PipeReader.init)

        if let stdin, let input {
            ignoreBrokenPipe(on: stdin.fileHandleForWriting)
            try? stdin.fileHandleForWriting.write(contentsOf: input)
            try? stdin.fileHandleForWriting.close()
        }

        guard exited.wait(timeout: .now() + deadline) == .success else {
            kill(process.processIdentifier, SIGKILL)
            throw Failure.timedOut
        }

        return Output(
            status: process.terminationStatus,
            stdout: output.finish(),
            stderr: errors?.finish() ?? Data()
        )
    }

    /// Writing to a child that has already exited raises SIGPIPE, which
    /// kills this whole process; `try?` can't catch a signal. With this the
    /// write just fails.
    public static func ignoreBrokenPipe(on handle: FileHandle) {
        _ = fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1)
    }

    /// Reads a pipe as it fills.
    private final class PipeReader: @unchecked Sendable {
        private static let capacity = 65_536

        private let handle: FileHandle
        private let source: any DispatchSourceRead
        private let ended = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var data = Data()
        private var hasEnded = false
        private var isFinished = false

        init(_ pipe: Pipe) {
            handle = pipe.fileHandleForReading
            let descriptor = handle.fileDescriptor
            _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
            source = DispatchSource.makeReadSource(
                fileDescriptor: descriptor,
                queue: .global(qos: .userInitiated)
            )
            // These hold on to the reader until the pipe's last writer is
            // gone: a grandchild that outlives the helper can keep writing.
            source.setEventHandler { _ = self.read() }
            source.setCancelHandler { try? self.handle.close() }
            source.resume()
        }

        /// Everything the helper wrote. Call it once the helper has exited:
        /// what it left in the pipe is read here, not whenever a busy
        /// machine gets round to the handler above.
        func finish() -> Data {
            var left = Self.capacity
            while left > 0 {
                let count = read()
                if count == 0 { break }
                left -= count
            }
            // A grandchild can keep the pipe open past the helper's own exit.
            _ = ended.wait(timeout: .now() + 0.05)
            return lock.withLock {
                isFinished = true
                defer { data = Data() }
                return data
            }
        }

        /// How much there was, up to what a pipe holds.
        private func read() -> Int {
            lock.withLock {
                guard !hasEnded else { return 0 }
                var chunk = [UInt8](repeating: 0, count: Self.capacity)
                var count = 0
                repeat {
                    count = Darwin.read(handle.fileDescriptor, &chunk, chunk.count)
                } while count < 0 && errno == EINTR
                if count > 0 {
                    if !isFinished { data.append(contentsOf: chunk[..<count]) }
                    return count
                }
                if count == 0 || errno != EAGAIN {
                    hasEnded = true
                    source.cancel()
                    ended.signal()
                }
                return 0
            }
        }
    }
}
