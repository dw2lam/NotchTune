import Foundation
import IOKit
import IOKit.pwr_mgt
import Observation

/// The one thing about it that needs an administrator, once: a rule for
/// `sudo` that lets this user run two exact commands without a password,
/// the ones that turn sleep with the lid closed off and back on.
enum LidPermission {
    static let folder = "/etc/sudoers.d"

    static func fileName(user: uid_t) -> String { "notchtune_lid_\(user)" }

    static func rule(user: uid_t, pmset: String = "/usr/bin/pmset") -> String {
        """
        # NotchTune: Keep Awake with the lid closed. Remove it in NotchTune's settings.
        #\(user) ALL=(root) NOPASSWD: \(pmset) -a disablesleep 1, \(pmset) -a disablesleep 0
        """
    }

    /// Written beside its place under a name `sudo` skips, checked by
    /// macOS's own checker, and only then moved in: a broken rule could stop
    /// `sudo` for the whole Mac.
    static func install(user: uid_t, folder: String = folder, owner: String? = "root:wheel") -> String {
        let folder = FanHelperInstallScript.shellQuote(folder)
        return """
        set -e
        [ -d \(folder) ] || /bin/mkdir -m 755 \(folder)
        new=$(/usr/bin/mktemp \(folder)/.notchtune.XXXXXX)
        trap '/bin/rm -f "$new"' EXIT
        printf '%s\\n' \(FanHelperInstallScript.shellQuote(rule(user: user))) > "$new"
        \(owner.map { "/usr/sbin/chown \($0) \"$new\"" } ?? ":")
        /bin/chmod 440 "$new"
        /usr/sbin/visudo -cf "$new" >/dev/null
        /bin/mv -f "$new" \(folder)/\(fileName(user: user))
        """
    }

    /// Also puts sleep back when NotchTune has it off: its script no longer
    /// can.
    static func remove(user: uid_t, isOff: Bool, folder: String = folder, pmset: String = "/usr/bin/pmset") -> String {
        "/bin/rm -f \(FanHelperInstallScript.shellQuote(folder))/\(fileName(user: user))"
            + (isOff ? "\n" + LidGuardScript.repair(tools: .init(sudo: "", pmset: pmset)) : "")
    }
}

/// Staying awake with the lid closed. Only root can turn that sleep off
/// (`pmset disablesleep`), it stays off through restarts, and a Mac left
/// that way could run hot in a bag. So NotchTune never just flips it: a
/// small script turns it off, watches, and turns it back on when the session
/// ends or NotchTune is gone, however it went (quit, crash, force quit). A
/// mark kept meanwhile lets the next launch put right what a power cut left.
enum LidGuardScript {
    /// Where the tools are; tests point these at stand-ins.
    struct Tools {
        var sudo = "/usr/bin/sudo -n"
        var pmset = "/usr/bin/pmset"
        var ioreg = "/usr/sbin/ioreg"
        /// Seconds between looks.
        var interval = "5"

        fileprivate var quotedPmset: String { FanHelperInstallScript.shellQuote(pmset) }
        fileprivate func setSleep(_ isOff: String) -> String { "\(sudo) \(quotedPmset) -a disablesleep \(isOff)" }
    }

    /// The stop file's contents when a closed lid should put the Mac to
    /// sleep as soon as it can again.
    static let sleepWord = "sleep"
    /// macOS doesn't let the user do this (any more).
    static let notAllowed: Int32 = 4

    /// `stopFile` existing means "done". `markFile` exists for as long as
    /// this has sleep off. Nothing in either is ever run.
    static func guarding(pid: Int32, stopFile: String, markFile: String, tools: Tools = Tools()) -> String {
        let pmset = tools.quotedPmset
        let ioreg = FanHelperInstallScript.shellQuote(tools.ioreg)
        return """
        app=\(pid)
        stop=\(FanHelperInstallScript.shellQuote(stopFile))
        mark=\(FanHelperInstallScript.shellQuote(markFile))
        born=$(/bin/ps -o lstart= -p "$app") || exit 3
        [ -n "$born" ] || exit 3
        is_off() { \(ioreg) -r -k AppleClamshellState -d 1 | /usr/bin/grep -q '"SleepDisabled" = Yes'; }
        # Another app's doing isn't this one's to undo.
        mine=
        is_off || mine=1
        [ -z "$mine" ] || : > "$mark"
        if ! \(tools.setSleep("1")); then
          [ -z "$mine" ] || /bin/rm -f "$mark"
          exit \(notAllowed)
        fi
        (
          trap '' HUP
          restore() {
            trap '' TERM INT
            [ -n "$mine" ] || return 0
            for n in 1 2 3 4 5; do
              if \(tools.setSleep("0")); then /bin/rm -f "$mark"; break; fi
              /bin/sleep 1
            done
          }
          trap 'restore; exit 0' TERM INT
          turns=0
          while kill -0 "$app" 2>/dev/null && [ ! -e "$stop" ]; do
            /bin/sleep \(tools.interval)
            turns=$((turns + 1))
            # Another app ending its own session, or a setting, turned sleep
            # back on: this session still needs it off.
            if [ $((turns % 2)) -eq 0 ] && [ ! -e "$stop" ] && ! is_off; then
              : > "$mark"
              mine=1
              \(tools.setSleep("1"))
            fi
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
          if [ "$word" = \(sleepWord) ] && ! is_off; then
            /bin/sleep 1
            \(ioreg) -r -k AppleClamshellState -d 1 | /usr/bin/grep -q '"AppleClamshellState" = Yes' && \(pmset) sleepnow
          fi
        ) </dev/null >/dev/null 2>&1 &
        exit 0
        """
    }

    /// Puts sleep back by hand, when a restart or power cut got in the way.
    static func repair(tools: Tools = Tools()) -> String {
        tools.setSleep("0").trimmingCharacters(in: .whitespaces)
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
    /// `LidPermission`'s rule is in place.
    var hasPermission: () -> Bool
    /// Runs a script as root, after macOS asks for a password.
    var runAsAdministrator: @MainActor (_ script: String, _ prompt: String) async throws -> Void
    /// Runs a script as the user, and gives its exit status.
    var run: @MainActor (_ script: String) async -> Int32
    /// Every display off, and on again.
    var sleepDisplay: @MainActor () -> Void
    var wakeDisplay: @MainActor () -> Void
    var stopFileFolder: () -> URL
    /// Outlives a restart, unlike the stop file.
    var markFile: () -> URL
    var now: () -> Date
    var schedule: @MainActor (Date, @escaping @MainActor () -> Void) -> EverydayCancel

    static let live = LidSystem(
        hasLid: { rootDomain("AppleClamshellState") != nil },
        isSleepDisabled: { rootDomain("SleepDisabled") ?? false },
        isLidClosed: { rootDomain("AppleClamshellState") ?? false },
        hasPermission: {
            FileManager.default.fileExists(atPath: LidPermission.folder + "/" + LidPermission.fileName(user: getuid()))
        },
        runAsAdministrator: { script, prompt in
            do throws(AdministratorPrompt.Failure) {
                try await AdministratorPrompt.run(FanHelperInstallScript.appleScript(running: script, prompt: prompt))
            } catch {
                throw error.isCancelled ? LidGuardError.cancelled : .failed
            }
        },
        run: runAsUser,
        sleepDisplay: turnDisplayOff,
        wakeDisplay: turnDisplayOn,
        stopFileFolder: { FileManager.default.temporaryDirectory },
        markFile: {
            let folder = (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser).appendingPathComponent("NotchTune", isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // Its own for each build: one must not end another's session.
            return folder.appendingPathComponent("lid-sleep-is-off." + (Bundle.main.bundleIdentifier ?? "tests"))
        },
        now: { Date() },
        schedule: EverydayClock.at
    )

    private static func runAsUser(_ script: String) async -> Int32 {
        await systemOffMain { (try? TimedProcess.run("/bin/sh", arguments: ["-c", script], timeout: 10).status) ?? -1 }
    }

    private static func turnDisplayOff() {
        Task { await systemOffMain { _ = try? TimedProcess.run("/usr/bin/pmset", arguments: ["displaysleepnow"], timeout: 5) } }
    }

    private static func turnDisplayOn() {
        var id = IOPMAssertionID(0)
        IOPMAssertionDeclareUserActivity("NotchTune: the lid opened" as CFString, kIOPMUserActiveLocal, &id)
    }

    /// A yes or no from the power manager; reading it changes nothing.
    private static func rootDomain(_ key: String) -> Bool? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        return IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Bool
    }

    /// Calls back when the lid opens or closes.
    static func watchLid(_ changed: @escaping @MainActor () -> Void) -> EverydayCancel {
        final class Box {
            let call: @MainActor () -> Void
            init(_ call: @escaping @MainActor () -> Void) { self.call = call }
        }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != 0, let port = IONotificationPortCreate(kIOMainPortDefault) else { return {} }
        defer { IOObjectRelease(service) }
        IONotificationPortSetDispatchQueue(port, .main)
        let box = Unmanaged.passRetained(Box(changed))
        var notifier = io_object_t(0)
        IOServiceAddInterestNotification(port, service, kIOGeneralInterest, { context, _, message, _ in
            // kIOPMMessageClamshellStateChange, a macro Swift can't read.
            guard message == 0xE003_4100, let context else { return }
            let box = Unmanaged<Box>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { box.call() }
        }, box.toOpaque(), &notifier)
        return {
            if notifier != 0 { IOObjectRelease(notifier) }
            IONotificationPortDestroy(port)
            // After anything already on its way to the main queue.
            DispatchQueue.main.async { box.release() }
        }
    }
}

/// Turns the guard on and off, and notices when sleep was left off.
@MainActor
@Observable
final class LidGuard {
    enum State: Equatable {
        case off
        case starting
        case on
        /// Told to stop; the script is putting sleep back.
        case restoring
        /// Sleep is still off and no script is left to turn it back on.
        case needsRepair
    }

    private(set) var state = State.off
    /// Set up: the rule is there, and it works as far as anyone knows.
    private(set) var isAllowed = false
    /// macOS is asking for the password, which can take minutes.
    private(set) var isAsking = false
    /// Why it didn't turn on, until the next try.
    private(set) var problem: String?

    /// How long the script gets to act before it counts as failed.
    static let patience: TimeInterval = 12

    @ObservationIgnored private let saved: EverydayDefaults
    @ObservationIgnored private let system: LidSystem
    @ObservationIgnored private var stopFile: URL?
    @ObservationIgnored private var cancelCheck: EverydayCancel?
    @ObservationIgnored private var hasRepairedQuietly = false
    /// The script that's starting, for tests to wait on.
    @ObservationIgnored private(set) var work: Task<Void, Never>?
    @ObservationIgnored var onNeedsRepair: () -> Void = {}
    /// It got where it was going, a while after it was asked.
    @ObservationIgnored var onSettled: () -> Void = {}

    init(defaults: UserDefaults, system: LidSystem) {
        saved = EverydayDefaults(defaults, .keepAwake)
        self.system = system
        isAllowed = system.hasPermission()
    }

    var isAvailable: Bool { system.hasLid() }
    var isOn: Bool { state == .on || state == .starting }

    /// There while a script of ours has sleep off. The script's own.
    private var hasMark: Bool { FileManager.default.fileExists(atPath: system.markFile().path) }
    private func removeMark() { try? FileManager.default.removeItem(at: system.markFile()) }

    // MARK: The permission

    /// Call only once the user has agreed: macOS asks for a password. Never
    /// again after that.
    @discardableResult
    func setUp() async -> Bool {
        guard isAvailable, !isAsking else { return false }
        problem = nil
        do {
            try await ask(
                LidPermission.install(user: getuid()),
                "NotchTune wants to keep your Mac awake with the lid closed. You're asked only this once."
            )
        } catch {
            if error as? LidGuardError != .cancelled { problem = "macOS didn't allow it." }
            return false
        }
        isAllowed = system.hasPermission()
        if !isAllowed { problem = "macOS didn't allow it." }
        return isAllowed
    }

    /// Takes the rule away again, and puts sleep back if it's off.
    func removePermission() async {
        guard !isAsking else { return }
        problem = nil
        do {
            try await ask(
                LidPermission.remove(user: getuid(), isOff: hasMark), "NotchTune wants to give up its permission to turn lid sleep off."
            )
        } catch {
            if error as? LidGuardError != .cancelled { problem = "macOS didn't remove it." }
        }
        isAllowed = system.hasPermission()
    }

    private func ask(_ script: String, _ prompt: String) async throws {
        isAsking = true
        defer { isAsking = false }
        try await system.runAsAdministrator(script, prompt)
    }

    // MARK: On and off

    /// Something changed that makes another try worth it.
    func forgetProblem() { if problem != nil { problem = nil } }

    func turnOn() {
        guard isAvailable, isAllowed, stopFile == nil, state == .off || state == .needsRepair else { return }
        problem = nil
        hasRepairedQuietly = false
        cancelCheck?()
        let file = system.stopFileFolder().appendingPathComponent("notchtune-lid-\(UUID().uuidString)")
        stopFile = file
        state = .starting
        let script = LidGuardScript.guarding(
            pid: ProcessInfo.processInfo.processIdentifier, stopFile: file.path, markFile: system.markFile().path
        )
        work = Task {
            started(file, status: await system.run(script))
            onSettled()
        }
    }

    private func started(_ file: URL, status: Int32) {
        let isWanted = stopFile == file
        guard status == 0 else {
            // No script is there to take it.
            try? FileManager.default.removeItem(at: file)
            if isWanted { stopFile = nil }
            guard state == .starting || state == .restoring else { return }
            state = .off
            guard isWanted else { return }
            if status == LidGuardScript.notAllowed {
                isAllowed = false
                problem = "macOS no longer allows it. Set it up again."
            } else {
                problem = "macOS didn't turn it on."
            }
            return
        }
        // Turned off meanwhile: the script finds the stop file and puts sleep
        // straight back.
        if !isWanted, state != .restoring { return }
        check(until: system.now() + Self.patience)
    }

    /// Lets the Mac sleep with its lid closed again. `sleepsNow`: a lid that
    /// is already closed should count.
    func turnOff(sleepsNow: Bool) {
        guard let stopFile else { return }
        cancelCheck?()
        cancelCheck = nil
        self.stopFile = nil
        write(stopFile, sleepsNow: sleepsNow)
        state = .restoring
        check(until: system.now() + Self.patience)
    }

    /// Quitting. The file ends the script; so does this process ending.
    func prepareForQuit(sleepsNow: Bool) {
        cancelCheck?()
        cancelCheck = nil
        if let stopFile { write(stopFile, sleepsNow: sleepsNow) }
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
        isAllowed = system.hasPermission()
        // 2.6.0 and earlier kept the mark elsewhere.
        if saved.bool("lidGuardIsOn", false) {
            saved.set("lidGuardIsOn", nil)
            if system.isSleepDisabled() { FileManager.default.createFile(atPath: system.markFile().path, contents: nil) }
        }
        guard hasMark, state == .off else { return }
        guard system.isSleepDisabled() else { return removeMark() }
        // The last run's script may be a moment from putting it back.
        state = .restoring
        check(until: system.now() + Self.patience)
    }

    /// Follows sleep turning off (starting) or back on (restoring).
    private func check(until deadline: Date) {
        cancelCheck?()
        cancelCheck = system.schedule(system.now() + 1) { [weak self] in
            guard let self else { return }
            cancelCheck = nil
            let isDisabled = system.isSleepDisabled(), isLate = system.now() >= deadline
            switch state {
            case .starting where isDisabled:
                state = .on
            case .starting where isLate:
                turnOff(sleepsNow: false)
                problem = "macOS didn't turn it on."
            // Without the mark it's another app that has it off.
            case .restoring where !isDisabled || !hasMark:
                removeMark()
                state = .off
            case .restoring where isLate:
                guard isAllowed, !hasRepairedQuietly else {
                    state = .needsRepair
                    return onNeedsRepair()
                }
                hasRepairedQuietly = true
                work = Task { _ = await system.run(LidGuardScript.repair()) }
                return check(until: system.now() + Self.patience)
            case .starting, .restoring:
                return check(until: deadline)
            default:
                return
            }
            onSettled()
        }
    }

    /// The button beside "still off": asks for a password.
    func repair() async {
        guard state == .needsRepair, !isAsking else { return }
        do {
            try await ask(
                LidGuardScript.repair(tools: .init(sudo: "")), "NotchTune wants to let your Mac sleep again when the lid is closed."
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
        problem = nil
        removeMark()
    }
}
