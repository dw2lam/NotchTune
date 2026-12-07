// Stands in for Airband's EventLog (https://tangled.org/kaeden.codes/airband,
// Sources/Airband/Support/EventLog.swift; MIT, (c) 2026 Kaeden Murphy).
// NotchTune has no diagnostics menu, so transitions go to the unified log
// (subsystem app.notchtune, category high-stereo) and a short in-memory tail
// that tests and the Settings page can read.

import Foundation
import os

public enum HighStereoLog {
    private static let logger = Logger(subsystem: "app.notchtune", category: "high-stereo")
    private static let lock = NSLock()
    nonisolated(unsafe) private static var tail: [String] = []
    private static let maxEntries = 60

    public static func log(_ message: String) {
        logger.debug("\(message, privacy: .public)")
        lock.lock()
        tail.append(message)
        if tail.count > maxEntries {
            tail.removeFirst(tail.count - maxEntries)
        }
        lock.unlock()
    }

    /// The latest messages, oldest first.
    public static func recent() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return tail
    }
}
