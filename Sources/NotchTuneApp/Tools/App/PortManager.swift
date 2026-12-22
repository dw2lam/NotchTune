// Ported from Vorssaint (Sources/Vorssaint/Services/PortManager), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import Darwin
import Foundation
import Observation

/// One program listening on one TCP port.
struct ListeningPort: Identifiable, Equatable, Sendable {
    let port: Int
    /// As lsof prints them, such as `*:3000` or `127.0.0.1:3000`.
    var addresses: [String]
    let pid: pid_t
    let process: String
    let user: String
    let uid: uid_t
    var path = ""
    /// When the process started. A pid alone is reused, so a stop confirmed
    /// from an old row must match this too.
    var startedAt: UInt64?

    var id: String { "\(port)-\(pid)" }

    /// Other machines on the network can reach it, unless a firewall says no.
    var isOnNetwork: Bool { addresses.contains { ["*", "0.0.0.0", "::"].contains(PortList.host($0)) } }

    var copyText: String { "localhost:\(port)" }

    /// A wildcard isn't a destination, and localhost may not reach a program
    /// bound to one address.
    var browserURL: URL? {
        guard (1...65535).contains(port) else { return nil }
        let hosts = addresses.map(PortList.host)
        let reachable = hosts.contains { ["*", "0.0.0.0", "::", "127.0.0.1", "::1"].contains($0) }
        let host = reachable ? "localhost" : hosts.first ?? "localhost"
        return URL(string: "http://\(host.contains(":") ? "[\(host)]" : host):\(port)")
    }
}

enum PortList {
    static let command = AppToolCommand(
        "/usr/sbin/lsof", ["-nP", "+c0", "-iTCP", "-sTCP:LISTEN", "-F", "pcuLn"], timeout: 5
    )

    /// The part before the port, without an IPv6 address's brackets.
    static func host(_ address: String) -> String {
        guard let colon = address.lastIndex(of: ":") else { return address }
        return address[..<colon].trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    }

    /// lsof's field output: one letter, then the value. `p` starts a process
    /// and `f` a file of it.
    static func parse(_ text: String) -> [ListeningPort] {
        var pid: pid_t = 0, name = "", user = "", uid: uid_t = 0
        var rows: [String: ListeningPort] = [:]
        for line in text.split(separator: "\n") {
            let value = String(line.dropFirst())
            switch line.first {
            case "p": (pid, name, user, uid) = (pid_t(value) ?? 0, "", "", 0)
            case "c": name = unescaped(value)
            case "L": user = value
            case "u": uid = uid_t(value) ?? 0
            case "n":
                // "a->b" is a connection, not a listener.
                guard pid > 0, !value.contains("->"), let last = value.split(separator: ":").last,
                      let port = Int(last), (1...65535).contains(port) else { continue }
                let row = ListeningPort(port: port, addresses: [value], pid: pid, process: name, user: user, uid: uid)
                if rows[row.id] == nil {
                    rows[row.id] = row
                } else if rows[row.id]?.addresses.contains(value) == false {
                    rows[row.id]?.addresses.append(value)
                }
            default: continue
            }
        }
        return rows.values.sorted { ($0.port, $0.process, $0.pid) < ($1.port, $1.process, $1.pid) }
    }

    /// lsof writes a space in a name as `\x20`.
    static func unescaped(_ name: String) -> String {
        guard name.contains("\\x") else { return name }
        var bytes: [UInt8] = []
        var rest = Array(name.utf8)[...]
        while let byte = rest.first {
            if byte == UInt8(ascii: "\\"), rest.count >= 4, rest[rest.startIndex + 1] == UInt8(ascii: "x"),
               let code = UInt8(String(decoding: rest[(rest.startIndex + 2)..<(rest.startIndex + 4)], as: UTF8.self), radix: 16) {
                bytes.append(code)
                rest = rest.dropFirst(4)
            } else {
                bytes.append(byte)
                rest = rest.dropFirst()
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    static func isSystem(_ row: ListeningPort) -> Bool { ProtectedApps.isSystemPath(row.path) }

    /// Never the kernel, launchd, the login session or NotchTune.
    static func mayStop(_ row: ListeningPort, uid: uid_t, ownPID: pid_t) -> Bool {
        row.pid > 1 && row.pid != ownPID && row.uid == uid && row.startedAt != nil && !isSystem(row)
            && !["launchd", "windowserver", "loginwindow", "kernel_task"].contains(row.process.lowercased())
    }
}

/// What the kernel says about a process. Only reads.
struct ProcessFacts: Sendable {
    var startedAt: @Sendable (pid_t) -> UInt64?
    var path: @Sendable (pid_t) -> String

    static let live = ProcessFacts(
        startedAt: { pid in
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
            return info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
        },
        path: { pid in
            var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
            let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
            return length > 0 ? String(decoding: buffer.prefix(Int(length)), as: UTF8.self) : ""
        }
    )
}

@MainActor
@Observable
final class PortManagerModel {
    /// A stop in progress: asked for, sent, or refused by the process.
    enum Stop: Equatable {
        case confirming(ListeningPort)
        case stopping(ListeningPort)
        /// It's still there after SIGTERM.
        case stillRunning(ListeningPort)
        case failed(ListeningPort)

        var row: ListeningPort {
            switch self {
            case .confirming(let row), .stopping(let row), .stillRunning(let row), .failed(let row): row
            }
        }
    }

    private(set) var ports: [ListeningPort] = []
    private(set) var hasLoaded = false
    private(set) var failed = false
    var stop: Stop?

    @ObservationIgnored let services: AppToolServices
    @ObservationIgnored private let options: AppToolOptions
    @ObservationIgnored private let facts: ProcessFacts
    @ObservationIgnored private let uid: uid_t
    @ObservationIgnored private let pause: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var stopTask: Task<Void, Never>?
    var showsSystem: Bool { didSet { options.set("showsSystem", showsSystem) } }

    static let interval: Duration = .seconds(5)

    init(services: AppToolServices, options: AppToolOptions, facts: ProcessFacts = .live, uid: uid_t = getuid(),
         pause: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0, tolerance: .seconds(1)) }) {
        self.services = services
        self.options = options
        self.facts = facts
        self.uid = uid
        self.pause = pause
        showsSystem = options.bool("showsSystem", false)
    }

    var visiblePorts: [ListeningPort] { showsSystem ? ports : ports.filter { !PortList.isSystem($0) } }
    var hiddenCount: Int { ports.count - visiblePorts.count }

    func mayStop(_ row: ListeningPort) -> Bool { PortList.mayStop(row, uid: uid, ownPID: getpid()) }

    /// Lists again every few seconds until the task is cancelled, which
    /// happens as soon as the card is out of sight.
    func keepRefreshing() async {
        while !Task.isCancelled {
            await refresh()
            do { try await pause(Self.interval) } catch { return }
        }
    }

    func refresh() async {
        let services = services, facts = facts
        let found = await Task.detached(priority: .utility) { () -> [ListeningPort]? in
            let result = await services.run(PortList.command, nil)
            // lsof exits 1 when nothing is listening.
            guard result.status >= 0 else { return nil }
            return PortList.parse(result.text).map { row in
                var row = row
                row.startedAt = facts.startedAt(row.pid)
                row.path = facts.path(row.pid)
                return row
            }
        }.value
        guard !Task.isCancelled else { return }
        failed = found == nil
        if let found, found != ports { ports = found }
        hasLoaded = true
    }

    /// Stops the process behind a confirmed row. A second, separate click
    /// forces it.
    func confirmStop(force: Bool = false) {
        guard let row = stop?.row, mayStop(row) else { return }
        // The process may have ended and its pid been given to another.
        guard facts.startedAt(row.pid) == row.startedAt else {
            stop = nil
            return
        }
        guard services.signal(row.pid, force ? SIGKILL : SIGTERM) == 0 else {
            stop = .failed(row)
            return
        }
        stop = .stopping(row)
        stopTask?.cancel()
        stopTask = Task { [weak self, facts, pause] in
            for _ in 0..<6 {
                do { try await pause(.milliseconds(400)) } catch { return }
                if facts.startedAt(row.pid) != row.startedAt { break }
            }
            guard let self, case .stopping(row) = stop else { return }
            stop = facts.startedAt(row.pid) == row.startedAt ? (force ? .failed(row) : .stillRunning(row)) : nil
            await refresh()
        }
    }

    func reset() {
        stopTask?.cancel()
        stopTask = nil
        stop = nil
        ports = []
        hasLoaded = false
        failed = false
    }
}
