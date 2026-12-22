// Ported from Vorssaint (Sources/Vorssaint/Services/CleaningMode/CleaningUnlockCounter.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import AppKit

/// Counts Escape pressed on purpose: any other key starts over, a held key
/// counts once, and so does a long pause, which a cloth could make.
struct CleaningUnlockCounter {
    static let escape: Int64 = 53
    static let threshold = 5
    /// Generous: someone pressing slowly must be able to finish.
    static let window: TimeInterval = 6

    private(set) var progress = 0
    private var last: TimeInterval?

    /// True once there have been enough.
    mutating func press(_ code: Int64, isRepeat: Bool = false, at time: TimeInterval) -> Bool {
        guard !isRepeat else { return false }
        guard code == Self.escape else {
            reset()
            return false
        }
        progress = last.map { time - $0 <= Self.window } ?? false ? progress + 1 : 1
        last = time
        return progress >= Self.threshold
    }

    mutating func reset() {
        progress = 0
        last = nil
    }
}

/// What the lock sees of an event.
enum CleaningInput: Equatable {
    case keyDown(Int64, isRepeat: Bool)
    case keyUp(Int64)
    /// The modifiers held after this event.
    case modifiers(UInt64)
    /// Volume, brightness, media.
    case systemKey
    case scrollOrGesture

    static let systemDefined = CGEventType(rawValue: 14)!
    static let gesture = CGEventType(rawValue: 29)!
    static let modifierMask: UInt64 = CGEventFlags([
        .maskShift, .maskControl, .maskAlternate, .maskCommand, .maskSecondaryFn, .maskAlphaShift,
    ]).rawValue

    init?(_ type: CGEventType, _ event: CGEvent) {
        switch type {
        case .keyDown:
            self = .keyDown(
                event.getIntegerValueField(.keyboardEventKeycode),
                isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            )
        case .keyUp: self = .keyUp(event.getIntegerValueField(.keyboardEventKeycode))
        case .flagsChanged: self = .modifiers(event.flags.rawValue & Self.modifierMask)
        case .scrollWheel, Self.gesture: self = .scrollOrGesture
        case Self.systemDefined:
            // Also carries mouse button notes (subtype 7), which are not keys.
            guard let subtype = NSEvent(cgEvent: event)?.subtype.rawValue, subtype == 8 || subtype == 1 else { return nil }
            self = .systemKey
        default: return nil
        }
    }
}

/// Decides, on the lock's own thread, which events get through, and when
/// the lock is over. It needs nothing from the main thread: past its
/// deadline, or after five Escapes, every key works again even if the rest
/// of the app has hung.
final class CleaningGate: @unchecked Sendable {
    enum Ending: Equatable, Sendable { case escape, timeout }

    private let lock = NSLock()
    private let deadline: TimeInterval
    private let clock: @Sendable () -> TimeInterval
    private let onProgress: @Sendable (Int) -> Void
    private let onEnd: @Sendable (Ending) -> Void
    private var counter = CleaningUnlockCounter()
    private var isOpen = false
    /// Keys whose press the lock let by before it began: their release must
    /// come through, or the Mac would think them still held.
    private var swallowedKeys = Set<Int64>()
    private var heldModifiers: UInt64

    init(
        deadline: TimeInterval,
        heldModifiers: UInt64 = 0,
        clock: @escaping @Sendable () -> TimeInterval,
        onProgress: @escaping @Sendable (Int) -> Void,
        onEnd: @escaping @Sendable (Ending) -> Void
    ) {
        self.deadline = deadline
        self.heldModifiers = heldModifiers & CleaningInput.modifierMask
        self.clock = clock
        self.onProgress = onProgress
        self.onEnd = onEnd
    }

    /// Whether the lock keeps this event from the Mac.
    func swallows(_ input: CleaningInput) -> Bool {
        var progress: Int?
        var ending: Ending?
        let swallows = lock.withLock { () -> Bool in
            guard !isOpen else { return false }
            let now = clock()
            guard now < deadline else {
                isOpen = true
                ending = .timeout
                return false
            }
            let before = counter.progress
            defer { if counter.progress != before { progress = counter.progress } }
            switch input {
            case let .keyDown(code, isRepeat):
                swallowedKeys.insert(code)
                if counter.press(code, isRepeat: isRepeat, at: now) {
                    isOpen = true
                    ending = .escape
                }
                return true
            case let .keyUp(code):
                return swallowedKeys.remove(code) != nil
            case let .modifiers(flags):
                counter.reset()
                guard flags != heldModifiers, flags & ~heldModifiers == 0 else { return true }
                heldModifiers = flags
                return false
            case .systemKey:
                counter.reset()
                return true
            case .scrollOrGesture:
                return true
            }
        }
        if let progress { onProgress(progress) }
        if let ending { onEnd(ending) }
        return swallows
    }

    /// The deadline, for when no key is pressed to notice it.
    func expire() {
        let isFirst = lock.withLock {
            defer { isOpen = true }
            return !isOpen
        }
        if isFirst { onEnd(.timeout) }
    }

    /// Lets everything through from now on, without a word.
    func open() { lock.withLock { isOpen = true } }

    var isLetting: Bool { lock.withLock { isOpen } }
}
