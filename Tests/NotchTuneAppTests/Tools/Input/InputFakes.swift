import AppKit
import Foundation
@testable import NotchTuneApp

/// Nothing here taps, posts, reads or changes anything real.

final class FakeInputTap: InputTap, @unchecked Sendable {
    let request: InputTapRequest
    let startsWell: Bool
    private(set) var isRunning = false
    private(set) var stops = 0
    init(_ request: InputTapRequest, startsWell: Bool) {
        self.request = request
        self.startsWell = startsWell
    }
    func start() -> Bool { isRunning = startsWell; return startsWell }
    var runLoop: CFRunLoop? { isRunning ? CFRunLoopGetMain() : nil }
    func stop() { isRunning = false; stops += 1 }

    /// What macOS would deliver after the tap. Events placed ahead come first.
    func send(_ type: CGEventType, _ event: CGEvent) -> [CGEvent] {
        var ahead: [CGEvent] = []
        let result = request.handler(type, event) { ahead.append($0) }
        return ahead + (result.map { [$0] } ?? [])
    }
}

/// An `InputSystem` whose answers the test sets.
final class FakeInputSystem: @unchecked Sendable {
    struct Posted { let event: CGEvent; let target: InputPostTarget }

    private let lock = NSLock()
    private var postedEvents: [Posted] = []
    private var createdTaps: [FakeInputTap] = []

    var tapsStart = true
    var now: UInt64 = 10_000_000_000
    var pointer = CGPoint(x: 50, y: 50)
    var appUnder: pid_t?
    var windowNumber = 7
    var paths: [pid_t: String] = [:]
    var buttonsDown: Set<Int64> = []
    var keysDown: Set<CGKeyCode> = []
    var isSecureInputOn = false
    var windowLookups = 0

    var posted: [Posted] { lock.withLock { postedEvents } }
    var taps: [FakeInputTap] { lock.withLock { createdTaps } }
    func tap(_ name: String) -> FakeInputTap? { taps.last { $0.request.name == name && $0.isRunning } }
    func clearPosted() { lock.withLock { postedEvents = [] } }

    var system: InputSystem {
        InputSystem(
            makeTap: { request in
                let tap = FakeInputTap(request, startsWell: self.tapsStart)
                self.lock.withLock { self.createdTaps.append(tap) }
                return tap
            },
            post: { event, target in self.lock.withLock { self.postedEvents.append(Posted(event: event, target: target)) } },
            uptime: { self.now },
            // Events carry their time in nanoseconds here.
            eventTime: { $0.timestamp },
            isButtonDown: { self.buttonsDown.contains($0) },
            pointer: { self.pointer },
            appUnder: { _ in self.windowLookups += 1; return self.appUnder },
            windowNumber: { _ in self.windowNumber },
            executablePath: { self.paths[$0] },
            isTriggerKeyDown: { self.keysDown.contains($0) },
            isSecureInputOn: { self.isSecureInputOn },
            sinceTyping: { 9 },
            desktopKeys: { action in
                DesktopShortcuts.Keys(keyCode: action == .spaceLeft ? 123 : 124, flags: [.maskControl, .maskSecondaryFn])
            }
        )
    }
}

@MainActor
final class FakeInputEnvironment: InputEnvironment {
    var isSessionActive = true
    var frontApp: InputApp? = InputApp(pid: 500, bundleID: "com.example.editor", name: "Editor")
    var runningApps: [InputApp] = []
    private(set) var onChange: (@MainActor (InputEnvironmentChange) -> Void)?
    func watch(_ onChange: @escaping @MainActor (InputEnvironmentChange) -> Void) { self.onChange = onChange }
    func unwatch() { onChange = nil }
}

final class FakeGlideClock: GlideClock, @unchecked Sendable {
    private(set) var onFrame: (@Sendable (TimeInterval, TimeInterval) -> Void)?
    private(set) var isAttached = false
    var hasDisplays = true
    var isTicking: Bool { onFrame != nil }
    private var time: TimeInterval = 100

    func start(at point: CGPoint, onFrame: @escaping @Sendable (TimeInterval, TimeInterval) -> Void) -> Bool {
        guard hasDisplays else { return false }
        self.onFrame = onFrame
        return true
    }
    func stop() { onFrame = nil }
    func attach(to loop: CFRunLoop) { isAttached = true }
    func detach() { isAttached = false; onFrame = nil }

    func tick(_ interval: TimeInterval = 1.0 / 60) {
        time += interval
        onFrame?(time, interval)
    }
}

final class FakeTouchSource: TouchSource, @unchecked Sendable {
    var isAvailable = true
    var hasTrackpad = true
    private(set) var onFrame: FrameHandler?
    private(set) var change: (@MainActor () -> Void)?
    func start(_ onFrame: @escaping FrameHandler) -> Bool {
        guard hasTrackpad else { return false }
        self.onFrame = onFrame
        return true
    }
    func stop() { onFrame = nil }
    func onChange(_ handler: (@MainActor () -> Void)?) { change = handler }
}

/// Keyboards whose tables live as long as the fake does, like macOS's.
final class FakeKeyboards: KeyboardHID, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [UInt64: [KeyMapping]?]
    private var writeCount = 0
    var canList = true
    var refuses: Set<UInt64> = []
    /// Says yes to a write and does nothing.
    var ignores: Set<UInt64> = []
    var isCapsLockLit = false
    /// Runs before each write takes effect.
    var beforeWrite: (() -> Void)?

    init(_ tables: [UInt64: [KeyMapping]?]) { stored = tables }

    var contents: [UInt64: [KeyMapping]?] {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
    var writes: Int { lock.withLock { writeCount } }

    func tables() -> [UInt64: [KeyMapping]?]? { canList ? contents : nil }
    func write(_ table: [KeyMapping], to id: UInt64) -> Bool {
        beforeWrite?()
        return lock.withLock {
            writeCount += 1
            guard stored[id] != nil, !refuses.contains(id) else { return false }
            if !ignores.contains(id) { stored.updateValue(table, forKey: id) }
            return true
        }
    }
    func isCapsLockOn() -> Bool? { lock.withLock { isCapsLockLit } }
    func setCapsLock(_ isOn: Bool) -> Bool { lock.withLock { isCapsLockLit = isOn }; return true }
}

final class FakeMice: PointerHID, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [UInt64: Mouse]
    private(set) var writes = 0
    var beforeWrite: (() -> Void)?
    init(_ mice: [UInt64: Mouse]) { stored = mice }
    var contents: [UInt64: Mouse] {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
    func mice() -> [UInt64: Mouse]? { contents }
    func write(_ value: PointerValue, _ key: String, to id: UInt64) -> Bool {
        beforeWrite?()
        return lock.withLock {
            writes += 1
            guard stored[id] != nil else { return false }
            stored[id]?.values[key] = value
            return true
        }
    }
}

@MainActor
final class InputRig {
    let fake = FakeInputSystem()
    let environment = FakeInputEnvironment()
    let clock = FakeGlideClock()
    let touches = FakeTouchSource()
    let keyboards: FakeKeyboards
    let mice: FakeMice
    var isThreeFingerDragOn = false
    let permission = Shared(PermissionStatus.allowed)
    var deviceWatchers = 0
    var onDevice: (@MainActor () -> Void)?
    var inputSourceSwitches = 0
    let hub: InputHub

    init(
        _ defaults: UserDefaults, keyboards: [UInt64: [KeyMapping]?] = [1: []],
        mice: [UInt64: Mouse] = [9: Mouse(curve: nil, values: [PointerAcceleration.linearKey: PointerValue(raw: 0, isBoolean: true)])],
        handlesSideButtons: @escaping @Sendable (InputApp) -> Bool = { _ in false }
    ) {
        self.keyboards = FakeKeyboards(keyboards)
        self.mice = FakeMice(mice)
        weak var rig: InputRig?
        let probe = PermissionProbe(status: { [permission] in $0 == .accessibility ? permission.value : .denied },
                                    notifications: { .denied })
        hub = InputHub(defaults: defaults, permissions: PermissionCenter(probe: probe), dependencies: InputDependencies(
            system: fake.system, environment: environment, glideClock: clock, touches: touches,
            keyboards: self.keyboards, mice: self.mice,
            watchDevices: { onChange in
                rig?.deviceWatchers += 1
                rig?.onDevice = onChange
                return { rig?.deviceWatchers -= 1; rig?.onDevice = nil }
            },
            mainMenu: { nil }, isThreeFingerDragOn: { rig?.isThreeFingerDragOn ?? false },
            handlesSideButtons: handlesSideButtons,
            selectNextInputSource: { rig?.inputSourceSwitches += 1 },
            // Trying again by itself, a third of a second in, would be in the
            // way of what a slow machine still has to look at.
            recheckDelays: [3600]
        ))
        rig = self
    }

    /// Lets queued work and what it sends back to the main thread finish.
    func settle() async {
        for _ in 0..<4 {
            hub.waitUntilIdle()
            try? await Task.sleep(for: .milliseconds(5))
            await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        }
    }
}

// MARK: Events, built in memory and never posted

func inputWheelEvent(
    line: (Int64, Int64) = (0, 0), point: (Int64, Int64)? = nil, fixed: (Double, Double)? = nil,
    isContinuous: Bool = false, flags: CGEventFlags = [], time: UInt64 = 1_000_000_000,
    target: pid_t = 500, source: pid_t = 0
) -> CGEvent {
    let event = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: 0, wheel2: 0, wheel3: 0)!
    event.setIntegerValueField(.scrollWheelEventIsContinuous, value: isContinuous ? 1 : 0)
    event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: line.0)
    event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: line.1)
    if let fixed {
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: fixed.0)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: fixed.1)
    }
    if let point {
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: point.0)
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: point.1)
    }
    event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(target))
    event.setIntegerValueField(.eventSourceUnixProcessID, value: Int64(source))
    event.flags = flags
    event.timestamp = time
    return event
}

func inputButtonEvent(_ type: CGEventType, _ button: Int64, at point: CGPoint = CGPoint(x: 10, y: 10), time: UInt64) -> CGEvent {
    let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .center)!
    event.setIntegerValueField(.mouseEventButtonNumber, value: button)
    event.flags = []
    event.timestamp = time
    return event
}

func inputKeyEvent(
    _ code: CGKeyCode, down: Bool, isRepeat: Bool = false, flags: CGEventFlags = [], time: UInt64
) -> CGEvent {
    let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)!
    event.setIntegerValueField(.keyboardEventAutorepeat, value: isRepeat ? 1 : 0)
    event.flags = flags
    event.timestamp = time
    return event
}

