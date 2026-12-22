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
final class ToolEventTap: @unchecked Sendable {
    typealias Handler = @Sendable (CGEventType, CGEvent) -> CGEvent?

    /// Marks events NotchTune posts itself (`eventSourceUserData`), which
    /// every tap passes through untouched.
    static let ownEventMark: Int64 = 0x4E54_544C

    private let mask: CGEventMask
    private let location: CGEventTapLocation
    private let options: CGEventTapOptions
    private let handler: Handler
    private let lock = NSLock()
    private var port: CFMachPort?
    private var runLoop: CFRunLoop?

    init(
        events: [CGEventType],
        location: CGEventTapLocation = .cgSessionEventTap,
        options: CGEventTapOptions = .defaultTap,
        handler: @escaping Handler
    ) {
        mask = events.reduce(0) { $0 | (1 << CGEventMask($1.rawValue)) }
        self.location = location
        self.options = options
        self.handler = handler
    }

    deinit { stop() }

    var isRunning: Bool { lock.withLock { port != nil } }

    @discardableResult
    func start() -> Bool {
        guard !isRunning else { return true }
        guard AXIsProcessTrusted() else { return false }
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard let port = CGEvent.tapCreate(
            tap: location, place: .headInsertEventTap, options: options, eventsOfInterest: mask,
            callback: { _, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                let tap = Unmanaged<ToolEventTap>.fromOpaque(context).takeUnretainedValue()
                return tap.handle(type, event)
            },
            userInfo: context
        ) else { return false }
        lock.withLock { self.port = port }

        let ready = DispatchSemaphore(value: 0)
        let box = PortBox(port: port)
        let thread = Thread { [weak self] in
            let source = CFMachPortCreateRunLoopSource(nil, box.port, 0)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            let loop = CFRunLoopGetCurrent()
            self?.lock.withLock { self?.runLoop = loop }
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = "NotchTune event tap"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        return true
    }

    func stop() {
        let (port, loop) = lock.withLock {
            defer { self.port = nil; self.runLoop = nil }
            return (self.port, self.runLoop)
        }
        if let port {
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
        }
        if let loop { CFRunLoopStop(loop) }
    }

    private struct PortBox: @unchecked Sendable { let port: CFMachPort }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let port = lock.withLock({ port }) { CGEvent.tapEnable(tap: port, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        guard event.getIntegerValueField(.eventSourceUserData) != Self.ownEventMark else {
            return Unmanaged.passUnretained(event)
        }
        guard let result = handler(type, event) else { return nil }
        return result === event ? Unmanaged.passUnretained(event) : Unmanaged.passRetained(result)
    }
}
