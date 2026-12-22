import AppKit
import SwiftUI

/// Brightness (and a monitor's own speaker volume) for every display. Reads
/// the displays when its card appears, when one comes or goes while the card
/// is up, and at a shortcut; never on a timer.
@MainActor
@Observable
final class DisplaysModule: ToolModule {
    /// Which display the shortcuts move.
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
    /// A level this fresh is stepped from without asking the display again.
    static let trustWindow: TimeInterval = 3

    let id = ToolFeatureID.displays
    private(set) var displays: [DisplayReading] = []
    private(set) var hasScanned = false
    /// The level a shortcut just set, shown for a moment in the closed notch.
    private(set) var flash: Double?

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
    private(set) var shortcuts: [Action: ToolShortcut] = [:]

    @ObservationIgnored private let context: ToolContext
    @ObservationIgnored private let system: System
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
    @ObservationIgnored private var flashTask: Task<Void, Never>?
    @ObservationIgnored private var knownAt: [UInt32: TimeInterval] = [:]
    @ObservationIgnored private var pendingLevels: [UInt32: Double] = [:]
    @ObservationIgnored private var pendingVolumes: [UInt32: Double] = [:]
    /// What the user has moved since the last look began.
    @ObservationIgnored private var movedLevels: [UInt32: Double] = [:]
    @ObservationIgnored private var movedVolumes: [UInt32: Double] = [:]
    @ObservationIgnored private var isWriting = false
    @ObservationIgnored private var pendingSteps = 0
    @ObservationIgnored private var isStepping = false

    init(_ context: ToolContext, system: System? = nil) {
        self.context = context
        self.system = system ?? System()
        let options = SystemOptions(.displays, in: context.defaults)
        self.options = options
        movesTogether = options.bool("together", default: false)
        step = options.int("step", oneOf: Self.steps, default: 6)
        target = options.string("target").flatMap(Target.init) ?? .pointer
        showsVolume = options.bool("volume", default: true)
        dimsUnsupported = options.bool("dims", default: false)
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
        ]
        for action in Action.allCases { register(action) }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        tokens.forEach { $0.cancel() }
        tokens = []
        changeTask?.cancel()
        flashTask?.cancel()
        flash = nil
        pendingLevels = [:]
        pendingVolumes = [:]
        pendingSteps = 0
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
    /// quiet, and look again only if the card is up.
    private func displaysChanged() {
        changeTask?.cancel()
        changeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self, self.isRunning else { return }
            guard Set(self.system.names().keys) != self.scannedScreens else { return self.reapplyDimming() }
            self.enqueue { $0.forgetConnections() }
            self.reapplyDimming()
            self.hasScanned = false
            if self.isLive { await self.refresh() }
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
        } while needsScan
    }

    private func rescan() {
        guard isRunning, isLive else { return hasScanned = false }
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

    private func put(_ level: Double, on id: UInt32) {
        guard isRunning, let index = displays.firstIndex(where: { $0.id == id }), displays[index].isAdjustable else { return }
        displays[index].level = level
        knownAt[id] = system.uptime()
        pendingLevels[id] = level
        movedLevels[id] = level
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
                    _ = await perform { $0.setLevel(level, of: id) }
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

    /// `direction` is 1 or -1. Presses that arrive while a display is being
    /// asked for its level add up instead of starting from the same one.
    func step(_ direction: Int) {
        guard isRunning else { return }
        pendingSteps += direction
        guard !isStepping else { return }
        isStepping = true
        Task {
            await takeSteps()
            isStepping = false
        }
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
            let change = Double(pendingSteps * step) / 100
            pendingSteps = 0
            guard isRunning, !ids.isEmpty else { return }
            // Kept in step, they move from the first one's level.
            let shared = movesTogether ? ids.first.flatMap { current[$0] } : nil
            for id in ids { put(DisplayDDC.clamp((shared ?? current[id] ?? 0.5) + change), on: id) }
            show(displays.first { $0.id == ids[0] }?.level)
        }
        pendingSteps = 0
    }

    private func targets() -> [UInt32] {
        let adjustable = displays.filter(\.isAdjustable).map(\.id)
        if movesTogether { return adjustable }
        switch target {
        case .all: return adjustable
        case .main: return adjustable.filter { $0 == system.mainDisplay() }
        case .pointer: return adjustable.filter { $0 == system.pointerDisplay() }
        }
    }

    private func show(_ level: Double?) {
        flash = level
        flashTask?.cancel()
        flashTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { self?.flash = nil }
        }
    }

    var closedActivity: ToolClosedActivity? {
        flash.map {
            ToolClosedActivity(
                feature: id, symbol: $0 < 0.5 ? "sun.min.fill" : "sun.max.fill",
                text: SystemMetricsFormat.percent($0), progress: $0, priority: .countdown
            )
        }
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
