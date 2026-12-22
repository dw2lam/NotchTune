// Ported from Vorssaint (Sources/Vorssaint/Services/SmoothScrollService.swift,
// ScrollInverter.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit

/// Calls back once per screen refresh while a glide runs.
protocol GlideClock: AnyObject, Sendable {
    /// On the tap's thread. `point` picks the display. False if there is
    /// nothing to call back.
    func start(at point: CGPoint, onFrame: @escaping @Sendable (_ timestamp: TimeInterval, _ duration: TimeInterval) -> Void) -> Bool
    func stop()
    /// Makes ready on the tap's run loop, for the displays there are now.
    @MainActor func attach(to loop: CFRunLoop)
    func detach()
}

/// The one tap handler for every scroll feature. Wheel events and glide
/// frames both run on the tap's thread; the lock is for options changing.
final class ScrollEngine: @unchecked Sendable {
    /// The annotated stage: each event already names the app it goes to,
    /// which is how a glide keeps scrolling the window it started in.
    static let tapLocation = CGEventTapLocation.cgAnnotatedSessionEventTap

    private let system: InputSystem
    private let clock: any GlideClock
    private let ownPID: pid_t
    private let onShortcut: @Sendable (ToolShortcut) -> Void
    private let onCapture: @Sendable (Int64) -> Void

    private let lock = NSLock()
    private var config = ScrollConfig()
    private var pipeline = ScrollPipeline()
    private var glide: Running?
    /// Glides in a row the display never moved. At two, notches go through
    /// as they come until the displays change.
    private var stalls = 0
    /// Whether a process that posts scrolling is a remote-control app.
    private var remoteSources: [pid_t: Bool] = [:]

    private struct Running {
        var engine = SmoothScroll.Engine()
        var options: SmoothScroll.Options
        var target: SmoothScroll.Target
        var shape: Shape
        /// The latest notch: its frames keep its window and position.
        var template: CGEvent
        var flags: CGEventFlags
        var lastFrame: TimeInterval?
        /// When the clock last showed signs of life.
        var aliveAt: UInt64

        /// A glide only carries on with notches of its own kind.
        struct Shape: Equatable {
            var isContinuous, isSideways, isShifted: Bool
        }
    }

    init(
        system: InputSystem, clock: any GlideClock,
        ownPID: pid_t = ProcessInfo.processInfo.processIdentifier,
        onShortcut: @escaping @Sendable (ToolShortcut) -> Void,
        onCapture: @escaping @Sendable (Int64) -> Void
    ) {
        self.system = system
        self.clock = clock
        self.ownPID = ownPID
        self.onShortcut = onShortcut
        self.onCapture = onCapture
    }

    var isGliding: Bool { lock.withLock { glide != nil } }

    func update(_ config: ScrollConfig) {
        let endsGlide = lock.withLock {
            defer { self.config = config }
            return config.smooth != self.config.smooth || config.leaveAlone != self.config.leaveAlone
        }
        if endsGlide { stopGlide() }
    }

    /// The clock was made afresh.
    func clockChanged() { lock.withLock { stalls = 0 } }

    /// Ends a glide where it is.
    func stopGlide() {
        let wasGliding = lock.withLock {
            defer { glide = nil }
            return glide != nil
        }
        if wasGliding { clock.stop() }
    }

    func handle(_ event: CGEvent) -> CGEvent? {
        let source = pid_t(truncatingIfNeeded: event.getIntegerValueField(.eventSourceUnixProcessID))
        guard source != ownPID else { return event }
        let target = pid_t(truncatingIfNeeded: event.getIntegerValueField(.eventTargetUnixProcessID))
        let tick = WheelTick(event, time: system.eventTime(event))

        let (outcome, config, window) = lock.withLock {
            let config = self.config
            // Another computer's scrolling was already set up over there.
            let isLeftAlone = config.leaveAlone.contains(target) || (source != 0 && isRemote(source))
            let window = config.smooth != nil && stalls < 2 && target > 0 && target != ownPID && !isLeftAlone
                ? system.windowNumber(event) : 0
            return (pipeline.process(tick, config, isLeftAlone: isLeftAlone, canGlide: window > 0), config, window)
        }

        switch outcome {
        case .pass:
            // Some wheels follow every notch with an empty event.
            if tick.vertical.moves || tick.horizontal.moves { stopGlide() }
            return event
        case let .rewrite(tick, linesOnly):
            stopGlide()
            tick.write(to: event, linesOnly: linesOnly)
            return event
        case .swallow:
            return nil
        case let .sideWheel(side, isNew):
            guard isNew else { return nil }
            if config.isCapturing {
                onCapture(side)
            } else if let shortcut = config.sideWheel[side] {
                onShortcut(shortcut)
            }
            return nil
        case let .glide(step):
            guard let options = config.smooth, let template = event.copy() else { return event }
            let target = SmoothScroll.Target(point: event.location, pid: target, window: window)
            // Without a glide to carry it, the notch goes through as it came.
            return add(step, options, template, target) ? nil : event
        }
    }

    /// False if the display isn't calling back, so the notch must not be
    /// swallowed.
    private func add(
        _ step: ScrollPipeline.Glide, _ options: SmoothScroll.Options, _ template: CGEvent, _ target: SmoothScroll.Target
    ) -> Bool {
        let now = system.uptime()
        if lock.withLock({ glide.map { now > $0.aliveAt && now - $0.aliveAt > Self.stall } ?? false }) {
            lock.withLock { stalls += 1 }
            stopGlide()
            return false
        }
        let shape = Running.Shape(isContinuous: step.isContinuous, isSideways: step.isSideways,
                                  isShifted: step.flags.contains(.maskShift))
        let isNew = lock.withLock {
            var running = glide ?? Running(
                options: options, target: target, shape: shape, template: template, flags: step.flags, aliveAt: now)
            let isNew = glide == nil
            if running.shape != shape || target.isElsewhere(from: running.target) { running.engine.reset() }
            running.shape = shape
            running.options = options
            running.target = target
            running.template = template
            running.flags = step.flags
            running.engine.add(vertical: step.vertical, horizontal: step.horizontal)
            glide = running
            return isNew
        }
        guard isNew else { return true }
        let isTicking = clock.start(at: target.point) { [weak self] in self?.frame(at: $0, duration: $1) }
        if !isTicking { lock.withLock { glide = nil } }
        return isTicking
    }

    private static let stall: UInt64 = 300_000_000

    /// One screen refresh of the glide.
    func frame(at timestamp: TimeInterval, duration: TimeInterval) {
        let next: (frame: SmoothScroll.Frame, glide: Running)? = lock.withLock {
            guard var running = glide else { return nil }
            let elapsed = running.lastFrame.map { timestamp - $0 } ?? (duration > 0 ? duration : 1.0 / 60)
            running.lastFrame = timestamp
            running.aliveAt = system.uptime()
            stalls = 0
            let frame = running.engine.advance(elapsed, running.options)
            glide = frame.isLast ? nil : running
            return (frame, running)
        }
        guard let next else { return clock.stop() }
        if next.frame.vertical != 0 || next.frame.horizontal != 0 { post(next.frame, next.glide) }
        if next.frame.isLast { clock.stop() }
    }

    /// The notch's own event, with its travel replaced by this frame's.
    /// Sent to the app the glide started in, wherever the pointer is now.
    private func post(_ frame: SmoothScroll.Frame, _ glide: Running) {
        func pixels(_ value: Double) -> Int32 { Int32(min(max(value, -100_000), 100_000)) }
        guard let event = glide.template.copy(), let wheel = CGEvent(
            scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
            wheel1: pixels(frame.vertical), wheel2: pixels(frame.horizontal), wheel3: 0
        ) else { return }
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        WheelTick(wheel, time: 0).write(to: event, linesOnly: false)
        for field: CGEventField in [
            .scrollWheelEventDeltaAxis3, .scrollWheelEventPointDeltaAxis3, .scrollWheelEventScrollPhase,
            .scrollWheelEventMomentumPhase, .scrollWheelEventScrollCount,
        ] { event.setIntegerValueField(field, value: 0) }
        event.setIntegerValueField(.eventSourceUnixProcessID, value: Int64(ownPID))
        event.flags = glide.flags
        event.timestamp = system.uptime()
        system.post(event, .app(glide.target.pid))
    }

    // MARK: Remote control

    /// Under the lock. Looks each process up once.
    private func isRemote(_ pid: pid_t) -> Bool {
        if let known = remoteSources[pid] { return known }
        if remoteSources.count > 64 { remoteSources.removeAll() }
        let isRemote = Self.isRemoteControl(system.executablePath(pid) ?? "")
        remoteSources[pid] = isRemote
        return isRemote
    }

    /// Screen Sharing and its like post the other computer's scrolling here,
    /// trackpad included, looking just like a mouse wheel.
    static func isRemoteControl(_ path: String) -> Bool {
        let path = path.lowercased()
        return ["screensharing", "ardagent", "remotedesktop", "remote desktop", "vnc", "teamviewer", "anydesk",
                "rustdesk", "parsec", "splashtop", "jump desktop", "remoting_me2me"].contains(where: path.contains)
    }
}

/// `GlideClock` on the display's own refresh. One link per display, paused
/// (which costs nothing) except while a glide runs, on the tap's run loop so
/// a busy main thread never stutters the glide.
final class DisplayGlideClock: NSObject, GlideClock, @unchecked Sendable {
    private struct Display {
        let frame: CGRect
        let link: CADisplayLink
    }

    private struct Box<Value>: @unchecked Sendable { let value: Value }

    /// Only touched on `loop`'s thread, apart from `loop` itself.
    private var displays: [Display] = []
    private var running: Display?
    private var onFrame: (@Sendable (TimeInterval, TimeInterval) -> Void)?
    private let lock = NSLock()
    private var loop: CFRunLoop?
    /// Counts glides, so a late stop never ends the next one.
    private var generation = 0

    /// Makes the links again, for the displays there are now.
    @MainActor
    func attach(to loop: CFRunLoop) {
        detach()
        lock.withLock { self.loop = loop }
        let primary = NSScreen.screens.first?.frame.maxY ?? 0
        let made = Box(value: NSScreen.screens.map { screen in
            // Events use a top-left origin.
            Display(frame: CGRect(x: screen.frame.minX, y: primary - screen.frame.maxY,
                                  width: screen.frame.width, height: screen.frame.height),
                    link: screen.displayLink(target: self, selector: #selector(tick)))
        })
        perform(on: loop) { [self] in
            for display in made.value {
                display.link.isPaused = true
                display.link.add(to: .current, forMode: .common)
            }
            displays = made.value
        }
    }

    /// A link keeps its target alive until it's invalidated.
    func detach() {
        let loop = lock.withLock {
            defer { self.loop = nil }
            return self.loop
        }
        guard let loop else { return }
        perform(on: loop) { [self] in
            for display in displays { display.link.invalidate() }
            displays = []
            running = nil
            onFrame = nil
        }
    }

    private func perform(on loop: CFRunLoop, _ work: @escaping () -> Void) {
        CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue, work)
        CFRunLoopWakeUp(loop)
    }

    func start(at point: CGPoint, onFrame: @escaping @Sendable (TimeInterval, TimeInterval) -> Void) -> Bool {
        guard let display = displays.first(where: { $0.frame.contains(point) }) ?? displays.first else { return false }
        lock.withLock { generation += 1 }
        running?.link.isPaused = true
        self.onFrame = onFrame
        running = display
        display.link.isPaused = false
        return true
    }

    func stop() {
        // Options can change (on the main thread) in the middle of a glide.
        let (loop, stopped) = lock.withLock { (self.loop, generation) }
        guard let loop else { return }
        guard CFRunLoopGetCurrent() === loop else {
            return perform(on: loop) { [self] in
                if lock.withLock({ generation }) == stopped { pause() }
            }
        }
        pause()
    }

    private func pause() {
        running?.link.isPaused = true
        running = nil
        onFrame = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        onFrame?(link.timestamp, link.duration)
    }
}
