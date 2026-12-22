import Foundation
import NotchTuneFanKit
import os

// NotchTune's fan helper: a root launch daemon that writes fan settings to
// the SMC for the app, over XPC, and nothing else.
//
//   NotchTuneFanHelper --label <label> --client-id <app bundle id>
//       Serves the mach service <label> (launchd starts it as root). Only
//       a client signed as <app bundle id> with the helper's own
//       certificate may connect.
//   NotchTuneFanHelper --self-test
//       Unprivileged check (refuses to run as root): reads the fans, round
//       trips the XPC protocol on an anonymous listener, shows a write
//       failing for lack of privileges (without changing anything) and a
//       pinned listener turning away a client that doesn't match.

let logger = Logger(subsystem: "app.notchtune.FanHelper", category: "fans")

func argument(after flag: String) -> String? {
    let arguments = CommandLine.arguments
    guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}

/// Runs the watchdog check every few seconds, but only while a fan is
/// manual: an idle helper does no work at all.
final class Watchdog: @unchecked Sendable {
    private let queue = DispatchQueue(label: "app.notchtune.FanHelper.watchdog")
    private let timer: DispatchSourceTimer
    private var isArmed = false

    init(handler: FanCommandHandler) {
        timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 3, repeating: 3, leeway: .seconds(1))
        timer.setEventHandler { handler.watchdogCheck() }
    }

    func set(armed: Bool) {
        queue.async { [self] in
            guard armed != isArmed else { return }
            isArmed = armed
            if armed { timer.resume() } else { timer.suspend() }
        }
    }
}

if CommandLine.arguments.contains("--self-test") {
    exit(FanHelperSelfTest.run())
}

guard let label = argument(after: "--label"), FanHelperConstants.isValidIdentifier(label),
      let clientID = argument(after: "--client-id"), FanHelperConstants.isValidIdentifier(clientID) else {
    logger.error("Usage: NotchTuneFanHelper --label <label> --client-id <bundle id>")
    exit(64)
}
guard getuid() == 0 else {
    logger.error("The fan helper must run as root (launchd starts it)")
    exit(77)
}

let signing = FanClientRequirement.currentProcessSigning()
guard let requirement = FanClientRequirement.make(
    clientIdentifier: clientID,
    teamID: signing.teamID,
    leafCertificateSHA1: signing.leafCertificateSHA1
), FanClientRequirement.isWellFormed(requirement) else {
    // Unsigned or ad-hoc: there's no certificate to pin clients to, and an
    // unpinned root service would let anything drive the fans.
    logger.error("The fan helper isn't signed with a certificate; refusing to serve")
    exit(78)
}
guard let smc = IOKitSMC() else {
    logger.error("AppleSMC can't be opened")
    exit(69)
}

let floorFile = URL(fileURLWithPath: "/Library/Application Support/\(label)/floors.json")
let engine = FanControlEngine(smc: smc, floorStore: FileFanFloorStore(url: floorFile))
let handler = FanCommandHandler(engine: engine)
let watchdog = Watchdog(handler: handler)
handler.log = { message in logger.notice("\(message, privacy: .public)") }
handler.onManualChange = { manual in watchdog.set(armed: manual) }

// launchd sends SIGTERM on bootout (uninstall, update) and at shutdown.
signal(SIGTERM, SIG_IGN)
signal(SIGINT, SIG_IGN)
let terminationSources = [SIGTERM, SIGINT].map { number in
    let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
    source.setEventHandler {
        handler.shutDown()
        exit(0)
    }
    source.resume()
    return source
}
// A crash (or kill) while a fan was manual left it that way: undo it. Only
// now, so a SIGTERM waits for it instead of cutting it short.
handler.startUp()

let service = FanHelperService(handler: handler, clientRequirement: requirement)
let listener = NSXPCListener(machServiceName: label)
listener.delegate = service
listener.resume()
logger.notice("Fan helper v\(FanHelperConstants.version) serving \(label, privacy: .public) for \(clientID, privacy: .public) (\(engine.profile.strategy.rawValue, privacy: .public), \(engine.profile.fanCount) fans)")
withExtendedLifetime((terminationSources, listener, service, watchdog)) {
    dispatchMain()
}
