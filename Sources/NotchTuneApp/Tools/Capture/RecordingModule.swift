// Ported from Vorssaint (Services/Recorder/ScreenRecorderService.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import AVFoundation
import SwiftUI

struct RecordingOptions: Equatable {
    var folder: URL?
    var format = RecordingFormat()
    var systemAudio = false
    var microphone = false
    var countdown = 3
    var showsCursor = true
    var showsClicks = false
    var hidesNotchTune = true
    var showsControls = true
    var showsResult = true
    var makesGIF = false
    var gif = MediaGIFOptions()

    static let countdowns = [0, 3, 5, 10]
    static var defaultFolder: URL { URL.moviesDirectory.appendingPathComponent("Screen Recordings", isDirectory: true) }

    init() {}

    init(_ saved: CaptureDefaults) {
        folder = saved.folder("folder")
        format.container = saved.choice("container", .mp4)
        format.codec = saved.choice("codec", .hevc)
        format.quality = saved.choice("quality", .balanced)
        format.frameRate = saved.number("frameRate", 30, of: RecordingFormat.frameRates)
        systemAudio = saved.bool("systemAudio", false)
        microphone = saved.bool("microphone", false)
        countdown = saved.number("countdown", 3, of: Self.countdowns)
        showsCursor = saved.bool("cursor", true)
        showsClicks = saved.bool("clicks", false)
        hidesNotchTune = saved.bool("hidesNotchTune", true)
        showsControls = saved.bool("controls", true)
        showsResult = saved.bool("result", true)
        makesGIF = saved.bool("gif", false)
        gif.width = saved.number("gifWidth", 640, of: MediaGIFOptions.widths)
        gif.frameRate = saved.number("gifFrameRate", 12, of: MediaGIFOptions.frameRates)
    }

    func save(_ saved: CaptureDefaults) {
        saved.set("folder", folder?.path)
        saved.set("container", format.container.rawValue)
        saved.set("codec", format.codec.rawValue)
        saved.set("quality", format.quality.rawValue)
        saved.set("frameRate", format.frameRate)
        saved.set("systemAudio", systemAudio)
        saved.set("microphone", microphone)
        saved.set("countdown", countdown)
        saved.set("cursor", showsCursor)
        saved.set("clicks", showsClicks)
        saved.set("hidesNotchTune", hidesNotchTune)
        saved.set("controls", showsControls)
        saved.set("result", showsResult)
        saved.set("gif", makesGIF)
        saved.set("gifWidth", gif.width)
        saved.set("gifFrameRate", gif.frameRate)
    }
}

/// Records an area, a window or a screen. On but idle it holds its shortcuts
/// and nothing else: the stream, the timer and the observers are made when a
/// recording starts and gone when it ends.
@MainActor
@Observable
final class RecordingModule: ToolModule {
    enum Phase: Equatable {
        case idle
        case countdown(until: Date)
        case starting
        case recording(isPaused: Bool)
        /// Closing the file, or making the GIF.
        case finishing(String)
    }

    /// What the recorder asks of the Mac around a recording.
    struct Surroundings {
        var freeBytes: @MainActor (URL) -> Int64?
        var targetExists: @MainActor (CaptureTarget) -> Bool
        /// Keeps the Mac awake; returns the undo.
        var stayAwake: @MainActor () -> () -> Void
        /// Tells it the Mac goes to sleep or changes user.
        var workspace = NSWorkspace.shared.notificationCenter

        static let live = Surroundings(
            freeBytes: { folder in
                let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
                return free(important: values?.volumeAvailableCapacityForImportantUsage, plain: values?.volumeAvailableCapacity)
            },
            targetExists: { target in
                switch target {
                case .area(let area): CaptureWindows.exists(display: area.display)
                case .display(let id): CaptureWindows.exists(display: id)
                case .window(let id, _): CaptureWindows.exists(id)
                }
            },
            stayAwake: {
                let token = ProcessInfo.processInfo.beginActivity(
                    options: [.userInitiated, .idleDisplaySleepDisabled], reason: "Recording the screen"
                )
                return { ProcessInfo.processInfo.endActivity(token) }
            }
        )

        /// `important` counts what macOS can clear away, but network and some
        /// external disks answer it with 0.
        static func free(important: Int64?, plain: Int?) -> Int64? {
            if let important, important > 0 { return important }
            return plain.map(Int64.init) ?? important
        }
    }

    static let actions: [(id: String, title: String)] = [
        ("area", "Area shortcut"), ("window", "Window shortcut"), ("screen", "Full screen shortcut"),
        ("stop", "Stop shortcut"), ("pause", "Pause shortcut"),
    ]
    /// Refusing to start beats filling the disk halfway.
    static let bytesToStart: Int64 = 2_000_000_000
    static let bytesToContinue: Int64 = 500_000_000

    let id = ToolFeatureID.screenRecording
    @ObservationIgnored let context: ToolContext
    @ObservationIgnored let outlet: CaptureOutlet
    @ObservationIgnored private let makeSource: @Sendable () -> any RecordingSource
    @ObservationIgnored private let pick: @MainActor (CaptureSelection.Request, @escaping (CaptureTarget?) -> Void) -> Void
    @ObservationIgnored private let surroundings: Surroundings
    @ObservationIgnored private let showsWindows: Bool
    @ObservationIgnored private let shortcuts: ToolShortcutCenter
    private var stored: RecordingOptions?
    private(set) var phase = Phase.idle
    /// Seconds recorded, updated once a second.
    private(set) var elapsed = 0.0
    private(set) var lastFile: URL?

    @ObservationIgnored private var target: CaptureTarget?
    @ObservationIgnored private var session: RecordingSession?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var gifCancelled = CaptureFlag()
    @ObservationIgnored private(set) var timer: Timer?
    @ObservationIgnored private var ticks = 0
    @ObservationIgnored private var observers: [(NotificationCenter, any NSObjectProtocol)] = []
    @ObservationIgnored private var letSleep: (() -> Void)?
    @ObservationIgnored private var controls: CaptureFloatingPanel?
    @ObservationIgnored private var frame: CaptureFloatingPanel?
    @ObservationIgnored private var result: CaptureThumbnailController?
    @ObservationIgnored private var trimmer: MediaToolsWindow?

    init(
        context: ToolContext,
        outlet: CaptureOutlet = .live,
        surroundings: Surroundings = .live,
        showsWindows: Bool = true,
        shortcuts: ToolShortcutCenter = .shared,
        makeSource: @escaping @Sendable () -> any RecordingSource = { ScreenRecordingSource() },
        pick: @escaping @MainActor (CaptureSelection.Request, @escaping (CaptureTarget?) -> Void) -> Void = CaptureSelection.pick
    ) {
        self.context = context
        self.outlet = outlet
        self.surroundings = surroundings
        self.showsWindows = showsWindows
        self.shortcuts = shortcuts
        self.makeSource = makeSource
        self.pick = pick
    }

    private var saved: CaptureDefaults { CaptureDefaults(defaults: context.defaults, feature: id) }

    var options: RecordingOptions {
        get { stored ?? RecordingOptions(saved) }
        set {
            stored = newValue
            newValue.save(saved)
        }
    }

    // MARK: Module

    func start() {
        stored = RecordingOptions(saved)
        registerShortcuts()
    }

    func stop() {
        shortcuts.removeAll(for: id)
        gifCancelled.raise()
        if isBusy { finish(tell: false) }
        result?.close()
        trimmer?.model.cancel()
        trimmer?.close()
        trimmer = nil
        stored = nil
    }

    /// Waits for the file to be closed: it must play afterwards.
    func prepareForQuit() {
        shortcuts.removeAll(for: id)
        gifCancelled.raise()
        work?.cancel()
        session?.finishNow()
        tidy()
        phase = .idle
    }

    func registerShortcuts() {
        for action in Self.actions {
            shortcuts.set("\(id.rawValue).\(action.id)", ToolShortcutCenter.saved(id, action.id, in: context.defaults)) { [weak self] in
                self?.perform(action.id)
            }
        }
    }

    private func perform(_ action: String) {
        switch action {
        case "stop": finish()
        case "pause": togglePause()
        // The shortcut that started it also ends it.
        case _ where isBusy: finish()
        default:
            context.closeNotch()
            if let kind = ScreenshotModule.Kind(rawValue: action) { record(kind) }
        }
    }

    var isBusy: Bool { phase != .idle }

    var tiles: [ToolTile] {
        switch phase {
        case .idle:
            return [
                ToolTile(id: "recording.area", feature: id, title: "Record Area", symbol: "rectangle.dashed.badge.record") { [weak self] in self?.record(.area) },
                ToolTile(id: "recording.window", feature: id, title: "Record Window", symbol: "macwindow.badge.plus") { [weak self] in self?.record(.window) },
                ToolTile(id: "recording.screen", feature: id, title: "Record Screen", symbol: "record.circle") { [weak self] in self?.record(.screen) },
            ]
        case .countdown, .starting:
            return [ToolTile(id: "recording.stop", feature: id, title: "Cancel", symbol: "xmark.circle", isActive: true, closesNotch: false) { [weak self] in self?.finish() }]
        case .recording(let isPaused):
            return [
                ToolTile(id: "recording.stop", feature: id, title: "Stop Recording", symbol: "stop.fill", isActive: true) { [weak self] in self?.finish() },
                ToolTile(id: "recording.pause", feature: id, title: isPaused ? "Resume" : "Pause", symbol: isPaused ? "play.fill" : "pause.fill", closesNotch: false) { [weak self] in self?.togglePause() },
            ]
        case .finishing(let what):
            return [ToolTile(id: "recording.finishing", feature: id, title: what, symbol: "hourglass", isActive: true, closesNotch: false) {}]
        }
    }

    var closedActivity: ToolClosedActivity? {
        switch phase {
        case .idle: nil
        case .countdown(let end): ToolClosedActivity(feature: id, symbol: "record.circle", priority: .countdown, endsAt: end)
        case .starting: ToolClosedActivity(feature: id, symbol: "record.circle", priority: .countdown)
        case .recording(let isPaused):
            ToolClosedActivity(
                feature: id, symbol: isPaused ? "pause.circle.fill" : "record.circle.fill", text: RecordingClock.label(elapsed), priority: .alert
            )
        case .finishing(let what): ToolClosedActivity(feature: id, symbol: "hourglass", text: what, priority: .progress)
        }
    }

    var settingsView: AnyView? { AnyView(RecordingSettings(module: self)) }

    // MARK: Starting

    /// From a tile or a shortcut.
    func record(_ kind: ScreenshotModule.Kind) {
        guard !isBusy, isAllowed() else { return }
        switch kind {
        case .area, .window:
            let request = CaptureSelection.Request(
                mode: kind == .area ? .area : .window, verb: "record", hidesNotchTune: options.hidesNotchTune
            )
            pick(request) { [weak self] target in
                if let target { self?.begin(target) }
            }
        case .screen:
            if let display = NSScreen.captureUnderPointer?.captureDisplayID { begin(.display(display)) }
        }
    }

    /// Screen Recording always; the microphone only once it's switched on.
    private func isAllowed() -> Bool {
        guard context.ensurePermissions(for: .screenRecording) else { return false }
        guard options.microphone, !context.permissions.isUsable(.microphone) else { return true }
        context.permissions.request(.microphone)
        return false
    }

    func begin(_ target: CaptureTarget) {
        guard !isBusy else { return }
        let options = options
        let folder = CaptureFiles.reachable(options.folder) ?? RecordingOptions.defaultFolder
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            return context.notice("The recording folder can't be used. Pick another in Settings › Capture & Media.")
        }
        if let free = surroundings.freeBytes(folder), free < Self.bytesToStart {
            return context.notice("There isn't enough free disk space to record.")
        }
        result?.close()
        self.target = target
        elapsed = 0
        phase = options.countdown > 0 ? .countdown(until: .now.addingTimeInterval(TimeInterval(options.countdown))) : .starting
        showPanels(target)
        let url = CaptureFiles.freeURL(
            in: folder, name: "Recording \(CaptureFiles.timestamp(.now))", fileExtension: options.format.container.rawValue
        )
        let request = RecordingRequest(
            target: target, frameRate: options.format.frameRate, systemAudio: options.systemAudio, microphone: options.microphone,
            showsCursor: options.showsCursor, showsClicks: options.showsClicks, hidesNotchTune: options.hidesNotchTune,
            ownTools: Set([controls?.captureID, frame?.captureID].compactMap { $0 })
        )
        work = Task { [weak self, makeSource] in
            do {
                if options.countdown > 0 {
                    try await Task.sleep(for: .seconds(options.countdown), tolerance: .milliseconds(50))
                    self?.phase = .starting
                }
                let session = try await RecordingSession(source: makeSource(), request: request, format: options.format, url: url)
                guard let self, !Task.isCancelled else {
                    _ = await session.finish()
                    return
                }
                self.session = session
                try await session.start { [weak self] in
                    Task { @MainActor in self?.endedByItself() }
                }
                if !Task.isCancelled, case .starting = phase { didStart() }
            } catch {
                guard let self, !Task.isCancelled else { return }
                tidy()
                phase = .idle
                context.notice(CaptureFailure(error).message)
            }
        }
    }

    private func didStart() {
        phase = .recording(isPaused: false)
        letSleep = surroundings.stayAwake()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        ticks = 0
        observe(surroundings.workspace, NSWorkspace.willSleepNotification)
        observe(surroundings.workspace, NSWorkspace.sessionDidResignActiveNotification)
        let center = NotificationCenter.default
        observers.append((center, center.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.stopIfTargetLeft() } }))
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name) {
        observers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish() }
        }))
    }

    func tick() {
        guard let session, case .recording = phase else { return }
        elapsed = session.clock.elapsed(at: RecordingClock.now)
        ticks += 1
        // A closed window ends its recording without a word from macOS.
        if ticks % 2 == 0 { stopIfTargetLeft() }
        if ticks % 10 == 0, let free = surroundings.freeBytes(session.url.deletingLastPathComponent()), free < Self.bytesToContinue {
            context.notice("The recording stopped because the disk is almost full.")
            finish()
        }
    }

    private func stopIfTargetLeft() {
        if let target, !surroundings.targetExists(target) { finish() }
    }

    func togglePause() {
        guard let session, case .recording(let isPaused) = phase else { return }
        let now = RecordingClock.now
        // Before the first picture there's nothing to pause, and showing it
        // as paused would record on behind the user's back.
        guard isPaused ? session.clock.resume(at: now) : session.clock.pause(at: now) else { return }
        elapsed = session.clock.elapsed(at: now)
        phase = .recording(isPaused: !isPaused)
    }

    // MARK: Ending

    private func endedByItself() {
        if case .starting = phase { context.notice(CaptureFailure.failed.message) }
        finish()
    }

    /// Stops the countdown or the recording. The file is always closed.
    func finish(tell: Bool = true) {
        switch phase {
        case .idle, .finishing: return
        case .countdown:
            work?.cancel()
            tidy()
            phase = .idle
        case .starting:
            // Too early for anything worth keeping.
            work?.cancel()
            let session = session
            tidy()
            phase = .idle
            Task {
                _ = await session?.finish()
                if let url = session?.url { try? FileManager.default.removeItem(at: url) }
            }
        case .recording:
            guard let session else { return }
            let options = options
            tidy(keepingSession: true)
            phase = .finishing("Saving")
            work = Task { [weak self] in
                let ok = await session.finish()
                // As it was started: the options may have changed since.
                if ok, session.request.systemAudio, session.request.microphone {
                    await MediaVideos.joinSound(in: session.url, container: session.format.container)
                }
                self?.session = nil
                await self?.deliver(session.url, isWhole: ok, options: options, tell: tell)
            }
        }
    }

    /// Waits for what's under way, for tests.
    func settle() async { await work?.value }

    private func tidy(keepingSession: Bool = false) {
        timer?.invalidate()
        timer = nil
        for (center, observer) in observers { center.removeObserver(observer) }
        observers = []
        letSleep?()
        letSleep = nil
        for panel in [controls, frame] {
            panel?.orderOut(nil)
            panel?.contentView = nil
        }
        controls = nil
        frame = nil
        target = nil
        if !keepingSession { session = nil }
    }

    private func deliver(_ file: URL, isWhole: Bool, options: RecordingOptions, tell: Bool) async {
        guard isWhole else {
            let ending = await Self.earlyEnding(file)
            if FileManager.default.fileExists(atPath: file.path) { lastFile = file }
            phase = .idle
            if tell, stored != nil { context.notice(ending) }
            return
        }
        lastFile = file
        // It may be turned off while the file is saved or the GIF is made.
        if options.makesGIF, tell, stored != nil { await makeGIF(of: file) }
        phase = .idle
        guard tell, stored != nil else { return }
        if options.showsResult { await showResult(file) } else { context.notice("Recording saved.") }
    }

    /// What to say about a file that couldn't be finished.
    static func earlyEnding(_ file: URL) async -> String {
        let folder = file.deletingLastPathComponent()
        if (try? await AVURLAsset(url: file).load(.isPlayable)) == true {
            return "The recording stopped early. What was saved is in “\(folder.lastPathComponent)”."
        }
        // An empty recording is removed; its folder only goes with its disk.
        let isEmpty = !FileManager.default.fileExists(atPath: file.path) && FileManager.default.fileExists(atPath: folder.path)
        return isEmpty ? "Nothing was recorded." : "The recording stopped because it couldn't be saved to “\(folder.lastPathComponent)”."
    }

    @discardableResult
    func makeGIF(of file: URL) async -> URL? {
        let options = options
        let wasIdle = phase == .idle
        phase = .finishing("GIF")
        gifCancelled = CaptureFlag()
        defer { if wasIdle { phase = .idle } }
        do {
            return try await MediaVideos.gif(
                file, to: nil, options: options.gif, trim: nil, progress: MediaProgress(isCancelled: { [gifCancelled] in gifCancelled.isRaised })
            )
        } catch MediaFailure.cancelled {
            return nil
        } catch {
            context.notice((error as? MediaFailure)?.message ?? "The GIF couldn't be made.")
            return nil
        }
    }

    /// From a finished recording's card. Never over one started since, which
    /// would lose its Stop button.
    func makeGIFFromCard(of file: URL) async {
        guard !isBusy, let gif = await makeGIF(of: file) else { return }
        outlet.reveal([gif])
    }

    // MARK: Windows

    private func showPanels(_ target: CaptureTarget) {
        guard showsWindows else { return }
        let screen = NSScreen.screens.first { screen in
            switch target {
            case .area(let area): screen.captureDisplayID == area.display
            case .display(let id): screen.captureDisplayID == id
            case .window(_, let frame): CGDisplayBounds(screen.captureDisplayID).contains(CGPoint(x: frame.midX, y: frame.midY))
            }
        } ?? NSScreen.main
        guard let screen else { return }
        if case .area(let area) = target {
            let around = CGRect(
                x: screen.frame.minX + area.rect.minX, y: screen.frame.maxY - area.rect.maxY, width: area.rect.width, height: area.rect.height
            ).insetBy(dx: -4, dy: -4)
            let panel = CaptureFloatingPanel(size: around.size)
            panel.ignoresMouseEvents = true
            panel.contentView = NSHostingView(rootView: RecordingFrame())
            panel.setFrame(around, display: true)
            panel.orderFrontRegardless()
            frame = panel
        }
        guard options.showsControls else { return }
        let host = NSHostingView(rootView: RecordingControls(module: self).environment(\.colorScheme, .dark))
        let panel = CaptureFloatingPanel(size: RecordingControls.panelSize)
        panel.isMovableByWindowBackground = true
        panel.contentView = host
        let visible = screen.visibleFrame
        panel.setFrameOrigin(CGPoint(x: visible.midX - RecordingControls.panelSize.width / 2, y: visible.minY + 12))
        panel.appear()
        controls = panel
    }

    private func showResult(_ file: URL) async {
        guard showsWindows else { return }
        let length = RecordingClock.label(elapsed)
        let poster = await MediaVideos.poster(file, maxPixels: 480)
        // Turned off, or already on to the next recording.
        guard stored != nil, !isBusy, lastFile == file else { return }
        result?.close()
        let controller = CaptureThumbnailController(size: ScreenshotThumbnailView.panelSize, corner: .right, seconds: 12)
        controller.show { controller in
            RecordingResultView(
                poster: poster, file: file, length: length, size: MediaFiles.size(file),
                actions: RecordingResultActions(
                    open: { [weak self] in self?.outlet.open(file) },
                    reveal: { [weak self] in self?.outlet.reveal([file]) },
                    copy: { [weak self] in self?.outlet.copyFile(file) },
                    trim: { [weak self, weak controller] in
                        controller?.close()
                        self?.trim(file)
                    },
                    gif: { [weak self, weak controller] in
                        controller?.close()
                        Task { [weak self] in await self?.makeGIFFromCard(of: file) }
                    },
                    close: { [weak controller] in controller?.close() }
                ),
                onHover: controller.hover
            )
        }
        controller.onClose = { [weak self, weak controller] in
            if self?.result === controller { self?.result = nil }
        }
        result = controller
    }

    /// The media window, opened on this recording. Works whether or not
    /// Media Tools is on.
    private func trim(_ file: URL) { prepareTrimmer(file).show() }

    func prepareTrimmer(_ file: URL) -> MediaToolsWindow {
        let window = trimmer ?? MediaToolsWindow(model: MediaToolsModel(saved: CaptureDefaults(defaults: context.defaults, feature: .mediaTools), outlet: outlet))
        window.onClose = { [weak self] in
            // Nothing would show its work, or stop it.
            self?.trimmer?.model.cancel()
            self?.trimmer = nil
        }
        trimmer = window
        window.model.add([file])
        window.model.operation = .video
        return window
    }
}

// MARK: - Views

/// Thin red corners around the recorded area. Never in the recording.
struct RecordingFrame: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 5, style: .continuous)
            .strokeBorder(Color(red: 0.95, green: 0.27, blue: 0.27).opacity(0.9), lineWidth: 2)
            .accessibilityHidden(true)
    }
}

/// The bar at the bottom of the screen while recording.
struct RecordingControls: View {
    static let panelSize = CGSize(width: 230, height: 68)
    static let red = Color(red: 0.95, green: 0.27, blue: 0.27)

    let module: RecordingModule

    var body: some View {
        HStack(spacing: 10) {
            switch module.phase {
            case .countdown(let end):
                Image(systemName: "record.circle").foregroundStyle(Self.red)
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text("Starts in \(max(1, Int(end.timeIntervalSince(context.date).rounded(.up))))")
                        .monospacedDigit()
                }
                button("Cancel", "xmark") { module.finish() }
            case .recording(let isPaused):
                Circle().fill(isPaused ? V6Palette.paper.opacity(0.4) : Self.red).frame(width: 9, height: 9)
                Text(RecordingClock.label(module.elapsed))
                    .monospacedDigit()
                    .frame(minWidth: 44, alignment: .leading)
                button(isPaused ? "Resume" : "Pause", isPaused ? "play.fill" : "pause.fill") { module.togglePause() }
                button("Stop recording", "stop.fill", tint: Self.red) { module.finish() }
            default:
                ProgressView().controlSize(.small)
                Text("Starting…")
            }
        }
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(V6Palette.paper)
        .padding(.leading, 15)
        .padding(.trailing, 7)
        .frame(height: 40)
        .background(Capsule().fill(Color(white: 0.09)))
        .overlay(Capsule().strokeBorder(V6Palette.paper.opacity(0.14), lineWidth: 0.75))
        .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
        .frame(width: Self.panelSize.width, height: Self.panelSize.height)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Recording controls")
    }

    private func button(_ title: String, _ symbol: String, tint: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(tint == nil ? V6Palette.paper : .white)
                .frame(width: 28, height: 28)
                .background(Circle().fill(tint ?? V6Palette.paper.opacity(0.13)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
    }
}

@MainActor
struct RecordingResultActions {
    var open: () -> Void = {}
    var reveal: () -> Void = {}
    var copy: () -> Void = {}
    var trim: () -> Void = {}
    var gif: () -> Void = {}
    var close: () -> Void = {}
}

struct RecordingResultView: View {
    let poster: CGImage?
    let file: URL
    let length: String
    let size: Int64
    let actions: RecordingResultActions
    var onHover: (Bool) -> Void = { _ in }
    var showsButtons = false
    @State private var isHovered = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    private var isActive: Bool { isHovered || showsButtons || voiceOver }

    var body: some View {
        CaptureThumbnailCard(image: poster, isActive: isActive) {
            VStack(spacing: 7) {
                CapturePillButton("Play", symbol: "play.fill", action: actions.open)
                CapturePillButton("Trim or export", symbol: "scissors", action: actions.trim)
                CapturePillButton("Make a GIF", symbol: "photo.stack", action: actions.gif)
            }
        } corners: {
            CaptureCornerButton("Close", symbol: "xmark", action: actions.close)
            CaptureCornerButton("Copy file", symbol: "doc.on.doc", action: actions.copy)
            CaptureCornerButton("Show in Finder", symbol: "folder", action: actions.reveal)
        }
        .overlay(alignment: .bottomTrailing) {
            Text("\(length) · \(size.formatted(.byteCount(style: .file)))")
                .font(.system(size: 10, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(V6Palette.paper.opacity(0.95))
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Capsule().fill(Color.black.opacity(0.68)))
                .padding(30)
        }
        .onDrag { NSItemProvider(object: file as NSURL) }
        .onHover { inside in
            isHovered = inside
            onHover(inside)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Recording, \(length)")
    }
}

struct RecordingSettings: View {
    @Bindable var module: RecordingModule

    private static var showsClicksOption: Bool {
        if #available(macOS 15, *) { true } else { false }
    }

    var body: some View {
        CaptureShortcutRows(feature: .screenRecording, actions: RecordingModule.actions, defaults: module.context.defaults, onChange: module.registerShortcuts)
        SettingsRowDivider()
        CaptureFolderRow(folder: module.options.folder, fallback: "Movies › Screen Recordings") { module.options.folder = $0 }
        SettingsRowDivider()
        SettingsToggleRow("Record the Mac's sound", isOn: $module.options.systemAudio)
        SettingsRowDivider()
        SettingsToggleRow("Record the microphone", subtitle: "Asks for \(PermissionKind.microphone.title) when you turn it on.", isOn: Binding(
            get: { module.options.microphone },
            set: { on in
                module.options.microphone = on
                // The one place that asks ahead of time: this click.
                module.context.permissions.refresh()
                if on, !module.context.permissions.isUsable(.microphone) { module.context.permissions.request(.microphone) }
            }
        ))
        SettingsRowDivider()
        SettingsPickerRow("Countdown", selection: $module.options.countdown, segments: RecordingOptions.countdowns.map {
            SettingsSegment($0, $0 == 0 ? "Off" : "\($0) seconds")
        })
        SettingsRowDivider()
        SettingsPickerRow("Frame rate", selection: $module.options.format.frameRate, segments: RecordingFormat.frameRates.map {
            SettingsSegment($0, "\($0) fps")
        })
        SettingsRowDivider()
        SettingsPickerRow("Quality", selection: $module.options.format.quality, style: .segmented, segments: [
            SettingsSegment(.small, "Small file"), SettingsSegment(.balanced, "Balanced"), SettingsSegment(.high, "High"),
        ])
        SettingsRowDivider()
        SettingsPickerRow("File type", selection: $module.options.format.container, style: .segmented, segments: RecordingFormat.Container.allCases.map {
            SettingsSegment($0, $0.rawValue.uppercased())
        })
        SettingsRowDivider()
        SettingsPickerRow("Encoding", subtitle: "HEVC files are smaller. H.264 plays everywhere.", selection: $module.options.format.codec, style: .segmented, segments: RecordingFormat.Codec.allCases.map {
            SettingsSegment($0, $0.title)
        })
        SettingsRowDivider()
        SettingsToggleRow("Include the pointer", isOn: $module.options.showsCursor)
        if Self.showsClicksOption {
            SettingsRowDivider()
            SettingsToggleRow("Ring around clicks", isOn: $module.options.showsClicks)
        }
        SettingsRowDivider()
        SettingsToggleRow("Leave NotchTune out", subtitle: "Hides the notch and NotchTune's windows from the video.", isOn: $module.options.hidesNotchTune)
        SettingsRowDivider()
        SettingsToggleRow("Controls on screen", subtitle: "A small bar with the time, pause and stop. It's never recorded.", isOn: $module.options.showsControls)
        SettingsRowDivider()
        SettingsToggleRow("Show the recording when it's done", isOn: $module.options.showsResult)
        SettingsRowDivider()
        SettingsToggleRow("Also make a GIF", isOn: $module.options.makesGIF)
        SettingsRowDivider()
        SettingsPickerRow("GIF width", selection: $module.options.gif.width, segments: MediaGIFOptions.widths.map { SettingsSegment($0, "\($0) px") })
        SettingsRowDivider()
        SettingsPickerRow("GIF frame rate", selection: $module.options.gif.frameRate, segments: MediaGIFOptions.frameRates.map { SettingsSegment($0, "\($0) fps") })
    }
}
