import AppKit
import SwiftUI

/// Brightness (and a monitor's own speaker volume) for every display, from
/// the card, a shortcut or the keyboard's own keys. Reads the displays when
/// its card appears, when one comes or goes, and at a key; never on a timer.
@MainActor
@Observable
final class DisplaysModule: ToolModule {
    /// Which display the keys and shortcuts move.
    enum Target: String, CaseIterable, Sendable {
        case pointer, main, all
    }

    /// The parts of macOS it uses, replaceable in tests.
    @MainActor
    struct System {
        var hardware: any DisplayHardware = LiveDisplayHardware()
        var names: @MainActor () -> [UInt32: String] = {
            Dictionary(NSScreen.screens.compactMap { screen in
                (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)
                    .map { ($0.uint32Value, screen.localizedName) }
            }, uniquingKeysWith: { first, _ in first })
        }
        var pointerDisplay: @MainActor () -> UInt32? = {
            guard let point = CGEvent(source: nil)?.location else { return nil }
            var id: CGDirectDisplayID = 0
            var count: UInt32 = 0
            guard CGGetDisplaysWithPoint(point, 1, &id, &count) == .success, count > 0 else { return nil }
            return id
        }
        var mainDisplay: @MainActor () -> UInt32 = { CGMainDisplayID() }
        var displaysChanged: SystemSignal = SystemSignals.displaysChanged
        var didWake: SystemSignal = SystemSignals.didWake
        var shortcuts: @MainActor () -> ToolShortcutCenter = { .shared }
        var uptime: @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
        /// Starts listening for the keys; nil when macOS won't have it.
        var watchKeys: @MainActor (LevelKeyGate, _ ordinaryKeys: Bool, _ onLost: @escaping @MainActor () -> Void) -> (() -> Void)? =
            LevelKeyGate.watch
        /// The user is back, perhaps from allowing it in System Settings.
        var didReturn: SystemSignal = SystemSignals.didReturn
        var tick: @MainActor () -> Void = VolumeTick.play
    }

    enum Action: String, CaseIterable {
        case brighter, dimmer, sleep

        var title: String {
            switch self {
            case .brighter: "Brighter"
            case .dimmer: "Dimmer"
            case .sleep: "Sleep displays"
            }
        }
    }

    static let steps = [5, 6, 10, 20]
    /// macOS's own: sixteen steps from dark to bright.
    nonisolated static let systemStep = 6
    /// A level this fresh is stepped from without asking the display again.
    static let trustWindow: TimeInterval = 3

    let id = ToolFeatureID.displays
    private(set) var displays: [DisplayReading] = []
    private(set) var hasScanned = false
    /// NotchTune is answering the keys it was asked to.
    private(set) var hasKeys = false

    var movesTogether: Bool { didSet { options.set(movesTogether, "together") } }
    var step: Int { didSet { options.set(step, "step") } }
    var target: Target { didSet { options.set(target.rawValue, "target") } }
    var showsVolume: Bool { didSet { options.set(showsVolume, "volume"); rescan() } }
    var dimsUnsupported: Bool {
        didSet {
            options.set(dimsUnsupported, "dims")
            if !dimsUnsupported { enqueue { $0.restoreDimming() } }
            rescan()
        }
    }
    var takesBrightnessKeys: Bool { didSet { options.set(takesBrightnessKeys, "brightnessKeys"); rewatchKeys() } }
    var takesVolumeKeys: Bool { didSet { options.set(takesVolumeKeys, "volumeKeys"); rewatchKeys() } }
    private(set) var shortcuts: [Action: ToolShortcut] = [:]

    @ObservationIgnored private let context: ToolContext
    @ObservationIgnored private let system: System
    @ObservationIgnored private let audio: AudioHub?
    @ObservationIgnored private let options: SystemOptions
    @ObservationIgnored private let queue = DispatchQueue(label: "app.notchtune.displays", qos: .userInitiated)
    @ObservationIgnored private var tokens: [SystemSignalToken] = []
    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private var isLive = false
    @ObservationIgnored private var isScanning = false
    @ObservationIgnored private var needsScan = false
    /// The screens there were at the last look.
    @ObservationIgnored private var scannedScreens: Set<UInt32> = []
    @ObservationIgnored private var changeTask: Task<Void, Never>?
    @ObservationIgnored private var knownAt: [UInt32: TimeInterval] = [:]
    @ObservationIgnored private var pendingLevels: [UInt32: Double] = [:]
    @ObservationIgnored private var pendingVolumes: [UInt32: Double] = [:]
    /// What the user has moved since the last look began.
    @ObservationIgnored private var movedLevels: [UInt32: Double] = [:]
    @ObservationIgnored private var movedVolumes: [UInt32: Double] = [:]
    /// Set by a key: the backlight glides there, as it does for macOS.
    @ObservationIgnored private var gliding: Set<UInt32> = []
    @ObservationIgnored private var isWriting = false
    /// In quarters of a step.
    @ObservationIgnored private var pendingSteps = 0
    @ObservationIgnored private var isStepping = false
    @ObservationIgnored private var pendingVolumeSteps = 0
    @ObservationIgnored private var isSteppingVolume = false
    @ObservationIgnored private var volumeKnownAt: TimeInterval?
    /// What a monitor goes back to when its speakers are unmuted.
    @ObservationIgnored private var mutedVolumes: [UInt32: Double] = [:]
    @ObservationIgnored private var stopKeys: (() -> Void)?
    @ObservationIgnored private lazy var gate = LevelKeyGate { [weak self] key, isFine, isRepeat in
        DispatchQueue.main.async { self?.press(key, isFine: isFine, isRepeat: isRepeat) }
    }

    init(_ context: ToolContext, audio: AudioHub? = nil, system: System? = nil) {
        self.context = context
        self.audio = audio
        self.system = system ?? System()
        let options = SystemOptions(.displays, in: context.defaults)
        self.options = options
        movesTogether = options.bool("together", default: false)
        step = options.int("step", oneOf: Self.steps, default: Self.systemStep)
        target = options.string("target").flatMap(Target.init) ?? .pointer
        showsVolume = options.bool("volume", default: true)
        dimsUnsupported = options.bool("dims", default: false)
        takesBrightnessKeys = options.bool("brightnessKeys", default: true)
        takesVolumeKeys = options.bool("volumeKeys", default: true)
        for action in Action.allCases {
            shortcuts[action] = ToolShortcutCenter.saved(.displays, action.rawValue, in: context.defaults)
        }
    }

    // MARK: Lifecycle

    func start() {
        guard !isRunning else { return }
        isRunning = true
        tokens = [
            system.displaysChanged { [weak self] in self?.displaysChanged() },
            system.didWake { [weak self] in self?.macDidWake() },
            system.didReturn { [weak self] in self?.watchKeys() },
        ]
        for action in Action.allCases { register(action) }
        watchKeys()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        tokens.forEach { $0.cancel() }
        tokens = []
        changeTask?.cancel()
        letGoOfKeys()
        context.gauge.hide()
        pendingLevels = [:]
        pendingVolumes = [:]
        gliding = []
        pendingSteps = 0
        pendingVolumeSteps = 0
        mutedVolumes = [:]
        displays = []
        hasScanned = false
        knownAt = [:]
        system.shortcuts().removeAll(for: id)
        // After any write already on its way.
        enqueue {
            $0.restoreDimming()
            $0.forgetConnections()
        }
    }

    func prepareForQuit() {
        // macOS puts the picture back itself when the app goes, too.
        system.hardware.restoreDimming()
        stop()
    }

    /// Connections are remade in sleep, and a monitor still waking may have
    /// turned us away.
    private func macDidWake() {
        scannedScreens = []
        displaysChanged()
    }

    /// macOS repeats this many times a second while HDR ramps, so wait for
    /// quiet, and look again only if the card is up or the keys need to know
    /// what there is.
    private func displaysChanged() {
        changeTask?.cancel()
        changeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self, self.isRunning else { return }
            guard Set(self.system.names().keys) != self.scannedScreens else { return self.reapplyDimming() }
            self.enqueue { $0.forgetConnections() }
            self.reapplyDimming()
            self.hasScanned = false
            if self.isLive || self.hasKeys { await self.refresh() }
        }
    }

    private func reapplyDimming() {
        if dimsUnsupported { enqueue { $0.reapplyDimming() } }
    }

    // MARK: Reading

    func setLive(_ live: Bool) async {
        isLive = live
        if live { await refresh() }
    }

    func refresh() async {
        guard isRunning else { return }
        guard !isScanning else { return needsScan = true }
        isScanning = true
        defer { isScanning = false }
        repeat {
            needsScan = false
            movedLevels = pendingLevels
            movedVolumes = pendingVolumes
            let names = system.names(), dims = dimsUnsupported, volume = showsVolume
            let found = await perform { $0.scan(names: names, dimsUnsupported: dims, readsVolume: volume) }
            guard isRunning else { return }
            scannedScreens = Set(names.keys)
            let now = system.uptime()
            var next = found
            for index in next.indices {
                let id = next[index].id
                // What the user moved meanwhile beats what was just read.
                if let moved = movedLevels[id] { next[index].level = moved }
                if let moved = movedVolumes[id] { next[index].volume = moved }
                knownAt[id] = now
            }
            if next != displays { displays = next }
            hasScanned = true
            updateGate()
        } while needsScan
    }

    private func rescan() {
        guard isRunning, isLive || hasKeys else { return hasScanned = false }
        Task { await refresh() }
    }

    // MARK: Changing

    func setLevel(_ level: Double, of id: UInt32) {
        let level = DisplayDDC.clamp(level)
        let ids = movesTogether ? displays.filter(\.isAdjustable).map(\.id) : [id]
        for id in ids { put(level, on: id) }
    }

    func setVolume(_ volume: Double, of id: UInt32) {
        guard isRunning, let index = displays.firstIndex(where: { $0.id == id }), displays[index].volume != nil else { return }
        displays[index].volume = DisplayDDC.clamp(volume)
        pendingVolumes[id] = displays[index].volume
        movedVolumes[id] = displays[index].volume
        drain()
    }

    private func put(_ level: Double, on id: UInt32, glides: Bool = false) {
        guard isRunning, let index = displays.firstIndex(where: { $0.id == id }), displays[index].isAdjustable else { return }
        displays[index].level = level
        knownAt[id] = system.uptime()
        pendingLevels[id] = level
        movedLevels[id] = level
        if glides { gliding.insert(id) } else { gliding.remove(id) }
        drain()
    }

    /// A drag folds into one write of the newest value at a time: a monitor
    /// takes about 70 ms for each.
    private func drain() {
        guard !isWriting else { return }
        isWriting = true
        Task {
            while true {
                if let (id, level) = pendingLevels.first {
                    pendingLevels[id] = nil
                    let glides = gliding.remove(id) != nil
                    _ = await perform { $0.setLevel(level, of: id, glides: glides) }
                } else if let (id, volume) = pendingVolumes.first {
                    pendingVolumes[id] = nil
                    _ = await perform { $0.setVolume(volume, of: id) }
                } else {
                    break
                }
            }
            isWriting = false
        }
    }

    /// `direction` is 1 or -1; a fine step is a quarter of one. Presses that
    /// arrive while a display is being asked for its level add up instead of
    /// starting from the same one.
    func step(_ direction: Int, isFine: Bool = false) {
        guard isRunning else { return }
        pendingSteps += direction * (isFine ? 1 : 4)
        guard !isStepping else { return }
        isStepping = true
        Task {
            await takeSteps()
            isStepping = false
        }
    }

    /// The next stop up or down, as macOS does it: the stops are fixed, so a
    /// level between two lands on one, and the ends are always reached.
    nonisolated static func stepped(_ level: Double, by quarters: Int, step: Int) -> Double {
        guard quarters != 0 else { return DisplayDDC.clamp(level) }
        let whole = quarters % 4 == 0
        let size = (step == systemStep ? 1.0 / 16 : Double(step) / 100) / (whole ? 1 : 4)
        let count = Double(whole ? quarters / 4 : quarters)
        // A monitor rounds what it's given: a hair off a stop is on it.
        let slack = 0.1
        let stop = quarters > 0 ? (level / size + slack).rounded(.down) : (level / size - slack).rounded(.up)
        return DisplayDDC.clamp((stop + count) * size)
    }

    private func takeSteps() async {
        if !hasScanned { await refresh() }
        while pendingSteps != 0, isRunning {
            let ids = targets()
            var current: [UInt32: Double] = [:]
            for id in ids {
                let shown = displays.first { $0.id == id }?.level
                if let at = knownAt[id], system.uptime() - at < Self.trustWindow, let shown {
                    current[id] = shown
                } else {
                    // The monitor has buttons of its own.
                    current[id] = await perform { $0.level(of: id) } ?? shown ?? 0.5
                }
            }
            let quarters = pendingSteps
            pendingSteps = 0
            guard isRunning, let first = ids.first else { return }
            // Kept in step, they move from the first one's level.
            let shared = movesTogether ? current[first] : nil
            for id in ids {
                put(Self.stepped(shared ?? current[id] ?? 0.5, by: quarters, step: step), on: id, glides: true)
            }
            guard let shown = displays.first(where: { $0.id == first }), let level = shown.level else { continue }
            let isAll = ids.count > 1
            context.gauge.show(
                NotchGauge.Reading(
                    kind: .brightness, level: level,
                    name: isAll ? "All displays" : displays.count > 1 ? shown.name : nil, display: isAll ? nil : first
                ),
                isAtLimit: abs(level - (current[first] ?? level)) < 0.001
            )
        }
        pendingSteps = 0
    }

    private func targets() -> [UInt32] {
        let adjustable = displays.filter(\.isAdjustable)
        if movesTogether || target == .all { return adjustable.map(\.id) }
        let wanted = target == .main ? system.mainDisplay() : system.pointerDisplay()
        // One that takes no commands leaves the keys to one that does, as
        // macOS does with the built-in display.
        let display = adjustable.first { $0.id == wanted } ?? adjustable.first(where: \.isBuiltIn) ?? adjustable.first
        return display.map { [$0.id] } ?? []
    }

    func sleepDisplays() { enqueue { $0.sleepDisplays() } }

    // MARK: Shortcuts

    func setShortcut(_ shortcut: ToolShortcut?, for action: Action) {
        shortcuts[action] = shortcut
        ToolShortcutCenter.save(shortcut, .displays, action.rawValue, in: context.defaults)
        if isRunning { register(action) }
    }

    private func register(_ action: Action) {
        system.shortcuts().set("\(id.rawValue).\(action.rawValue)", shortcuts[action]) { [weak self] in
            switch action {
            case .brighter: self?.step(1)
            case .dimmer: self?.step(-1)
            case .sleep: self?.sleepDisplays()
            }
        }
    }

    // MARK: The brightness and volume keys

    /// Starts answering the keys if that's wanted and allowed. Never asks;
    /// tries again when the user comes back to NotchTune or to the Mac.
    func watchKeys() {
        guard isRunning, stopKeys == nil, takesBrightnessKeys || takesVolumeKeys else { return }
        context.permissions.refresh()
        // Allowed only for chosen apps, a key would work in some and not in
        // others.
        guard context.permissions.status(.accessibility) == .allowed,
              let stop = system.watchKeys(gate, takesBrightnessKeys, { [weak self] in self?.letGoOfKeys() }) else { return }
        stopKeys = stop
        hasKeys = true
        if takesVolumeKeys { audio?.attach(id) { [weak self] _, _ in self?.updateGate() } }
        if hasScanned { updateGate() } else { Task { await refresh() } }
    }

    private func letGoOfKeys() {
        stopKeys?()
        stopKeys = nil
        hasKeys = false
        gate.keys = []
        audio?.detach(id)
    }

    private func rewatchKeys() {
        letGoOfKeys()
        watchKeys()
    }

    /// Only the keys that would do something are taken from macOS.
    private func updateGate() {
        guard hasKeys else { return }
        var keys: Set<LevelKey> = []
        if takesBrightnessKeys, displays.contains(where: \.isAdjustable) { keys = LevelKey.brightness }
        if takesVolumeKeys, let speakers {
            keys.formUnion([.volumeUp, .volumeDown])
            if speakers != .mac || audio?.state.outputLevel.isMuted != nil { keys.insert(.mute) }
        }
        gate.keys = keys
    }

    private func press(_ key: LevelKey, isFine: Bool, isRepeat: Bool) {
        guard isRunning else { return }
        switch key {
        case .brightnessUp: step(1, isFine: isFine)
        case .brightnessDown: step(-1, isFine: isFine)
        case .volumeUp: stepVolume(1, isFine: isFine)
        case .volumeDown: stepVolume(-1, isFine: isFine)
        case .mute: if !isRepeat { Task { await toggleMute() } }
        }
        if !isRepeat, !LevelKey.brightness.contains(key), key != .mute { system.tick() }
    }

    private enum Speakers: Equatable {
        /// The sound output, which macOS can turn up and down.
        case mac
        /// A monitor's, over its cable: macOS has no volume for those.
        case monitor(UInt32)
    }

    /// Whose volume the keys move.
    private var speakers: Speakers? {
        guard let audio, audio.isLoaded, let output = audio.state.output else { return nil }
        if audio.state.outputLevel.volume != nil { return .mac }
        guard output.transport == .display else { return nil }
        let monitors = displays.filter { $0.volume != nil }
        let match = monitors.first { $0.name == output.name } ?? (monitors.count == 1 ? monitors.first : nil)
        return match.map { .monitor($0.id) }
    }

    private func stepVolume(_ direction: Int, isFine: Bool) {
        pendingVolumeSteps += direction * (isFine ? 1 : 4)
        guard !isSteppingVolume else { return }
        isSteppingVolume = true
        Task {
            while pendingVolumeSteps != 0, isRunning { await takeVolumeSteps() }
            pendingVolumeSteps = 0
            isSteppingVolume = false
        }
    }

    /// The volume may have been moved in Control Center or by an app since.
    private func freshenVolume() async {
        let now = system.uptime()
        if volumeKnownAt.map({ now - $0 >= 1 }) ?? true { await audio?.refresh().value }
        volumeKnownAt = system.uptime()
    }

    private func takeVolumeSteps() async {
        await freshenVolume()
        let quarters = pendingVolumeSteps
        pendingVolumeSteps = 0
        guard isRunning, let speakers else { return }
        let old: Double, new: Double
        switch speakers {
        case .mac:
            old = audio?.state.outputLevel.volume ?? 0
            new = Self.stepped(old, by: quarters, step: Self.systemStep)
            audio?.setVolume(new, .output)
        case let .monitor(id):
            old = displays.first { $0.id == id }?.volume ?? 0
            // From mute, up starts where it was.
            new = Self.stepped(old == 0 && quarters > 0 ? mutedVolumes[id] ?? 0 : old, by: quarters, step: Self.systemStep)
            mutedVolumes[id] = nil
            setVolume(new, of: id)
        }
        showVolume(speakers, isAtLimit: abs(new - old) < 0.001)
    }

    private func toggleMute() async {
        await freshenVolume()
        guard isRunning, let speakers else { return }
        switch speakers {
        case .mac:
            guard let audio else { return }
            audio.setMuted(!(audio.state.outputLevel.isMuted ?? false), .output)
        case let .monitor(id):
            let volume = displays.first { $0.id == id }?.volume ?? 0
            if volume > 0 { mutedVolumes[id] = volume }
            setVolume(volume > 0 ? 0 : mutedVolumes.removeValue(forKey: id) ?? 0.25, of: id)
        }
        showVolume(speakers)
    }

    private func showVolume(_ speakers: Speakers, isAtLimit: Bool = false) {
        guard let output = audio?.state.output else { return }
        switch speakers {
        case .mac:
            guard let level = audio?.state.outputLevel, let volume = level.volume else { return }
            context.gauge.show(NotchGauge.Reading(
                kind: .volume, level: volume, isMuted: level.isMuted ?? false,
                name: output.transport == .builtIn ? nil : output.name
            ), isAtLimit: isAtLimit)
        case let .monitor(id):
            guard let monitor = displays.first(where: { $0.id == id }), let volume = monitor.volume else { return }
            context.gauge.show(NotchGauge.Reading(kind: .volume, level: volume, name: monitor.name, display: id), isAtLimit: isAtLimit)
        }
    }

    // MARK: The queue

    private func enqueue(_ work: @escaping @Sendable (any DisplayHardware) -> Void) {
        let hardware = system.hardware
        queue.async { work(hardware) }
    }

    private func perform<T: Sendable>(_ work: @escaping @Sendable (any DisplayHardware) -> T) async -> T {
        let hardware = system.hardware
        return await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work(hardware)) }
        }
    }

    // MARK: Views

    func notchSection(isLive: Bool) -> AnyView? { AnyView(DisplaysCard(module: self, isLive: isLive)) }
    var settingsView: AnyView? { AnyView(DisplaysSettings(module: self)) }
}
