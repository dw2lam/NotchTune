// Ported from Vorssaint (Sources/Vorssaint/Services/EventTap.swift,
// PointerTapRunLoop.swift, EventTimestamp.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation

/// Runs on the tap's thread. Return the event (changed or not) to pass it
/// on, nil to swallow it. `postAhead` places an event in front of the one
/// being handled.
typealias InputTapHandler = @Sendable (
    _ type: CGEventType, _ event: CGEvent, _ postAhead: (CGEvent) -> Void
) -> CGEvent?

struct InputTapRequest: Sendable {
    var name: String
    var events: Set<CGEventType>
    var location: CGEventTapLocation
    var handler: InputTapHandler
    /// macOS turned the tap off for a moment, so events went past unseen:
    /// forget anything that assumes the handler saw every one of them.
    var onInterrupted: @Sendable () -> Void
    /// The tap is off and stays off (permission withdrawn, or it kept being
    /// turned off). The owner undoes whatever relies on it.
    var onLost: @Sendable () -> Void
}

protocol InputTap: AnyObject, Sendable {
    /// False if macOS won't have it. Only called with control of every app
    /// allowed (see `InputHub`), so it never prompts.
    func start() -> Bool
    /// The run loop its handler runs on, while it runs.
    var runLoop: CFRunLoop? { get }
    /// Whether events still reach it. Asks macOS, so only now and then.
    var isWorking: Bool { get }
    func stop()
}

extension InputTap {
    var isWorking: Bool { true }
}

/// `ToolEventTap` for the input features. The difference that matters: it
/// says when macOS interrupted it, which a feature holding half a click or a
/// held key has to know to never leave one stuck.
final class InputEventTap: InputTap, @unchecked Sendable {
    /// Turned off this often within a minute, the tap gives up: input that
    /// works without the feature beats input that stutters with it.
    static let interruptionLimit = 6

    private let request: InputTapRequest
    private let lock = NSLock()
    private var port: CFMachPort?
    private var loop: CFRunLoop?
    private var isStopped = false
    private var interruptions: [TimeInterval] = []
    private var pulse: TapPulse?

    init(_ request: InputTapRequest) {
        self.request = request
    }

    var runLoop: CFRunLoop? { lock.withLock { loop } }

    var isWorking: Bool {
        let (port, pulse) = lock.withLock { (self.port, self.pulse) }
        guard let port, CGEvent.tapIsEnabled(tap: port) else { return false }
        return pulse?.isSilent(TapPulse.live) != true
    }

    func start() -> Bool {
        guard lock.withLock({ port == nil && !isStopped }), Self.isAllowed() else { return false }
        let mask = request.events.reduce(CGEventMask(0)) { $0 | (1 << CGEventMask($1.rawValue)) }
        guard let port = CGEvent.tapCreate(
            tap: request.location, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
            callback: { proxy, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                let tap = Unmanaged<InputEventTap>.fromOpaque(context).takeUnretainedValue()
                return tap.handle(proxy, type, event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        if !CGEvent.tapIsEnabled(tap: port) { CGEvent.tapEnable(tap: port, enable: true) }
        guard CGEvent.tapIsEnabled(tap: port) else {
            CFMachPortInvalidate(port)
            return false
        }
        let pulse = TapPulse(mask, TapPulse.live)
        lock.withLock {
            self.port = port
            self.pulse = pulse
        }

        let ready = DispatchSemaphore(value: 0)
        let box = Box(port)
        // The thread keeps `self` alive until its run loop has ended, so the
        // callback's unretained pointer is always good.
        let thread = Thread { [self] in
            CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, box.value, 0), .commonModes)
            lock.withLock { loop = CFRunLoopGetCurrent() }
            ready.signal()
            while !lock.withLock({ isStopped }) {
                if CFRunLoopRunInMode(.defaultMode, .greatestFiniteMagnitude, false) == .finished { break }
            }
        }
        thread.name = "NotchTune input: \(request.name)"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        return true
    }

    /// Off at once; the port goes away on its own thread, after a callback
    /// that may be running there has returned.
    func stop() {
        let (port, loop) = lock.withLock {
            defer { self.port = nil; self.loop = nil; isStopped = true }
            return (self.port, self.loop)
        }
        guard let port else { return }
        CGEvent.tapEnable(tap: port, enable: false)
        guard let loop else { return CFMachPortInvalidate(port) }
        let box = Box(port)
        CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) {
            CFMachPortInvalidate(box.value)
            CFRunLoopStop(CFRunLoopGetCurrent())
        }
        CFRunLoopWakeUp(loop)
    }

    private struct Box<Value>: @unchecked Sendable {
        let value: Value
        init(_ value: Value) { self.value = value }
    }

    private func handle(_ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            rearm()
            return Unmanaged.passUnretained(event)
        }
        lock.withLock { pulse?.hasHeard = true }
        guard event.getIntegerValueField(.eventSourceUserData) != ToolEventTap.ownEventMark else {
            return Unmanaged.passUnretained(event)
        }
        return autoreleasepool {
            guard let result = request.handler(type, event, { $0.tapPostEvent(proxy) }) else { return nil }
            return result === event ? Unmanaged.passUnretained(event) : Unmanaged.passRetained(result)
        }
    }

    /// The same answer `PermissionCenter` gives, readable from this thread.
    private static func isAllowed() -> Bool { PermissionProbe.live.status(.accessibility) == .allowed }

    private func rearm() {
        let now = ProcessInfo.processInfo.systemUptime
        // Turning a tap off on purpose is reported like any other.
        let current: (port: CFMachPort, isPersistent: Bool)? = lock.withLock {
            guard !isStopped, let port else { return nil }
            interruptions.removeAll { now - $0 > 60 }
            interruptions.append(now)
            return (port, interruptions.count > Self.interruptionLimit)
        }
        guard let current else { return }
        request.onInterrupted()
        // A tap that turns itself back on after its permission was withdrawn
        // makes the whole Mac wait for it on every event.
        if Self.isAllowed(), !current.isPersistent {
            CGEvent.tapEnable(tap: current.port, enable: true)
            // macOS can refuse while it still says yes.
            if CGEvent.tapIsEnabled(tap: current.port) { return }
        }
        request.onLost()
    }
}

/// Event times as nanoseconds of uptime. A session tap sees nanoseconds; a
/// tap at the HID stage sees hardware events in mach ticks and posted ones in
/// nanoseconds, so each is read as whichever of the two lands nearer to now.
enum EventTime {
    static let ticks: (numer: UInt64, denom: UInt64) = {
        var info = mach_timebase_info_data_t()
        guard mach_timebase_info(&info) == KERN_SUCCESS, info.numer > 0, info.denom > 0 else { return (1, 1) }
        return (UInt64(info.numer), UInt64(info.denom))
    }()

    static func nanoseconds(_ event: CGEvent) -> UInt64 {
        nanoseconds(raw: event.timestamp, nowTicks: mach_absolute_time(), ticks: ticks)
    }

    static func nanoseconds(raw: UInt64, nowTicks: UInt64, ticks: (numer: UInt64, denom: UInt64)) -> UInt64 {
        guard ticks.numer != ticks.denom, ticks.denom > 0 else { return raw }
        let converted = scaled(raw, ticks), now = scaled(nowTicks, ticks)
        return distance(raw, now) <= distance(converted, now) ? raw : converted
    }

    private static func scaled(_ value: UInt64, _ ticks: (numer: UInt64, denom: UInt64)) -> UInt64 {
        let whole = (value / ticks.denom).multipliedReportingOverflow(by: ticks.numer)
        guard !whole.overflow else { return .max }
        let sum = whole.partialValue.addingReportingOverflow((value % ticks.denom) * ticks.numer / ticks.denom)
        return sum.overflow ? .max : sum.partialValue
    }

    private static func distance(_ a: UInt64, _ b: UInt64) -> UInt64 { a >= b ? a - b : b - a }
}

/// Where a posted event enters the system.
enum InputPostTarget: Equatable, Sendable {
    /// Where the hardware's own events enter, so everything sees it.
    case hardware
    /// Past the HID stage.
    case session
    /// Straight to one app.
    case app(pid_t)
}

/// What the input features ask of macOS, replaceable in tests so nothing
/// real is tapped, posted or read.
struct InputSystem: Sendable {
    var makeTap: @Sendable (InputTapRequest) -> any InputTap
    /// Posts with our own mark, which every tap of ours passes through.
    var post: @Sendable (CGEvent, InputPostTarget) -> Void
    var uptime: @Sendable () -> UInt64
    var eventTime: @Sendable (CGEvent) -> UInt64
    var isButtonDown: @Sendable (Int64) -> Bool
    var pointer: @Sendable () -> CGPoint
    /// The app whose window is under a point, ignoring our own windows.
    var appUnder: @Sendable (CGPoint) -> pid_t?
    /// The window a wheel event is headed for, 0 if none.
    var windowNumber: @Sendable (CGEvent) -> Int
    var executablePath: @Sendable (pid_t) -> String?
    var isTriggerKeyDown: @Sendable (CGKeyCode) -> Bool
    var isSecureInputOn: @Sendable () -> Bool
    /// Seconds since any key was pressed.
    var sinceTyping: @Sendable () -> TimeInterval
    /// The user's shortcut for a desktop action, nil if it has none.
    var desktopKeys: @Sendable (DesktopDrag.Action) -> DesktopShortcuts.Keys?

    static let live = InputSystem(
        makeTap: { InputEventTap($0) },
        post: { event, target in
            event.setIntegerValueField(.eventSourceUserData, value: ToolEventTap.ownEventMark)
            switch target {
            case .hardware: event.post(tap: .cghidEventTap)
            case .session: event.post(tap: .cgSessionEventTap)
            case let .app(pid): event.postToPid(pid)
            }
        },
        uptime: { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) },
        eventTime: { EventTime.nanoseconds($0) },
        isButtonDown: { button in
            guard let button = UInt32(exactly: button).flatMap(CGMouseButton.init(rawValue:)) else { return false }
            return CGEventSource.buttonState(.hidSystemState, button: button)
        },
        pointer: { CGEvent(source: nil)?.location ?? .zero },
        appUnder: { WindowUnderPointer.owner(at: $0) },
        windowNumber: { NSEvent(cgEvent: $0)?.windowNumber ?? 0 },
        executablePath: { pid in
            var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
            let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
            guard length > 0 else { return nil }
            return String(decoding: buffer.prefix(Int(length)).map(UInt8.init(bitPattern:)), as: UTF8.self)
        },
        isTriggerKeyDown: { CGEventSource.keyState(.hidSystemState, key: $0) },
        isSecureInputOn: { IsSecureEventInputEnabled() },
        sinceTyping: { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown) },
        desktopKeys: { DesktopShortcuts.keys(for: $0) }
    )
}

/// Which app's window a press lands on, from the window server's list. Only
/// ordinary windows count: click-through overlays sit on higher layers.
enum WindowUnderPointer {
    struct Window: Equatable {
        let pid: pid_t
        let layer: Int
        let alpha: Double
        let frame: CGRect
    }

    static func owner(at point: CGPoint) -> pid_t? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        let windows = (list as? [[String: Any]] ?? []).compactMap(window)
        return owner(at: point, in: windows, own: ProcessInfo.processInfo.processIdentifier)
    }

    /// `windows` is front to back.
    static func owner(at point: CGPoint, in windows: [Window], own: pid_t) -> pid_t? {
        windows.first { $0.layer == 0 && $0.alpha > 0 && $0.pid != own && $0.frame.contains(point) }?.pid
    }

    private static func window(_ info: [String: Any]) -> Window? {
        guard let pid = info[kCGWindowOwnerPID as String] as? pid_t,
              let bounds = info[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds)
        else { return nil }
        return Window(pid: pid, layer: info[kCGWindowLayer as String] as? Int ?? 0,
                      alpha: info[kCGWindowAlpha as String] as? Double ?? 1, frame: frame)
    }
}
