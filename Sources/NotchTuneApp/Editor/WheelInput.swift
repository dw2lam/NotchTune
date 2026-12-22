import AppKit
import SwiftUI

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
