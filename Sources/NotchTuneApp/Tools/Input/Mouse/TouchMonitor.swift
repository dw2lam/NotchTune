// Ported from Vorssaint (Sources/Vorssaint/Services/MiddleClick/MiddleClickService.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import CoreGraphics
import Foundation

/// Streams the fingers on every trackpad, a frame at a time.
protocol TouchSource: AnyObject, Sendable {
    /// `touch` works out where they are, for the few frames that need it.
    typealias FrameHandler = @Sendable (_ fingers: Int, _ touch: () -> MiddleClick.Touch?) -> Void
    /// Whether this Mac can be asked at all.
    var isAvailable: Bool { get }
    /// False if there is no trackpad.
    @MainActor func start(_ onFrame: @escaping FrameHandler) -> Bool
    @MainActor func stop()
    /// Called when a trackpad comes or goes.
    @MainActor func onChange(_ handler: (@MainActor () -> Void)?)
}

/// Counts fingers for Middle Click and spots its taps.
final class TouchMonitor: @unchecked Sendable {
    private let source: any TouchSource
    private let now: @Sendable () -> TimeInterval
    private let sinceTyping: @Sendable () -> TimeInterval
    private let onTap: @Sendable () -> Void
    private let lock = NSLock()
    private var tracker = MiddleClick.Tracker()

    init(source: any TouchSource, system: InputSystem, onTap: @escaping @Sendable () -> Void) {
        self.source = source
        now = { TimeInterval(system.uptime()) / 1_000_000_000 }
        sinceTyping = system.sinceTyping
        self.onTap = onTap
    }

    @MainActor private(set) var isRunning = false
    @MainActor private(set) var hasTrackpad = false

    func update(tapFingers: Int, isThreeFingerDragOn: Bool) {
        lock.withLock {
            tracker.tapFingers = tapFingers
            tracker.isThreeFingerDragOn = isThreeFingerDragOn
        }
    }

    @MainActor
    func start() {
        guard !isRunning, source.isAvailable else { return }
        isRunning = true
        hasTrackpad = source.start { [weak self] in self?.frame($0, $1) }
        source.onChange { [weak self] in self?.restart() }
    }

    /// Trackpads come and go with sleep and Bluetooth, and a registration
    /// doesn't survive it.
    @MainActor
    func restart() {
        guard isRunning else { return }
        source.stop()
        lock.withLock { tracker.reset() }
        hasTrackpad = source.start { [weak self] in self?.frame($0, $1) }
    }

    @MainActor
    func stop() {
        guard isRunning else { return }
        isRunning = false
        hasTrackpad = false
        source.onChange(nil)
        source.stop()
        lock.withLock { tracker.reset() }
    }

    private func frame(_ fingers: Int, _ touch: () -> MiddleClick.Touch?) {
        if lock.withLock({ tracker.frame(fingers, touch, at: now(), sinceTyping: sinceTyping) }) { onTap() }
    }

    /// The fingers down as a button is pressed.
    func fingersForPress() -> MiddleClick.Fingers {
        lock.withLock {
            tracker.clicked()
            return tracker.fingers(at: now())
        }
    }

    /// macOS's own "Three Finger Drag", in either trackpad's settings.
    static func isThreeFingerDragOn() -> Bool {
        ["com.apple.AppleMultitouchTrackpad", "com.apple.driver.AppleBluetoothMultitouch.trackpad"].contains {
            (CFPreferencesCopyAppValue("TrackpadThreeFingerDrag" as CFString, $0 as CFString) as? NSNumber)?.boolValue == true
        }
    }
}

/// `TouchSource` over MultitouchSupport, which is private: every symbol is
/// looked up, and without one the feature says so and does nothing.
final class MultitouchTouchSource: TouchSource, @unchecked Sendable {
    private typealias Callback = @convention(c) (
        UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, Int32, Double, Int32
    ) -> Int32

    private struct Library: @unchecked Sendable {
        let list: @convention(c) () -> Unmanaged<CFArray>?
        let register: @convention(c) (UnsafeMutableRawPointer, Callback?) -> Void
        let start: @convention(c) (UnsafeMutableRawPointer, Int32) -> Void
        let stop: @convention(c) (UnsafeMutableRawPointer) -> Void

        static let shared: Library? = {
            guard let handle = dlopen(
                "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_NOW
            ), let list = dlsym(handle, "MTDeviceCreateList"),
                let register = dlsym(handle, "MTRegisterContactFrameCallback"),
                let start = dlsym(handle, "MTDeviceStart"), let stop = dlsym(handle, "MTDeviceStop")
            else { return nil }
            return Library(list: unsafeBitCast(list, to: (@convention(c) () -> Unmanaged<CFArray>?).self),
                           register: unsafeBitCast(register, to: (@convention(c) (UnsafeMutableRawPointer, Callback?) -> Void).self),
                           start: unsafeBitCast(start, to: (@convention(c) (UnsafeMutableRawPointer, Int32) -> Void).self),
                           stop: unsafeBitCast(stop, to: (@convention(c) (UnsafeMutableRawPointer) -> Void).self))
        }()
    }

    /// The callback carries no context, so frames go to whoever is listening.
    private final class Listener: @unchecked Sendable {
        private let lock = NSLock()
        private var handler: FrameHandler?
        func set(_ handler: FrameHandler?) { lock.withLock { self.handler = handler } }
        func frame(_ fingers: Int, _ touch: () -> MiddleClick.Touch?) { lock.withLock { handler }?(fingers, touch) }
    }

    private static let listener = Listener()

    private static let callback: Callback = { _, touches, count, _, _ in
        MultitouchTouchSource.listener.frame(Int(count)) { MultitouchTouchSource.touch(touches, Int(count)) }
        return 0
    }

    private var devices: CFArray?
    private var watcher: DeviceWatcher?

    var isAvailable: Bool { Library.shared != nil }

    @MainActor
    func start(_ onFrame: @escaping FrameHandler) -> Bool {
        guard devices == nil, let library = Library.shared, let list = library.list()?.takeRetainedValue(),
              CFArrayGetCount(list) > 0 else { return false }
        Self.listener.set(onFrame)
        devices = list
        for device in Self.pointers(list) {
            library.register(device, Self.callback)
            library.start(device, 0)
        }
        return true
    }

    @MainActor
    func stop() {
        Self.listener.set(nil)
        guard let devices, let library = Library.shared else { return }
        for device in Self.pointers(devices) {
            library.stop(device)
            library.register(device, nil)
        }
        self.devices = nil
    }

    @MainActor
    func onChange(_ handler: (@MainActor () -> Void)?) {
        watcher?.stop()
        watcher = handler.flatMap { DeviceWatcher("AppleMultitouchDevice", $0) }
    }

    private static func pointers(_ list: CFArray) -> [UnsafeMutableRawPointer] {
        (0..<CFArrayGetCount(list)).compactMap { CFArrayGetValueAtIndex(list, $0).map(UnsafeMutableRawPointer.init(mutating:)) }
    }

    /// Every touch is a 96-byte record with its position, 0…1 across the
    /// pad, as two floats at 32 and 36: unchanged for over a decade. Anything
    /// outside that range means it moved after all, and taps stand down
    /// rather than misfire.
    static func touch(_ touches: UnsafeMutableRawPointer?, _ count: Int) -> MiddleClick.Touch? {
        guard let touches, count > 0, count <= 32 else { return nil }
        func position(_ index: Int) -> (x: Float, y: Float) {
            let record = touches + index * 96
            return (record.loadUnaligned(fromByteOffset: 32, as: Float.self), record.loadUnaligned(fromByteOffset: 36, as: Float.self))
        }
        var x: Float = 0, y: Float = 0, spread: Float = 0
        for index in 0..<count {
            let at = position(index)
            guard at.x >= -0.2, at.x <= 1.2, at.y >= -0.2, at.y <= 1.2 else { return nil }
            x += at.x
            y += at.y
        }
        x /= Float(count)
        y /= Float(count)
        for index in 0..<count {
            let at = position(index)
            spread += ((at.x - x) * (at.x - x) + (at.y - y) * (at.y - y)).squareRoot()
        }
        return MiddleClick.Touch(x: x, y: y, spread: spread / Float(count))
    }
}
