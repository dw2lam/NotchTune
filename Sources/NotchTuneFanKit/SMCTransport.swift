import Foundation
import IOKit

/// What the SMC says about a key: how many bytes its value takes, its
/// four-character data type ("flt ", "fpe2", "ui8 "…) and its attribute bits.
public struct SMCKeyInfo: Sendable, Equatable {
    public var size: Int
    public var type: String
    public var attributes: UInt8

    public init(size: Int, type: String, attributes: UInt8 = 0) {
        self.size = size
        self.type = type
        self.attributes = attributes
    }

    /// Bit 0x40 marks a key the SMC accepts writes to (as root).
    public var isWritable: Bool { attributes & 0x40 != 0 }
}

/// Why an SMC call failed.
public enum SMCError: Error, Sendable, Equatable, CustomStringConvertible {
    /// No AppleSMC service, or it couldn't be opened.
    case unavailable
    /// The IOKit call itself failed (`kern_return_t`), e.g. not privileged.
    case io(Int32)
    /// The SMC answered with a non-zero result byte.
    case smc(UInt8)
    /// A value whose type this code can't encode or decode.
    case unsupportedType(String)
    /// A value that doesn't fit its key.
    case badSize

    /// `kIOReturnNotPrivileged`: writes need root.
    public static let notPrivilegedCode = Int32(bitPattern: 0xE000_02C2)
    /// `kIOReturnNotPermitted`: what Apple Silicon (macOS 27, M5) answers a
    /// non-root write with.
    public static let notPermittedCode = Int32(bitPattern: 0xE000_02C1)
    /// The key doesn't exist on this Mac.
    public static let keyNotFound: UInt8 = 0x84
    /// Rejected, e.g. while thermalmonitord holds the fans (mode 3).
    public static let badCommand: UInt8 = 0x82
    /// The key exists but isn't writable.
    public static let notWritable: UInt8 = 0x86
    /// Reported on some writes that still take effect: verify by reading back.
    public static let mayStillApply: UInt8 = 0x87

    public var isNotPrivileged: Bool {
        self == .io(Self.notPrivilegedCode) || self == .io(Self.notPermittedCode)
    }
    public var isMissingKey: Bool { self == .smc(Self.keyNotFound) }

    public var description: String {
        switch self {
        case .unavailable:
            return "The SMC can't be opened"
        case .io(let code):
            if code == Self.notPrivilegedCode || code == Self.notPermittedCode {
                return String(format: "Not privileged: writes need root (0x%08x)", UInt32(bitPattern: code))
            }
            return String(format: "IOKit error 0x%08x", UInt32(bitPattern: code))
        case .smc(let code):
            switch code {
            case Self.keyNotFound: return "SMC key not found (0x84)"
            case Self.badCommand: return "SMC refused the command (0x82)"
            case Self.notWritable: return "SMC key isn't writable (0x86)"
            default: return String(format: "SMC error 0x%02x", code)
            }
        case .unsupportedType(let type):
            return "Unsupported SMC type \"\(type)\""
        case .badSize:
            return "Value doesn't fit the SMC key"
        }
    }
}

/// The three SMC calls fan control needs. The real one talks to AppleSMC;
/// tests use a fake with the keys of a given Mac.
public protocol SMCTransport: AnyObject {
    func keyInfo(_ key: String) throws(SMCError) -> SMCKeyInfo
    func read(_ key: String) throws(SMCError) -> (info: SMCKeyInfo, bytes: [UInt8])
    func write(_ key: String, bytes: [UInt8]) throws(SMCError)
}

public extension SMCTransport {
    /// The key's value as a number, or nil when it's missing or unreadable.
    func value(_ key: String) -> Double? {
        guard let raw = try? read(key) else { return nil }
        return SMCCodec.decode(type: raw.info.type, bytes: raw.bytes)
    }

    func exists(_ key: String) -> Bool {
        (try? keyInfo(key)) != nil
    }

    /// Encodes `value` in the key's own type and writes it.
    func write(_ key: String, value: Double) throws(SMCError) {
        let info = try keyInfo(key)
        guard let bytes = SMCCodec.encode(value, type: info.type, size: info.size) else {
            throw .unsupportedType(info.type)
        }
        try write(key, bytes: bytes)
    }
}

/// The AppleSMC user client. Reading needs no privileges; writing needs
/// root. The SMC speaks one fixed 80-byte struct (`SMCParamStruct` in the
/// open smcFanControl sources), built byte by byte at the C offsets rather
/// than as a Swift struct, whose layout Swift doesn't promise to match.
public final class IOKitSMC: SMCTransport, @unchecked Sendable {
    private var connection: io_connect_t = 0
    private let lock = NSLock()
    /// Key info doesn't change while the Mac runs; asking twice per read
    /// would double the calls.
    private var infoCache: [String: SMCKeyInfo] = [:]

    enum Offset {
        static let key = 0
        static let dataSize = 28
        static let dataType = 32
        static let dataAttributes = 36
        static let result = 40
        static let command = 42
        static let bytes = 48
        static let structSize = 80
    }

    enum Command: UInt8 {
        case readKey = 5
        case writeKey = 6
        case keyAtIndex = 8
        case keyInfo = 9
    }

    /// The `data32` field, which carries the index for `keyAtIndex`.
    private static let indexOffset = 44

    /// The SMC user client's one method: "handle this struct".
    private static let kernelIndexSMC: UInt32 = 2

    /// Nil when there's no AppleSMC service or it can't be opened.
    public init?() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var connection: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == kIOReturnSuccess else { return nil }
        self.connection = connection
    }

    deinit {
        if connection != 0 { IOServiceClose(connection) }
    }

    public func keyInfo(_ key: String) throws(SMCError) -> SMCKeyInfo {
        lock.lock()
        defer { lock.unlock() }
        return try lockedKeyInfo(key)
    }

    public func read(_ key: String) throws(SMCError) -> (info: SMCKeyInfo, bytes: [UInt8]) {
        lock.lock()
        defer { lock.unlock() }
        let info = try lockedKeyInfo(key)
        var request = Self.emptyStruct()
        Self.put(SMCCodec.fourCharCode(key), into: &request, at: Offset.key)
        Self.put(UInt32(info.size), into: &request, at: Offset.dataSize)
        request[Offset.command] = Command.readKey.rawValue
        let reply = try call(request)
        return (info, Array(reply[Offset.bytes..<(Offset.bytes + info.size)]))
    }

    public func write(_ key: String, bytes: [UInt8]) throws(SMCError) {
        lock.lock()
        defer { lock.unlock() }
        let info = try lockedKeyInfo(key)
        guard bytes.count == info.size else { throw .badSize }
        var request = Self.emptyStruct()
        Self.put(SMCCodec.fourCharCode(key), into: &request, at: Offset.key)
        Self.put(UInt32(info.size), into: &request, at: Offset.dataSize)
        request[Offset.command] = Command.writeKey.rawValue
        for (index, byte) in bytes.enumerated() {
            request[Offset.bytes + index] = byte
        }
        _ = try call(request)
    }

    /// Every key the SMC has, in its own order. Thousands of calls, so read
    /// once and cache: sensor names differ by Mac and aren't documented.
    public func allKeys() -> [String] {
        guard let raw = try? read("#KEY"),
              let count = SMCCodec.decode(type: raw.info.type, bytes: raw.bytes),
              count > 0 else { return [] }
        lock.lock()
        defer { lock.unlock() }
        let total = UInt32(min(count, 10_000))
        var keys: [String] = []
        keys.reserveCapacity(Int(total))
        for index in 0..<total {
            var request = Self.emptyStruct()
            Self.put(index, into: &request, at: Self.indexOffset)
            request[Offset.command] = Command.keyAtIndex.rawValue
            guard let reply = try? call(request) else { continue }
            keys.append(SMCCodec.fourCharString(Self.get(reply, at: Offset.key)))
        }
        return keys
    }

    private func lockedKeyInfo(_ key: String) throws(SMCError) -> SMCKeyInfo {
        if let cached = infoCache[key] { return cached }
        var request = Self.emptyStruct()
        Self.put(SMCCodec.fourCharCode(key), into: &request, at: Offset.key)
        request[Offset.command] = Command.keyInfo.rawValue
        let reply = try call(request)
        let size = Int(Self.get(reply, at: Offset.dataSize))
        guard size > 0, size <= 32 else { throw .badSize }
        let info = SMCKeyInfo(
            size: size,
            type: SMCCodec.fourCharString(Self.get(reply, at: Offset.dataType)),
            attributes: reply[Offset.dataAttributes]
        )
        infoCache[key] = info
        return info
    }

    private func call(_ input: [UInt8]) throws(SMCError) -> [UInt8] {
        guard connection != 0 else { throw .unavailable }
        var input = input
        var output = Self.emptyStruct()
        var outputSize = Offset.structSize
        let status = input.withUnsafeMutableBytes { inputBytes in
            output.withUnsafeMutableBytes { outputBytes in
                IOConnectCallStructMethod(
                    connection,
                    Self.kernelIndexSMC,
                    inputBytes.baseAddress,
                    Offset.structSize,
                    outputBytes.baseAddress,
                    &outputSize
                )
            }
        }
        guard status == kIOReturnSuccess else { throw .io(status) }
        guard output[Offset.result] == 0 else { throw .smc(output[Offset.result]) }
        return output
    }

    private static func emptyStruct() -> [UInt8] {
        [UInt8](repeating: 0, count: Offset.structSize)
    }

    /// The struct's integers are in the CPU's own byte order, as C lays them.
    private static func put(_ value: UInt32, into buffer: inout [UInt8], at offset: Int) {
        withUnsafeBytes(of: value) { raw in
            for index in 0..<4 { buffer[offset + index] = raw[index] }
        }
    }

    private static func get(_ buffer: [UInt8], at offset: Int) -> UInt32 {
        var value: UInt32 = 0
        withUnsafeMutableBytes(of: &value) { raw in
            for index in 0..<4 { raw[index] = buffer[offset + index] }
        }
        return value
    }
}
