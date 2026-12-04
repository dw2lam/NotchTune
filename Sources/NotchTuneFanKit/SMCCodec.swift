import Foundation

/// SMC value encoding, by four-character data type. Apple Silicon (and T2
/// Intel Macs) store fan speeds as little-endian IEEE `flt ` floats; older
/// Intel Macs as `fpe2`, big-endian unsigned 14.2 fixed point. Integers
/// (`ui8 `, `ui16`, `ui32`) are big-endian.
public enum SMCCodec {
    public static func decode(type: String, bytes: [UInt8]) -> Double? {
        func bigEndian16() -> UInt16? {
            guard bytes.count >= 2 else { return nil }
            return UInt16(bytes[0]) << 8 | UInt16(bytes[1])
        }
        switch type {
        case "fpe2":
            return bigEndian16().map { Double($0) / 4 }
        case "sp78":
            return bigEndian16().map { Double(Int16(bitPattern: $0)) / 256 }
        case "flt ":
            guard bytes.count >= 4 else { return nil }
            let bits = UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24
            let value = Double(Float(bitPattern: bits))
            return value.isFinite ? value : nil
        case "ui8 ", "flag":
            return bytes.first.map { Double($0) }
        case "ui16":
            return bigEndian16().map { Double($0) }
        case "ui32":
            guard bytes.count >= 4 else { return nil }
            return Double(UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16 | UInt32(bytes[2]) << 8 | UInt32(bytes[3]))
        default:
            return nil
        }
    }

    /// `value` as `size` bytes of `type`, or nil for a type that can't hold
    /// it (negative or out-of-range integers, unknown types). Fixed point
    /// rounds to the nearest step.
    public static func encode(_ value: Double, type: String, size: Int) -> [UInt8]? {
        guard value.isFinite else { return nil }
        var bytes: [UInt8]
        switch type {
        case "flt ":
            let bits = Float(value).bitPattern
            bytes = [0, 8, 16, 24].map { UInt8(truncatingIfNeeded: bits >> UInt32($0)) }
        case "fpe2":
            let raw = (value * 4).rounded()
            guard raw >= 0, raw <= Double(UInt16.max) else { return nil }
            let word = UInt16(raw)
            bytes = [UInt8(word >> 8), UInt8(word & 0xFF)]
        case "ui8 ", "flag":
            guard let byte = UInt8(exactly: value.rounded()) else { return nil }
            bytes = [byte]
        case "ui16":
            guard let word = UInt16(exactly: value.rounded()) else { return nil }
            bytes = [UInt8(word >> 8), UInt8(word & 0xFF)]
        case "ui32":
            guard let word = UInt32(exactly: value.rounded()) else { return nil }
            bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: word >> UInt32($0)) }
        default:
            return nil
        }
        guard bytes.count <= size else { return nil }
        // Pad to the key's size (a ui8 flag stored in a wider slot).
        return bytes + [UInt8](repeating: 0, count: size - bytes.count)
    }

    /// A four-character SMC key ("F0Ac") as the 32-bit code the SMC expects.
    public static func fourCharCode(_ key: String) -> UInt32 {
        key.utf8.prefix(4).reduce(0) { $0 << 8 | UInt32($1) }
    }

    /// The reverse, for data types the SMC hands back.
    public static func fourCharString(_ code: UInt32) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: code >> UInt32($0)) }
        return String(decoding: bytes, as: UTF8.self)
    }
}
