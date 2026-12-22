import AppKit
import Observation
import SwiftUI

/// A wheel on screen: its motion, the card in the middle and a tick for each
/// one that passes. It can go round and round, so there's always a card on
/// either side. Draws frames only while it's rolling.
@MainActor
@Observable
final class WheelModel {
    /// Where it's drawn, in places: going round, every card has many.
    private(set) var position: Double
    /// The card in the middle. Changes once per card, so only what follows
    /// the card redraws with it.
    private(set) var centered: Int
    private(set) var count: Int
    /// Points of travel per card.
    @ObservationIgnored let spacing: CGFloat
    @ObservationIgnored let loops: Bool
    /// Jumps instead of rolling (Reduce Motion).
    @ObservationIgnored var skipsMotion = false
    /// A new card reached the middle.
    @ObservationIgnored var onChange: ((Int) -> Void)?
    /// Starts the display link; set by the view that has one.
    @ObservationIgnored var needsFrames: (() -> Void)?
    @ObservationIgnored private var motion: WheelMotion
    @ObservationIgnored private var place: Int
    @ObservationIgnored private var lastTick: TimeInterval = 0

    /// Ticks closer together than this run into one buzz.
    private static let tickInterval: TimeInterval = 0.03
    /// Times round before it would run into an end: nobody gets there.
    private static let laps = 1000

    init(count: Int, centered: Int = 0, spacing: CGFloat, loops: Bool = false) {
        self.count = count
        self.spacing = spacing
        self.loops = loops
        motion = Self.motion(count: count, centered: centered, loops: loops)
        position = motion.position
        place = motion.centered
        self.centered = count > 0 ? place % count : 0
    }

    private static func motion(count: Int, centered: Int, loops: Bool) -> WheelMotion {
        loops
            ? WheelMotion(count: count * laps, position: count * (laps / 2) + centered)
            : WheelMotion(count: count, position: centered)
    }

    var isMoving: Bool { motion.isMoving }

    /// The card at a place, or nil past an end.
    func card(at place: Int) -> Int? {
        guard count > 0, place >= 0, place < motion.count else { return nil }
        return place % count
    }

    func hold() { motion.hold() }

    func drag(by points: Double) {
        motion.drag(by: points / spacing)
        publish()
    }

    func release(at pointsPerSecond: Double) {
        motion.release(at: pointsPerSecond / spacing)
        move()
    }

    /// Rolls to a card, the short way round.
    func spin(to card: Int) {
        guard count > 0 else { return }
        var way = card - centered
        if loops {
            if way > count / 2 { way -= count } else if way < -(count / 2) { way += count }
        }
        spin(toPlace: place + way)
    }

    func spin(toPlace place: Int) {
        motion.spin(to: place)
        move()
    }

    /// One card on from where it's going, so quick presses add up.
    func step(by cards: Int) {
        spin(toPlace: (motion.target ?? place) + cards)
    }

    /// New cards around the one in the middle, which is `centered` now.
    func reload(count: Int, centered: Int) {
        self.count = count
        motion = Self.motion(count: count, centered: centered, loops: loops)
        publish(ticks: false)
    }

    /// One frame. False once it's at rest.
    func advance(by seconds: TimeInterval) -> Bool {
        motion.advance(by: seconds)
        publish()
        return motion.isMoving
    }

    private func move() {
        if skipsMotion {
            motion.jump(to: motion.target ?? place)
            publish()
        } else if motion.isMoving {
            needsFrames?()
        }
    }

    private func publish(ticks: Bool = true) {
        if position != motion.position { position = motion.position }
        place = motion.centered
        let card = count > 0 ? place % count : 0
        guard centered != card else { return }
        centered = card
        guard ticks else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastTick >= Self.tickInterval {
            lastTick = now
            NotchHaptics.play(.buttons)
        }
        onChange?(card)
    }
}

/// What `WheelInputView` reads from a scroll event.
struct WheelScroll {
    var x: Double = 0
    var y: Double = 0
    /// From a trackpad or Magic Mouse; a notched wheel isn't.
    var isPrecise = true
    var phase: NSEvent.Phase = []
    var momentum: NSEvent.Phase = []
    var time: TimeInterval
}

/// Rolls `wheel` by dragging the view with the mouse.
struct WheelDrag: ViewModifier {
    let wheel: WheelModel
    @State private var swipe: WheelSwipe?
    @State private var dragged: CGFloat = 0
    /// Resets by itself if the drag is cancelled without an end.
    @GestureState private var isDragging = false

    func body(content: Content) -> some View {
        content
            .gesture(
                DragGesture(minimumDistance: 3)
                    .updating($isDragging) { _, state, _ in state = true }
                    .onChanged { value in
                        var current = swipe ?? WheelSwipe()
                        let points = current.move(x: value.translation.width - dragged, y: 0, at: Self.now)
                        swipe = current
                        dragged = value.translation.width
                        wheel.drag(by: points)
                    }
                    .onEnded { _ in letGo() }
            )
            .onChange(of: isDragging) { _, isDragging in
                if !isDragging { DispatchQueue.main.async { letGo() } }
            }
    }

    /// The gesture's own velocity outlives a rest before letting go.
    private func letGo() {
        guard let swipe else { return }
        self.swipe = nil
        dragged = 0
        wheel.release(at: swipe.speed(at: Self.now))
    }

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
}

/// Rolls `wheel` with two fingers, a mouse wheel or a trackpad flick
/// anywhere over the view it's behind, and drives its frames.
struct WheelInput: NSViewRepresentable {
    let wheel: WheelModel

    func makeNSView(context: Context) -> WheelInputView { WheelInputView(wheel: wheel) }

    func updateNSView(_ view: WheelInputView, context: Context) {
        view.wheel = wheel
    }

    static func dismantleNSView(_ view: WheelInputView, coordinator: ()) {
        view.stop()
    }
}

final class WheelInputView: NSView {
    var wheel: WheelModel {
        didSet {
            guard wheel !== oldValue else { return }
            oldValue.needsFrames = nil
            connect()
            if wheel.isMoving { startFrames() }
        }
    }

    private var monitor: Any?
    private var link: CADisplayLink?
    private var lastFrame: TimeInterval?
    /// The swipe under way, if it started over this view.
    private var swipe: WheelSwipe?
    /// Ends a swipe that comes without phases (some mice, other apps'
    /// smooth scrolling).
    private var phaselessEnd: DispatchWorkItem?

    init(wheel: WheelModel) {
        self.wheel = wheel
        super.init(frame: .zero)
        connect()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Clicks go to what's in front.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            stop()
        } else if monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                nonisolated(unsafe) let event = event
                let isOurs = MainActor.assumeIsolated { self?.handle(event) ?? false }
                return isOurs ? nil : event
            }
            if wheel.isMoving { startFrames() }
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        phaselessEnd?.cancel()
        link?.invalidate()
        link = nil
        swipe = nil
    }

    private func connect() {
        wheel.needsFrames = { [weak self] in self?.startFrames() }
    }

    // MARK: Frames

    private func startFrames() {
        guard link == nil, window != nil else { return }
        lastFrame = nil
        // A window that's on no display gets no frames (and has nobody to
        // see them): straight there.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.link != nil, lastFrame == nil else { return }
            while wheel.advance(by: 1.0 / 60) {}
            self.link?.invalidate()
            self.link = nil
        }
        let link = displayLink(target: self, selector: #selector(frame(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func frame(_ link: CADisplayLink) {
        let elapsed = lastFrame.map { link.targetTimestamp - $0 } ?? link.duration
        lastFrame = link.targetTimestamp
        if !wheel.advance(by: elapsed) {
            link.invalidate()
            self.link = nil
        }
    }

    // MARK: Scrolling

    private func handle(_ event: NSEvent) -> Bool {
        roll(
            WheelScroll(
                x: event.scrollingDeltaX, y: event.scrollingDeltaY, isPrecise: event.hasPreciseScrollingDeltas,
                phase: event.phase, momentum: event.momentumPhase, time: event.timestamp
            ),
            isOver: event.window === window && bounds.contains(convert(event.locationInWindow, from: nil))
        )
    }

    /// True when the scroll was this wheel's: one that started over it.
    func roll(_ scroll: WheelScroll, isOver: Bool) -> Bool {
        guard scroll.isPrecise else {
            guard isOver else { return false }
            // A notched mouse wheel: a card a notch.
            let delta = scroll.y != 0 ? scroll.y : scroll.x
            if delta != 0 { wheel.step(by: delta < 0 ? 1 : -1) }
            return true
        }
        // It glides by itself, to a card; macOS' own momentum would fight it.
        if scroll.momentum != [] { return isOver }

        if scroll.phase == [] {
            guard isOver || swipe != nil else { return false }
            follow(scroll)
            phaselessEnd?.cancel()
            let end = DispatchWorkItem { [weak self] in self?.finish(at: scroll.time) }
            phaselessEnd = end
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: end)
            return true
        }
        if scroll.phase.contains(.mayBegin) || scroll.phase.contains(.began) {
            guard isOver else { return false }
            wheel.hold()
            swipe = WheelSwipe()
        }
        guard swipe != nil else { return false }
        if scroll.phase.contains(.ended) || scroll.phase.contains(.cancelled) {
            finish(at: scroll.time)
        } else {
            follow(scroll)
        }
        return true
    }

    private func follow(_ scroll: WheelScroll) {
        var current = swipe ?? WheelSwipe()
        let points = current.move(x: scroll.x, y: scroll.y, at: scroll.time)
        swipe = current
        if points != 0 { wheel.drag(by: points) }
    }

    private func finish(at time: TimeInterval) {
        guard let ended = swipe else { return }
        swipe = nil
        wheel.release(at: ended.speed(at: time))
    }
}
