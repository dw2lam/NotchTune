import ApplicationServices
import Foundation

/// One CGEvent tap on a thread of its own, so a busy main thread never
/// delays the user's keys or pointer. macOS turns off a tap that is slow to
/// answer; this turns it back on. Needs Accessibility: `start` returns false
/// without it, and never prompts.
///
/// `handler` runs on the tap's thread: be quick, touch no UI, and read
/// options from a snapshot behind a lock. Return the event (changed or not),
/// or nil to swallow it.
///
/// `onLost` runs on the tap's thread too, when macOS turned the tap off for
/// good. It isn't running any more; `start` can try again later.
///
/// A running tap keeps itself alive: whoever starts one has to `stop` it.
final class ToolEventTap: @unchecked Sendable {
    typealias Handler = @Sendable (CGEventType, CGEvent) -> CGEvent?

    /// Marks events NotchTune posts itself (`eventSourceUserData`), which
    /// every tap passes through untouched.
    static let ownEventMark: Int64 = 0x4E54_544C

    /// Turned off this often within a minute, the tap gives up: input that
    /// works without the feature beats input that stutters with it.
    static let interruptionLimit = 6

    /// The calls to macOS, replaceable in tests so nothing real is tapped.
    struct System: Sendable {
        var isAllowed: @Sendable () -> Bool
        var makePort: @Sendable (
            CGEventTapLocation, CGEventTapOptions, CGEventMask, CGEventTapCallBack, UnsafeMutableRawPointer
        ) -> CFMachPort?
        var enable: @Sendable (CFMachPort, Bool) -> Void
        var isEnabled: @Sendable (CFMachPort) -> Bool = { _ in true }
        var count: TapPulse.Count = { _ in 0 }

        static let live = System(
            isAllowed: { AXIsProcessTrusted() && isSessionOnScreen() },
            makePort: { location, options, mask, callback, context in
                CGEvent.tapCreate(
                    tap: location, place: .headInsertEventTap, options: options, eventsOfInterest: mask,
                    callback: callback, userInfo: context
                )
            },
            enable: { CGEvent.tapEnable(tap: $0, enable: $1) },
            isEnabled: { CGEvent.tapIsEnabled(tap: $0) },
            count: TapPulse.live
        )

        /// False while another user has the screen. No answer counts as yes.
        static func isSessionOnScreen() -> Bool {
            let session = CGSessionCopyCurrentDictionary() as? [String: Any]
            return (session?[kCGSessionOnConsoleKey as String] as? NSNumber)?.boolValue ?? true
        }
    }

    private let mask: CGEventMask
    private let location: CGEventTapLocation
    private let options: CGEventTapOptions
    private let system: System
    private let handler: Handler
    private let onLost: @Sendable () -> Void
    private let lock = NSLock()
    private var port: CFMachPort?
    private var runLoop: CFRunLoop?
    private var interruptions: [TimeInterval] = []
    private var pulse: TapPulse?

    init(
        events: [CGEventType],
        location: CGEventTapLocation = .cgSessionEventTap,
        options: CGEventTapOptions = .defaultTap,
        system: System = .live,
        onLost: @escaping @Sendable () -> Void = {},
        handler: @escaping Handler
    ) {
        mask = events.reduce(0) { $0 | (1 << CGEventMask($1.rawValue)) }
        self.location = location
        self.options = options
        self.system = system
        self.onLost = onLost
        self.handler = handler
    }

    var isRunning: Bool { lock.withLock { port != nil } }

    /// Whether events really reach it. Around a change of its permission
    /// macOS can switch a tap off without a word, and one made too early can
    /// stay silent. Asks macOS, so only now and then.
    var isWorking: Bool {
        let (port, pulse) = lock.withLock { (self.port, self.pulse) }
        guard let port, system.isEnabled(port) else { return false }
        return pulse?.isSilent(system.count) != true
    }

    @discardableResult
    func start() -> Bool {
        guard !isRunning else { return true }
        guard system.isAllowed() else { return false }
        guard let port = system.makePort(
            location, options, mask,
            { _, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                let tap = Unmanaged<ToolEventTap>.fromOpaque(context).takeUnretainedValue()
                return tap.handle(type, event)
            },
            Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        // Without the permission macOS hands some out switched off.
        guard turnsOn(port) else {
            CFMachPortInvalidate(port)
            return false
        }
        let pulse = TapPulse(mask, system.count)
        lock.withLock {
            self.port = port
            self.pulse = pulse
            interruptions = []
        }

        let ready = DispatchSemaphore(value: 0)
        let box = PortBox(port: port)
        // The thread keeps `self` alive until its run loop has ended and the
        // port is closed, so the callback's unretained pointer is always good.
        let thread = Thread { [self] in
            CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, box.port, 0), .commonModes)
            lock.withLock { runLoop = CFRunLoopGetCurrent() }
            ready.signal()
            while lock.withLock({ self.port === box.port }) {
                if CFRunLoopRunInMode(.defaultMode, .greatestFiniteMagnitude, false) == .finished { break }
            }
            CFMachPortInvalidate(box.port)
        }
        thread.name = "NotchTune event tap"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        return true
    }

    private func turnsOn(_ port: CFMachPort) -> Bool {
        if system.isEnabled(port) { return true }
        system.enable(port, true)
        return system.isEnabled(port)
    }

    /// Off at once; the port is closed on its own thread, after a callback
    /// that may be running there has returned.
    func stop() { _ = close(nil) }

    /// False if `expected` isn't the port in use any more.
    private func close(_ expected: CFMachPort?) -> Bool {
        let open: (port: CFMachPort, loop: CFRunLoop?)? = lock.withLock {
            guard let port, expected == nil || expected === port else { return nil }
            defer { self.port = nil; runLoop = nil }
            return (port, runLoop)
        }
        guard let open else { return false }
        system.enable(open.port, false)
        if let loop = open.loop {
            // A block waits for a loop that hasn't begun yet; a stop is lost on it.
            CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) { CFRunLoopStop(CFRunLoopGetCurrent()) }
            CFRunLoopWakeUp(loop)
        }
        return true
    }

    private struct PortBox: @unchecked Sendable { let port: CFMachPort }

    /// On the tap's thread.
    func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            interrupted()
            return Unmanaged.passUnretained(event)
        }
        lock.withLock { pulse?.hasHeard = true }
        guard event.getIntegerValueField(.eventSourceUserData) != Self.ownEventMark else {
            return Unmanaged.passUnretained(event)
        }
        return autoreleasepool {
            guard let result = handler(type, event) else { return nil }
            return result === event ? Unmanaged.passUnretained(event) : Unmanaged.passRetained(result)
        }
    }

    private func interrupted() {
        let now = ProcessInfo.processInfo.systemUptime
        // Turning a tap off on purpose is reported like any other.
        let current: (port: CFMachPort, isPersistent: Bool)? = lock.withLock {
            guard let port else { return nil }
            interruptions.removeAll { now - $0 > 60 }
            interruptions.append(now)
            return (port, interruptions.count > Self.interruptionLimit)
        }
        guard let current else { return }
        // A tap that turns itself back on after its permission was withdrawn,
        // or while another user has the screen, makes the whole Mac wait for
        // it on every event. And macOS can refuse while it still says yes.
        if !current.isPersistent, system.isAllowed() {
            system.enable(current.port, true)
            if system.isEnabled(current.port) { return }
        }
        if close(current.port) { onLost() }
    }
}
