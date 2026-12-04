import Foundation
import NotchTuneFanKit

enum FanHelperClientError: Error, Equatable, LocalizedError {
    /// No helper answered (not installed, not running, or it turned this
    /// app away because the signatures don't match).
    case unreachable(String)
    case timedOut

    var errorDescription: String? {
        switch self {
        case .unreachable(let detail): "The fan helper didn't answer (\(detail))"
        case .timedOut: "The fan helper took too long to answer"
        }
    }
}

/// The app's side of the helper's XPC API. Tests swap in a fake.
protocol FanHelperConnecting: AnyObject, Sendable {
    func version() async throws -> Int
    func readFans() async throws -> FanHelperResponse
    func setMode(fan: Int, manual: Bool) async throws -> FanHelperResponse
    func setTarget(fan: Int, rpm: Double) async throws -> FanHelperResponse
    func resetAll() async throws -> FanHelperResponse
    /// For quitting: blocks up to `timeout` seconds.
    func resetAllBlocking(timeout: TimeInterval)
    /// Drops the connection (the helper hands the fans back if this client
    /// held them).
    func disconnect()
}

/// Talks to the installed helper's mach service. The connection is opened
/// on first use and dropped when the controller goes back to automatic,
/// so an idle NotchTune holds nothing open.
final class XPCFanHelperClient: FanHelperConnecting, @unchecked Sendable {
    private let serviceName: String
    /// Pins the helper too, when this app is signed with a certificate: the
    /// service must be signed as `serviceName` with the same certificate.
    private let helperRequirement: String?
    private let lock = NSLock()
    private var connection: NSXPCConnection?

    init(serviceName: String) {
        self.serviceName = serviceName
        let signing = FanClientRequirement.currentProcessSigning()
        helperRequirement = FanClientRequirement.make(
            clientIdentifier: serviceName,
            teamID: signing.teamID,
            leafCertificateSHA1: signing.leafCertificateSHA1
        )
    }

    deinit {
        connection?.invalidate()
    }

    private func currentConnection() -> NSXPCConnection {
        lock.withLock {
            if let connection { return connection }
            let connection = NSXPCConnection(machServiceName: serviceName, options: .privileged)
            connection.remoteObjectInterface = .fanHelper()
            if let helperRequirement {
                connection.setCodeSigningRequirement(helperRequirement)
            }
            connection.invalidationHandler = { [weak self, weak connection] in
                guard let self, let connection else { return }
                self.lock.withLock {
                    if self.connection === connection { self.connection = nil }
                }
            }
            connection.resume()
            self.connection = connection
            return connection
        }
    }

    func disconnect() {
        let old = lock.withLock { () -> NSXPCConnection? in
            defer { connection = nil }
            return connection
        }
        old?.invalidate()
    }

    func version() async throws -> Int {
        try await call { proxy, done in proxy.helperVersion { done($0) } }
    }

    func readFans() async throws -> FanHelperResponse {
        FanHelperResponse.decode(try await call { proxy, done in proxy.readFans { done($0) } })
    }

    func setMode(fan: Int, manual: Bool) async throws -> FanHelperResponse {
        FanHelperResponse.decode(try await call { proxy, done in proxy.setFanMode(fan, manual: manual) { done($0) } })
    }

    func setTarget(fan: Int, rpm: Double) async throws -> FanHelperResponse {
        FanHelperResponse.decode(try await call { proxy, done in proxy.setFanTarget(fan, rpm: rpm) { done($0) } })
    }

    func resetAll() async throws -> FanHelperResponse {
        FanHelperResponse.decode(try await call { proxy, done in proxy.resetAllFans { done($0) } })
    }

    func resetAllBlocking(timeout: TimeInterval) {
        let done = DispatchSemaphore(value: 0)
        let proxy = currentConnection().remoteObjectProxyWithErrorHandler { _ in done.signal() } as? FanHelperXPCProtocol
        proxy?.resetAllFans { _ in done.signal() }
        _ = done.wait(timeout: .now() + timeout)
    }

    /// One call with a reply, an error, or a timeout, whichever comes first.
    /// The timeout allows for a mode switch that waits out an unlock (10 s).
    private func call<T: Sendable>(
        timeout: TimeInterval = 20,
        _ body: @escaping (FanHelperXPCProtocol, @escaping @Sendable (T) -> Void) -> Void
    ) async throws -> T {
        let connection = currentConnection()
        return try await withCheckedThrowingContinuation { continuation in
            let once = ResumeOnce(continuation)
            let proxy = connection.remoteObjectProxyWithErrorHandler { error in
                once.resume(throwing: FanHelperClientError.unreachable((error as NSError).localizedDescription))
            } as? FanHelperXPCProtocol
            guard let proxy else {
                once.resume(throwing: FanHelperClientError.unreachable("no proxy"))
                return
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) {
                once.resume(throwing: FanHelperClientError.timedOut)
            }
            body(proxy) { once.resume(returning: $0) }
        }
    }
}

/// Resumes a continuation exactly once, from whichever callback is first.
private final class ResumeOnce<T: Sendable>: @unchecked Sendable {
    private var continuation: CheckedContinuation<T, any Error>?
    private let lock = NSLock()

    init(_ continuation: CheckedContinuation<T, any Error>) {
        self.continuation = continuation
    }

    func resume(returning value: T) {
        take()?.resume(returning: value)
    }

    func resume(throwing error: any Error) {
        take()?.resume(throwing: error)
    }

    private func take() -> CheckedContinuation<T, any Error>? {
        lock.withLock {
            defer { continuation = nil }
            return continuation
        }
    }
}
