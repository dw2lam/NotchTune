import Foundation
import IOKit
import Observation

/// Staying awake with the lid closed. Only root can turn that sleep off
/// (`pmset disablesleep`), and left off a Mac could run hot in a bag, so
/// NotchTune never just flips it: after macOS's own password prompt, one
/// small root script turns it off, watches, and turns it back on when the
/// session ends or NotchTune is gone, however it went (quit, crash, force
/// quit, shutdown). A mark saved first lets the next launch check.
enum LidGuardScript {
    /// Where the tools are; tests point these at stand-ins.
    struct Tools {
        var pmset = "/usr/bin/pmset"
        var ioreg = "/usr/sbin/ioreg"
        /// Seconds between looks.
        var interval = "5"
    }

    /// The stop file's contents when a closed lid should put the Mac to
    /// sleep as soon as it can again.
    static let sleepWord = "sleep"

    /// `stopFile` existing means "done". Nothing in it is ever run.
    static func guarding(pid: Int32, stopFile: String, tools: Tools = Tools()) -> String {
        let stop = FanHelperInstallScript.shellQuote(stopFile)
        let pmset = FanHelperInstallScript.shellQuote(tools.pmset)
        let ioreg = FanHelperInstallScript.shellQuote(tools.ioreg)
        return """
        app=\(pid)
        stop=\(stop)
        born=$(/bin/ps -o lstart= -p "$app") || exit 3
        [ -n "$born" ] || exit 3
        (
          trap '' HUP
          restore() {
            trap '' TERM INT
            for n in 1 2 3 4 5; do \(pmset) -a disablesleep 0 && break; /bin/sleep 1; done
          }
          trap 'restore; exit 0' TERM INT
          \(pmset) -a disablesleep 1
          turns=0
          while kill -0 "$app" 2>/dev/null && [ ! -e "$stop" ]; do
            /bin/sleep \(tools.interval)
            turns=$((turns + 1))
            # A new process can take over a dead one's number.
            if [ $((turns % 12)) -eq 0 ] && [ "$(/bin/ps -o lstart= -p "$app")" != "$born" ]; then break; fi
          done
          if [ -f "$stop" ]; then
            word=$(/usr/bin/head -c 16 "$stop" 2>/dev/null)
            /bin/rm -f "$stop"
          elif \(pmset) -g ps | /usr/bin/grep -q 'Battery Power'; then
            word=\(sleepWord)
          else
            word=
          fi
          restore
          # macOS looks at the lid only as it closes: one that shut during the
          # session would keep the Mac awake until the battery ran out.
          if [ "$word" = \(sleepWord) ]; then
            /bin/sleep 1
            \(ioreg) -r -k AppleClamshellState -d 1 | /usr/bin/grep -q '"AppleClamshellState" = Yes' && \(pmset) sleepnow
          fi
        ) </dev/null >/dev/null 2>&1 &
        exit 0
        """
    }

    /// Puts sleep back by hand, when a restart or power cut got in the way.
    static func repair(tools: Tools = Tools()) -> String {
        "\(FanHelperInstallScript.shellQuote(tools.pmset)) -a disablesleep 0"
    }
}

enum LidGuardError: Error, Equatable {
    case cancelled
    case failed
}

@MainActor
struct LidSystem {
    /// This Mac has a lid.
    var hasLid: () -> Bool
    /// Sleep is off for the whole Mac right now, whoever did it.
    var isSleepDisabled: () -> Bool
    var isLidClosed: () -> Bool
    /// Runs a script as root, after macOS asks for a password.
    var runAsAdministrator: @MainActor (_ script: String, _ prompt: String) async throws -> Void
    var stopFileFolder: () -> URL
    var now: () -> Date
    var schedule: @MainActor (Date, @escaping @MainActor () -> Void) -> EverydayCancel

    static let live = LidSystem(
        hasLid: { rootDomain("AppleClamshellState") != nil },
        isSleepDisabled: { rootDomain("SleepDisabled") ?? false },
        isLidClosed: { rootDomain("AppleClamshellState") ?? false },
        runAsAdministrator: { script, prompt in
            do throws(AdministratorPrompt.Failure) {
                try await AdministratorPrompt.run(FanHelperInstallScript.appleScript(running: script, prompt: prompt))
            } catch {
                throw error.isCancelled ? LidGuardError.cancelled : .failed
            }
        },
        stopFileFolder: { FileManager.default.temporaryDirectory },
        now: { Date() },
        schedule: EverydayClock.at
    )

    /// A yes or no from the power manager; reading it changes nothing.
    private static func rootDomain(_ key: String) -> Bool? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        return IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Bool
    }
}

/// Turns the guard on and off, and notices when sleep was left off.
@MainActor
@Observable
final class LidGuard {
    enum State: Equatable {
        case off
        /// Waiting for the password, then for macOS to say sleep is off.
        case starting
        case on
        /// Something else (another app, or a setting) already has sleep off.
        /// Not ours to turn back on.
        case alreadyOff
        /// Told to stop; the script is putting sleep back.
        case restoring
        /// Sleep is still off and no script is left to turn it back on.
        case needsRepair
    }

    private(set) var state = State.off
    /// Why it didn't turn on, until the next try.
    private(set) var problem: String?

    /// How long the script gets to act before it counts as failed.
    static let patience: TimeInterval = 12

    @ObservationIgnored private let saved: EverydayDefaults
    @ObservationIgnored private let system: LidSystem
    @ObservationIgnored private var stopFile: URL?
    @ObservationIgnored private var cancelCheck: EverydayCancel?
    /// macOS is asking for the password, which can take minutes.
    @ObservationIgnored private var isAsking = false
    @ObservationIgnored var onNeedsRepair: () -> Void = {}

    init(defaults: UserDefaults, system: LidSystem) {
        saved = EverydayDefaults(defaults, .keepAwake)
        self.system = system
    }

    var isAvailable: Bool { system.hasLid() }
    var isOn: Bool { state == .on || state == .starting || state == .alreadyOff }

    /// Set while a script of ours may have sleep off.
    private var mark: Bool {
        get { saved.bool("lidGuardIsOn", false) }
        set { saved.set("lidGuardIsOn", newValue ? true : nil) }
    }

    /// Call only once the user has agreed: macOS asks for a password.
    func turnOn() async {
        guard isAvailable, !isAsking, state == .off || state == .needsRepair else { return }
        problem = nil
        if system.isSleepDisabled() {
            state = .alreadyOff
            return
        }
        let file = system.stopFileFolder().appendingPathComponent("notchtune-lid-\(UUID().uuidString)")
        mark = true
        stopFile = file
        state = .starting
        isAsking = true
        defer { isAsking = false }
        do {
            try await system.runAsAdministrator(
                LidGuardScript.guarding(pid: ProcessInfo.processInfo.processIdentifier, stopFile: file.path),
                "NotchTune wants to keep your Mac awake with the lid closed until this session ends."
            )
        } catch {
            mark = false
            guard stopFile == file else {
                // Turned off meanwhile, and no script is there to take this.
                try? FileManager.default.removeItem(at: file)
                return
            }
            stopFile = nil
            state = .off
            if error as? LidGuardError != .cancelled { problem = "macOS didn't allow it." }
            return
        }
        // Turned off meanwhile: the script finds the stop file and puts
        // sleep straight back.
        if stopFile != file { state = .restoring }
        check(until: system.now() + Self.patience)
    }

    /// Lets the Mac sleep with its lid closed again. `sleepsNow`: a lid that
    /// is already closed should count.
    func turnOff(sleepsNow: Bool) {
        // Already on its way back, and being watched until it is.
        guard state != .restoring else { return }
        cancelCheck?()
        cancelCheck = nil
        guard let stopFile else {
            if state != .needsRepair { state = .off }
            return
        }
        self.stopFile = nil
        write(stopFile, sleepsNow: sleepsNow)
        // Nothing to put back yet. `turnOn` picks this up once it's answered.
        guard !isAsking else { return state = .off }
        state = .restoring
        check(until: system.now() + Self.patience)
    }

    /// Quitting. The file ends the script; so does this process ending.
    func prepareForQuit() {
        cancelCheck?()
        cancelCheck = nil
        if let stopFile { write(stopFile, sleepsNow: system.isLidClosed()) }
        stopFile = nil
        state = .off
    }

    private func write(_ file: URL, sleepsNow: Bool) {
        let word = sleepsNow ? LidGuardScript.sleepWord : ""
        // The script reads it once, then removes it.
        FileManager.default.createFile(atPath: file.path, contents: Data(word.utf8))
    }

    /// At launch: was sleep left off by a session that never got to end?
    func recover() {
        guard mark, state == .off, !isAsking else { return }
        guard system.isSleepDisabled() else {
            mark = false
            return
        }
        // The last run's script may be a moment from putting it back.
        state = .restoring
        check(until: system.now() + Self.patience)
    }

    /// Follows sleep turning off (starting) or back on (restoring).
    private func check(until deadline: Date) {
        cancelCheck = system.schedule(system.now() + 1) { [weak self] in
            guard let self else { return }
            cancelCheck = nil
            let isDisabled = system.isSleepDisabled()
            switch state {
            case .starting where isDisabled:
                state = .on
            case .restoring where !isDisabled:
                state = .off
                mark = false
            case .starting where system.now() >= deadline:
                turnOff(sleepsNow: false)
                problem = "macOS didn't turn it on."
            case .restoring where system.now() >= deadline:
                state = .needsRepair
                onNeedsRepair()
            case .starting, .restoring:
                check(until: deadline)
            default:
                break
            }
        }
    }

    /// The button beside "still off": asks for a password.
    func repair() async {
        guard state == .needsRepair, !isAsking else { return }
        isAsking = true
        defer { isAsking = false }
        do {
            try await system.runAsAdministrator(
                LidGuardScript.repair(), "NotchTune wants to let your Mac sleep again when the lid is closed."
            )
            // Unless it was ignored meanwhile.
            guard state == .needsRepair else { return }
            state = .restoring
            check(until: system.now() + Self.patience)
        } catch {
            guard state == .needsRepair else { return }
            problem = error as? LidGuardError == .cancelled ? nil : "macOS didn't allow it."
        }
    }

    /// The user would rather leave it: it may be another app's doing.
    func dismissRepair() {
        guard state == .needsRepair else { return }
        state = .off
        mark = false
    }
}
