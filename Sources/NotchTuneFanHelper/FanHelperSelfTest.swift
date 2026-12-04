import Foundation
import NotchTuneFanKit

/// `--self-test`: proves the helper's pieces work on this Mac without root
/// and without changing any fan. See main.swift.
enum FanHelperSelfTest {
    static func run() -> Int32 {
        guard getuid() != 0 else {
            print("self-test: refusing to run as root (it must not be able to write)")
            return 77
        }
        var failures = 0
        func check(_ ok: Bool, _ message: String) {
            print("\(ok ? "PASS" : "FAIL") \(message)")
            if !ok { failures += 1 }
        }

        guard let smc = IOKitSMC() else {
            print("FAIL AppleSMC can't be opened")
            return 1
        }
        let engine = FanControlEngine(smc: smc)
        let profile = engine.profile
        print("profile: \(profile.fanCount) fans, \(profile.strategy.rawValue), mode key \(profile.modeKeyFormat ?? "-"), Ftst \(profile.needsUnlock)")
        let handler = FanCommandHandler(engine: engine)

        // 1. Open anonymous listener: the protocol round-trips.
        let open = FanHelperService(handler: handler, clientRequirement: nil)
        let openListener = NSXPCListener.anonymous()
        openListener.delegate = open
        openListener.resume()
        let client = NSXPCConnection(listenerEndpoint: openListener.endpoint)
        client.remoteObjectInterface = .fanHelper()
        client.resume()
        defer { client.invalidate() }

        let version = call(client) { proxy, done in proxy.helperVersion { done(.version($0)) } }
        check(version == .version(FanHelperConstants.version), "helperVersion round trip (\(String(describing: version)))")

        if case .data(let data)? = call(client, { proxy, done in proxy.readFans { done(.data($0)) } }) {
            let response = FanHelperResponse.decode(data)
            let fans = response.snapshot?.fans ?? []
            check(response.error == nil && fans.count == profile.fanCount, "readFans round trip: \(fans.map { "fan \($0.index + 1) \(Int($0.actualRPM)) rpm [\(Int($0.minRPM))–\(Int($0.maxRPM))] target \(Int($0.targetRPM ?? 0)) manual \($0.isManual)" })")
        } else {
            check(false, "readFans round trip")
        }

        // 2. A write without root fails cleanly. Only "fan 1 to automatic"
        //    while its mode key already reads 0 (automatic): even a write
        //    that somehow went through would change nothing.
        if profile.strategy == .modeKey, let format = profile.modeKeyFormat {
            let key = format.replacingOccurrences(of: "%d", with: "0")
            let before = smc.value(key)
            if before == 0 {
                if case .data(let data)? = call(client, { proxy, done in proxy.setFanMode(0, manual: false) { done(.data($0)) } }) {
                    let response = FanHelperResponse.decode(data)
                    check(response.notPrivileged, "no-op write without root is refused as not privileged (\(response.error ?? "no error"))")
                } else {
                    check(false, "setFanMode reply")
                }
                check(smc.value(key) == 0, "\(key) still reads 0 (automatic)")
            } else {
                print("SKIP write check: \(key) reads \(before.map { String($0) } ?? "nothing"), not 0")
            }
        } else {
            print("SKIP write check: strategy \(profile.strategy.rawValue)")
        }

        // 3. A pinned listener turns away a client that doesn't match.
        let signing = FanClientRequirement.currentProcessSigning()
        let pinnedRequirement = FanClientRequirement.make(
            clientIdentifier: "app.notchtune.selftest.nobody",
            teamID: signing.teamID,
            leafCertificateSHA1: signing.leafCertificateSHA1
        ) ?? "identifier \"app.notchtune.selftest.nobody\""
        check(FanClientRequirement.isWellFormed(pinnedRequirement), "requirement compiles: \(pinnedRequirement)")
        let pinned = FanHelperService(handler: handler, clientRequirement: pinnedRequirement)
        let pinnedListener = NSXPCListener.anonymous()
        pinnedListener.delegate = pinned
        pinnedListener.resume()
        let stranger = NSXPCConnection(listenerEndpoint: pinnedListener.endpoint)
        stranger.remoteObjectInterface = .fanHelper()
        stranger.resume()
        defer { stranger.invalidate() }
        let refused = call(stranger) { proxy, done in proxy.helperVersion { done(.version($0)) } }
        if case .failed(let message)? = refused {
            check(true, "pinned listener refused a non-matching client (\(message))")
        } else {
            check(false, "pinned listener refused a non-matching client (got \(String(describing: refused)))")
        }

        // 4. …and lets in one that does: this very process, when it's signed
        //    with a certificate (the packaged helper), pinned the same way
        //    the real service pins the app.
        if let identifier = signing.identifier,
           let ownRequirement = FanClientRequirement.make(
               clientIdentifier: identifier,
               teamID: signing.teamID,
               leafCertificateSHA1: signing.leafCertificateSHA1
           ) {
            let welcoming = FanHelperService(handler: handler, clientRequirement: ownRequirement)
            let welcomingListener = NSXPCListener.anonymous()
            welcomingListener.delegate = welcoming
            welcomingListener.resume()
            let friend = NSXPCConnection(listenerEndpoint: welcomingListener.endpoint)
            friend.remoteObjectInterface = .fanHelper()
            friend.resume()
            defer { friend.invalidate() }
            let answer = call(friend) { proxy, done in proxy.helperVersion { done(.version($0)) } }
            check(answer == .version(FanHelperConstants.version), "pinned listener let in a matching client (\(ownRequirement))")
        } else {
            print("SKIP matching-client check: this build isn't signed with a certificate")
        }

        check(!handler.isManual, "no fan was left manual")
        print(failures == 0 ? "self-test passed" : "self-test: \(failures) failure(s)")
        return failures == 0 ? 0 : 1
    }

    enum Outcome: Equatable {
        case version(Int)
        case data(Data)
        case failed(String)
    }

    private final class Box: @unchecked Sendable {
        var outcome: Outcome?
        let lock = NSLock()
        let done = DispatchSemaphore(value: 0)

        func finish(_ outcome: Outcome) {
            lock.lock()
            defer { lock.unlock() }
            guard self.outcome == nil else { return }
            self.outcome = outcome
            done.signal()
        }
    }

    private static func call(
        _ connection: NSXPCConnection,
        _ body: (FanHelperXPCProtocol, @escaping @Sendable (Outcome) -> Void) -> Void
    ) -> Outcome? {
        let box = Box()
        let proxy = connection.remoteObjectProxyWithErrorHandler { error in
            box.finish(.failed((error as NSError).localizedDescription))
        } as? FanHelperXPCProtocol
        guard let proxy else { return nil }
        body(proxy) { box.finish($0) }
        guard box.done.wait(timeout: .now() + 5) == .success else { return nil }
        return box.lock.withLock { box.outcome }
    }
}
