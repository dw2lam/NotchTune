// Ported from Vorssaint (Sources/Vorssaint/Services/Display/BrightnessService.swift), GPL-3.0-or-later.
// Copyright (C) 2026 Vorssaint. Modified for NotchTune.

import CoreGraphics
import Foundation
import IOKit
import IOKit.graphics

/// One display, as the card shows it.
struct DisplayReading: Equatable, Identifiable, Sendable {
    enum Method: Equatable, Sendable {
        /// macOS's own backlight control: built-in panels, Apple displays.
        case system
        /// DDC/CI, over the monitor's cable.
        case ddc
        /// The picture is darkened, for a monitor that takes no commands.
        case software
        case unsupported
    }

    let id: UInt32
    var name: String
    var isBuiltIn = false
    var method: Method
    /// 0…1; nil when the display takes a level but won't say what it is.
    var level: Double?
    /// The monitor's own speakers, 0…1; nil without any.
    var volume: Double?

    var isAdjustable: Bool { method != .unsupported }
}

/// The displays themselves. Every call may block for a while and is made on
/// one serial queue; tests use a fake.
protocol DisplayHardware: Sendable {
    func scan(names: [UInt32: String], dimsUnsupported: Bool, readsVolume: Bool) -> [DisplayReading]
    func level(of id: UInt32) -> Double?
    /// `glides` takes a moment over it, where macOS itself would.
    @discardableResult func setLevel(_ level: Double, of id: UInt32, glides: Bool) -> Bool
    @discardableResult func setVolume(_ volume: Double, of id: UInt32) -> Bool
    /// Displays came or went: look for their services again.
    func forgetConnections()
    /// macOS resets the picture's curve on wake and reconnection.
    func reapplyDimming()
    func restoreDimming()
    func sleepDisplays()
}

final class LiveDisplayHardware: DisplayHardware, @unchecked Sendable {
    private struct Route {
        var fingerprint: String
        var method: DisplayReading.Method
        var service: CFTypeRef?
        var address: UInt32 = DisplayDDC.chipAddress
        var maximum: UInt16 = 100
        var answers = false
        var volumeMaximum: UInt16?
    }

    private struct Curve {
        var red: [CGGammaValue], green: [CGGammaValue], blue: [CGGammaValue]
        var count: UInt32
        var fingerprint: String
    }

    // Touched only on the caller's serial queue, apart from the curves.
    private var routes: [UInt32: Route] = [:]
    private var lastCommand: [UInt32: TimeInterval] = [:]
    /// The last level given to a monitor that never answers.
    private var lastLevel: [String: Double] = [:]

    private let curveLock = NSLock()
    private var curves: [UInt32: Curve] = [:]
    private var dimmed: [UInt32: Double] = [:]

    /// Software dimming stops here, so a screen is never lost to black.
    static let dimmingFloor = 0.15

    // MARK: Reading

    func scan(names: [UInt32: String], dimsUnsupported: Bool, readsVolume: Bool) -> [DisplayReading] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(16, &ids, &count) == .success else { return [] }

        var readings: [DisplayReading] = []
        var unresolved: [(index: Int, identity: DisplayDDC.DisplayIdentity)] = []
        var identities: [DisplayDDC.DisplayIdentity] = []
        for id in ids.prefix(Int(count)) {
            let info = DisplaySymbols.info(id)
            if info["kCGDisplayIsVirtualDevice"] as? Bool ?? false || info["kCGDisplayIsAirPlay"] as? Bool ?? false { continue }
            let fingerprint = Self.fingerprint(id)
            if routes[id]?.fingerprint != fingerprint { routes[id] = nil }
            var reading = DisplayReading(
                id: id, name: names[id] ?? Self.productName(info) ?? "Display",
                isBuiltIn: CGDisplayIsBuiltin(id) != 0, method: .unsupported
            )
            // A sleeping panel answers zero, whatever it is set to.
            if CGDisplayIsAsleep(id) == 0, let level = DisplaySymbols.systemLevel(id) {
                reading.method = .system
                reading.level = level
                if routes[id]?.method != .system { routes[id] = Route(fingerprint: fingerprint, method: .system) }
            } else if !reading.isBuiltIn {
                let identity = Self.identity(info)
                identities.append(identity)
                if routes[id] == nil { unresolved.append((readings.count, identity)) }
            }
            readings.append(reading)
        }

        // The registry is walked once per connection, not once per look.
        if !unresolved.isEmpty {
            let services = DisplaySymbols.hasDDC ? Self.externalServices() : []
            let assigned = DisplayDDC.assign(displays: unresolved.map(\.identity), services: services.map(\.identity))
            for (position, candidate) in unresolved.enumerated() {
                let id = readings[candidate.index].id
                var route = Route(fingerprint: Self.fingerprint(id), method: .unsupported)
                if let match = assigned[position] {
                    route.method = .ddc
                    route.service = services[match].service
                    route.address = services[match].address
                }
                routes[id] = route
            }
        }

        for index in readings.indices where readings[index].method == .unsupported {
            let id = readings[index].id
            guard var route = routes[id] else { continue }
            // Asked again even after it refused: it may have been waking up.
            if route.service != nil { probe(id, &route, readsVolume: readsVolume, into: &readings[index]) }
            if route.method == .ddc {
                curveLock.withLock { if dimmed[id] != nil { restoreCurve(id) } }
            } else {
                route.method = dimsUnsupported ? .software : .unsupported
                readings[index].method = route.method
                readings[index].level = dimsUnsupported ? curveLock.withLock { dimmed[id] ?? 1 } : nil
            }
            routes[id] = route
        }
        return readings.sorted { ($0.isBuiltIn ? 0 : 1, $0.id) < ($1.isBuiltIn ? 0 : 1, $1.id) }
    }

    private func probe(_ id: UInt32, _ route: inout Route, readsVolume: Bool, into reading: inout DisplayReading) {
        switch read(DisplayDDC.luminance, id, route) {
        case let .replied(current, maximum):
            route.maximum = DisplayDDC.ceiling(maximum)
            route.answers = true
            reading.level = DisplayDDC.level(current, maximum: maximum)
        case .silent:
            reading.level = lastLevel[route.fingerprint]
        case .refused:
            // Adapters and TVs that reject every write carry no commands.
            route.method = .unsupported
            return
        }
        route.method = .ddc
        reading.method = .ddc
        // Speakers only count when they report a range: a monitor with none
        // still answers, with an empty one.
        if readsVolume, route.answers, case let .replied(current, maximum) = read(DisplayDDC.speakerVolume, id, route), maximum > 0 {
            route.volumeMaximum = maximum
            reading.volume = DisplayDDC.level(current, maximum: maximum)
        }
    }

    func level(of id: UInt32) -> Double? {
        guard let route = routes[id], route.fingerprint == Self.fingerprint(id) else { return nil }
        switch route.method {
        case .system: return CGDisplayIsAsleep(id) == 0 ? DisplaySymbols.systemLevel(id) : nil
        case .ddc:
            guard route.answers, case let .replied(current, maximum) = read(DisplayDDC.luminance, id, route) else {
                return lastLevel[route.fingerprint]
            }
            return DisplayDDC.level(current, maximum: maximum)
        case .software: return curveLock.withLock { dimmed[id] ?? 1 }
        case .unsupported: return nil
        }
    }

    // MARK: Writing

    func setLevel(_ level: Double, of id: UInt32, glides: Bool) -> Bool {
        // A display number can be reused by another monitor.
        guard let route = routes[id], route.fingerprint == Self.fingerprint(id) else { return false }
        let level = DisplayDDC.clamp(level)
        switch route.method {
        case .system:
            if glides, let now = DisplaySymbols.systemLevel(id) { glide(id, from: now, to: level) }
            return DisplaySymbols.setBrightness?(id, Float(level)) == 0
        case .ddc:
            lastLevel[route.fingerprint] = level
            return write(DisplayDDC.luminance, DisplayDDC.value(level, maximum: route.maximum), id, route)
        case .software: return dim(id, to: level)
        case .unsupported: return false
        }
    }

    /// All but the last of the way: five frames, over before a held key
    /// repeats, so the light swells instead of jumping.
    private func glide(_ id: UInt32, from start: Double, to end: Double) {
        guard abs(end - start) > 0.01 else { return }
        for frame in 1..<Self.glideFrames {
            let part = Double(frame) / Double(Self.glideFrames)
            _ = DisplaySymbols.setBrightness?(id, Float(start + (end - start) * part * (2 - part)))
            Thread.sleep(forTimeInterval: 0.008)
        }
    }

    private static let glideFrames = 6

    func setVolume(_ volume: Double, of id: UInt32) -> Bool {
        guard let route = routes[id], let maximum = route.volumeMaximum, route.fingerprint == Self.fingerprint(id) else { return false }
        return write(DisplayDDC.speakerVolume, DisplayDDC.value(volume, maximum: maximum), id, route)
    }

    func forgetConnections() { routes = [:] }

    func sleepDisplays() {
        _ = try? TimedProcess.run("/usr/bin/pmset", arguments: ["displaysleepnow"], timeout: 5)
    }

    // MARK: Darkening the picture

    private func dim(_ id: UInt32, to level: Double) -> Bool {
        curveLock.withLock {
            let fingerprint = Self.fingerprint(id)
            // Read only while the screen shows its own curve: a dimmed one
            // read back would darken it again each time.
            if dimmed[id] == nil || curves[id]?.fingerprint != fingerprint {
                curves[id] = Self.curve(id, fingerprint)
            }
            guard let curve = curves[id] else { return false }
            let factor = Float(max(level, Self.dimmingFloor))
            let applied = CGSetDisplayTransferByTable(
                id, curve.count, curve.red.map { $0 * factor }, curve.green.map { $0 * factor }, curve.blue.map { $0 * factor }
            ) == .success
            if applied { dimmed[id] = factor < 0.999 ? Double(factor) : nil }
            return applied
        }
    }

    func reapplyDimming() {
        let wanted = curveLock.withLock { dimmed }
        for (id, level) in wanted where CGDisplayIsOnline(id) != 0 { _ = dim(id, to: level) }
    }

    func restoreDimming() {
        curveLock.withLock {
            for id in Array(dimmed.keys) { restoreCurve(id) }
            curves = [:]
        }
    }

    /// Call with the lock held.
    private func restoreCurve(_ id: UInt32) {
        dimmed[id] = nil
        guard let curve = curves.removeValue(forKey: id), curve.fingerprint == Self.fingerprint(id) else { return }
        CGSetDisplayTransferByTable(id, curve.count, curve.red, curve.green, curve.blue)
    }

    private static func curve(_ id: UInt32, _ fingerprint: String) -> Curve? {
        let capacity = 256
        var red = [CGGammaValue](repeating: 0, count: capacity), green = red, blue = red
        var count: UInt32 = 0
        guard CGGetDisplayTransferByTable(id, UInt32(capacity), &red, &green, &blue, &count) == .success, count > 0 else { return nil }
        return Curve(red: red, green: green, blue: blue, count: min(count, UInt32(capacity)), fingerprint: fingerprint)
    }

    // MARK: DDC transactions

    private enum Reply {
        case replied(current: UInt16, maximum: UInt16)
        /// Takes writes and never answers.
        case silent
        case refused
    }

    private func pace(_ id: UInt32) {
        let delay = DisplayDDC.commandDelay(now: ProcessInfo.processInfo.systemUptime, last: lastCommand[id])
        if delay > 0 { Thread.sleep(forTimeInterval: delay) }
    }

    private func read(_ code: UInt8, _ id: UInt32, _ route: Route) -> Reply {
        guard let write = DisplaySymbols.writeI2C, let read = DisplaySymbols.readI2C, let service = route.service else { return .refused }
        pace(id)
        defer { lastCommand[id] = ProcessInfo.processInfo.systemUptime }
        var request = DisplayDDC.readPacket(code)
        var accepted = false
        for attempt in 0..<DisplayDDC.attempts {
            if attempt > 0 { Thread.sleep(forTimeInterval: DisplayDDC.retryPause) }
            var sent = false
            // Some answer only a second request close behind the first, so
            // the last attempt sends two.
            for _ in 0..<(attempt == DisplayDDC.attempts - 1 ? 2 : 1) {
                Thread.sleep(forTimeInterval: DisplayDDC.writePause)
                if write(service, route.address, DisplayDDC.dataAddress, &request, UInt32(request.count)) == KERN_SUCCESS { sent = true }
            }
            accepted = accepted || sent
            guard sent else { continue }
            Thread.sleep(forTimeInterval: DisplayDDC.readPause)
            var reply = [UInt8](repeating: 0, count: DisplayDDC.replyLength)
            if read(service, route.address, 0, &reply, UInt32(reply.count)) == KERN_SUCCESS,
               let parsed = DisplayDDC.parse(reply, code: code) {
                return .replied(current: parsed.current, maximum: parsed.maximum)
            }
        }
        return accepted ? .silent : .refused
    }

    private func write(_ code: UInt8, _ value: UInt16, _ id: UInt32, _ route: Route) -> Bool {
        guard let write = DisplaySymbols.writeI2C, let service = route.service else { return false }
        pace(id)
        defer { lastCommand[id] = ProcessInfo.processInfo.systemUptime }
        var packet = DisplayDDC.writePacket(code, value: value)
        for attempt in 0..<DisplayDDC.attempts {
            if attempt > 0 { Thread.sleep(forTimeInterval: DisplayDDC.retryPause) }
            var accepted = false
            for _ in 0..<2 {
                Thread.sleep(forTimeInterval: DisplayDDC.writePause)
                accepted = write(service, route.address, DisplayDDC.dataAddress, &packet, UInt32(packet.count)) == KERN_SUCCESS || accepted
            }
            if accepted { return true }
        }
        return false
    }

    // MARK: Identity

    private static func fingerprint(_ id: UInt32) -> String {
        "\(CGDisplayVendorNumber(id)):\(CGDisplayModelNumber(id)):\(CGDisplaySerialNumber(id))"
    }

    private static func productName(_ info: [String: Any]) -> String? {
        guard let names = info["DisplayProductName"] as? [String: String] else { return nil }
        return names["en_US"] ?? names.first?.value
    }

    private static func identity(_ info: [String: Any]) -> DisplayDDC.DisplayIdentity {
        func number(_ key: String) -> Int64? { (info[key] as? NSNumber)?.int64Value }
        return DisplayDDC.DisplayIdentity(
            vendorID: number(kDisplayVendorID), productID: number(kDisplayProductID),
            weekOfManufacture: number(kDisplayWeekOfManufacture), yearOfManufacture: number(kDisplayYearOfManufacture),
            horizontalSize: number(kDisplayHorizontalImageSize), verticalSize: number(kDisplayVerticalImageSize),
            location: info[kIODisplayLocationKey] as? String, productName: productName(info),
            serialNumber: number(kDisplaySerialNumber)
        )
    }

    /// Each external monitor is a framebuffer entry (who it is) followed by
    /// its video service (where its I2C bus is). Only services marked
    /// External take DDC.
    private static func externalServices() -> [(identity: DisplayDDC.ServiceIdentity, service: CFTypeRef, address: UInt32)] {
        guard let create = DisplaySymbols.createService else { return [] }
        var iterator = io_iterator_t()
        guard IORegistryCreateIterator(kIOMainPortDefault, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively), &iterator) == KERN_SUCCESS
        else { return [] }
        defer { IOObjectRelease(iterator) }
        func property(_ entry: io_service_t, _ key: String) -> Any? {
            IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        }
        var results: [(DisplayDDC.ServiceIdentity, CFTypeRef, UInt32)] = []
        var pending = DisplayDDC.ServiceIdentity()
        while case let entry = IOIteratorNext(iterator), entry != IO_OBJECT_NULL {
            defer { IOObjectRelease(entry) }
            var buffer = [CChar](repeating: 0, count: 128)
            guard IORegistryEntryGetName(entry, &buffer) == KERN_SUCCESS else { continue }
            let name = text(buffer)
            if name.contains("AppleCLCD2") || name.contains("IOMobileFramebufferShim") {
                pending = DisplayDDC.ServiceIdentity()
                pending.edidUUID = property(entry, "EDID UUID") as? String ?? ""
                var path = [CChar](repeating: 0, count: 512)
                if IORegistryEntryGetPath(entry, kIOServicePlane, &path) == KERN_SUCCESS { pending.location = text(path) }
                if let product = (property(entry, "DisplayAttributes") as? [String: Any])?["ProductAttributes"] as? [String: Any] {
                    pending.productName = product["ProductName"] as? String ?? ""
                    pending.serialNumber = (product["SerialNumber"] as? NSNumber)?.int64Value ?? 0
                }
            } else if name == "DCPAVServiceProxy", property(entry, "Location") as? String == "External",
                      let service = create(kCFAllocatorDefault, entry)?.takeRetainedValue() {
                let provider = IORegistryEntrySearchCFProperty(
                    entry, kIOServicePlane, "EPICProviderClass" as CFString, kCFAllocatorDefault,
                    IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
                ) as? String
                results.append((pending, service, DisplayDDC.address(providerClass: provider)))
            }
        }
        return results
    }

    private static func text(_ buffer: [CChar]) -> String {
        String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}

/// Brightness has no public API. Each call is looked up at run time; one
/// that's missing (Intel Macs have no video services) means "not supported".
private enum DisplaySymbols {
    typealias GetLevel = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    typealias SetLevel = @convention(c) (UInt32, Float) -> Int32
    typealias CreateInfo = @convention(c) (UInt32) -> Unmanaged<CFDictionary>?
    typealias CreateService = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
    typealias Transfer = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn

    private static let displayServices = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
    private static let coreDisplay = "/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay"

    static let getBrightness: GetLevel? = symbol(displayServices, "DisplayServicesGetBrightness")
    static let setBrightness: SetLevel? = symbol(displayServices, "DisplayServicesSetBrightness")
    static let createInfo: CreateInfo? = symbol(coreDisplay, "CoreDisplay_DisplayCreateInfoDictionary")
    static let createService: CreateService? = symbol(coreDisplay, "IOAVServiceCreateWithService")
    static let writeI2C: Transfer? = symbol(coreDisplay, "IOAVServiceWriteI2C")
    static let readI2C: Transfer? = symbol(coreDisplay, "IOAVServiceReadI2C")

    static var hasDDC: Bool { createService != nil && writeI2C != nil && readI2C != nil }

    static func systemLevel(_ id: UInt32) -> Double? {
        var level: Float = -1
        guard setBrightness != nil, getBrightness?(id, &level) == 0, (0...1).contains(level) else { return nil }
        return Double(level)
    }

    static func info(_ id: UInt32) -> [String: Any] {
        createInfo?(id)?.takeRetainedValue() as? [String: Any] ?? [:]
    }

    private static func symbol<T>(_ path: String, _ name: String) -> T? {
        guard let handle = dlopen(path, RTLD_LAZY), let pointer = dlsym(handle, name) else { return nil }
        return unsafeBitCast(pointer, to: T.self)
    }
}
