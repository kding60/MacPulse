import Foundation
import IOKit
import IOKit.ps

// MARK: - AppleSMC Structs (Exact 80-byte C ABI layout)

private struct SMCVersion {
    var major: UInt8 = 0
    var minor: UInt8 = 0
    var build: UInt8 = 0
    var reserved: UInt8 = 0
    var release: UInt16 = 0
}

private struct SMCPLimitData {
    var version: UInt16 = 0
    var length: UInt16 = 0
    var cpuPLimit: UInt32 = 0
    var gpuPLimit: UInt32 = 0
    var memPLimit: UInt32 = 0
}

private struct SMCKeyInfoData {
    var dataSize: UInt32 = 0
    var dataType: UInt32 = 0
    var dataAttributes: UInt8 = 0
    var pad0: UInt8 = 0
    var pad1: UInt8 = 0
    var pad2: UInt8 = 0
}

private typealias SMCBytes = (
    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
)

private struct SMCKeyData {
    var key: UInt32 = 0
    var vers: SMCVersion = SMCVersion()
    var pLimitData: SMCPLimitData = SMCPLimitData()
    var keyInfo: SMCKeyInfoData = SMCKeyInfoData()
    var result: UInt8 = 0
    var status: UInt8 = 0
    var data8: UInt8 = 0
    var pad: UInt8 = 0
    var data32: UInt32 = 0
    var bytes: SMCBytes = (
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    )
}

private let kKernelIndexSMC: UInt32 = 2
private let kSMCCmdReadBytes: UInt8 = 5
private let kSMCCmdWriteBytes: UInt8 = 6
private let kSMCCmdReadIndex: UInt8 = 8
private let kSMCCmdReadKeyInfo: UInt8 = 9

private func fourCC(_ s: String) -> UInt32 {
    var result: UInt32 = 0
    for byte in s.utf8.prefix(4) {
        result = (result << 8) | UInt32(byte)
    }
    return result
}

private final class AppleSMCClient {
    private var conn: io_connect_t = 0

    init() throws {
        precondition(MemoryLayout<SMCKeyData>.size == 80, "SMCKeyData ABI mismatch: \(MemoryLayout<SMCKeyData>.size)")
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else {
            throw NSError(domain: "MacPulseSMC", code: 1, userInfo: [NSLocalizedDescriptionKey: "AppleSMC service not found"])
        }
        defer { IOObjectRelease(service) }
        let kr = IOServiceOpen(service, mach_task_self_, 0, &conn)
        guard kr == kIOReturnSuccess else {
            throw NSError(domain: "MacPulseSMC", code: Int(kr), userInfo: [NSLocalizedDescriptionKey: "Failed to open AppleSMC (kr=\(kr))"])
        }
    }

    deinit {
        if conn != 0 {
            IOServiceClose(conn)
        }
    }

    private func call(_ input: inout SMCKeyData) throws -> SMCKeyData {
        var output = SMCKeyData()
        var outputSize = MemoryLayout<SMCKeyData>.size
        let kr = IOConnectCallStructMethod(
            conn,
            kKernelIndexSMC,
            &input,
            MemoryLayout<SMCKeyData>.size,
            &output,
            &outputSize
        )
        guard kr == kIOReturnSuccess else {
            throw NSError(domain: "MacPulseSMC", code: Int(kr), userInfo: [NSLocalizedDescriptionKey: "SMC call failed (kr=\(kr))"])
        }
        return output
    }

    func listKeys(prefix: String) -> [String] {
        guard let countBytes = try? readBytes("#KEY"), countBytes.count == 4 else { return [] }
        let total = Int(countBytes[0]) << 24 | Int(countBytes[1]) << 16 | Int(countBytes[2]) << 8 | Int(countBytes[3])
        var matches: [String] = []
        for idx in 0..<total {
            var input = SMCKeyData()
            input.data8 = kSMCCmdReadIndex
            input.data32 = UInt32(idx)
            guard let out = try? call(&input), out.result == 0 else { continue }
            let k = out.key
            let chars: [UInt8] = [
                UInt8((k >> 24) & 0xFF),
                UInt8((k >> 16) & 0xFF),
                UInt8((k >> 8) & 0xFF),
                UInt8(k & 0xFF)
            ]
            let name = String(decoding: chars, as: UTF8.self)
            if name.hasPrefix(prefix) {
                matches.append(name)
            }
        }
        return matches
    }

    func keyInfo(_ key: String) throws -> SMCKeyInfoData {
        var input = SMCKeyData()
        input.key = fourCC(key)
        input.data8 = kSMCCmdReadKeyInfo
        let out = try call(&input)
        guard out.result == 0 else {
            throw NSError(domain: "MacPulseSMC", code: Int(out.result), userInfo: [NSLocalizedDescriptionKey: "SMC key \(key) unavailable (result=\(out.result))"])
        }
        return out.keyInfo
    }

    func readBytes(_ key: String) throws -> [UInt8] {
        let info = try keyInfo(key)
        var input = SMCKeyData()
        input.key = fourCC(key)
        input.keyInfo.dataSize = info.dataSize
        input.data8 = kSMCCmdReadBytes
        let out = try call(&input)
        guard out.result == 0 else {
            throw NSError(domain: "MacPulseSMC", code: Int(out.result), userInfo: [NSLocalizedDescriptionKey: "SMC read \(key) failed (result=\(out.result))"])
        }
        return withUnsafeBytes(of: out.bytes) { raw in
            Array(raw.prefix(Int(info.dataSize)))
        }
    }

    func writeBytes(_ key: String, _ data: [UInt8], knownInfo: SMCKeyInfoData? = nil) throws {
        let info = try knownInfo ?? keyInfo(key)
        var input = SMCKeyData()
        input.key = fourCC(key)
        input.keyInfo.dataSize = info.dataSize
        input.data8 = kSMCCmdWriteBytes
        withUnsafeMutableBytes(of: &input.bytes) { raw in
            for (idx, byte) in data.prefix(Int(info.dataSize)).enumerated() {
                raw[idx] = byte
            }
        }
        let out = try call(&input)
        guard out.result == 0 else {
            throw NSError(domain: "MacPulseSMC", code: Int(out.result), userInfo: [NSLocalizedDescriptionKey: "SMC write \(key) failed (result=\(out.result))"])
        }
    }
}

// MARK: - CLI Commands

private func printStatus(_ smc: AppleSMCClient) {
    let keys = ["CH0B", "CH0C", "CH0I", "CHTE", "CHTC", "CHIE", "bfD0", "bfE0", "bfF0"]
    var payload: [String: String] = [:]
    for key in keys {
        if let bytes = try? smc.readBytes(key) {
            payload[key] = bytes.map { String(format: "%02x", $0) }.joined()
        }
    }
    if let jsonData = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
       let str = String(data: jsonData, encoding: .utf8) {
        print(str)
    } else {
        print("{}")
    }
}

private func isWritable(_ info: SMCKeyInfoData) -> Bool {
    (info.dataAttributes & 0x40) != 0
}

private func leUInt32Bytes(_ value: UInt32) -> [UInt8] {
    let le = value.littleEndian
    return withUnsafeBytes(of: le) { Array($0) }
}

private let kExitAdapterCutoffRequired: Int32 = 10

private func trySetFirmwareLimit(_ smc: AppleSMCClient, enabled: Bool, upperPercent: Int, lowerPercent: Int) -> Bool {
    guard let f0 = try? smc.keyInfo("bfF0"), isWritable(f0),
          let d0 = try? smc.keyInfo("bfD0"), isWritable(d0), d0.dataSize >= 4,
          let e0 = try? smc.keyInfo("bfE0"), isWritable(e0), e0.dataSize >= 4 else {
        return false
    }
    do {
        if enabled {
            let clampedUpper = UInt32(min(100, max(50, upperPercent)))
            let clampedLower = UInt32(min(Int(clampedUpper), max(20, lowerPercent)))
            try smc.writeBytes("bfD0", leUInt32Bytes(clampedUpper), knownInfo: d0)
            try smc.writeBytes("bfE0", leUInt32Bytes(clampedLower), knownInfo: e0)
            do {
                try smc.writeBytes("bfF0", [0x01], knownInfo: f0)
            } catch {
                // Roll back threshold registers if activation key is entitlement-gated
                _ = try? smc.writeBytes("bfD0", leUInt32Bytes(0), knownInfo: d0)
                _ = try? smc.writeBytes("bfE0", leUInt32Bytes(0), knownInfo: e0)
                throw error
            }
        } else {
            try smc.writeBytes("bfF0", [0x00], knownInfo: f0)
            try smc.writeBytes("bfD0", leUInt32Bytes(0), knownInfo: d0)
            try smc.writeBytes("bfE0", leUInt32Bytes(0), knownInfo: e0)
        }
        return true
    } catch {
        return false
    }
}

private func restoreACAdapter(_ smc: AppleSMCClient) -> Bool {
    var restoredAny = false
    for key in ["CH0I", "CHIE"] {
        if let info = try? smc.keyInfo(key), isWritable(info) {
            if (try? smc.writeBytes(key, [0x00], knownInfo: info)) != nil {
                restoredAny = true
            }
        }
    }
    return restoredAny
}

private func setCharging(
    _ smc: AppleSMCClient,
    enabled: Bool,
    limitPercent: Int = 80,
    allowAdapterCutoff: Bool = true
) throws {
    if enabled {
        // Restore all writable charging-inhibit, firmware-limit, and adapter-cutoff keys so AC is always re-enabled.
        var wroteAny = false
        for key in ["CH0B", "CH0C"] {
            if let info = try? smc.keyInfo(key), isWritable(info),
               (try? smc.writeBytes(key, [0x00], knownInfo: info)) != nil {
                wroteAny = true
            }
        }
        for key in ["CHTE", "CHTC"] {
            if let info = try? smc.keyInfo(key), isWritable(info), info.dataSize >= 4,
               (try? smc.writeBytes(key, [0x00, 0x00, 0x00, 0x00], knownInfo: info)) != nil {
                wroteAny = true
            }
        }
        if trySetFirmwareLimit(smc, enabled: false, upperPercent: 0, lowerPercent: 0) {
            wroteAny = true
        }
        if restoreACAdapter(smc) {
            wroteAny = true
        }
        guard wroteAny else {
            throw NSError(domain: "MacPulseSMC", code: 2, userInfo: [NSLocalizedDescriptionKey: "No writable charging SMC key found"])
        }
        return
    }

    // Pausing charging: prefer keys that keep the AC adapter connected (ExternalConnected = Yes)
    // so clamshell mode and external displays never drop.

    // 1. Legacy Apple Silicon (macOS 12-15): CH0B + CH0C = 02 pauses charging while keeping AC connected.
    var wroteLegacy = false
    for key in ["CH0B", "CH0C"] {
        if let info = try? smc.keyInfo(key), isWritable(info) {
            if (try? smc.writeBytes(key, [0x02], knownInfo: info)) != nil {
                wroteLegacy = true
            }
        }
    }
    if wroteLegacy {
        _ = restoreACAdapter(smc)
        print("{\"method\":\"legacy-inhibit\"}")
        return
    }

    // 2. Writable 4-byte charge-inhibit key (CHTE / CHTC) if firmware allows writes (keeps AC connected).
    for key in ["CHTE", "CHTC"] {
        if let info = try? smc.keyInfo(key), isWritable(info), info.dataSize >= 4 {
            if (try? smc.writeBytes(key, [0x01, 0x00, 0x00, 0x00], knownInfo: info)) != nil {
                _ = restoreACAdapter(smc)
                print("{\"method\":\"charge-inhibit\"}")
                return
            }
        }
    }

    // 3. Modern Apple Silicon firmware SoC limit keys (bfD0 upper, bfE0 lower, bfF0 enable) — keeps AC connected.
    let lowerPercent = max(20, limitPercent - 2)
    if trySetFirmwareLimit(smc, enabled: true, upperPercent: limitPercent, lowerPercent: lowerPercent) {
        _ = restoreACAdapter(smc)
        print("{\"method\":\"firmware-limit\"}")
        return
    }

    // 4. Fallback: CHIE = 0x08 inhibits AC adapter input (ExternalConnected = No).
    //    If caller disallowed adapter cutoff (e.g., external display / clamshell mode active), restore AC and signal.
    if let info = try? smc.keyInfo("CHIE"), isWritable(info) {
        if !allowAdapterCutoff {
            _ = try? smc.writeBytes("CHIE", [0x00], knownInfo: info)
            fputs("ADAPTER_CUTOFF_REQUIRED: Only CHIE adapter-cutoff is writable on this macOS version.\n", stderr)
            exit(kExitAdapterCutoffRequired)
        }
        try smc.writeBytes("CHIE", [0x08], knownInfo: info)
        print("{\"method\":\"adapter-cutoff\"}")
        return
    }

    throw NSError(domain: "MacPulseSMC", code: 2, userInfo: [NSLocalizedDescriptionKey: "No writable charging SMC key found"])
}

private func setDischarging(_ smc: AppleSMCClient, forced: Bool) throws {
    // Legacy Apple Silicon: CH0I = 01 forces discharge, 00 restores AC.
    // macOS Tahoe (26.x): CHIE = 08 inhibits adapter (forces discharge), 00 restores AC.
    if let info = try? smc.keyInfo("CH0I"), isWritable(info) {
        try smc.writeBytes("CH0I", [forced ? 0x01 : 0x00], knownInfo: info)
    } else if let info = try? smc.keyInfo("CHIE"), isWritable(info) {
        try smc.writeBytes("CHIE", [forced ? 0x08 : 0x00], knownInfo: info)
    } else {
        throw NSError(domain: "MacPulseSMC", code: 3, userInfo: [NSLocalizedDescriptionKey: "No writable discharge SMC key found"])
    }
}

// MARK: - Hold Watcher

private let safetyFloorPercent = 20

private let ownerPath = "/var/run/macpulse-smc.owner"

/// The keys on this Mac that can pause charging or cut the adapter off. Looks three times, as a lookup can fail.
private func findHoldKeys(_ smc: AppleSMCClient) -> Set<String> {
    var found: Set<String> = []
    for attempt in 0..<3 {
        if attempt > 0 { usleep(200_000) }
        for key in ["CH0B", "CH0C", "CHTE", "CHTC", "bfF0", "CH0I", "CHIE"] {
            if let info = try? smc.keyInfo(key), isWritable(info) { found.insert(key) }
        }
    }
    return found
}

private func batteryPercent() -> Int? {
    guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
          let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
    for source in sources {
        guard let details = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
              details[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
              let current = details[kIOPSCurrentCapacityKey] as? Int,
              let maximum = details[kIOPSMaxCapacityKey] as? Int, maximum > 0 else { continue }
        return current * 100 / maximum
    }
    return nil
}

/// Call after pausing charging or cutting the adapter off for the app `owner`.
private func startWatcher(owner: pid_t?, _ smc: AppleSMCClient) throws {
    guard let owner else { return }
    if let path = HoldWatcher.executablePath(),
       HoldWatcher.spawnDetached(path: path, arguments: ["watch", "\(owner)"]) { return }
    try setCharging(smc, enabled: true)
    throw NSError(domain: "MacPulseSMC", code: 4, userInfo: [NSLocalizedDescriptionKey: "Could not start the charging safety watcher"])
}

private func runWatcher(owner: pid_t) throws {
    let lockPath = "/var/run/macpulse-smc-\(owner).lock"
    guard HoldWatcher.acquireLock(path: lockPath) else { return }
    var client = try? AppleSMCClient()
    for _ in 0..<30 where client == nil {
        sleep(1)
        client = try? AppleSMCClient()
    }
    guard let smc = client else { throw NSError(domain: "MacPulseSMC", code: 5, userInfo: [NSLocalizedDescriptionKey: "Could not open the SMC"]) }
    let keys = findHoldKeys(smc)
    HoldWatcher.run(
        owner: owner,
        // A key that can't be read may well be holding: assume so and try again.
        isHeld: { keys.contains { key in (try? smc.readBytes(key))?.contains { $0 != 0 } ?? true } },
        isAtSafetyFloor: { (batteryPercent() ?? 100) <= safetyFloorPercent },
        isReplaced: { HoldWatcher.isReplaced(owner: owner, path: ownerPath) },
        release: { try? setCharging(smc, enabled: true) }
    )
    if kill(owner, 0) != 0 { unlink(lockPath) }
}

private func runPurge() throws {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/sbin/purge")
    try proc.run()
    proc.waitUntilExit()
    if proc.terminationStatus != 0 {
        throw NSError(domain: "MacPulseSMC", code: Int(proc.terminationStatus), userInfo: [NSLocalizedDescriptionKey: "purge exited with status \(proc.terminationStatus)"])
    }
}

// MARK: - Entry Point

var args = Array(CommandLine.arguments.dropFirst())
var owner: pid_t?
if let index = args.firstIndex(of: "--owner"), index + 1 < args.count {
    owner = pid_t(args[index + 1]).flatMap { $0 > 1 ? $0 : nil }
    args.removeSubrange(index...(index + 1))
}
guard let command = args.first else {
    fputs("Usage: macpulse-smc <version|status|charge-on|charge-off|discharge-on|discharge-off|purge>\n", stderr)
    exit(2)
}

do {
    switch command {
    case "version":
        print(helperVersion)
    case "watch":
        guard args.count > 1, let pid = pid_t(args[1]), pid > 1 else {
            fputs("Usage: macpulse-smc watch <pid>\n", stderr)
            exit(2)
        }
        try runWatcher(owner: pid)
    case "status":
        let smc = try AppleSMCClient()
        printStatus(smc)
    case "probe":
        let smc = try AppleSMCClient()
        let prefix = args.count > 1 ? args[1] : "CH"
        let chKeys = smc.listKeys(prefix: prefix)
        for k in chKeys {
            let info = try? smc.keyInfo(k)
            let attrs = info?.dataAttributes ?? 0
            let writable = (attrs & 0x40) != 0 ? "W" : "-"
            let readable = (attrs & 0x80) != 0 ? "R" : "-"
            if prefix.isEmpty && writable != "W" { continue }
            let bytes = (try? smc.readBytes(k))?.map { String(format: "%02x", $0) }.joined() ?? "err"
            print("\(k) [\(readable)\(writable) attr=\(String(format: "0x%02x", attrs)) size=\(info?.dataSize ?? 0)]: \(bytes)")
        }
    case "charge-on":
        let smc = try AppleSMCClient()
        try setCharging(smc, enabled: true)
    case "charge-off":
        let smc = try AppleSMCClient()
        let flags = Array(args.dropFirst())
        let allowAdapterCutoff = !flags.contains("--no-adapter-cutoff")
        let limitPercent = flags.compactMap { Int($0) }.first ?? 80
        if let owner { HoldWatcher.recordOwner(owner, path: ownerPath) }
        try setCharging(smc, enabled: false, limitPercent: limitPercent, allowAdapterCutoff: allowAdapterCutoff)
        try startWatcher(owner: owner, smc)
    case "discharge-on":
        let smc = try AppleSMCClient()
        if let owner { HoldWatcher.recordOwner(owner, path: ownerPath) }
        try setDischarging(smc, forced: true)
        try startWatcher(owner: owner, smc)
    case "discharge-off":
        let smc = try AppleSMCClient()
        try setDischarging(smc, forced: false)
    case "purge":
        try runPurge()
        print("{\"purge\":\"ok\"}")
    default:
        fputs("Unknown command: \(command)\n", stderr)
        exit(2)
    }
} catch {
    fputs("Error: \(error.localizedDescription)\n", stderr)
    exit(1)
}
