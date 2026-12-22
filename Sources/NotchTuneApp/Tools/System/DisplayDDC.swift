// Ported from Vorssaint (Sources/Vorssaint/Services/Display/BrightnessSupport.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import Foundation

/// DDC/CI, the protocol a monitor's own buttons use: packets, replies and
/// scaling. No I/O, so every byte is testable.
enum DisplayDDC {
    static let luminance: UInt8 = 0x10
    static let speakerVolume: UInt8 = 0x62
    /// The 7-bit I2C address monitors listen on, and the host's own.
    static let chipAddress: UInt32 = 0x37
    static let dataAddress: UInt32 = 0x51
    /// The HDMI port of some Macs is a DisplayPort converter that accepts
    /// writes to the standard address and passes none of them on; the
    /// monitor behind it answers here instead.
    static let hdmiConverterAddress: UInt32 = 0xB7
    static let hdmiConverterClass = "AppleDCPMCDP29XX"
    static let replyLength = 11

    // Monitors lose transactions that arrive back to back: every write waits
    // first, reads settle longer, and whole commands stay 50 ms apart. Some
    // drop their signal until power cycled when a slider streams faster.
    static let writePause = 0.010
    static let readPause = 0.050
    static let retryPause = 0.020
    static let commandInterval = 0.050
    static let attempts = 5

    static func address(providerClass: String?) -> UInt32 {
        providerClass == hdmiConverterClass ? hdmiConverterAddress : chipAddress
    }

    /// The checksum covers the destination and source addresses too:
    /// monitors that check it replay their previous reply otherwise.
    static func packet(_ payload: [UInt8]) -> [UInt8] {
        var bytes = [UInt8(0x80 | (payload.count + 1)), UInt8(payload.count)] + payload
        bytes.append(bytes.reduce(UInt8(chipAddress << 1) ^ UInt8(dataAddress)) { $0 ^ $1 })
        return bytes
    }

    static func writePacket(_ code: UInt8, value: UInt16) -> [UInt8] {
        packet([code, UInt8(value >> 8), UInt8(value & 0xFF)])
    }

    static func readPacket(_ code: UInt8) -> [UInt8] { packet([code]) }

    /// Some monitors fall one reply behind and hand back the previous
    /// request's answer, so the code has to match as well as the checksum.
    static func parse(_ reply: [UInt8], code: UInt8) -> (current: UInt16, maximum: UInt16)? {
        guard reply.count >= replyLength else { return nil }
        let checksum = reply.dropLast().reduce(UInt8(0x50)) { $0 ^ $1 }
        guard checksum == reply.last, reply[2] == 0x02, reply[3] == 0, reply[4] == code else { return nil }
        return (UInt16(reply[8]) << 8 | UInt16(reply[9]), UInt16(reply[6]) << 8 | UInt16(reply[7]))
    }

    /// How long the next command must still wait after the last one.
    static func commandDelay(now: TimeInterval, last: TimeInterval?) -> TimeInterval {
        guard let last, last <= now else { return 0 }
        return max(0, commandInterval - (now - last))
    }

    /// A monitor that reports no range still takes writes: assume 0–100.
    static func ceiling(_ maximum: UInt16) -> UInt16 { maximum > 0 ? maximum : 100 }

    static func level(_ current: UInt16, maximum: UInt16) -> Double {
        min(1, Double(current) / Double(ceiling(maximum)))
    }

    static func value(_ level: Double, maximum: UInt16) -> UInt16 {
        UInt16((clamp(level) * Double(ceiling(maximum))).rounded())
    }

    static func clamp(_ level: Double) -> Double {
        level.isFinite ? min(max(level, 0), 1) : 0
    }

    // MARK: Which I2C service belongs to which monitor

    /// What CoreDisplay knows about a display.
    struct DisplayIdentity: Sendable {
        var vendorID: Int64?
        var productID: Int64?
        var weekOfManufacture: Int64?
        var yearOfManufacture: Int64?
        var horizontalSize: Int64?
        var verticalSize: Int64?
        var location: String?
        var productName: String?
        var serialNumber: Int64?
    }

    /// What the I/O registry says about an external video service.
    struct ServiceIdentity: Sendable {
        var edidUUID = ""
        var location = ""
        var productName = ""
        var serialNumber: Int64 = 0
    }

    /// The EDID UUID holds identity fields at fixed places; each that matches
    /// scores a point, and the same registry path decides on its own.
    static func score(_ service: ServiceIdentity, _ display: DisplayIdentity, requiresIdentity: Bool = false) -> Int {
        var score = 0
        func chunk(_ location: Int) -> String { String(service.edidUUID.prefix(location + 4).suffix(4)) }
        func matches(_ key: String, _ location: Int) -> Bool { key != "0000" && key == chunk(location) }

        if let vendor = display.vendorID, matches(String(format: "%04X", UInt16(clamping: vendor)), 0) { score += 1 }
        if let product = display.productID {
            let value = UInt16(clamping: product)
            if matches(String(format: "%02X%02X", UInt8(value & 0xFF), UInt8(value >> 8)), 4) { score += 1 }
        }
        let sameProduct = score == 2
        let sameLocation = !service.location.isEmpty && service.location == display.location
        let sameName = !service.productName.isEmpty && service.productName.lowercased() == display.productName?.lowercased()
        if serialsConflict(service, display) { return 0 }
        if requiresIdentity, !(sameLocation || sameProduct || sameName) { return 0 }

        if let week = display.weekOfManufacture, let year = display.yearOfManufacture, year >= 1990,
           matches(String(format: "%02X%02X", UInt8(clamping: week), UInt8(clamping: year - 1990)), 19) { score += 1 }
        if let width = display.horizontalSize, let height = display.verticalSize,
           matches(String(format: "%02X%02X", UInt8(clamping: width / 10), UInt8(clamping: height / 10)), 30) { score += 1 }
        if sameLocation { score += 10 }
        if sameName { score += 1 }
        if service.serialNumber != 0, service.serialNumber == display.serialNumber { score += 1 }
        return score
    }

    private static func serialsConflict(_ service: ServiceIdentity, _ display: DisplayIdentity) -> Bool {
        guard let serial = display.serialNumber, serial != 0, service.serialNumber != 0 else { return false }
        return serial != service.serialNumber
    }

    /// Display index → service index. A tie is left unassigned (two identical
    /// monitors must not move each other's brightness) unless another display
    /// claiming its own service settles it.
    static func assign(displays: [DisplayIdentity], services: [ServiceIdentity]) -> [Int: Int] {
        if displays.count == 1, services.count == 1 {
            return serialsConflict(services[0], displays[0]) ? [:] : [0: 0]
        }
        let scores = displays.indices.flatMap { display in
            services.indices.map { service in
                (display: display, service: service,
                 score: score(services[service], displays[display], requiresIdentity: displays.count > 1))
            }
        }
        var remaining = scores.filter { pair in
            pair.score > 0 && !scores.contains { $0.service == pair.service && $0.score > pair.score }
        }
        var result: [Int: Int] = [:]
        while let match = remaining.first(where: { pair in
            !remaining.contains { other in
                (other.service == pair.service && other.display != pair.display)
                    || (other.display == pair.display && other.service != pair.service && other.score >= pair.score)
            }
        }) {
            result[match.display] = match.service
            remaining.removeAll { $0.display == match.display || $0.service == match.service }
        }
        return result
    }
}
