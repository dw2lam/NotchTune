import AppKit
import Observation

/// NotchTune's side of DotStudio: finds the app, keeps a connection to it
/// while its tab is on, and passes on what's clicked. DotStudio puts its menu
/// bar icon away for as long as the connection is there.
///
/// Nothing here runs by itself: it wakes when DotStudio opens or quits, says
/// something, or is asked something.
@MainActor
@Observable
final class DotStudioLink {
    nonisolated static let bundleID = "com.davidlam.DotStudio"

    /// The DotStudio on this Mac.
    struct Installed: Equatable, Sendable {
        var url: URL
        /// The connection it knows (`DotStudioRemote` in its Info.plist); nil
        /// for one from before there was any.
        var remote: Int?
    }

    enum Phase: Equatable, Sendable {
        /// The tab is off.
        case off
        /// It's from before it could be connected to.
        case needsUpdate
        case closed
        /// Opening, or not answering yet.
        case connecting
        case connected
        /// Open, but it doesn't answer.
        case silent
    }

    @MainActor
    struct System {
        var installed: @MainActor () -> Installed? = { DotStudioLink.findApp() }
        var isRunning: @MainActor () -> Bool = {
            DotStudioLink.runningID != nil
        }
        /// Opens it; `quietly` without a window or coming to the front.
        var open: @MainActor (URL, _ quietly: Bool, _ done: @escaping @MainActor () -> Void) -> Void = { url, quietly, done in
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = !quietly
            if quietly { configuration.arguments = ["--in-background"] }
            NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, _ in
                DispatchQueue.main.async { MainActor.assumeIsolated(done) }
            }
        }
        /// Lets DotStudio come to the front, for a window it's asked to open.
        var stepAside: @MainActor () -> Void = {
            NSApp?.yieldActivation(toApplicationWithBundleIdentifier: DotStudioLink.bundleID)
        }
        /// DotStudio opened or quit. Told from the list of what's running:
        /// macOS posts no launch or quit for an app without a Dock icon.
        var cameOrWent: SystemSignal = { fire in
            let last = LastSeen(DotStudioLink.runningID)
            let observation = NSWorkspace.shared.observe(\.runningApplications) { _, _ in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { if last.changes(to: DotStudioLink.runningID) { fire() } }
                }
            }
            return SystemSignalToken { observation.invalidate() }
        }
        var socket = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/DotStudio/.remote.sock").path
        /// The waits before each try, in seconds: it takes a moment to open.
        var tries: [Double] = [0, 0.3, 0.6, 1, 2, 3, 5, 8]
        /// The wait before calling back one that hung up right away.
        var breather: Double = 2
        /// Hanging up within this of connecting is right away.
        var rightAway: Duration = .seconds(2)
        /// How long an open connection has to say something.
        var patience: Duration = .seconds(5)
        /// How long a click may show what it's expected to do.
        var trust: Duration = .milliseconds(1500)
    }

    /// The DotStudio last seen running.
    @MainActor
    private final class LastSeen {
        private var id: pid_t?
        init(_ id: pid_t?) { self.id = id }

        func changes(to new: pid_t?) -> Bool {
            defer { id = new }
            return new != id
        }
    }

    private static var runningID: pid_t? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.processIdentifier
    }

    private(set) var installed: Installed?
    private(set) var phase: Phase = .off
    private(set) var state: DotStudioState?
    /// The last one it sent, without what a click is expected to change.
    @ObservationIgnored private var said: DotStudioState?
    @ObservationIgnored private var doubt: Task<Void, Never>?
    /// What went wrong with the last click, in DotStudio's words.
    private(set) var failure: String?
    @ObservationIgnored let stills: DotStudioStills
    /// What a click on a style puts it on. The wallpaper, unless it was
    /// changed: whoever opens the notch is looking at the desktop.
    var target: DotStudioTarget = .wallpaper

    @ObservationIgnored let system: System
    @ObservationIgnored private var isOn = false
    @ObservationIgnored private var watch: SystemSignalToken?
    @ObservationIgnored private var line: DotStudioLine?
    @ObservationIgnored private var attempt: Task<Void, Never>?
    @ObservationIgnored private var connectedAt: ContinuousClock.Instant?
    /// Counts connections, so an old one's last words aren't taken for the
    /// new one's.
    @ObservationIgnored private var call = 0
    /// DotStudio came or went, or was found.
    @ObservationIgnored var onChange: (() -> Void)?

    init(system: System = System()) {
        self.system = system
        stills = DotStudioStills()
        stills.request = { [weak self] in self?.send(.stills($0)) }
    }

    /// It can be connected to, not only found.
    var canConnect: Bool { (installed?.remote ?? 0) >= 1 }
    var isStarted: Bool { watch != nil }

    // MARK: Coming and going

    /// Looks for DotStudio, and connects if its tab is on.
    func start(isOn: Bool) {
        guard watch == nil else { return }
        self.isOn = isOn
        watch = system.cameOrWent { [weak self] in self?.appCameOrWent() }
        look()
        if isOn { connect() }
    }

    func stop() {
        watch?.cancel()
        watch = nil
        hangUp()
        phase = .off
    }

    /// The tab was turned on or off.
    func setOn(_ on: Bool) {
        guard isOn != on else { return }
        isOn = on
        guard isStarted else { return }
        if on {
            look()
            connect()
        } else {
            hangUp()
            phase = .off
        }
    }

    /// Looks again: it may have been installed, updated or removed.
    func look() {
        guard isStarted else { return }
        let found = system.installed()
        if found != installed { installed = found }
    }

    private func appCameOrWent() {
        look()
        onChange?()
        guard isOn else { return }
        if !system.isRunning() {
            hangUp()
            phase = canConnect || installed == nil ? .closed : .needsUpdate
        } else if line == nil {
            connect()
        }
    }

    /// Opens DotStudio without its window, then connects.
    func openApp() {
        guard let installed else { return }
        if system.isRunning() { return connect() }
        // One that can't be connected to is opened to be updated.
        if canConnect { phase = .connecting }
        system.open(installed.url, canConnect) { [weak self] in
            // Open, or it couldn't be: `connect` tells which.
            guard let self, isOn, isStarted, phase == .connecting, attempt == nil else { return }
            connect()
        }
    }

    func connect() { connect(after: 0) }

    private func connect(after delay: Double) {
        guard isOn, isStarted else { return }
        guard canConnect else {
            phase = installed == nil ? .closed : .needsUpdate
            return
        }
        guard system.isRunning() else {
            phase = .closed
            return
        }
        hangUp()
        phase = .connecting
        attempt = Task { [weak self, tries = system.tries, patience = system.patience] in
            var unanswered = 0
            for (index, wait) in tries.enumerated() {
                let wait = index == 0 ? max(wait, delay) : wait
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                guard !Task.isCancelled, let self else { return }
                // It was on its way out.
                guard self.system.isRunning() else { return self.phase = .closed }
                guard self.ring() else { continue }
                // It said hello, or it isn't DotStudio.
                try? await Task.sleep(for: patience)
                guard !Task.isCancelled else { return }
                if self.phase == .connected { return }
                self.dropLine()
                // Someone's there and says nothing: more tries won't help.
                unanswered += 1
                if unanswered == 2 { break }
            }
            guard !Task.isCancelled else { return }
            self?.phase = .silent
        }
    }

    /// One try at the socket.
    private func ring() -> Bool {
        call += 1
        let call = call
        let line = DotStudioLine(path: system.socket) { [weak self] data in
            guard let event = DotStudioWire.event(from: data) else { return }
            Task { @MainActor in self?.heard(event, on: call) }
        } onEnd: { [weak self] in
            Task { @MainActor in self?.ended(call) }
        }
        guard let line else { return false }
        self.line = line
        line.listen()
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        line.send(DotStudioWire.line(.hello(version: version ?? "dev")))
        return true
    }

    private func heard(_ event: DotStudioWire.Event, on call: Int) {
        guard call == self.call else { return }
        switch event {
        case .welcome:
            break
        case let .state(new):
            said = new
            if new != state { state = new }
            stills.keep(new.styles)
            if phase != .connected {
                phase = .connected
                connectedAt = .now
                attempt?.cancel()
                attempt = nil
            }
        case let .still(style, stamp, jpeg):
            stills.arrived(style, stamp: stamp, jpeg: jpeg)
        case let .failed(message):
            failure = message
            // It didn't happen, and nothing new follows to say so.
            if let said, said != state { state = said }
        }
    }

    /// DotStudio hung up: it quit, which its own signal says more surely, or
    /// it will be back.
    private func ended(_ call: Int) {
        guard call == self.call, line != nil else { return }
        line = nil
        let wasConnected = phase == .connected
        guard isOn, isStarted, wasConnected else { return }
        // One that keeps hanging up isn't called back at once every time.
        let lasted = connectedAt.map { ContinuousClock.now - $0 } ?? .zero
        connect(after: lasted < system.rightAway ? system.breather : 0)
    }

    private func dropLine() {
        call += 1
        line?.hangUp()
        line = nil
    }

    private func hangUp() {
        attempt?.cancel()
        attempt = nil
        doubt?.cancel()
        doubt = nil
        dropLine()
        if state != nil { state = nil }
        said = nil
        failure = nil
        stills.forget()
    }

    // MARK: Asking

    /// `now` shows what will be true at once; DotStudio's answer, a moment
    /// later, has the last word.
    func send(_ request: DotStudioRequest, now change: ((inout DotStudioState) -> Void)? = nil) {
        guard phase == .connected, let line else { return }
        if failure != nil { failure = nil }
        if let change, var expected = state {
            change(&expected)
            if expected != state {
                state = expected
                confirm()
            }
        }
        if request.opensWindow { system.stepAside() }
        line.send(DotStudioWire.line(request))
    }

    /// DotStudio says nothing when a click changed nothing, like a style for
    /// displays that each have their own. Then what it said last still holds.
    private func confirm() {
        doubt?.cancel()
        doubt = Task { [weak self, trust = system.trust] in
            try? await Task.sleep(for: trust)
            guard !Task.isCancelled, let self, phase == .connected, let said, said != state else { return }
            state = said
        }
    }

    func play(_ style: UUID, on target: DotStudioTarget) {
        switch target {
        case .screensaver:
            send(.playScreensaver(style)) { $0.screensaver.now = style }
        case .wallpaper:
            send(.setWallpaper(style)) {
                $0.wallpaper.style = style
                $0.wallpaper.isOn = true
                $0.wallpaper.follows = false
                $0.wallpaper.isPaused = false
            }
        }
    }

    /// Nothing, with no wallpaper on.
    func pauseOrResumeWallpaper() {
        guard let wallpaper = state?.wallpaper, wallpaper.isOn else { return }
        send(.pauseWallpaper(!wallpaper.isPaused)) { $0.wallpaper.isPaused = !wallpaper.isPaused }
    }

    // MARK: Finding it

    /// The one that's open, else the one macOS would open.
    private static func findApp() -> Installed? {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.bundleURL
        guard let url = running ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        // Read from the file: a `Bundle` remembers what it said before an update.
        let info = NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist"))
        return Installed(url: url, remote: (info?["DotStudioRemote"] as? NSNumber)?.intValue)
    }
}

/// What a style is put on.
enum DotStudioTarget: String, CaseIterable, Identifiable, Sendable {
    case wallpaper, screensaver
    var id: String { rawValue }
    var title: String { self == .screensaver ? "Screensaver" : "Wallpaper" }
}
