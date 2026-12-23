import CoreWLAN
import Darwin
import Foundation
import IOKit.ps
import SystemConfiguration

/// One fast round of readings (taken every second while the tab is open).
struct VitalsSample: Sendable, Equatable {
    var cpu: CPUTicks?
    var memory: MemoryReading?
    var network: NetworkCounters?
    /// Seconds since boot when the sample was taken, for rates.
    var takenAt: TimeInterval
    var gpu: GPUReading? = nil
}

/// Where the System tab's numbers come from. The real one makes syscalls;
/// tests swap in a fake. Every call may block briefly, so the sampler makes
/// them off the main actor.
///
/// `demand` says which parts the Vitals tab shows; the rest are skipped
/// (left nil or empty), so a hidden widget costs nothing.
protocol SystemMetricsReading: Sendable {
    func readVitals(_ demand: SystemMetricsDemand) -> VitalsSample
    func readThermal(_ demand: SystemMetricsDemand) -> ThermalReading
    func readVolumes() -> [VolumeReading]
    /// Nil on Macs without a battery.
    func readBattery() -> BatteryReading?
    /// Live watts and the battery's temperature; nil without a battery.
    func readBatteryPower() -> BatteryPower?
    /// The same without the temperature, whose sensors take a while to open.
    func readChargingPower() -> BatteryPower?
    func readNetworkDetails(_ demand: SystemMetricsDemand) -> NetworkDetails
    func readBootTime() -> Date?
}

extension SystemMetricsReading {
    /// Everything (the fan controller's temperature reads, probes).
    func readVitals() -> VitalsSample { readVitals(.all) }
    func readThermal() -> ThermalReading { readThermal(.all) }
    func readNetworkDetails() -> NetworkDetails { readNetworkDetails(.all) }
    func readBatteryPower() -> BatteryPower? { nil }
    func readChargingPower() -> BatteryPower? { nil }
}

/// Reads everything from public, permission-free system calls (plus the SMC
/// and HID sensor SPI for temperatures and fans). Nothing here touches the
/// network or asks the user for anything.
final class SystemMetricsReader: SystemMetricsReading, @unchecked Sendable {
    private let lock = NSLock()
    /// Opened on first use and kept: opening the SMC or the HID event system
    /// costs more than reading them.
    private var smc: SMCReader??
    private var hidSensors: HIDTemperatureSensors??
    private var store: SCDynamicStore?

    init() {}

    // MARK: Vitals

    func readVitals(_ demand: SystemMetricsDemand) -> VitalsSample {
        VitalsSample(
            cpu: demand.contains(.cpu) ? Self.cpuTicks() : nil,
            memory: demand.contains(.memory) ? Self.memory() : nil,
            network: demand.contains(.traffic) ? Self.networkCounters() : nil,
            takenAt: ProcessInfo.processInfo.systemUptime,
            gpu: demand.contains(.gpu) ? Self.gpu() : nil
        )
    }

    /// The busiest GPU's utilisation and memory from its `IOAccelerator`
    /// "PerformanceStatistics", the counters Activity Monitor's GPU
    /// History draws from. Nil when no GPU reports them.
    static func gpu() -> GPUReading? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }
        var best: GPUReading?
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            guard let stats = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any],
                  let percent = (stats["Device Utilization %"] as? NSNumber)?.doubleValue else { continue }
            func property(_ key: String) -> Any? {
                IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
                    ?? IORegistryEntrySearchCFProperty(service, kIOServicePlane, key as CFString, kCFAllocatorDefault,
                                                       IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents))
            }
            let reading = GPUReading(
                utilization: min(1, max(0, percent / 100)),
                name: property("model") as? String
                    ?? (property("model") as? Data).flatMap { String(data: $0, encoding: .utf8)?.trimmingCharacters(in: .controlCharacters) },
                coreCount: (property("gpu-core-count") as? NSNumber)?.intValue,
                memoryInUseBytes: (stats["In use system memory"] as? NSNumber)?.uint64Value
                    ?? (stats["vramUsedBytes"] as? NSNumber)?.uint64Value
            )
            if best == nil || reading.utilization > best!.utilization { best = reading }
        }
        return best
    }

    /// Ticks summed over every core (`host_processor_info`).
    static func cpuTicks() -> CPUTicks? {
        var cpuCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        let status = host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &cpuCount, &info, &infoCount)
        guard status == KERN_SUCCESS, let info else { return nil }
        defer {
            vm_deallocate(
                mach_task_self_,
                vm_address_t(UInt(bitPattern: info)),
                vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride)
            )
        }
        var ticks = CPUTicks(user: 0, system: 0, idle: 0, nice: 0)
        let stride = Int(CPU_STATE_MAX)
        for cpu in 0..<Int(cpuCount) {
            let base = cpu * stride
            // The counters are 32-bit and unsigned in practice.
            func at(_ state: Int32) -> UInt64 { UInt64(UInt32(bitPattern: info[base + Int(state)])) }
            ticks.user += at(CPU_STATE_USER)
            ticks.system += at(CPU_STATE_SYSTEM)
            ticks.idle += at(CPU_STATE_IDLE)
            ticks.nice += at(CPU_STATE_NICE)
        }
        return ticks
    }

    static func memory() -> MemoryReading? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard status == KERN_SUCCESS, let total: UInt64 = sysctlValue("hw.memsize") else { return nil }
        let pages = VMPageCounts(
            pageSize: UInt64(getpagesize()),
            internal: UInt64(stats.internal_page_count),
            purgeable: UInt64(stats.purgeable_count),
            wired: UInt64(stats.wire_count),
            compressed: UInt64(stats.compressor_page_count)
        )
        let level: Int32 = sysctlValue("kern.memorystatus_vm_pressure_level") ?? 1
        let parts = SystemMetricsMath.memoryBreakdown(pages)
        let swap = swapUsage()
        return MemoryReading(
            totalBytes: total,
            usedBytes: SystemMetricsMath.memoryUsedBytes(pages, totalBytes: total),
            pressure: MemoryPressure(sysctlLevel: Int(level)),
            appBytes: parts.app,
            wiredBytes: parts.wired,
            compressedBytes: parts.compressed,
            swapUsedBytes: swap?.used,
            swapTotalBytes: swap?.total ?? 0
        )
    }

    /// `vm.swapusage`, what `sysctl vm.swapusage` and Activity Monitor's
    /// "Swap Used" show.
    static func swapUsage() -> (used: UInt64, total: UInt64)? {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else { return nil }
        return (usage.xsu_used, usage.xsu_total)
    }

    /// 64-bit byte counters from the routing socket's `NET_RT_IFLIST2`
    /// dump (getifaddrs' `if_data` counters are 32-bit and wrap at 4 GB).
    static func networkCounters() -> NetworkCounters? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &length, nil, 0) == 0, length > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, UInt32(mib.count), &buffer, &length, nil, 0) == 0 else { return nil }

        var counters = NetworkCounters(bytesIn: 0, bytesOut: 0)
        buffer.withUnsafeBytes { raw in
            var offset = 0
            while offset + MemoryLayout<if_msghdr>.size <= length {
                let header = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
                let messageLength = Int(header.ifm_msglen)
                guard messageLength > 0 else { break }
                if Int32(header.ifm_type) == RTM_IFINFO2,
                   offset + MemoryLayout<if_msghdr2>.size <= length {
                    let message = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    let flags = message.ifm_flags
                    var nameBuffer = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
                    let name = if_indextoname(UInt32(message.ifm_index), &nameBuffer)
                        .map { String(cString: $0) } ?? ""
                    if SystemMetricsMath.countsTowardsThroughput(
                        name: name,
                        isUp: flags & IFF_UP != 0,
                        isLoopback: flags & IFF_LOOPBACK != 0
                    ) {
                        counters.bytesIn &+= message.ifm_data.ifi_ibytes
                        counters.bytesOut &+= message.ifm_data.ifi_obytes
                    }
                }
                offset += messageLength
            }
        }
        return counters
    }

    // MARK: Thermal

    func readThermal(_ demand: SystemMetricsDemand) -> ThermalReading {
        lock.lock()
        defer { lock.unlock() }
        let state = ThermalPressure(ProcessInfo.processInfo.thermalState)
        guard !demand.isDisjoint(with: .thermal) else {
            // Nothing on screen needs a sensor: don't open the SMC or HID.
            return ThermalReading(cpuCelsius: nil, sensorNames: [], fans: [], thermalState: state)
        }
        if hidSensors == nil { hidSensors = .some(HIDTemperatureSensors()) }
        if smc == nil { smc = .some(SMCReader()) }

        let cpu = demand.contains(.cpuTemperature) ? cpuCelsius() : (celsius: nil, sensors: [])
        return ThermalReading(
            cpuCelsius: cpu.celsius,
            sensorNames: cpu.sensors,
            fans: demand.contains(.fans) ? (smc ?? nil)?.fans() ?? [] : [],
            thermalState: state,
            gpuCelsius: !demand.contains(.gpuTemperature) ? nil : (smc ?? nil)?.gpuCelsius()
                ?? (hidSensors ?? nil).flatMap { hid in
                    // M1/M2 name their GPU sensors "GPU MTR Temp Sensor…".
                    let gpu = hid.readings().filter { $0.name.lowercased().contains("gpu") && SystemMetricsMath.isPlausibleCelsius($0.celsius) }
                    return gpu.isEmpty ? nil : gpu.map(\.celsius).reduce(0, +) / Double(gpu.count)
                }
        )
    }

    /// The CPU's temperature and the sensors it came from. Call with the
    /// lock held and the readers opened.
    private func cpuCelsius() -> (celsius: Double?, sensors: [String]) {
        #if arch(arm64)
        // The cores' own SMC sensors, as Macs Fan Control and Stats show;
        // the HID die sensors below run ~10 °C cooler than the cores.
        if let smc = smc ?? nil, let cores = smc.appleCPUCelsius() {
            return (cores.celsius, ["SMC Tp/Te (\(cores.count) sensors)"])
        }
        #endif
        if let hid = hidSensors ?? nil,
           let average = SystemMetricsMath.cpuTemperature(from: hid.readings()) {
            return (average.celsius, average.sensors)
        }
        if let smc = smc ?? nil, let intel = smc.intelCPUCelsius() {
            return (intel, ["SMC TC0P"])
        }
        return (nil, [])
    }

    // MARK: Storage

    /// The startup disk, then local volumes the user mounted (external
    /// drives, disk images). Network shares are skipped: asking a stalled
    /// server for its capacity can hang.
    func readVolumes() -> [VolumeReading] {
        let keys: [URLResourceKey] = [
            .volumeNameKey, .volumeIsRootFileSystemKey, .volumeIsInternalKey, .volumeIsLocalKey,
            .volumeIsBrowsableKey, .volumeIsEjectableKey, .volumeIsRemovableKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
        ]
        var volumes: [VolumeReading] = []
        for path in Self.localVolumePaths() {
            let url = URL(fileURLWithPath: path, isDirectory: true)
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            let isRoot = values.volumeIsRootFileSystem ?? false
            guard values.volumeIsLocal ?? false, values.volumeIsBrowsable ?? true else { continue }
            // Internal fixed volumes other than the startup disk are system
            // plumbing (Recovery, Preboot…). The built-in SD slot counts as
            // internal, so a removable or ejectable volume is always shown.
            let isUserMounted = !(values.volumeIsInternal ?? true)
                || (values.volumeIsRemovable ?? false)
                || (values.volumeIsEjectable ?? false)
            guard isRoot || isUserMounted else { continue }
            guard let total = values.volumeTotalCapacity, total > 0 else { continue }
            let important = values.volumeAvailableCapacityForImportantUsage ?? 0
            let available = important > 0 ? important : Int64(values.volumeAvailableCapacity ?? 0)
            volumes.append(VolumeReading(
                name: values.volumeName ?? url.lastPathComponent,
                path: url.path,
                totalBytes: Int64(total),
                availableBytes: available,
                isStartupDisk: isRoot,
                isInternal: values.volumeIsInternal ?? true,
                isEjectable: (values.volumeIsEjectable ?? false) || (values.volumeIsRemovable ?? false)
            ))
        }
        return volumes.sorted { lhs, rhs in
            if lhs.isStartupDisk != rhs.isStartupDisk { return lhs.isStartupDisk }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    /// Where the local volumes the user can see are mounted, from the
    /// kernel's own list, which asks the volumes nothing: one stalled server
    /// would hold up every other figure in Vitals.
    static func localVolumePaths() -> [String] {
        let count = getfsstat(nil, 0, MNT_NOWAIT)
        guard count > 0 else { return ["/"] }
        var mounts = Array(repeating: statfs(), count: Int(count) + 8)
        let filled = getfsstat(&mounts, Int32(mounts.count * MemoryLayout<statfs>.stride), MNT_NOWAIT)
        return mounts.prefix(max(0, Int(filled)))
            .filter { SystemMetricsMath.isLocalUserVolume(mountFlags: $0.f_flags) }
            .map { mount in
                withUnsafeBytes(of: mount.f_mntonname) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
            }
    }

    // MARK: Battery

    func readBattery() -> BatteryReading? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(info, source)?
                .takeUnretainedValue() as? [String: Any],
                description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                description[kIOPSIsPresentKey] as? Bool ?? true else { continue }
            let current = description[kIOPSCurrentCapacityKey] as? Int ?? 0
            let maximum = description[kIOPSMaxCapacityKey] as? Int ?? 100
            let percent = maximum > 0 ? Int((Double(current) / Double(maximum) * 100).rounded()) : current
            let isCharging = description[kIOPSIsChargingKey] as? Bool ?? false
            let pluggedIn = description[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
            let minutes = isCharging
                ? description[kIOPSTimeToFullChargeKey] as? Int
                : (pluggedIn ? nil : description[kIOPSTimeToEmptyKey] as? Int)
            return BatteryReading(
                percent: min(100, max(0, percent)),
                isCharging: isCharging,
                isPluggedIn: pluggedIn,
                minutesRemaining: SystemMetricsMath.batteryMinutes(minutes),
                health: BatteryHealth.parse(
                    smartBattery: BatteryHealth.readSmartBatteryProperties(),
                    powerSource: description,
                    adapter: pluggedIn ? BatteryHealth.readAdapterDetails() : [:]
                )
            )
        }
        return nil
    }

    func readBatteryPower() -> BatteryPower? {
        let properties = BatteryPower.readSmartBatteryProperties()
        guard !properties.isEmpty else { return nil }
        lock.lock()
        if hidSensors == nil { hidSensors = .some(HIDTemperatureSensors()) }
        let sensors = (hidSensors ?? nil)?.readings()
            .filter { BatteryPower.isBatterySensor($0.name) }
            .map(\.celsius) ?? []
        lock.unlock()
        return BatteryPower.parse(smartBattery: properties, batterySensors: sensors)
    }

    func readChargingPower() -> BatteryPower? {
        let properties = BatteryPower.readSmartBatteryProperties()
        return properties.isEmpty ? nil : BatteryPower.parse(smartBattery: properties)
    }

    // MARK: Network details

    func readNetworkDetails(_ demand: SystemMetricsDemand) -> NetworkDetails {
        lock.lock()
        if store == nil {
            store = SCDynamicStoreCreate(nil, "NotchTune System" as CFString, nil, nil)
        }
        let store = self.store
        lock.unlock()
        guard let store else { return .offline }

        let ipv4State = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
        let ipv6State = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv6" as CFString) as? [String: Any]
        let dnsState = SCDynamicStoreCopyValue(store, "State:/Network/Global/DNS" as CFString) as? [String: Any]

        guard let name = (ipv4State?["PrimaryInterface"] ?? ipv6State?["PrimaryInterface"]) as? String else {
            return .offline
        }
        let addresses = Self.addresses(of: name)
        let kind = Self.kind(ofInterface: name)
        var details = NetworkDetails(
            interfaceName: name,
            kind: kind,
            ipv4: addresses.ipv4,
            ipv6: addresses.ipv6,
            router: (ipv4State?["Router"] ?? ipv6State?["Router"]) as? String,
            dnsServers: dnsState?["ServerAddresses"] as? [String] ?? [],
            rssi: nil,
            transmitRateMbps: nil
        )
        // Signal and rate need no Location access (only the network's name
        // does, which the tab never asks for). Behind a VPN the Wi-Fi link
        // still carries the traffic, so its signal is worth showing too.
        // Skipped when the Signal line isn't on screen.
        guard demand.contains(.wifiSignal) else { return details }
        let wifi: CWInterface? = switch kind {
        case .wifi: CWWiFiClient.shared().interface(withName: name)
        case .vpn: CWWiFiClient.shared().interface()
        case .ethernet, .other: nil
        }
        if let wifi {
            // 0 means "not associated" for both.
            let rssi = wifi.rssiValue()
            let rate = wifi.transmitRate()
            details.rssi = rssi < 0 ? rssi : nil
            details.transmitRateMbps = rate > 0 ? rate : nil
        }
        return details
    }

    /// Wi-Fi, Ethernet or a VPN tunnel (by name; SystemConfiguration's
    /// interface list doesn't include tunnels).
    private static func kind(ofInterface name: String) -> NetworkInterfaceKind {
        if SystemMetricsMath.isTunnelInterface(name) { return .vpn }
        guard let interfaces = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] else { return .other }
        for interface in interfaces where SCNetworkInterfaceGetBSDName(interface) as String? == name {
            let type = SCNetworkInterfaceGetInterfaceType(interface) as String?
            if type == kSCNetworkInterfaceTypeIEEE80211 as String { return .wifi }
            if type == kSCNetworkInterfaceTypeEthernet as String { return .ethernet }
        }
        return .other
    }

    /// The interface's IPv4 address and its best IPv6 one (a global address
    /// over a unique-local one; never link-local).
    private static func addresses(of name: String) -> (ipv4: String?, ipv6: String?) {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return (nil, nil) }
        defer { freeifaddrs(head) }
        var ipv4: String?
        var ipv6Candidates: [String] = []
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let item = entry.pointee
            guard String(cString: item.ifa_name) == name, let address = item.ifa_addr else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let family = Int32(address.pointee.sa_family)
            guard family == AF_INET || family == AF_INET6,
                  getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let text = String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            if family == AF_INET {
                ipv4 = ipv4 ?? text
            } else {
                ipv6Candidates.append(text)
            }
        }
        return (ipv4, SystemMetricsMath.preferredIPv6(ipv6Candidates))
    }

    // MARK: Uptime

    func readBootTime() -> Date? {
        guard let boot: timeval = Self.sysctlValue("kern.boottime"), boot.tv_sec > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(boot.tv_sec) + TimeInterval(boot.tv_usec) / 1_000_000)
    }

    // MARK: Helpers

    private static func sysctlValue<T>(_ name: String) -> T? {
        var size = MemoryLayout<T>.size
        let pointer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: MemoryLayout<T>.alignment)
        defer { pointer.deallocate() }
        guard sysctlbyname(name, pointer, &size, nil, 0) == 0, size == MemoryLayout<T>.size else { return nil }
        return pointer.load(as: T.self)
    }
}
