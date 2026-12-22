import AppKit
import Observation

/// Everything the input features reach outside the app, replaceable in tests.
@MainActor
struct InputDependencies {
    var system: InputSystem
    var environment: any InputEnvironment
    var glideClock: any GlideClock
    var touches: any TouchSource
    var keyboards: any KeyboardHID
    var mice: any PointerHID
    /// Calls back when a keyboard or mouse is connected or disconnected.
    /// Returns what stops it.
    var watchDevices: (@escaping @MainActor () -> Void) -> (@MainActor () -> Void)
    var mainMenu: () -> NSMenu?
    var isThreeFingerDragOn: () -> Bool
    /// Runs off the main thread: it reads the app's Info.plist.
    var handlesSideButtons: @Sendable (InputApp) -> Bool
    var selectNextInputSource: @MainActor () -> Void
    var recheckDelays = AccessWatch.delays

    static func live() -> InputDependencies {
        InputDependencies(
            system: .live,
            environment: SystemInputEnvironment(),
            glideClock: DisplayGlideClock(),
            touches: MultitouchTouchSource(),
            keyboards: SystemKeyboardHID(),
            mice: SystemPointerHID(),
            watchDevices: { onChange in
                let watcher = DeviceWatcher("IOHIDEventService", onChange)
                return { watcher?.stop() }
            },
            mainMenu: { NSApp?.mainMenu },
            isThreeFingerDragOn: { TouchMonitor.isThreeFingerDragOn() },
            handlesSideButtons: { app in
                let info = app.bundlePath.flatMap { Bundle(path: $0)?.infoDictionary }
                return SideButtonRoute.handlesButtonsItself(app.bundleID, info)
            },
            selectNextInputSource: { InputSource.selectNext() }
        )
    }
}

/// Runs the input features on three event taps: one for the wheel, one for
/// the mouse buttons, one for the keyboard. Each exists only while a feature
/// that needs it is on, this user is at the screen and NotchTune may control
/// every app; otherwise macOS doesn't wait for NotchTune at all.
///
/// Allowed only chosen apps, a tap would work in some places and not in
/// others, and a key could go down in one and come up in the other. So that
/// counts as not allowed.
@MainActor
@Observable
final class InputHub {
    enum Tap: CaseIterable, Sendable { case scroll, buttons, keys }

    private(set) var running: Set<ToolFeatureID> = []
    /// Nil while the super key isn't meant to be mapped.
    private(set) var superKeyResult: KeyMapper.Result?
    private(set) var isCapturing = false

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let permissions: PermissionCenter
    @ObservationIgnored private let dependencies: InputDependencies
    private var system: InputSystem { dependencies.system }

    @ObservationIgnored private var taps: [Tap: (tap: any InputTap, events: Set<CGEventType>)] = [:]
    /// Taps macOS refused or kept turning off: left alone until NotchTune
    /// comes to the front, the Mac wakes or unlocks, or a switch is flipped.
    @ObservationIgnored private var resting: Set<Tap> = []
    @ObservationIgnored private var isWatching = false
    @ObservationIgnored private var isAsleep = false
    @ObservationIgnored private var isQuitting = false
    @ObservationIgnored private var unwatchDevices: (@MainActor () -> Void)?
    @ObservationIgnored private var onCapture: ((Int64) -> Void)?
    /// Whether an app sees to Back and Forward itself, once known.
    @ObservationIgnored private var sideButtonApps: [String: Bool] = [:]

    init(defaults: UserDefaults, permissions: PermissionCenter, dependencies: InputDependencies = .live()) {
        self.defaults = defaults
        self.permissions = permissions
        self.dependencies = dependencies
    }

    // MARK: Options

    /// Read when first needed: a feature that's off does no work at launch.
    @ObservationIgnored private var loadedSettings: InputSettings?

    var settings: InputSettings {
        get {
            access(keyPath: \.settings)
            if let loadedSettings { return loadedSettings }
            let settings = InputSettings(defaults)
            loadedSettings = settings
            return settings
        }
        set {
            let old = settings
            guard newValue != old else { return }
            withMutation(keyPath: \.settings) { loadedSettings = newValue }
            newValue.save(to: defaults, replacing: old)
            sync()
        }
    }

    func isOn(_ feature: ToolFeatureID) -> Bool { running.contains(feature) }

    // MARK: Parts, made when first used

    @ObservationIgnored private let frontPID = Shared<pid_t?>(nil)
    /// Keys are pressed from here, so a tap never waits for them.
    @ObservationIgnored private let output = DispatchQueue(label: "app.notchtune.input-output", qos: .userInteractive)

    @ObservationIgnored private(set) lazy var scroll: ScrollEngine = ScrollEngine(
        system: system, clock: dependencies.glideClock,
        onShortcut: { [output, system] shortcut in output.async { KeyPress.post(shortcut, system) } },
        onCapture: { [weak self] input in DispatchQueue.main.async { self?.captured(input) } }
    )

    @ObservationIgnored private(set) lazy var keys: KeyEngine = KeyEngine(
        system: system,
        actions: KeyEngine.Actions(
            tap: { [weak self] action in DispatchQueue.main.async { self?.superKeyTapped(action) } },
            requestMapping: { [weak self] in DispatchQueue.main.async { self?.superKeyKeeper.mappingRequested() } }
        )
    )

    @ObservationIgnored private(set) lazy var touches: TouchMonitor = TouchMonitor(
        source: dependencies.touches, system: system,
        onTap: { [weak self] in DispatchQueue.main.async { self?.buttons.middleTap() } }
    )

    @ObservationIgnored private(set) lazy var buttons: ButtonEngine = {
        let keys = keys, touches = touches, navigator = navigator
        return ButtonEngine(
            system: system,
            actions: ButtonEngine.Actions(
                press: { [output, system] shortcut in output.async { KeyPress.post(shortcut, system) } },
                drag: { [output, system] action in output.async { DesktopShortcuts.press(action, system) } },
                navigate: { navigator.navigate($0) },
                capture: { [weak self] input in DispatchQueue.main.async { self?.captured(input) } },
                becameIdle: { [weak self] in DispatchQueue.main.async { self?.sync() } }
            ),
            superKeyFlags: { keys.flagsForClick() },
            fingers: { touches.fingersForPress() }
        )
    }()

    @ObservationIgnored private lazy var navigator: SideButtonNavigator = SideButtonNavigator(
        system: system, frontmost: { [frontPID] in frontPID.value })

    @ObservationIgnored private(set) lazy var superKeyKeeper: SuperKeyKeeper = SuperKeyKeeper(
        mapper: KeyMapper(hid: dependencies.keyboards, defaults: defaults), hid: dependencies.keyboards,
        engine: keys, system: system, onResult: { [weak self] in self?.superKeyResult = $0 }
    )

    @ObservationIgnored private(set) lazy var pointerKeeper: PointerKeeper = PointerKeeper(
        PointerAcceleration(hid: dependencies.mice, defaults: defaults))

    // MARK: On and off

    func start(_ feature: ToolFeatureID) {
        guard running.insert(feature).inserted else { return }
        resting = []
        if !isAllowed { permissions.refresh() }
        if feature == .sideButtons { navigator.readKeys(mainMenu: dependencies.mainMenu()) }
        sync()
        if isAllowed { lookForAWhile() }
    }

    func stop(_ feature: ToolFeatureID) {
        guard running.remove(feature) != nil else { return }
        if feature == .mouseButtons { endCapture() }
        permissions.setStuck(feature, false)
        sync()
        if running.isEmpty { recheck.cancel() }
    }

    /// `stop`, with everything back in place by the time it returns.
    func quit(_ feature: ToolFeatureID) {
        guard running.contains(feature) else { return }
        isQuitting = true
        defer { isQuitting = false }
        if feature == .superKey { superKeyKeeper.quit() }
        if feature == .pointerAcceleration { pointerKeeper.quit() }
        stop(feature)
    }

    var activeTaps: Set<Tap> { Set(taps.keys) }

    /// For tests.
    func waitUntilIdle() {
        superKeyKeeper.waitUntilIdle()
        pointerKeeper.waitUntilIdle()
        output.sync {}
    }

    /// As last read: only a grant for every app will do.
    private var isAllowed: Bool { permissions.status(.accessibility) == .allowed }

    /// Brings the taps, mappings and watchers in line with what is on.
    func sync() {
        watchSurroundings(!running.isEmpty)
        let isActive = dependencies.environment.isSessionActive && !isAsleep
        let canTap = isActive && isAllowed
        let settings = settings
        let front = running.isEmpty ? nil : dependencies.environment.frontApp
        frontPID.value = front?.pid

        let needsApps = !settings.mouseLeavesAlone.isEmpty && !running.isDisjoint(with: Self.mouseFeatures)
        let leaveAlone = needsApps
            ? AppsToLeaveAlone.processes(settings.mouseLeavesAlone, running: dependencies.environment.runningApps) : []

        // Keys before buttons: a click asks the super key.
        let keyConfig = KeyConfig(debounce: isOn(.keyDebounce) ? settings.keyDebounce : nil,
                                  superKey: isOn(.superKey) ? settings.superKey : nil)
        if !keyConfig.events.isEmpty || taps[.keys] != nil { keys.update(keyConfig) }
        runTap(.keys, canTap ? keyConfig.events : [])
        syncSuperKey(front)

        syncTouches(canTap)
        syncButtons(canTap, settings, leaveAlone, front)
        syncScroll(canTap, settings, leaveAlone)

        if isOn(.pointerAcceleration) || pointerKeeper.isStarted {
            pointerKeeper.keepOff(isActive && isOn(.pointerAcceleration))
        }
    }

    static let mouseFeatures: Set<ToolFeatureID> = [
        .smoothScroll, .linearScroll, .scrollDirection, .sidewaysScroll, .sideButtons, .mouseButtons, .middleClick,
        .clickFilter,
    ]

    private func syncSuperKey(_ front: InputApp?) {
        guard isOn(.superKey) || superKeyKeeper.isStarted else { return }
        // Without the tap the mapped key would do nothing at all.
        let isWanted = isOn(.superKey) && taps[.keys] != nil && front?.matches(settings.superKeyLeavesAlone) != true
        superKeyKeeper.keep(isWanted ? settings.superKey.source : nil)
        if !isWanted, superKeyResult != nil { superKeyResult = nil }
    }

    private func syncTouches(_ canTap: Bool) {
        let isWanted = canTap && isOn(.middleClick)
        guard isWanted || touches.isRunning else { return }
        touches.update(tapFingers: settings.tapFingers, isThreeFingerDragOn: dependencies.isThreeFingerDragOn())
        if isWanted { touches.start() } else { touches.stop() }
    }

    private func syncButtons(_ canTap: Bool, _ settings: InputSettings, _ leaveAlone: Set<pid_t>, _ front: InputApp?) {
        var config = ButtonConfig()
        if isOn(.clickFilter) { config.clickWindow = UInt64(settings.clickWindow) * 1_000_000 }
        config.middleClick = isOn(.middleClick)
        config.isThreeFingerDragOn = config.middleClick && dependencies.isThreeFingerDragOn()
        if isOn(.mouseButtons) {
            config.shortcuts = settings.buttonShortcuts.filter { $0.key >= 0 }
            config.dragButton = settings.dragButton
            config.dragMovesDesktop = settings.dragMovesDesktop
            config.isCapturing = isCapturing
        }
        config.sideButtons = isOn(.sideButtons)
        config.superKey = isOn(.superKey) && taps[.keys] != nil

        guard !config.events.isEmpty || taps[.buttons] != nil else { return }
        buttons.update(config, leaveAlone: leaveAlone, navigates: config.sideButtons ? sideButtonTarget(front) : nil)
        // A press that's half done is seen through to its release, unless
        // the tap is going away under it.
        if canTap, !isQuitting, buttons.isBusy, let current = taps[.buttons] {
            return runTap(.buttons, current.events)
        }
        runTap(.buttons, canTap ? config.events : [])
    }

    private func syncScroll(_ canTap: Bool, _ settings: InputSettings, _ leaveAlone: Set<pid_t>) {
        var config = ScrollConfig()
        if isOn(.scrollDirection) {
            config.reverseVertical = settings.reverseVertical
            config.reverseHorizontal = settings.reverseHorizontal
        }
        if isOn(.sidewaysScroll) { config.sidewaysKey = settings.sidewaysKey }
        if isOn(.smoothScroll) { config.smooth = settings.smooth }
        if isOn(.linearScroll) { config.linesPerNotch = settings.linesPerNotch }
        if isOn(.mouseButtons) {
            config.sideWheel = settings.buttonShortcuts.filter { $0.key < 0 }
            config.isCapturing = isCapturing
        }
        config.leaveAlone = leaveAlone
        guard config.needsTap || taps[.scroll] != nil else { return }

        scroll.update(config)
        let wasRunning = taps[.scroll] != nil
        runTap(.scroll, canTap && config.needsTap ? [.scrollWheel] : [])
        let needsClock = config.smooth != nil && taps[.scroll] != nil
        if needsClock != hasClock || (needsClock && !wasRunning) { attachClock(needsClock) }
    }

    @ObservationIgnored private var hasClock = false

    private func attachClock(_ isNeeded: Bool) {
        // Nothing would move it any more, and it'd swallow the next notches.
        scroll.stopGlide()
        dependencies.glideClock.detach()
        hasClock = false
        if isNeeded, let loop = taps[.scroll]?.tap.runLoop {
            dependencies.glideClock.attach(to: loop)
            scroll.clockChanged()
            hasClock = true
        }
    }

    // MARK: Taps

    private func runTap(_ kind: Tap, _ events: Set<CGEventType>) {
        if let current = taps[kind] {
            if current.events == events { return }
            endTap(kind)
        }
        guard !events.isEmpty, !resting.contains(kind) else { return }
        let tap = system.makeTap(request(kind, events))
        if tap.start() { taps[kind] = (tap, events) } else { resting.insert(kind) }
    }

    /// Everything it holds is let go first.
    private func endTap(_ kind: Tap) {
        guard let (tap, _) = taps.removeValue(forKey: kind) else { return }
        switch kind {
        case .scroll:
            scroll.stopGlide()
            // Its links live on the tap's run loop.
            dependencies.glideClock.detach()
            hasClock = false
        case .buttons:
            // The release is only posted; give it a moment to leave.
            if buttons.reset(), isQuitting { Thread.sleep(forTimeInterval: 0.02) }
        case .keys:
            keys.reset()
        }
        tap.stop()
    }

    private func request(_ kind: Tap, _ events: Set<CGEventType>) -> InputTapRequest {
        let onLost: @Sendable () -> Void = { [weak self] in DispatchQueue.main.async { self?.lost(kind) } }
        switch kind {
        case .scroll:
            return InputTapRequest(
                name: "scroll", events: events, location: ScrollEngine.tapLocation,
                handler: { [scroll] _, event, _ in scroll.handle(event) },
                onInterrupted: { [scroll] in scroll.stopGlide() }, onLost: onLost)
        case .buttons:
            return InputTapRequest(
                name: "buttons", events: events, location: ButtonEngine.tapLocation,
                handler: { [buttons] in buttons.handle($0, $1, postAhead: $2) },
                onInterrupted: { [buttons] in buttons.interrupted() }, onLost: onLost)
        case .keys:
            return InputTapRequest(
                name: "keys", events: events, location: KeyEngine.tapLocation,
                handler: { [keys] type, event, _ in keys.handle(type, event) },
                onInterrupted: { [keys] in keys.reset() }, onLost: onLost)
        }
    }

    /// Permission was withdrawn, or macOS kept turning the tap off.
    private func lost(_ kind: Tap) {
        guard taps[kind] != nil else { return }
        resting.insert(kind)
        endTap(kind)
        permissions.refresh()
        sync()
    }

    // MARK: Surroundings

    private func watchSurroundings(_ isNeeded: Bool) {
        if isNeeded != isWatching {
            isWatching = isNeeded
            if isNeeded {
                dependencies.environment.watch { [weak self] in self?.changed($0) }
            } else {
                dependencies.environment.unwatch()
            }
        }
        let needsDevices = isOn(.superKey) || isOn(.pointerAcceleration)
        if needsDevices, unwatchDevices == nil {
            unwatchDevices = dependencies.watchDevices { [weak self] in self?.recheckDevices() }
        } else if !needsDevices, let stop = unwatchDevices {
            unwatchDevices = nil
            stop()
        }
    }

    private func recheckDevices() {
        if isOn(.superKey) { superKeyKeeper.recheck() }
        if isOn(.pointerAcceleration) { pointerKeeper.recheck() }
    }

    func changed(_ change: InputEnvironmentChange) {
        switch change {
        case .session, .trust:
            isAsleep = false
            resting = []
            permissions.refresh()
            for feature in running { permissions.setStuck(feature, false) }
            sync()
            // Unlocking, and a new grant, can be on record moments to many
            // seconds after they are announced.
            lookForAWhile()
            // Whatever was in the way may be gone.
            if isOn(.superKey), superKeyResult != .mapped { superKeyKeeper.recheck() }
        case .sleep:
            isAsleep = true
            sync()
        case .wake:
            isAsleep = false
            resting = []
            permissions.refresh()
            sync()
            recheckDevices()
            touches.restart()
        case .frontApp:
            // Sleep can be called off without a word.
            let wasAsleep = isAsleep
            isAsleep = false
            // The rest works the same in every app.
            if wasAsleep || isOn(.sideButtons) || (isOn(.superKey) && !settings.superKeyLeavesAlone.isEmpty) { sync() }
        case .runningApps:
            if !settings.mouseLeavesAlone.isEmpty { sync() }
        case .displays:
            if hasClock { attachClock(true) }
        case .keyboardLayout:
            if isOn(.sideButtons) { navigator.readKeys(mainMenu: dependencies.mainMenu()) }
        }
    }

    @ObservationIgnored private let recheck = Settling()

    /// As `AccessWatch` does it: starts what couldn't start, and again what
    /// hears nothing. When neither helps, the features say so.
    private func lookForAWhile() {
        guard !running.isEmpty else { return }
        recheck.run(dependencies.recheckDelays) { [weak self] in
            guard let self else { return }
            permissions.refreshControl()
            for kind in Array(taps.keys) where taps[kind]?.tap.isWorking == false { endTap(kind) }
            resting = []
            sync()
        } then: { [weak self] in
            guard let self else { return }
            let shouldWork = dependencies.environment.isSessionActive && !isAsleep && isAllowed
            for feature in running {
                permissions.setStuck(feature, shouldWork && !resting.isDisjoint(with: Self.taps(of: feature)))
            }
        }
    }

    private static func taps(of feature: ToolFeatureID) -> Set<Tap> {
        switch feature {
        case .smoothScroll, .linearScroll, .scrollDirection, .sidewaysScroll: [.scroll]
        case .mouseButtons: [.scroll, .buttons]
        case .sideButtons, .middleClick, .clickFilter: [.buttons]
        case .keyDebounce, .superKey: [.keys]
        default: []
        }
    }

    /// The front app, if Back and Forward should go to its menu.
    private func sideButtonTarget(_ front: InputApp?) -> pid_t? {
        guard let front, front.pid != ProcessInfo.processInfo.processIdentifier,
              let key = front.bundleID ?? front.executablePath else { return nil }
        if let handlesThem = sideButtonApps[key] { return handlesThem ? nil : front.pid }
        // Until it's known the app keeps its buttons.
        let handles = dependencies.handlesSideButtons
        Task { [weak self] in
            let handlesThem = await Task.detached { handles(front) }.value
            guard let self, sideButtonApps[key] == nil else { return }
            sideButtonApps[key] = handlesThem
            if isOn(.sideButtons) { sync() }
        }
        return nil
    }

    private func superKeyTapped(_ action: SuperKey.TapAction) {
        guard isOn(.superKey) else { return }
        switch action {
        case .none: break
        case .escape: output.async { [system] in KeyPress.post(KeyPress.escape, [], to: .session, system) }
        case .capsLock: superKeyKeeper.toggleCapsLock()
        case .inputSource: dependencies.selectNextInputSource()
        }
    }

    // MARK: Picking a button in Settings

    /// The next extra button pressed or side wheel pushed goes to
    /// `onCapture` and nowhere else.
    func beginCapture(_ onCapture: @escaping (Int64) -> Void) {
        guard isOn(.mouseButtons) else { return }
        self.onCapture = onCapture
        isCapturing = true
        sync()
        captureTimeout.run([10]) { [weak self] in self?.endCapture() }
    }

    @ObservationIgnored private let captureTimeout = Settling()

    func endCapture() {
        guard isCapturing else { return }
        captureTimeout.cancel()
        isCapturing = false
        onCapture = nil
        sync()
    }

    private func captured(_ input: Int64) {
        guard isCapturing else { return }
        let onCapture = onCapture
        endCapture()
        onCapture?(input)
    }

    // MARK: For Settings

    var canUseTouches: Bool { dependencies.touches.isAvailable }
    var isThreeFingerDragOn: Bool { dependencies.isThreeFingerDragOn() }
    var runningApps: [InputApp] { dependencies.environment.runningApps }
    /// Whether a pressed button would be noticed.
    var canCapture: Bool { isAllowed }

    /// Dragging presses the user's own keyboard shortcuts for these.
    var isMissingDesktopShortcuts: Bool {
        DesktopDrag.Action.allCases.contains { system.desktopKeys($0) == nil }
    }
}

/// A value shared with the taps' threads.
final class Shared<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
