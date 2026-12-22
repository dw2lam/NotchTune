import Foundation

/// How a Mac's SMC takes manual fan speeds. Probed from which keys exist,
/// never from the model name, so new Macs work if they keep a known scheme.
public enum FanControlStrategy: String, Codable, Sendable, Equatable {
    /// Apple Silicon and T2 Intel Macs: a per-fan mode key (`F%dMd`, or
    /// lowercase `F%dmd` on M5) set to 1 (manual) or 0 (automatic), then the
    /// target in `F%dTg`. M3/M4 Pro/Max first need `Ftst` = 1.
    case modeKey
    /// Intel Macs before the T2: the `FS! ` bitmask (bit n forces fan n),
    /// then the target in `F%dTg` (fpe2).
    case forceBitmask
    /// The oldest Intel Macs: no forced mode, so the minimum `F%dMn` is
    /// raised as a floor and Apple's own control stays above it.
    case minimumFloor
    /// Fans the SMC won't let anyone drive: speeds are read-only.
    case unsupported
    /// No fans at all.
    case fanless

    public var canControl: Bool {
        switch self {
        case .modeKey, .forceBitmask, .minimumFloor: true
        case .unsupported, .fanless: false
        }
    }
}

/// What probing found.
public struct FanHardwareProfile: Codable, Sendable, Equatable {
    public var fanCount: Int
    public var strategy: FanControlStrategy
    /// "F%dmd" or "F%dMd" for `.modeKey`.
    public var modeKeyFormat: String?
    /// `Ftst` exists: unlock before manual mode (M3/M4 Pro/Max).
    public var needsUnlock: Bool

    public init(fanCount: Int, strategy: FanControlStrategy, modeKeyFormat: String? = nil, needsUnlock: Bool = false) {
        self.fanCount = fanCount
        self.strategy = strategy
        self.modeKeyFormat = modeKeyFormat
        self.needsUnlock = needsUnlock
    }
}

/// One fan, as the helper last read it.
public struct FanStatus: Codable, Sendable, Equatable, Identifiable {
    public var index: Int
    public var actualRPM: Double
    public var minRPM: Double
    public var maxRPM: Double
    /// The speed the SMC aims for (or, on floor-only Macs, the floor).
    public var targetRPM: Double?
    public var isManual: Bool

    public var id: Int { index }

    public init(index: Int, actualRPM: Double, minRPM: Double, maxRPM: Double, targetRPM: Double?, isManual: Bool) {
        self.index = index
        self.actualRPM = actualRPM
        self.minRPM = minRPM
        self.maxRPM = maxRPM
        self.targetRPM = targetRPM
        self.isManual = isManual
    }
}

public struct FanSnapshot: Codable, Sendable, Equatable {
    public var strategy: FanControlStrategy
    public var fans: [FanStatus]

    public init(strategy: FanControlStrategy, fans: [FanStatus]) {
        self.strategy = strategy
        self.fans = fans
    }

    public var canControl: Bool { strategy.canControl && !fans.isEmpty }
}

public enum FanControlError: Error, Sendable, Equatable, CustomStringConvertible {
    case smc(SMCError, key: String)
    case noSuchFan(Int)
    case notSupported(FanControlStrategy)
    /// Min/max couldn't be read, so no safe target exists.
    case rangeUnknown(fan: Int)
    case modeNotAccepted(fan: Int, readBack: Double?)
    case unlockTimedOut(fan: Int)
    case targetNotApplied(fan: Int, wrote: Double, readBack: Double?)
    /// Handed back, but the Mac doesn't say so (yet).
    case notReturned(fan: Int)
    /// `Ftst` doesn't read 0 again (yet).
    case stillUnlocked
    /// The helper is on its way out and takes no more fans.
    case stopping

    public var description: String {
        // Not Int(value): it traps on the odd huge number a bad read gives.
        func text(_ value: Double?) -> String {
            value.map { String(format: "%.0f", $0) } ?? "nothing"
        }
        return switch self {
        case .smc(let error, let key): "\(error) [\(key)]"
        case .noSuchFan(let fan): "No fan \(fan &+ 1)"
        case .notSupported(let strategy): "This Mac's fans can't be controlled (\(strategy.rawValue))"
        case .rangeUnknown(let fan): "Fan \(fan + 1)'s speed range can't be read"
        case .modeNotAccepted(let fan, let readBack):
            "Fan \(fan + 1) didn't switch to manual (mode reads \(text(readBack)))"
        case .unlockTimedOut(let fan): "Fan \(fan + 1) stayed locked by the system (Ftst unlock timed out)"
        case .targetNotApplied(let fan, let wrote, let readBack):
            "Fan \(fan + 1) didn't take \(text(wrote)) rpm (reads \(text(readBack)))"
        case .notReturned(let fan): "Fan \(fan + 1) didn't go back to automatic"
        case .stillUnlocked: "The fans stayed unlocked (Ftst)"
        case .stopping: "The fan helper is stopping"
        }
    }

    /// Writes need root: the helper isn't the one running this.
    public var isNotPrivileged: Bool {
        if case .smc(let error, _) = self { return error.isNotPrivileged }
        return false
    }
}

/// Where floor-only Macs keep each fan's original minimum, so a crash or
/// restart can still put it back. The helper keeps it in a root-owned file.
public protocol FanFloorStore: AnyObject {
    func load() -> [Int: Double]
    func save(_ floors: [Int: Double])
}

public enum FanControlMath {
    /// The speed to write for `rpm`: inside [min, max], never below the
    /// fan's own minimum and never 0. Nil when the range is unknown.
    public static func clampTarget(_ rpm: Double, minRPM: Double, maxRPM: Double) -> Double? {
        guard minRPM.isFinite, maxRPM.isFinite, minRPM > 0, maxRPM > minRPM else { return nil }
        guard rpm.isFinite else { return maxRPM }
        return min(maxRPM, max(minRPM, rpm.rounded()))
    }

    /// Close enough to count as applied: the SMC may round (fpe2 steps are
    /// a quarter rpm; floats lose nothing at these magnitudes).
    public static func matches(_ readBack: Double?, _ wrote: Double) -> Bool {
        guard let readBack else { return false }
        return abs(readBack - wrote) <= max(2, wrote * 0.005)
    }
}

/// Notes whether a key failed to answer, rather than not being there.
private final class ProbeSMC: SMCTransport {
    private let smc: SMCTransport
    private(set) var missedAnAnswer = false

    init(_ smc: SMCTransport) { self.smc = smc }

    func keyInfo(_ key: String) throws(SMCError) -> SMCKeyInfo {
        do { return try smc.keyInfo(key) } catch { throw noted(error) }
    }

    func read(_ key: String) throws(SMCError) -> (info: SMCKeyInfo, bytes: [UInt8]) {
        do { return try smc.read(key) } catch { throw noted(error) }
    }

    func write(_ key: String, bytes: [UInt8]) throws(SMCError) { try smc.write(key, bytes: bytes) }

    private func noted(_ error: SMCError) -> SMCError {
        if !error.isMissingKey { missedAnAnswer = true }
        return error
    }
}

/// Drives a Mac's fans through an `SMCTransport`. Not thread-safe: the
/// helper's `FanCommandHandler` serialises every call. Every write is read
/// back, since the SMC can silently drop writes it doesn't like.
public final class FanControlEngine {
    private let smc: SMCTransport
    private let floorStore: FanFloorStore?
    private let unlockTimeout: TimeInterval
    private let retryInterval: TimeInterval
    private let sleep: (TimeInterval) -> Void
    private let now: () -> Date

    /// Fans this engine switched to manual, or tried to, and hasn't seen back.
    public private(set) var manualFans: Set<Int> = []
    /// Something still has to go back to macOS.
    public var holdsFans: Bool { !manualFans.isEmpty || isUnlocked }
    private var cachedProfile: FanHardwareProfile?
    private var isUnlocked = false
    /// Floor-only Macs: each fan's minimum before it was raised.
    private var originalFloors: [Int: Double]
    /// Each fan's last good range. It doesn't change, and a fan held at a low
    /// speed has to be able to go faster when a read fails.
    private var knownRanges: [Int: (min: Double, max: Double)] = [:]
    private let stopLock = NSLock()
    private var hasStopped = false

    public init(
        smc: SMCTransport,
        floorStore: FanFloorStore? = nil,
        unlockTimeout: TimeInterval = 10,
        retryInterval: TimeInterval = 0.1,
        sleep: @escaping (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) },
        now: @escaping () -> Date = FanHelperConstants.steadyNow
    ) {
        self.smc = smc
        self.floorStore = floorStore
        self.unlockTimeout = unlockTimeout
        self.retryInterval = retryInterval
        self.sleep = sleep
        self.now = now
        self.originalFloors = floorStore?.load() ?? [:]
    }

    // MARK: Probing

    public var profile: FanHardwareProfile {
        if let cachedProfile { return cachedProfile }
        // Kept for as long as the helper runs, so a key that only failed to
        // answer mustn't pass for one this Mac doesn't have.
        var probing = ProbeSMC(smc)
        var profile = Self.probe(probing)
        for _ in 0..<3 where probing.missedAnAnswer {
            sleep(retryInterval)
            probing = ProbeSMC(smc)
            profile = Self.probe(probing)
        }
        cachedProfile = profile
        return profile
    }

    /// Which scheme this Mac uses, by which keys exist. Mode keys win over
    /// `FS! ` (T2 Macs may carry both); the minimum floor is the last resort
    /// and only where `F0Mn` says it's writable.
    public static func probe(_ smc: SMCTransport) -> FanHardwareProfile {
        let count = Int(min(8, max(0, smc.value("FNum") ?? 0)))
        guard count > 0 else { return FanHardwareProfile(fanCount: 0, strategy: .fanless) }
        let needsUnlock = smc.exists("Ftst")
        let hasTarget = smc.exists("F0Tg")
        if let format = modeKeyFormat(smc), hasTarget {
            return FanHardwareProfile(fanCount: count, strategy: .modeKey, modeKeyFormat: format, needsUnlock: needsUnlock)
        }
        if smc.exists("FS! "), hasTarget {
            return FanHardwareProfile(fanCount: count, strategy: .forceBitmask)
        }
        if let info = try? smc.keyInfo("F0Mn"), info.isWritable {
            return FanHardwareProfile(fanCount: count, strategy: .minimumFloor)
        }
        return FanHardwareProfile(fanCount: count, strategy: .unsupported)
    }

    /// M5 Macs name the mode key in lowercase (`F0md`); M1–M4 and T2 Intel
    /// use `F0Md`. SMC keys are case-sensitive, so ask for each.
    public static func modeKeyFormat(_ smc: SMCTransport) -> String? {
        if smc.exists("F0md") { return "F%dmd" }
        if smc.exists("F0Md") { return "F%dMd" }
        return nil
    }

    private func key(_ format: String, _ fan: Int) -> String {
        format.replacingOccurrences(of: "%d", with: String(fan))
    }

    private func modeKey(_ fan: Int) -> String {
        key(profile.modeKeyFormat ?? "F%dMd", fan)
    }

    // MARK: Reading

    public func snapshot() -> FanSnapshot {
        let profile = profile
        let mask = profile.strategy == .forceBitmask ? forcedFans() ?? 0 : 0
        let fans = (0..<profile.fanCount).compactMap { fan -> FanStatus? in
            guard let actual = smc.value("F\(fan)Ac") else { return nil }
            let range = self.range(fan)
            let isManual: Bool
            let target: Double?
            switch profile.strategy {
            case .modeKey:
                isManual = smc.value(modeKey(fan)) == 1
                target = smc.value("F\(fan)Tg")
            case .forceBitmask:
                isManual = mask & (1 << UInt16(fan)) != 0
                target = smc.value("F\(fan)Tg")
            case .minimumFloor:
                isManual = manualFans.contains(fan)
                target = smc.value("F\(fan)Mn")
            case .unsupported, .fanless:
                isManual = false
                target = smc.value("F\(fan)Tg")
            }
            return FanStatus(
                index: fan,
                actualRPM: max(0, actual),
                minRPM: range.min,
                maxRPM: range.max,
                targetRPM: target,
                isManual: isManual
            )
        }
        return FanSnapshot(strategy: profile.strategy, fans: fans)
    }

    /// The fan's own range. On floor-only Macs the minimum is the one from
    /// before it was raised.
    private func range(_ fan: Int) -> (min: Double, max: Double) {
        let minimum = originalFloors[fan] ?? smc.value("F\(fan)Mn") ?? 0
        let maximum = smc.value("F\(fan)Mx") ?? 0
        guard minimum > 0, maximum > minimum else { return knownRanges[fan] ?? (minimum, maximum) }
        knownRanges[fan] = (minimum, maximum)
        return (minimum, maximum)
    }

    // MARK: Writing

    /// Takes the fan out of Apple's hands. On Macs with `Ftst`, unlocks
    /// first and retries the mode write every `retryInterval` until it
    /// sticks or `unlockTimeout` passes (thermalmonitord lets go slowly,
    /// 5–6 s the first time).
    public func setManual(fan: Int) throws(FanControlError) {
        let profile = profile
        guard profile.strategy.canControl else { throw .notSupported(profile.strategy) }
        guard fan >= 0, fan < profile.fanCount else { throw .noSuchFan(fan) }
        guard !isStopping else { throw .stopping }
        switch profile.strategy {
        case .modeKey:
            try setModeKeyManual(fan: fan, profile: profile)
        case .forceBitmask:
            guard let mask = forcedFans() else { throw .modeNotAccepted(fan: fan, readBack: nil) }
            try take(fan, "FS! ", Double(mask | (1 << UInt16(fan))))
            let readBack = forcedFans()
            guard let readBack, readBack & (1 << UInt16(fan)) != 0 else {
                throw .modeNotAccepted(fan: fan, readBack: readBack.map(Double.init))
            }
        case .minimumFloor:
            if originalFloors[fan] == nil {
                guard let floor = smc.value("F\(fan)Mn"), floor > 0 else { throw .rangeUnknown(fan: fan) }
                originalFloors[fan] = floor
                floorStore?.save(originalFloors)
            }
        case .unsupported, .fanless:
            throw .notSupported(profile.strategy)
        }
        manualFans.insert(fan)
    }

    /// The write that takes a fan. It's held from here on, whatever the SMC
    /// answers: a write that didn't seem to take can still land later.
    private func take(_ fan: Int, _ key: String, _ value: Double) throws(FanControlError) {
        let wasHeld = manualFans.contains(fan)
        manualFans.insert(fan)
        do {
            try write(key, value)
        } catch {
            if error.isNotPrivileged, !wasHeld { manualFans.remove(fan) }
            throw error
        }
    }

    private func setModeKeyManual(fan: Int, profile: FanHardwareProfile) throws(FanControlError) {
        let key = modeKey(fan)
        // Asked of the hardware, as the mode is: the unlock can be gone too.
        if profile.needsUnlock, smc.value("Ftst") != 1 {
            isUnlocked = true
            do {
                try write("Ftst", 1)
            } catch {
                relockIfIdle()
                throw error
            }
        }
        // Without Ftst a refusal is final; a few quick tries only cover a
        // write reported as 0x87 that lands a beat later.
        let deadline = now().addingTimeInterval(profile.needsUnlock ? unlockTimeout : retryInterval * 3)
        var lastError: FanControlError?
        while true {
            do {
                try take(fan, key, 1)
            } catch {
                if error.isNotPrivileged {
                    relockIfIdle()
                    throw error
                }
                lastError = error
            }
            let readBack = smc.value(key)
            if readBack == 1 { return }
            if isStopping { throw .stopping }
            if now() >= deadline {
                if profile.needsUnlock {
                    // Drops the unlock too, or macOS would stay locked out.
                    try? setAutomatic(fan: fan)
                    throw .unlockTimedOut(fan: fan)
                }
                throw lastError ?? .modeNotAccepted(fan: fan, readBack: readBack)
            }
            sleep(retryInterval)
        }
    }

    /// Sets the fan's speed, clamped to its own [min, max], switching it to
    /// manual first if needed. Returns the speed actually written.
    @discardableResult
    public func setTarget(fan: Int, rpm: Double) throws(FanControlError) -> Double {
        let profile = profile
        guard profile.strategy.canControl else { throw .notSupported(profile.strategy) }
        guard fan >= 0, fan < profile.fanCount else { throw .noSuchFan(fan) }
        let range = range(fan)
        guard let target = FanControlMath.clampTarget(rpm, minRPM: range.min, maxRPM: range.max) else {
            throw .rangeUnknown(fan: fan)
        }
        // Asked of the hardware, not remembered: after sleep, or when
        // thermalmonitord takes a fan back (mode 3), it has to be retaken.
        if !isManualInHardware(fan, profile: profile) {
            try setManual(fan: fan)
        }
        manualFans.insert(fan)
        let key = profile.strategy == .minimumFloor ? "F\(fan)Mn" : "F\(fan)Tg"
        try write(key, target)
        let readBack = smc.value(key)
        guard FanControlMath.matches(readBack, target) else {
            throw .targetNotApplied(fan: fan, wrote: target, readBack: readBack)
        }
        return target
    }

    private func isManualInHardware(_ fan: Int, profile: FanHardwareProfile) -> Bool {
        switch profile.strategy {
        case .modeKey:
            return smc.value(modeKey(fan)) == 1
        case .forceBitmask:
            return (forcedFans() ?? 0) & (1 << UInt16(fan)) != 0
        case .minimumFloor:
            return manualFans.contains(fan)
        case .unsupported, .fanless:
            return false
        }
    }

    /// Hands the fan back to Apple. On `Ftst` Macs the unlock is dropped
    /// once no fan is manual any more. A fan that isn't seen to be back stays
    /// in `manualFans`, to be tried again.
    public func setAutomatic(fan: Int) throws(FanControlError) {
        let profile = profile
        guard profile.strategy.canControl else { throw .notSupported(profile.strategy) }
        guard fan >= 0, fan < profile.fanCount else { throw .noSuchFan(fan) }
        var refusal: FanControlError?
        do throws(FanControlError) {
            switch profile.strategy {
            case .modeKey:
                try write(modeKey(fan), 0)
            case .forceBitmask:
                // Unreadable: letting go of every fan is the safe side.
                let mask = (forcedFans() ?? 0) & ~(1 << UInt16(fan))
                try write("FS! ", Double(mask))
            case .minimumFloor:
                if let floor = originalFloors[fan] { try write("F\(fan)Mn", floor) }
            case .unsupported, .fanless:
                break
            }
        } catch {
            if error.isNotPrivileged { throw error }
            // Mode 3 refuses writes, and means macOS already has the fan.
            refusal = error
        }
        guard waitUntil({ isBackWithSystem(fan) }) else {
            manualFans.insert(fan)
            throw refusal ?? .notReturned(fan: fan)
        }
        forget(fan)
        relockIfIdle()
    }

    /// Every fan back to automatic, best effort: carries on past failures
    /// and returns them; `holdsFans` says whether to try again. Writes only
    /// what isn't automatic already, so it's safe to call on every start.
    @discardableResult
    public func resetAll() -> [FanControlError] {
        let profile = profile
        let fans = (0..<profile.fanCount).filter {
            manualFans.contains($0) || originalFloors[$0] != nil || !isBackWithSystem($0)
        }
        // Held until a reading says otherwise, whatever the writes answer.
        manualFans.formUnion(fans)
        var refusals: [String: FanControlError] = [:]
        func attempt(_ key: String, _ value: Double) {
            do { try write(key, value) } catch { refusals[key] = error }
        }
        switch profile.strategy {
        case .modeKey:
            for fan in fans { attempt(modeKey(fan), 0) }
            if profile.needsUnlock, isUnlocked || !isLocked {
                isUnlocked = true
                attempt("Ftst", 0)
            }
        case .forceBitmask:
            if !fans.isEmpty { attempt("FS! ", 0) }
        case .minimumFloor:
            for fan in fans {
                if let floor = originalFloors[fan] { attempt("F\(fan)Mn", floor) }
            }
        case .unsupported, .fanless:
            break
        }

        waitUntil { fans.allSatisfy(isBackWithSystem) && (!isUnlocked || isLocked) }
        var errors: [FanControlError] = []
        for fan in fans {
            if isBackWithSystem(fan) {
                forget(fan)
            } else {
                errors.append(refusals[controlKey(fan)] ?? .notReturned(fan: fan))
            }
        }
        if isUnlocked {
            if isLocked {
                isUnlocked = false
            } else {
                errors.append(refusals["Ftst"] ?? .stillUnlocked)
            }
        }
        return errors
    }

    /// No fan is taken from here on, and one waiting for its unlock gives up.
    /// The one call that may come from any thread.
    public func stop() {
        stopLock.withLock { hasStopped = true }
    }

    private var isStopping: Bool { stopLock.withLock { hasStopped } }

    /// `resetAll()` until it took, for when nobody comes after to try again.
    public func resetForGood(within limit: TimeInterval = 3) -> [FanControlError] {
        let deadline = now().addingTimeInterval(limit)
        while true {
            let errors = resetAll()
            guard holdsFans, now() < deadline else { return errors }
            sleep(retryInterval)
        }
    }

    /// Drops the `Ftst` unlock once no fan needs it. Does nothing otherwise,
    /// so it can be called again for one that didn't take.
    public func relockIfIdle() {
        guard profile.needsUnlock, isUnlocked, manualFans.isEmpty else { return }
        try? write("Ftst", 0)
        if waitUntil({ isLocked }) { isUnlocked = false }
    }

    private var isLocked: Bool { control("Ftst") == 0 }

    /// The value of a key that decides who runs the fans; nil when the SMC
    /// didn't answer, which is not the same as 0. A key this Mac doesn't have
    /// holds nothing.
    private func control(_ key: String) -> Double? {
        do {
            let raw = try smc.read(key)
            return SMCCodec.decode(type: raw.info.type, bytes: raw.bytes) ?? 0
        } catch {
            return error.isMissingKey ? 0 : nil
        }
    }

    /// The fans `FS! ` forces, or nil when it can't be read.
    private func forcedFans() -> UInt16? {
        control("FS! ").map { UInt16(exactly: $0) ?? 0 }
    }

    /// The key that decides who runs the fan.
    private func controlKey(_ fan: Int) -> String {
        switch profile.strategy {
        case .forceBitmask: "FS! "
        case .minimumFloor: "F\(fan)Mn"
        case .modeKey, .unsupported, .fanless: modeKey(fan)
        }
    }

    /// Whether the hardware itself says macOS has the fan. No answer is a no.
    private func isBackWithSystem(_ fan: Int) -> Bool {
        switch profile.strategy {
        case .modeKey:
            // 0 (automatic) or 3 (thermalmonitord) both mean Apple's in charge.
            return control(modeKey(fan)).map { $0 != 1 } ?? false
        case .forceBitmask:
            return forcedFans().map { $0 & (1 << UInt16(fan)) == 0 } ?? false
        case .minimumFloor:
            guard let floor = originalFloors[fan] else { return true }
            return FanControlMath.matches(smc.value("F\(fan)Mn"), floor)
        case .unsupported, .fanless:
            return true
        }
    }

    private func forget(_ fan: Int) {
        manualFans.remove(fan)
        guard originalFloors[fan] != nil else { return }
        originalFloors[fan] = nil
        floorStore?.save(originalFloors)
    }

    /// Gives a write a few tries to show: the SMC can take one a beat later.
    @discardableResult
    private func waitUntil(_ isDone: () -> Bool) -> Bool {
        let deadline = now().addingTimeInterval(retryInterval * 3)
        while !isDone() {
            guard now() < deadline else { return false }
            sleep(retryInterval)
        }
        return true
    }

    /// Writes in the key's own type. 0x87 ("may still apply") isn't an
    /// error here: the caller reads back.
    private func write(_ key: String, _ value: Double) throws(FanControlError) {
        do {
            try smc.write(key, value: value)
        } catch {
            if error == .smc(SMCError.mayStillApply) { return }
            throw .smc(error, key: key)
        }
    }
}
