// Ported from Vorssaint (Sources/Vorssaint/Services/SuperKey/SuperKeyService.swift,
// MouseAcceleration/MouseAccelerationService.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import Foundation

/// Repeats something a few times over the seconds after a device connects or
/// the Mac wakes: Bluetooth and USB devices settle a little after macOS first
/// mentions them. Never an ongoing timer.
@MainActor
final class Settling {
    private var task: Task<Void, Never>?

    /// The first delay counts from now, each other one from the one before.
    func run(
        _ delays: [TimeInterval], _ work: @escaping @MainActor () -> Void, then finish: @escaping @MainActor () -> Void = {}
    ) {
        task?.cancel()
        task = Task {
            for delay in delays {
                if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                guard !Task.isCancelled else { return }
                work()
            }
            finish()
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }
}

/// The latest request, so that work queued for an earlier one steps aside.
private final class Request: @unchecked Sendable {
    private let lock = NSLock()
    private var number = 0
    func next() -> Int { lock.withLock { number += 1; return number } }
    func isCurrent(_ request: Int) -> Bool { lock.withLock { number == request } }
}

/// How long quitting may wait for a keyboard or mouse to answer.
private let quitPatience: DispatchTimeInterval = .seconds(2)

/// Keeps the super key mapped while it should be, and only then.
@MainActor
final class SuperKeyKeeper {
    private let mapper: KeyMapper
    private let hid: any KeyboardHID
    private let engine: KeyEngine
    private let system: InputSystem
    private let onResult: @MainActor (KeyMapper.Result?) -> Void
    private let queue = DispatchQueue(label: "app.notchtune.super-key", qos: .userInitiated)
    private let request = Request()
    private let settling = Settling()
    private var source: SuperKey.Source?
    private(set) var isStarted = false
    private var lastRequestedMapping: UInt64 = 0

    init(
        mapper: KeyMapper, hid: any KeyboardHID, engine: KeyEngine, system: InputSystem,
        onResult: @escaping @MainActor (KeyMapper.Result?) -> Void
    ) {
        self.mapper = mapper
        self.hid = hid
        self.engine = engine
        self.system = system
        self.onResult = onResult
    }

    /// Nil takes the mapping out. The first call also repairs what a crash
    /// left behind.
    func keep(_ source: SuperKey.Source?) {
        guard !isStarted || source != self.source else { return }
        isStarted = true
        self.source = source
        settling.cancel()
        update()
    }

    /// Keyboards came or went, or the Mac woke up.
    func recheck() {
        guard source != nil else { return }
        settling.run([0, 0.5, 1, 1.5]) { [weak self] in self?.update() }
    }

    /// A key arrived unmapped. At most every few seconds, so a keyboard that
    /// refuses isn't asked with every press.
    func mappingRequested() {
        let now = system.uptime()
        guard source != nil, now < lastRequestedMapping || now - lastRequestedMapping > 3_000_000_000 else { return }
        lastRequestedMapping = now
        update()
    }

    private func update() { attempt(source, request.next(), 0) }

    private func attempt(_ source: SuperKey.Source?, _ number: Int, _ tries: Int) {
        queue.async { [mapper, engine, system, request, weak self] in
            guard request.isCurrent(number) else { return }
            // Changing a key's meaning while it's down would lose its
            // release. Caps Lock has none.
            let isDown = source.map { $0 != .capsLock && !engine.isArmed && system.isTriggerKeyDown($0.keyCode) }
                ?? engine.isSuperKeyHeld
            if isDown, tries < 25 {
                Thread.sleep(forTimeInterval: 0.2)
                return DispatchQueue.main.async { MainActor.assumeIsolated { self?.retry(source, number, tries + 1) } }
            }
            var result: KeyMapper.Result?
            if let source {
                let applied = mapper.apply(source)
                engine.arm(applied == .mapped)
                result = applied
            } else {
                mapper.clear()
                engine.arm(false)
            }
            DispatchQueue.main.async { [result] in
                MainActor.assumeIsolated {
                    if request.isCurrent(number) { self?.onResult(result) }
                }
            }
        }
    }

    private func retry(_ source: SuperKey.Source?, _ number: Int, _ tries: Int) {
        if request.isCurrent(number) { attempt(source, number, tries) }
    }

    func toggleCapsLock() {
        queue.async { [hid] in hid.setCapsLock(!(hid.isCapsLockOn() ?? false)) }
    }

    /// Done by the time it returns.
    func quit() {
        guard isStarted else { return }
        settling.cancel()
        source = nil
        isStarted = false
        _ = request.next()
        let done = DispatchSemaphore(value: 0)
        queue.async { [mapper, engine] in
            mapper.clear()
            engine.arm(false)
            done.signal()
        }
        _ = done.wait(timeout: .now() + quitPatience)
    }

    /// For tests.
    func waitUntilIdle() { queue.sync {} }
}

/// Keeps acceleration off on every mouse while it should be.
@MainActor
final class PointerKeeper {
    private let acceleration: PointerAcceleration
    private let queue = DispatchQueue(label: "app.notchtune.pointer", qos: .userInitiated)
    private let request = Request()
    private let settling = Settling()
    private var isOff = false
    private(set) var isStarted = false

    init(_ acceleration: PointerAcceleration) { self.acceleration = acceleration }

    func keepOff(_ isOff: Bool) {
        guard !isStarted || isOff != self.isOff else { return }
        isStarted = true
        self.isOff = isOff
        if isOff { recheck() } else { settling.cancel(); update() }
    }

    func recheck() {
        guard isOff else { return }
        settling.run([0, 0.25, 0.5, 0.75, 1]) { [weak self] in self?.update() }
    }

    private func update() {
        let number = request.next()
        queue.async { [acceleration, request, isOff] in
            guard request.isCurrent(number) else { return }
            if isOff { acceleration.apply() } else { acceleration.restore() }
        }
    }

    func quit() {
        guard isStarted else { return }
        settling.cancel()
        isOff = false
        isStarted = false
        _ = request.next()
        let done = DispatchSemaphore(value: 0)
        queue.async { [acceleration] in
            acceleration.restore()
            done.signal()
        }
        _ = done.wait(timeout: .now() + quitPatience)
    }

    func waitUntilIdle() { queue.sync {} }
}
