import Foundation
import IOKit

/// Reads keys from the System Management Controller through the AppleSMC
/// user client (no entitlement or permission needed to read). Used for fan
/// speeds everywhere and for the CPU temperature on Intel Macs.
///
/// The SMC speaks one fixed 80-byte struct (`SMCParamStruct` in the open
/// smcFanControl sources). It's built byte by byte at the C offsets rather
/// than as a Swift struct, whose layout Swift doesn't promise to match.
final class SMCReader: @unchecked Sendable {
    private var connection: io_connect_t = 0
    private let lock = NSLock()

    private enum Offset {
        static let key = 0
        static let dataSize = 28
        static let dataType = 32
        static let result = 40
        static let command = 42
        static let bytes = 48
        static let structSize = 80
    }

    private enum Command: UInt8 {
        case readKey = 5
        case keyInfo = 9
    }

    /// The SMC user client's one method: "handle this struct".
    private static let kernelIndexSMC: UInt32 = 2

    /// Nil when there's no AppleSMC service or it can't be opened.
    init?() {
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

    /// The key's value as a number, or nil when the key doesn't exist or
    /// its type isn't one `SystemMetricsMath.decodeSMC` understands.
    func value(_ key: String) -> Double? {
        guard let raw = read(key) else { return nil }
        return SystemMetricsMath.decodeSMC(type: raw.type, bytes: raw.bytes)
    }

    /// The key's raw bytes and four-character data type.
    func read(_ key: String) -> (type: String, bytes: [UInt8])? {
        lock.lock()
        defer { lock.unlock() }
        let code = SystemMetricsMath.fourCharCode(key)

        var info = Self.emptyStruct()
        Self.put(code, into: &info, at: Offset.key)
        info[Offset.command] = Command.keyInfo.rawValue
        guard let infoReply = call(info), infoReply[Offset.result] == 0 else { return nil }
        let size = Self.get(infoReply, at: Offset.dataSize)
        let type = Self.get(infoReply, at: Offset.dataType)
        guard size > 0, size <= 32 else { return nil }

        var request = Self.emptyStruct()
        Self.put(code, into: &request, at: Offset.key)
        Self.put(size, into: &request, at: Offset.dataSize)
        request[Offset.command] = Command.readKey.rawValue
        guard let reply = call(request), reply[Offset.result] == 0 else { return nil }
        let bytes = Array(reply[Offset.bytes..<(Offset.bytes + Int(size))])
        return (SystemMetricsMath.fourCharString(type), bytes)
    }

    private func call(_ input: [UInt8]) -> [UInt8]? {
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
        return status == kIOReturnSuccess ? output : nil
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

    // MARK: Fans

    /// Every fan's current, minimum and maximum speed. Fanless Macs (and
    /// Macs whose SMC hides the keys) give an empty list.
    func fans() -> [FanReading] {
        guard let count = value("FNum"), count >= 1 else { return [] }
        return (0..<min(Int(count), 8)).compactMap { index in
            guard let rpm = value("F\(index)Ac") else { return nil }
            return FanReading(
                index: index,
                rpm: max(0, rpm),
                minRPM: value("F\(index)Mn") ?? 0,
                maxRPM: value("F\(index)Mx") ?? 0
            )
        }
    }

    /// Intel's CPU proximity / die sensors; Apple Silicon reads its
    /// temperature from HID sensors instead.
    func intelCPUCelsius() -> Double? {
        for key in ["TC0P", "TC0D", "TC0E", "TC0F"] {
            if let value = value(key), SystemMetricsMath.isPlausibleCelsius(value) {
                return value
            }
        }
        return nil
    }
}
