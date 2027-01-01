import AppKit
import CoreWLAN
import Darwin
import Foundation
import IOBluetooth
import IOKit
import SystemConfiguration

// MARK: - Telemetry Models

struct CPUSample: Equatable, Sendable {
    let user: Double
    let system: Double
    var total: Double { min(100, user + system) }
    var available: Double { max(0, 100 - total) }
}

struct CoreLoad: Identifiable, Equatable, Sendable {
    let id: Int
    let percent: Double
    let isEfficiency: Bool
}

struct CPUSnapshot: Equatable, Sendable {
    let chipName: String
    let userPercent: Double
    let systemPercent: Double
    let totalPercent: Double
    let availablePercent: Double
    let temperatureCelsius: Double?
    let uptimeSeconds: TimeInterval
    let history: [CPUSample]
    var thermalState: ProcessInfo.ThermalState = .nominal
    // Read only while the CPU page is open
    var cores: [CoreLoad] = []
    var loadAverages: [Double] = []
    var gpuPercent: Int?

    var isThrottledByHeat: Bool { thermalState == .serious || thermalState == .critical }

    var thermalLabel: String {
        switch thermalState {
        case .nominal: "Normal"
        case .fair: "Slightly warm"
        case .serious: "Slowed down by heat"
        case .critical: "Slowed down a lot by heat"
        @unknown default: "Unknown"
        }
    }

    static let empty = CPUSnapshot(
        chipName: "Apple Silicon",
        userPercent: 0, systemPercent: 0, totalPercent: 0, availablePercent: 100,
        temperatureCelsius: nil, uptimeSeconds: 0, history: []
    )
}

/// macOS's own verdict, which says more than free memory: a healthy Mac keeps its memory full.
enum MemoryPressure: Equatable, Sendable {
    case normal, warning, critical

    var label: String {
        switch self {
        case .normal: "Normal pressure"
        case .warning: "Raised pressure"
        case .critical: "High pressure"
        }
    }

    var level: HealthSummary.Level {
        switch self {
        case .normal: .good
        case .warning: .warning
        case .critical: .critical
        }
    }
}

struct MemorySnapshot: Equatable, Sendable {
    let totalBytes: UInt64
    let availableBytes: UInt64
    let appBytes: UInt64
    let wiredBytes: UInt64
    let compressedBytes: UInt64
    let usedPercent: Double
    var pressure: MemoryPressure = .normal
    var cachedBytes: UInt64 = 0
    var swapUsedBytes: UInt64 = 0

    static let empty = MemorySnapshot(
        totalBytes: 0, availableBytes: 0, appBytes: 0,
        wiredBytes: 0, compressedBytes: 0, usedPercent: 0
    )
}

struct NetworkSnapshot: Equatable, Sendable {
    let isConnected: Bool
    let interfaceLabel: String
    let connectionType: String
    let securityLabel: String
    let securityIsStrong: Bool
    let localIP: String?
    let rssi: Int?
    let uploadBytesPerSec: Double
    let downloadBytesPerSec: Double
    let totalDownloadBytes: UInt64
    let totalUploadBytes: UInt64
    let downloadHistory: [Double]
    let uploadHistory: [Double]
    // Read only while the Network page is open
    var channel: String?
    var linkSpeedMbps: Double?
    var router: String?
    var dnsServers: [String] = []

    static let empty = NetworkSnapshot(
        isConnected: false, interfaceLabel: "No Internet", connectionType: "Disconnected",
        securityLabel: "None", securityIsStrong: false, localIP: nil, rssi: nil,
        uploadBytesPerSec: 0, downloadBytesPerSec: 0,
        totalDownloadBytes: 0, totalUploadBytes: 0,
        downloadHistory: [], uploadHistory: []
    )
}

struct SpeedTestResult: Equatable, Sendable {
    let downloadMbps: Double
    let uploadMbps: Double
    let latencyMs: Double
}

struct BluetoothDeviceItem: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let batteryPercent: Int?
    let deviceType: String
}

/// Processes of the same name inside one app, such as every `node` started from a terminal.
struct ProcessPart: Identifiable, Equatable, Sendable {
    let name: String
    var count: Int
    var cpuPercent: Double
    var memoryBytes: UInt64
    var id: String { name }

    /// `ps` gives a path, or whatever title the process chose: "npm exec vite --port 5173" becomes "npm exec vite".
    static func name(fromCommand command: String) -> String? {
        if command == "<defunct>" { return nil }
        let command = command.hasPrefix("-") ? String(command.dropFirst()) : command // Login shells
        if command.hasPrefix("/") { return URL(fileURLWithPath: command).lastPathComponent }
        let words = command.split(separator: " ").prefix { !$0.hasPrefix("-") && !$0.contains("/") }
        let name = words.isEmpty ? command : words.joined(separator: " ")
        return name.hasPrefix("(") && name.hasSuffix(")") ? String(name.dropFirst().dropLast()) : name // Exiting
    }

    /// The five largest, with the rest added together so the parts still account for the whole.
    static func largest(_ parts: [ProcessPart], byCPU: Bool) -> [ProcessPart] {
        guard parts.count > 1 else { return [] }
        let sorted = parts.sorted {
            byCPU && $0.cpuPercent != $1.cpuPercent ? $0.cpuPercent > $1.cpuPercent : $0.memoryBytes > $1.memoryBytes
        }
        guard sorted.count > 6 else { return sorted }
        let rest = sorted.dropFirst(5)
        return sorted.prefix(5) + [ProcessPart(
            name: "Everything else", count: rest.reduce(0) { $0 + $1.count },
            cpuPercent: rest.reduce(0) { $0 + $1.cpuPercent }, memoryBytes: rest.reduce(0) { $0 + $1.memoryBytes }
        )]
    }
}

struct ProcessConsumer: Identifiable, Equatable, Sendable {
    let id: pid_t
    let name: String
    let cpuPercent: Double
    let memoryBytes: UInt64
    let bundleIdentifier: String?
    let appBundlePath: String?
    let isApp: Bool
    var canQuit = false
    /// What is running inside it, busiest first. Empty when that is just the app's own process.
    var parts: [ProcessPart] = []

    /// Only real apps. Quitting background services, the Dock, Finder or the login window disrupts the whole session.
    static func isSafeToQuit(policy: NSApplication.ActivationPolicy?, bundlePath: String?) -> Bool {
        guard let bundlePath, bundlePath.hasSuffix(".app"),
              !bundlePath.hasPrefix("/System/Library/CoreServices/") else { return false }
        switch policy {
        case .regular: return true
        case .accessory: return !["/System/", "/Library/Apple/", "/usr/"].contains { bundlePath.hasPrefix($0) }
        default: return false
        }
    }
}

// MARK: - Apple Silicon Thermal Sensor (IOHID Dynamic Bridge)

private final class AppleSiliconThermalReader: @unchecked Sendable {
    private typealias CreateFn = @convention(c) (CFAllocator?) -> Unmanaged<CFTypeRef>?
    private typealias SetMatchingFn = @convention(c) (CFTypeRef, CFDictionary) -> Void
    private typealias CopyServicesFn = @convention(c) (CFTypeRef) -> Unmanaged<CFArray>?
    private typealias CopyPropertyFn = @convention(c) (CFTypeRef, CFString) -> Unmanaged<CFTypeRef>?
    private typealias CopyEventFn = @convention(c) (CFTypeRef, Int64, Int32, Int64) -> Unmanaged<CFTypeRef>?
    private typealias GetFloatValueFn = @convention(c) (CFTypeRef, Int32) -> Double

    private var handle: UnsafeMutableRawPointer?
    private var createFn: CreateFn?
    private var setMatchingFn: SetMatchingFn?
    private var copyServicesFn: CopyServicesFn?
    private var copyPropertyFn: CopyPropertyFn?
    private var copyEventFn: CopyEventFn?
    private var getFloatValueFn: GetFloatValueFn?

    private var hidClient: CFTypeRef?
    private var cachedThermalServices: [CFTypeRef] = []

    init() {
        guard let h = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW) else { return }
        handle = h
        createFn = dlsym(h, "IOHIDEventSystemClientCreate").map { unsafeBitCast($0, to: CreateFn.self) }
        setMatchingFn = dlsym(h, "IOHIDEventSystemClientSetMatching").map { unsafeBitCast($0, to: SetMatchingFn.self) }
        copyServicesFn = dlsym(h, "IOHIDEventSystemClientCopyServices").map { unsafeBitCast($0, to: CopyServicesFn.self) }
        copyPropertyFn = dlsym(h, "IOHIDServiceClientCopyProperty").map { unsafeBitCast($0, to: CopyPropertyFn.self) }
        copyEventFn = dlsym(h, "IOHIDServiceClientCopyEvent").map { unsafeBitCast($0, to: CopyEventFn.self) }
        getFloatValueFn = dlsym(h, "IOHIDEventGetFloatValue").map { unsafeBitCast($0, to: GetFloatValueFn.self) }
    }

    deinit {
        cachedThermalServices.removeAll()
        hidClient = nil
        if let h = handle { dlclose(h) }
    }

    private func ensureServices() -> [CFTypeRef] {
        if !cachedThermalServices.isEmpty { return cachedThermalServices }
        guard let createFn, let setMatchingFn, let copyServicesFn, let copyPropertyFn else { return [] }
        guard let client = createFn(kCFAllocatorDefault)?.takeRetainedValue() else { return [] }
        hidClient = client
        let matching: [String: Any] = ["PrimaryUsagePage": 0xFF00, "PrimaryUsage": 5]
        setMatchingFn(client, matching as CFDictionary)
        guard let services = copyServicesFn(client)?.takeRetainedValue() as? [CFTypeRef] else { return [] }

        var cpuServices: [CFTypeRef] = []
        for service in services {
            let name = (copyPropertyFn(service, "Product" as CFString)?.takeRetainedValue() as? String) ?? ""
            if name.contains("PMU tdie") || name.contains("eACC") || name.contains("pACC") || name.contains("SOC") {
                cpuServices.append(service)
            }
        }
        cachedThermalServices = cpuServices.isEmpty ? services : cpuServices
        return cachedThermalServices
    }

    func readCPUTemperatureCelsius() -> Double? {
        guard let copyEventFn, let getFloatValueFn else { return nil }
        let services = ensureServices()
        guard !services.isEmpty else { return nil }

        let kIOHIDEventTypeTemperature: Int64 = 15
        let kIOHIDEventFieldTemperatureLevel: Int32 = 15 << 16

        var temps: [Double] = []
        temps.reserveCapacity(services.count)
        for service in services {
            guard let event = copyEventFn(service, kIOHIDEventTypeTemperature, 0, 0)?.takeRetainedValue() else { continue }
            let temp = getFloatValueFn(event, kIOHIDEventFieldTemperatureLevel)
            if temp > 15 && temp < 120 {
                temps.append(temp)
            }
        }
        guard !temps.isEmpty else {
            // Reset cache in case HID services refreshed after wake
            cachedThermalServices.removeAll()
            return nil
        }
        return temps.reduce(0, +) / Double(temps.count)
    }
}

// MARK: - System Telemetry Collector

final class SystemTelemetryCollector: @unchecked Sendable {
    private let thermalReader = AppleSiliconThermalReader()
    private let chipName: String

    private var prevCPUTicks: (user: UInt64, system: UInt64, idle: UInt64, nice: UInt64)?
    private var cpuHistory: [CPUSample] = []
    private var prevCoreTicks: [(busy: UInt32, total: UInt32)] = []
    private var footprintCache: (uptime: TimeInterval, values: [pid_t: UInt64])?
    private lazy var efficiencyCores = Self.readEfficiencyCores()

    typealias ByteCounts = (received: UInt64, sent: UInt64)
    private var prevNetBytes: (counts: [String: ByteCounts], timestamp: Date)?
    private var downloadHistory: [Double] = []
    private var uploadHistory: [Double] = []

    // Cached slow-changing Wi-Fi metadata & Bluetooth devices to avoid repeated XPC / pmset spawns
    private var cachedWiFiMeta: (timestamp: Date, active: Bool, label: String, secLabel: String, secStrong: Bool)?
    private var cachedBluetooth: (timestamp: Date, devices: [BluetoothDeviceItem])?

    init() {
        self.chipName = Self.readChipName()
    }

    private static func readChipName() -> String {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        guard size > 0 else { return "Apple Silicon" }
        var buf = [CChar](repeating: 0, count: size)
        sysctlbyname("machdep.cpu.brand_string", &buf, &size, nil, 0)
        let bytes = buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func collectCPU(includeDetails: Bool = false) -> CPUSnapshot {
        var load = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &load) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, intPtr, &count)
            }
        }

        var userPct = 0.0
        var sysPct = 0.0

        if kr == KERN_SUCCESS {
            let cur = (
                user: UInt64(load.cpu_ticks.0),
                system: UInt64(load.cpu_ticks.1),
                idle: UInt64(load.cpu_ticks.2),
                nice: UInt64(load.cpu_ticks.3)
            )
            if let prev = prevCPUTicks {
                let dUser = cur.user &- prev.user
                let dSys = cur.system &- prev.system
                let dIdle = cur.idle &- prev.idle
                let dNice = cur.nice &- prev.nice
                let total = Double(dUser + dSys + dIdle + dNice)
                if total > 0 {
                    userPct = Double(dUser + dNice) / total * 100.0
                    sysPct = Double(dSys) / total * 100.0
                }
            }
            prevCPUTicks = cur
        }

        let sample = CPUSample(user: userPct, system: sysPct)
        cpuHistory.append(sample)
        if cpuHistory.count > 40 {
            cpuHistory.removeFirst(cpuHistory.count - 40)
        }

        return CPUSnapshot(
            chipName: chipName,
            userPercent: sample.user,
            systemPercent: sample.system,
            totalPercent: sample.total,
            availablePercent: sample.available,
            temperatureCelsius: thermalReader.readCPUTemperatureCelsius(),
            uptimeSeconds: Self.uptime(),
            history: cpuHistory,
            thermalState: ProcessInfo.processInfo.thermalState,
            cores: includeDetails ? collectCores() : [],
            loadAverages: includeDetails ? Self.loadAverages() : [],
            gpuPercent: includeDetails ? Self.gpuPercent() : nil
        )
    }

    /// Time since the last restart, like `uptime`. ProcessInfo.systemUptime leaves out time spent asleep.
    static func uptime() -> TimeInterval {
        var boot = timeval()
        var size = MemoryLayout<timeval>.stride
        guard sysctlbyname("kern.boottime", &boot, &size, nil, 0) == 0, boot.tv_sec > 0 else {
            return ProcessInfo.processInfo.systemUptime
        }
        return max(0, Date().timeIntervalSince1970 - Double(boot.tv_sec))
    }

    private func collectCores() -> [CoreLoad] {
        var coreCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &coreCount, &info, &infoCount) == KERN_SUCCESS,
              let info else { return [] }
        defer {
            let size = vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: info)), size)
        }
        let ticks = (0..<Int(coreCount)).map { core -> (busy: UInt32, total: UInt32) in
            let states = (0..<Int(CPU_STATE_MAX)).map { UInt32(bitPattern: info[core * Int(CPU_STATE_MAX) + $0]) }
            let total = states.reduce(0, &+)
            return (total &- states[Int(CPU_STATE_IDLE)], total)
        }
        defer { prevCoreTicks = ticks }
        guard prevCoreTicks.count == ticks.count else { return [] }
        return ticks.enumerated().map { index, now in
            let total = now.total &- prevCoreTicks[index].total
            let busy = now.busy &- prevCoreTicks[index].busy
            let percent = total > 0 ? min(100, Double(busy) / Double(total) * 100) : 0
            return CoreLoad(id: index, percent: percent, isEfficiency: efficiencyCores.contains(index))
        }
    }

    private static func readEfficiencyCores() -> Set<Int> {
        let cpus = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/cpus")
        guard cpus != 0 else { return [] }
        defer { IOObjectRelease(cpus) }
        var children: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(cpus, "IODeviceTree", &children) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(children) }
        var result: Set<Int> = []
        var index = 0
        while case let cpu = IOIteratorNext(children), cpu != 0 {
            defer { IOObjectRelease(cpu); index += 1 }
            let type = IORegistryEntryCreateCFProperty(cpu, "cluster-type" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Data
            if type?.first == UInt8(ascii: "E") { result.insert(index) }
        }
        return result
    }

    private static func loadAverages() -> [Double] {
        var values = [Double](repeating: 0, count: 3)
        return getloadavg(&values, 3) == 3 ? values : []
    }

    private static func gpuPercent() -> Int? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOAccelerator"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        let stats = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? [String: Any]
        return stats?["Device Utilization %"] as? Int
    }

    private static func memoryPressure() -> MemoryPressure {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else { return .normal }
        switch level {
        case 4: return .critical
        case 2: return .warning
        default: return .normal
        }
    }

    private static func swapUsedBytes() -> UInt64 {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        return sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 ? usage.xsu_used : 0
    }

    func collectMemory() -> MemorySnapshot {
        let total = ProcessInfo.processInfo.physicalMemory
        var vmStats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &vmStats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, intPtr, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return .empty }

        let pageSize = UInt64(sysconf(_SC_PAGESIZE))
        // Speculative pages are file cache, and counted in both
        let free = UInt64(vmStats.free_count - min(vmStats.speculative_count, vmStats.free_count)) * pageSize
        let fileCache = UInt64(vmStats.external_page_count) * pageSize
        let wired = UInt64(vmStats.wire_count) * pageSize
        let compressed = UInt64(vmStats.compressor_page_count) * pageSize
        let internalPages = UInt64(vmStats.internal_page_count) * pageSize
        let purgeable = UInt64(vmStats.purgeable_count) * pageSize

        let appMem = internalPages > purgeable ? (internalPages - purgeable) : internalPages
        // As in Activity Monitor: everything else is in use, including what the hardware reserves,
        // so this is more than app, wired and compressed memory added together.
        let available = min(total, free + fileCache)
        let used = total - available
        let usedPct = total > 0 ? Double(used) / Double(total) * 100.0 : 0

        return MemorySnapshot(
            totalBytes: total,
            availableBytes: available,
            appBytes: appMem,
            wiredBytes: wired,
            compressedBytes: compressed,
            usedPercent: usedPct,
            pressure: Self.memoryPressure(),
            cachedBytes: fileCache + purgeable,
            swapUsedBytes: Self.swapUsedBytes()
        )
    }

    /// 64-bit byte counters. getifaddrs and NET_RT_IFLIST2 give ordinary processes values that wrap at 4 GB.
    static func interfaceByteCounts(_ name: String) -> ByteCounts? {
        let index = if_nametoindex(name)
        guard index != 0 else { return nil }
        var mib: [Int32] = [CTL_NET, PF_LINK, NETLINK_GENERIC, IFMIB_IFDATA, Int32(index), IFDATA_GENERAL]
        var data = ifmibdata()
        var size = MemoryLayout<ifmibdata>.size
        guard sysctl(&mib, UInt32(mib.count), &data, &size, nil, 0) == 0 else { return nil }
        return (data.ifmd_data.ifi_ibytes, data.ifmd_data.ifi_obytes)
    }

    /// Traffic between two samples. Interfaces missing from either are skipped: one that reconnects keeps its old
    /// counter, which would otherwise show up as a huge burst.
    static func bytesTransferred(from old: [String: ByteCounts], to new: [String: ByteCounts]) -> ByteCounts {
        var total: ByteCounts = (0, 0)
        for (name, now) in new {
            guard let before = old[name] else { continue }
            if now.received >= before.received { total.received += now.received - before.received }
            if now.sent >= before.sent { total.sent += now.sent - before.sent }
        }
        return total
    }

    static func wifiSecurity(_ security: CWSecurity) -> (label: String, isStrong: Bool) {
        switch security {
        case .wpa3Personal, .wpa3Transition: return ("WPA3 Personal", true)
        case .wpa3Enterprise: return ("WPA3 Enterprise", true)
        case .wpa2Personal: return ("WPA2 Personal", true)
        case .wpa2Enterprise: return ("WPA2 Enterprise", true)
        case .OWE: return ("Enhanced Open", true)
        case .oweTransition: return ("Enhanced Open (Transition)", false)
        case .wpaPersonal, .wpaPersonalMixed: return ("WPA Personal", false)
        case .wpaEnterprise, .wpaEnterpriseMixed: return ("WPA Enterprise", false)
        case .WEP, .dynamicWEP: return ("WEP (Insecure)", false)
        case .none: return ("Open (Unencrypted)", false)
        default: return ("Unknown", false)
        }
    }

    func collectNetwork(includeDetails: Bool = false) -> NetworkSnapshot {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        var counts: [String: ByteCounts] = [:]
        var addresses: [(interface: String, ip: String)] = []

        if getifaddrs(&ifaddr) == 0, let first = ifaddr {
            defer { freeifaddrs(first) }
            var ptr: UnsafeMutablePointer<ifaddrs>? = first
            while let cur = ptr {
                let name = String(cString: cur.pointee.ifa_name)
                let flags = Int32(cur.pointee.ifa_flags)
                let isUp = (flags & IFF_UP) != 0 && (flags & IFF_RUNNING) != 0 && (flags & IFF_LOOPBACK) == 0
                if isUp, name.hasPrefix("en") {
                    let family = cur.pointee.ifa_addr?.pointee.sa_family
                    if family == UInt8(AF_LINK), let bytes = Self.interfaceByteCounts(name) {
                        counts[name] = bytes
                    } else if family == UInt8(AF_INET), let addr = cur.pointee.ifa_addr {
                        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                        if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                            let bytes = host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
                            addresses.append((name, String(decoding: bytes, as: UTF8.self)))
                        }
                    }
                }
                ptr = cur.pointee.ifa_next
            }
        }

        // With cable and Wi-Fi both connected, describe the one macOS is using. Through a VPN that isn't known.
        let ipv4 = Self.globalNetworkValue("IPv4")
        let primary = (ipv4?["PrimaryInterface"] as? String).flatMap { name in addresses.first { $0.interface == name } }

        let totalIn = counts.values.reduce(UInt64(0)) { $0 + $1.received }
        let totalOut = counts.values.reduce(UInt64(0)) { $0 + $1.sent }

        let now = Date()
        var downSpeed = 0.0
        var upSpeed = 0.0
        if let prev = prevNetBytes {
            let dt = now.timeIntervalSince(prev.timestamp)
            if dt > 0.1 {
                let moved = Self.bytesTransferred(from: prev.counts, to: counts)
                downSpeed = Double(moved.received) / dt
                upSpeed = Double(moved.sent) / dt
            }
        }
        prevNetBytes = (counts, now)

        downloadHistory.append(downSpeed)
        uploadHistory.append(upSpeed)
        if downloadHistory.count > 40 { downloadHistory.removeFirst(downloadHistory.count - 40) }
        if uploadHistory.count > 40 { uploadHistory.removeFirst(uploadHistory.count - 40) }

        // Cache CoreWLAN SSID/security for 15s to minimize airportd XPC wakeups
        var wifiMeta: (active: Bool, label: String, secLabel: String, secStrong: Bool)
        var rssiOut: Int? = nil

        if let cached = cachedWiFiMeta, now.timeIntervalSince(cached.timestamp) < 15.0 {
            wifiMeta = (cached.active, cached.label, cached.secLabel, cached.secStrong)
            if includeDetails && cached.active, let iface = CWWiFiClient.shared().interface() {
                let r = iface.rssiValue()
                if r != 0 { rssiOut = r }
            }
        } else {
            let wifiInterface = CWWiFiClient.shared().interface()
            let wifiRSSI = wifiInterface?.rssiValue() ?? 0
            let wifiActive = wifiInterface?.powerOn() == true && wifiRSSI != 0
            if includeDetails && wifiActive { rssiOut = wifiRSSI }

            let wLabel = (wifiInterface?.ssid()).flatMap { $0.isEmpty ? nil : $0 } ?? "Wi-Fi"
            let sec = wifiInterface?.security() ?? .unknown
            let (sLabel, sStrong) = Self.wifiSecurity(sec)
            cachedWiFiMeta = (now, wifiActive, wLabel, sLabel, sStrong)
            wifiMeta = (wifiActive, wLabel, sLabel, sStrong)
        }

        if let primary, let wifiName = CWWiFiClient.shared().interface()?.interfaceName, primary.interface != wifiName {
            wifiMeta.active = false
            rssiOut = nil
        }

        let label: String
        let connType: String
        let secLabel: String
        let secStrong: Bool

        if wifiMeta.active {
            label = wifiMeta.label
            connType = "Connected wirelessly"
            secLabel = wifiMeta.secLabel
            secStrong = wifiMeta.secStrong
        } else if !addresses.isEmpty {
            label = "Ethernet"
            connType = "Connected by cable"
            secLabel = "Wired LAN"
            secStrong = true
        } else {
            label = "No Internet"
            connType = "Disconnected"
            secLabel = "Offline"
            secStrong = false
        }

        return NetworkSnapshot(
            isConnected: !addresses.isEmpty || wifiMeta.active,
            interfaceLabel: label,
            connectionType: connType,
            securityLabel: secLabel,
            securityIsStrong: secStrong,
            localIP: (primary ?? addresses.first)?.ip,
            rssi: rssiOut,
            uploadBytesPerSec: upSpeed,
            downloadBytesPerSec: downSpeed,
            totalDownloadBytes: totalIn,
            totalUploadBytes: totalOut,
            downloadHistory: downloadHistory,
            uploadHistory: uploadHistory,
            channel: includeDetails && wifiMeta.active ? Self.wifiChannel() : nil,
            linkSpeedMbps: includeDetails && wifiMeta.active
                ? (CWWiFiClient.shared().interface()?.transmitRate()).flatMap { $0 > 0 ? $0 : nil } : nil,
            router: includeDetails ? ipv4?["Router"] as? String : nil,
            dnsServers: includeDetails ? Self.globalNetworkValue("DNS")?["ServerAddresses"] as? [String] ?? [] : []
        )
    }

    private static func globalNetworkValue(_ entity: String) -> [String: Any]? {
        SCDynamicStoreCopyValue(nil, "State:/Network/Global/\(entity)" as CFString) as? [String: Any]
    }

    private static func wifiChannel() -> String? {
        guard let channel = CWWiFiClient.shared().interface()?.wlanChannel() else { return nil }
        let band = switch channel.channelBand {
        case .band2GHz: " (2.4 GHz)"
        case .band5GHz: " (5 GHz)"
        case .band6GHz: " (6 GHz)"
        default: ""
        }
        return "\(channel.channelNumber)\(band)"
    }

    func collectBluetoothDevices(forceRefresh: Bool = false) -> [BluetoothDeviceItem] {
        let now = Date()
        if !forceRefresh, let cached = cachedBluetooth, now.timeIntervalSince(cached.timestamp) < 30.0 {
            return cached.devices
        }

        guard let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] else { return [] }
        let connected = paired.filter { $0.isConnected() }
        if connected.isEmpty {
            cachedBluetooth = (now, [])
            return []
        }

        var batteries = Self.readHIDBatteryLevels()
        // Only spawn pmset -g accps if any connected device wasn't found in native HID IOKit
        let missingBattery = connected.contains { dev in
            let lower = (dev.name ?? "").lowercased()
            return batteries[lower] == nil
        }
        if missingBattery {
            for (k, v) in Self.readAccessoryPowerSourceBatteries() {
                batteries[k] = v
            }
        }

        let devices = connected.map { dev -> BluetoothDeviceItem in
            let name = dev.name ?? "Bluetooth Device"
            let addr = dev.addressString ?? name
            let lower = name.lowercased()
            let battery = batteries[lower]
                ?? batteries.first(where: { lower.contains($0.key) || $0.key.contains(lower) })?.value
            let iconType: String
            if lower.contains("key") { iconType = "keyboard" }
            else if lower.contains("mouse") || lower.contains("anywhere") || lower.contains("master") { iconType = "computermouse" }
            else if lower.contains("airpods") || lower.contains("head") || lower.contains("buds") { iconType = "airpodspro" }
            else if lower.contains("trackpad") { iconType = "rectangle.and.hand.point.up.left" }
            else { iconType = "dot.radiowaves.left.and.right" }
            return BluetoothDeviceItem(id: addr, name: name, batteryPercent: battery, deviceType: iconType)
        }
        cachedBluetooth = (now, devices)
        return devices
    }

    private static func readAccessoryPowerSourceBatteries() -> [String: Int] {
        // Reads macOS accessory power sources (BLE keyboards, mice, AirPods, etc.) via pmset -g accps
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        proc.arguments = ["-g", "accps"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        guard (try? proc.run()) != nil else { return [:] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard let output = String(data: data, encoding: .utf8) else { return [:] }

        var result: [String: Int] = [:]
        // Line format: " -MX Keys Mini (id=50861156)\t95%; "
        for line in output.split(separator: "\n") {
            let s = String(line)
            guard s.contains(" -"), !s.contains("InternalBattery"),
                  let dashRange = s.range(of: " -"),
                  let idRange = s.range(of: " (id="),
                  dashRange.upperBound < idRange.lowerBound else { continue }
            let name = String(s[dashRange.upperBound..<idRange.lowerBound]).trimmingCharacters(in: .whitespaces)
            let tail = s[idRange.upperBound...]
            if let pctIdx = tail.firstIndex(of: "%") {
                let beforePct = tail[..<pctIdx]
                let digits = beforePct.reversed().prefix(while: { $0.isNumber }).reversed()
                if let pct = Int(String(digits)) {
                    result[name.lowercased()] = pct
                }
            }
        }
        return result
    }

    private static func readHIDBatteryLevels() -> [String: Int] {
        var result: [String: Int] = [:]
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleDeviceManagementHIDEventService"), &iter) == kIOReturnSuccess else {
            return result
        }
        defer { IOObjectRelease(iter) }
        var service = IOIteratorNext(iter)
        while service != 0 {
            defer {
                IOObjectRelease(service)
                service = IOIteratorNext(iter)
            }
            if let name = IORegistryEntryCreateCFProperty(service, "Product" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String,
               let pct = IORegistryEntryCreateCFProperty(service, "BatteryPercent" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Int {
                result[name.lowercased()] = pct
            }
        }
        return result
    }

    private static func topLevelAppBundle(fromPath path: String) -> (bundlePath: String, appName: String)? {
        // Extracts the outermost ".app" bundle from paths like:
        // "/Applications/Google Chrome.app/Contents/Frameworks/.../Google Chrome Helper.app/..."
        let parts = path.split(separator: "/")
        var built = ""
        for part in parts {
            built += "/" + part
            if part.hasSuffix(".app") {
                let name = String(part.dropLast(4))
                return (built, name)
            }
        }
        return nil
    }

    /// What Activity Monitor shows as an app's memory. Unlike the resident size from `ps`, it includes memory that
    /// has been compressed or swapped out. macOS only allows this for the user's own processes.
    static func memoryFootprint(of pid: pid_t) -> UInt64? {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return result == 0 ? info.ri_phys_footprint : nil
    }

    /// The same for every process, from `top`, which may read them all. Slow, so a reading is kept for a while.
    private func systemFootprints() -> [pid_t: UInt64] {
        let now = ProcessInfo.processInfo.systemUptime // Unlike the date, never goes backwards
        if let cached = footprintCache, now - cached.uptime < 10 { return cached.values }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/top")
        proc.arguments = ["-l", "1", "-stats", "pid,mem"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        guard (try? proc.run()) != nil else { return [:] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        let values = Self.parseFootprints(String(decoding: data, as: UTF8.self))
        if !values.isEmpty { footprintCache = (now, values) }
        return values
    }

    /// Lines such as "434    1106M", below a header.
    static func parseFootprints(_ output: String) -> [pid_t: UInt64] {
        let units: [Character: Double] = ["B": 1, "K": 1024, "M": 1_048_576, "G": 1_073_741_824]
        var result: [pid_t: UInt64] = [:]
        for line in output.split(separator: "\n") {
            let columns = line.split(separator: " ")
            guard columns.count == 2, let pid = pid_t(columns[0]),
                  let unit = columns[1].last.flatMap({ units[$0] }),
                  let amount = Double(columns[1].dropLast()), amount >= 0 else { continue }
            result[pid] = UInt64(amount * unit)
        }
        return result
    }

    func collectTopConsumers(sortByCPU: Bool, includeAll: Bool = false) -> [ProcessConsumer] {
        // Group processes by owning macOS Application (via NSRunningApplication, outermost .app bundle, or parent PID).
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/ps")
        proc.arguments = ["-axo", "pid=,ppid=,pcpu=,rss=,comm="]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        guard (try? proc.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()

        guard let output = String(data: data, encoding: .utf8) else { return [] }

        let runningApps = NSWorkspace.shared.runningApplications
        var appByPID: [pid_t: NSRunningApplication] = [:]
        var appByBundlePath: [String: NSRunningApplication] = [:]
        for app in runningApps {
            appByPID[app.processIdentifier] = app
            if let path = app.bundleURL?.path {
                appByBundlePath[path] = app
            }
        }

        struct RawProc {
            let pid: pid_t
            let ppid: pid_t
            let cpu: Double
            let memBytes: UInt64
            let comm: String
        }

        // The top five are apps, which can be read directly. Other users' processes only matter in the full list.
        let systemFootprints = includeAll && !sortByCPU ? systemFootprints() : [:]

        var rawList: [RawProc] = []
        var parentOf: [pid_t: pid_t] = [:]

        for line in output.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let parts = trimmed.split(maxSplits: 4, omittingEmptySubsequences: true, whereSeparator: { $0.isWhitespace })
            guard parts.count == 5,
                  let pid = pid_t(parts[0]),
                  let ppid = pid_t(parts[1]),
                  let cpu = Double(parts[2]),
                  let rssKB = UInt64(parts[3]) else { continue }
            let comm = String(parts[4])
            parentOf[pid] = ppid
            rawList.append(RawProc(pid: pid, ppid: ppid, cpu: cpu, memBytes: Self.memoryFootprint(of: pid) ?? systemFootprints[pid] ?? rssKB * 1024, comm: comm))
        }

        func owningGUIApp(for pid: pid_t) -> NSRunningApplication? {
            var cur = pid
            for _ in 0..<16 { // Tools run from a terminal can be nested deeply
                if let app = appByPID[cur], app.activationPolicy == .regular {
                    return app
                }
                guard let next = parentOf[cur], next > 1, next != cur else { break }
                cur = next
            }
            return nil
        }

        struct Agg {
            var pid: pid_t
            var name: String
            var cpu: Double
            var memBytes: UInt64
            var bundleID: String?
            var bundlePath: String?
            var isApp: Bool
            var canQuit: Bool
            var parts: [String: ProcessPart] = [:]
        }

        var grouped: [String: Agg] = [:]

        for item in rawList {
            let baseName = URL(fileURLWithPath: item.comm).lastPathComponent
            if baseName == "ps" || (!includeAll && (baseName == "kernel_task" || baseName == "WindowServer")) { continue }

            // 1. Check outermost .app bundle in path (catches Chrome Helper, Electron Helper, etc.)
            let bundleInfo = Self.topLevelAppBundle(fromPath: item.comm)
            let matchedApp: NSRunningApplication? =
                (bundleInfo.flatMap { appByBundlePath[$0.bundlePath] })
                ?? owningGUIApp(for: item.pid)
                ?? appByPID[item.pid]

            let displayName = matchedApp?.localizedName ?? bundleInfo?.appName ?? baseName
            let bundlePath = matchedApp?.bundleURL?.path ?? bundleInfo?.bundlePath
            let key = matchedApp?.bundleIdentifier ?? bundlePath ?? displayName
            let targetPID = matchedApp?.processIdentifier ?? item.pid
            let canQuit = matchedApp.map {
                ProcessConsumer.isSafeToQuit(policy: $0.activationPolicy, bundlePath: $0.bundleURL?.path)
            } ?? false
            let isGUI = (matchedApp?.activationPolicy == .regular) || (bundlePath != nil)

            if var existing = grouped[key] {
                existing.cpu += item.cpu
                existing.memBytes += item.memBytes
                if matchedApp?.activationPolicy == .regular {
                    existing.pid = targetPID
                    existing.isApp = true
                    existing.canQuit = canQuit
                }
                if existing.bundlePath == nil { existing.bundlePath = bundlePath }
                grouped[key] = existing
            } else {
                grouped[key] = Agg(
                    pid: targetPID,
                    name: displayName,
                    cpu: item.cpu,
                    memBytes: item.memBytes,
                    bundleID: matchedApp?.bundleIdentifier,
                    bundlePath: bundlePath,
                    isApp: isGUI,
                    canQuit: canQuit
                )
            }
            if let name = ProcessPart.name(fromCommand: item.comm) {
                var part = grouped[key]?.parts[name] ?? ProcessPart(name: name, count: 0, cpuPercent: 0, memoryBytes: 0)
                part.count += 1
                part.cpuPercent += item.cpu
                part.memoryBytes += item.memBytes
                grouped[key]?.parts[name] = part
            }
        }

        // Prefer real GUI / .app applications when available, falling back to all processes
        let appOnly = grouped.values.filter { $0.isApp }
        let pool = !includeAll && appOnly.count >= 3 ? appOnly : Array(grouped.values)

        let sorted = pool.sorted { a, b in
            sortByCPU ? (a.cpu > b.cpu) : (a.memBytes > b.memBytes)
        }

        return sorted.prefix(includeAll ? sorted.count : 5).map {
            ProcessConsumer(
                id: $0.pid,
                name: $0.name,
                cpuPercent: $0.cpu,
                memoryBytes: $0.memBytes,
                bundleIdentifier: $0.bundleID,
                appBundlePath: $0.bundlePath,
                isApp: $0.isApp,
                canQuit: $0.canQuit,
                parts: ProcessPart.largest(Array($0.parts.values), byCPU: sortByCPU)
            )
        }
    }

    func runSpeedTest() async throws -> SpeedTestResult {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/networkQuality")
                proc.arguments = ["-c"]
                let pipe = Pipe()
                proc.standardOutput = pipe
                proc.standardError = FileHandle.nullDevice
                do {
                    try proc.run()
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    proc.waitUntilExit()
                    guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                        throw NSError(domain: "MacPulse", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid networkQuality output"])
                    }
                    let dlBps = (json["dl_throughput"] as? Double) ?? 0
                    let ulBps = (json["ul_throughput"] as? Double) ?? 0
                    let rtt = (json["base_rtt"] as? Double) ?? 0
                    continuation.resume(returning: SpeedTestResult(
                        downloadMbps: dlBps / 1_000_000.0,
                        uploadMbps: ulBps / 1_000_000.0,
                        latencyMs: rtt
                    ))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}
