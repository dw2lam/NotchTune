import Foundation
import NotchTuneFanKit

/// An SMC with the keys of a given Mac, recording every write. Values are
/// stored as raw bytes, so the code under test encodes them itself.
final class FakeSMC: SMCTransport, @unchecked Sendable {
    struct Entry {
        var info: SMCKeyInfo
        var bytes: [UInt8]
    }

    var keys: [String: Entry] = [:]
    private(set) var writes: [(key: String, bytes: [UInt8])] = []
    /// Fails writes (e.g. not privileged) before they land.
    var failWrite: ((String) -> SMCError?)?
    /// Fails reads of a key the Mac has.
    var failRead: ((String) -> SMCError?)?
    /// The same for asking what kind of key it is.
    var failKeyInfo: ((String) -> SMCError?)?
    /// Mode keys ignore this many writes of 1 after Ftst is set, like
    /// thermalmonitord letting go slowly on M3/M4 Pro/Max.
    var modeWritesIgnoredAfterUnlock = 0
    /// With Ftst present, mode writes of 1 are ignored until Ftst = 1.
    var requiresUnlock = false
    private var ignoredSoFar = 0
    /// Speeds are taken but read back as the old one until `settle()`, as on
    /// an M5 Pro (about 190 ms).
    var targetsLag = false
    /// Speeds are accepted and then dropped.
    var dropsTargets = false
    /// Writes to these keys show only after `settle()`.
    var lagging: Set<String> = []
    private var landing: [String: [UInt8]] = [:]

    func settle() {
        for (key, bytes) in landing { keys[key]?.bytes = bytes }
        landing = [:]
    }

    func keyInfo(_ key: String) throws(SMCError) -> SMCKeyInfo {
        guard let entry = keys[key] else { throw .smc(SMCError.keyNotFound) }
        if let error = failKeyInfo?(key) { throw error }
        return entry.info
    }

    func read(_ key: String) throws(SMCError) -> (info: SMCKeyInfo, bytes: [UInt8]) {
        guard let entry = keys[key] else { throw .smc(SMCError.keyNotFound) }
        if let error = failRead?(key) { throw error }
        return (entry.info, entry.bytes)
    }

    func write(_ key: String, bytes: [UInt8]) throws(SMCError) {
        guard let entry = keys[key] else { throw .smc(SMCError.keyNotFound) }
        if let error = failWrite?(key) { throw error }
        guard bytes.count == entry.info.size else { throw .badSize }
        writes.append((key, bytes))
        if isModeKey(key), bytes.first == 1, requiresUnlock {
            guard value("Ftst") == 1 else { return }
            if ignoredSoFar < modeWritesIgnoredAfterUnlock {
                ignoredSoFar += 1
                return
            }
        }
        if lagging.contains(key) {
            landing[key] = bytes
            return
        }
        if key.hasSuffix("Tg") {
            if dropsTargets { return }
            if targetsLag {
                landing[key] = bytes
                return
            }
        }
        keys[key]?.bytes = bytes
    }

    private func isModeKey(_ key: String) -> Bool {
        key.count == 4 && key.hasPrefix("F") && (key.hasSuffix("md") || key.hasSuffix("Md"))
    }

    // MARK: Building

    func set(_ key: String, type: String, size: Int, value: Double, writable: Bool = true) {
        let bytes = SMCCodec.encode(value, type: type, size: size) ?? [UInt8](repeating: 0, count: size)
        keys[key] = Entry(info: SMCKeyInfo(size: size, type: type, attributes: writable ? 0xD4 : 0x84), bytes: bytes)
    }

    func writes(to key: String) -> [Double] {
        writes.filter { $0.key == key }.compactMap { write in
            keys[key].flatMap { SMCCodec.decode(type: $0.info.type, bytes: write.bytes) }
        }
    }

    /// Apple Silicon: `flt` fans, a ui8 mode key per fan.
    static func appleSilicon(
        fans: Int = 2,
        lowercaseMode: Bool = true,
        ftst: Bool = false,
        minRPM: Double = 2317,
        maxRPM: Double = 7826
    ) -> FakeSMC {
        let smc = FakeSMC()
        smc.set("FNum", type: "ui8 ", size: 1, value: Double(fans), writable: false)
        for fan in 0..<fans {
            smc.set("F\(fan)Ac", type: "flt ", size: 4, value: minRPM + 100, writable: false)
            smc.set("F\(fan)Tg", type: "flt ", size: 4, value: minRPM)
            smc.set("F\(fan)Mn", type: "flt ", size: 4, value: minRPM, writable: false)
            smc.set("F\(fan)Mx", type: "flt ", size: 4, value: maxRPM, writable: false)
            smc.set(lowercaseMode ? "F\(fan)md" : "F\(fan)Md", type: "ui8 ", size: 1, value: 0)
        }
        if ftst {
            smc.set("Ftst", type: "ui8 ", size: 1, value: 0)
            smc.requiresUnlock = true
        }
        return smc
    }

    /// Intel before the T2: `fpe2` fans, the `FS! ` bitmask.
    static func intel(fans: Int = 2, minRPM: Double = 1200, maxRPM: Double = 6000) -> FakeSMC {
        let smc = FakeSMC()
        smc.set("FNum", type: "ui8 ", size: 1, value: Double(fans), writable: false)
        smc.set("FS! ", type: "ui16", size: 2, value: 0)
        for fan in 0..<fans {
            smc.set("F\(fan)Ac", type: "fpe2", size: 2, value: minRPM + 50, writable: false)
            smc.set("F\(fan)Tg", type: "fpe2", size: 2, value: minRPM)
            smc.set("F\(fan)Mn", type: "fpe2", size: 2, value: minRPM)
            smc.set("F\(fan)Mx", type: "fpe2", size: 2, value: maxRPM, writable: false)
        }
        return smc
    }

    /// The oldest Intel Macs: only a writable minimum.
    static func intelFloorOnly(fans: Int = 1, minRPM: Double = 1500, maxRPM: Double = 5500) -> FakeSMC {
        let smc = FakeSMC()
        smc.set("FNum", type: "ui8 ", size: 1, value: Double(fans), writable: false)
        for fan in 0..<fans {
            smc.set("F\(fan)Ac", type: "fpe2", size: 2, value: minRPM, writable: false)
            smc.set("F\(fan)Mn", type: "fpe2", size: 2, value: minRPM)
            smc.set("F\(fan)Mx", type: "fpe2", size: 2, value: maxRPM, writable: false)
        }
        return smc
    }
}

final class MemoryFloorStore: FanFloorStore {
    var floors: [Int: Double] = [:]

    func load() -> [Int: Double] { floors }
    func save(_ floors: [Int: Double]) { self.floors = floors }
}

/// A clock that only moves when the engine sleeps.
final class FakeClock: @unchecked Sendable {
    var now = Date(timeIntervalSinceReferenceDate: 1_000_000)
    var sleeps = 0
    var onSleep: (() -> Void)?

    func sleep(_ seconds: TimeInterval) {
        sleeps += 1
        onSleep?()
        now = now.addingTimeInterval(seconds)
    }
}

extension FanControlEngine {
    static func testing(_ smc: SMCTransport, clock: FakeClock = FakeClock(), floorStore: FanFloorStore? = nil) -> FanControlEngine {
        FanControlEngine(
            smc: smc,
            floorStore: floorStore,
            unlockTimeout: 10,
            retryInterval: 0.1,
            sleep: { clock.sleep($0) },
            now: { clock.now }
        )
    }
}
