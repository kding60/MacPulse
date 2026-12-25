import Foundation
import IOKit
import IOKit.ps

// MARK: - Battery Models

enum ChargeLimiterMode: String, Sendable {
    case normal      // Charging allowed up to 100% (or limiter disabled)
    case limited     // Holding at/near charge limit (charging paused)
    case discharging // Forced battery discharge while on AC
    case topUp       // Temporarily charging to 100%, then returns to limited
}

struct BatterySnapshot: Equatable, Sendable {
    let percentage: Int
    let isCharging: Bool
    let isPluggedIn: Bool
    let isFullyCharged: Bool
    let cycleCount: Int
    let maxCycleCount: Int
    let healthPercent: Int
    let temperatureCelsius: Double?
    let watts: Double
    let timeRemainingMinutes: Int?
    var adapterWatts: Int?
    var voltage: Double?
    var capacityMAh: Int?
    var designCapacityMAh: Int?

    /// Lithium cells age quickly above this.
    static let hotCelsius = 45.0

    var timeRemainingText: String? {
        guard let minutes = timeRemainingMinutes, isCharging || !isPluggedIn else { return nil }
        let time = Formatters.uptime(TimeInterval(minutes * 60))
        return isCharging ? "\(time) to full" : "\(time) left"
    }

    static let empty = BatterySnapshot(
        percentage: 0, isCharging: false, isPluggedIn: false, isFullyCharged: false,
        cycleCount: 0, maxCycleCount: 1000, healthPercent: 100,
        temperatureCelsius: nil, watts: 0, timeRemainingMinutes: nil
    )

    var statusLabel: String {
        if isFullyCharged && isPluggedIn { return "Fully charged" }
        if isCharging { return "Charging" }
        if isPluggedIn { return "On power adapter" }
        return "On battery"
    }
}

// MARK: - Pure Charge Governor Decision Logic (Unit-Testable)

enum SMCAction: Equatable, Sendable {
    case none
    case enableCharging
    case pauseCharging
    case forceDischarge
}

struct ChargeGovernorPolicy: Sendable {
    static let safetyFloorPercent = 20

    /// Computes the exact SMC action to take given current battery state and user settings.
    static func decideAction(
        percentage: Int,
        isPluggedIn: Bool,
        limiterEnabled: Bool,
        limitPercent: Int,
        dischargeRequested: Bool,
        topUpRequested: Bool,
        holdACAboveLimit: Bool = false
    ) -> (action: SMCAction, shouldCancelDischarge: Bool, shouldCancelTopUp: Bool) {
        // Safety invariant: never block charging or force discharge at/below 20%.
        if percentage <= safetyFloorPercent {
            return (.enableCharging, true, false)
        }

        if !limiterEnabled {
            return (.enableCharging, true, true)
        }

        if topUpRequested {
            if percentage >= 100 {
                // Reached 100% — end Top Up and hold on AC (avoid CHIE=08 forced discharge)
                return (.enableCharging, true, true)
            }
            return (.enableCharging, true, false)
        }

        if dischargeRequested {
            if percentage <= limitPercent {
                // Discharged down to target limit — stop forced discharge and pause charging
                return (.pauseCharging, true, false)
            }
            return (isPluggedIn ? .forceDischarge : .pauseCharging, false, false)
        }

        // Above the limit without an explicit Discharge: pause charging. The caller must disallow adapter cutoff here
        // so AC stays connected instead of silently draining.
        if holdACAboveLimit && percentage > limitPercent {
            return (.pauseCharging, false, false)
        }

        // Normal charge-limit enforcement with 2% hysteresis to avoid rapid toggle oscillation
        if percentage >= limitPercent {
            return (.pauseCharging, false, false)
        } else if percentage <= max(safetyFloorPercent, limitPercent - 2) {
            return (.enableCharging, false, false)
        } else {
            return (.none, false, false)
        }
    }
}

struct SMCApplyResult: Equatable, Sendable {
    let ok: Bool
    let error: String?
    let deferredForExternalDisplay: Bool
}

// MARK: - Battery Reader & SMC Helper Bridge

final class BatteryService: @unchecked Sendable {
    static let helperPath = "/usr/local/bin/macpulse-smc"
    static let adapterCutoffRequiredExitCode: Int32 = 10
    /// Older helpers ignore newer safety flags. Keep in step with helperVersion in MacPulseSMC.
    static let requiredHelperVersion = 2

    /// macOS's own Maximum Capacity figure, refreshed hourly. Only touched by readBattery(), on the telemetry queue.
    private var cachedMaximumCapacity: (percent: Int?, readAt: Date)?

    func readBattery() -> BatterySnapshot {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return .empty }
        defer { IOObjectRelease(service) }

        var propsRef: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &propsRef, kCFAllocatorDefault, 0) == kIOReturnSuccess,
              let dict = propsRef?.takeRetainedValue() as? [String: Any],
              dict["BatteryInstalled"] as? Bool != false else {
            return .empty
        }

        let currentCap = (dict["CurrentCapacity"] as? Int) ?? 0
        let maxCap = (dict["MaxCapacity"] as? Int) ?? 100
        let percentage = maxCap > 0 ? min(100, max(0, Int(round(Double(currentCap) / Double(maxCap) * 100.0)))) : currentCap

        let health = systemMaximumCapacity() ?? Self.estimatedHealthPercent(
            nominal: dict["NominalChargeCapacity"] as? Int,
            rawMax: dict["AppleRawMaxCapacity"] as? Int,
            design: dict["DesignCapacity"] as? Int
        )

        let cycles = (dict["CycleCount"] as? Int) ?? 0
        let isCharging = (dict["IsCharging"] as? Bool) ?? false
        let externalConnected = (dict["ExternalConnected"] as? Bool) ?? false
        let fullyCharged = (dict["FullyCharged"] as? Bool) ?? (percentage >= 100 && externalConnected)

        // AppleSmartBattery reports Temperature in centi-Kelvin or centi-Celsius (on Apple Silicon it is centi-Celsius e.g. 2950 -> 29.5°C)
        var tempC: Double?
        if let rawTemp = dict["Temperature"] as? Int, rawTemp > 0 {
            let asC = Double(rawTemp) / 100.0
            if asC > 200 {
                tempC = asC - 273.15
            } else {
                tempC = asC
            }
        }

        let voltageMV = (dict["Voltage"] as? Int) ?? 0
        let amperageMA = (dict["InstantAmperage"] as? Int) ?? (dict["Amperage"] as? Int) ?? 0
        let watts = Double(voltageMV) * Double(amperageMA) / 1_000_000.0

        var timeRem: Int?
        if let mins = dict["TimeRemaining"] as? Int, mins > 0 && mins < 6000 {
            timeRem = mins
        }

        return BatterySnapshot(
            percentage: percentage,
            isCharging: isCharging,
            isPluggedIn: externalConnected,
            isFullyCharged: fullyCharged,
            cycleCount: cycles,
            maxCycleCount: 1000,
            healthPercent: health,
            temperatureCelsius: tempC,
            watts: watts,
            timeRemainingMinutes: timeRem,
            adapterWatts: externalConnected ? (dict["AdapterDetails"] as? [String: Any])?["Watts"] as? Int : nil,
            voltage: voltageMV > 0 ? Double(voltageMV) / 1000 : nil,
            capacityMAh: dict["NominalChargeCapacity"] as? Int,
            designCapacityMAh: dict["DesignCapacity"] as? Int
        )
    }

    private func systemMaximumCapacity() -> Int? {
        if let cached = cachedMaximumCapacity, Date().timeIntervalSince(cached.readAt) < 3600 { return cached.percent }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        proc.arguments = ["SPPowerDataType", "-json"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        var percent: Int?
        if (try? proc.run()) != nil {
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            percent = Self.parseMaximumCapacity(data)
        }
        cachedMaximumCapacity = (percent, Date())
        return percent
    }

    static func parseMaximumCapacity(_ json: Data) -> Int? {
        guard let root = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let items = root["SPPowerDataType"] as? [[String: Any]] else { return nil }
        for item in items {
            if let health = item["sppower_battery_health_info"] as? [String: Any],
               let text = health["sppower_battery_health_maximum_capacity"] as? String,
               let percent = Int(text.filter(\.isNumber)), (1...100).contains(percent) {
                return percent
            }
        }
        return nil
    }

    /// Fallback when macOS gives no figure. Nominal capacity is closer to it than the raw value, which reads low.
    static func estimatedHealthPercent(nominal: Int?, rawMax: Int?, design: Int?) -> Int {
        guard let design, design > 0,
              let capacity = [nominal, rawMax].compactMap({ $0 }).first(where: { $0 > 0 }) else { return 100 }
        return min(100, max(1, Int(round(Double(capacity) / Double(design) * 100.0))))
    }

    func isHelperInstalled() -> Bool {
        guard FileManager.default.isExecutableFile(atPath: Self.helperPath) else { return false }
        let res = runHelper(args: ["status"])
        return res.exitCode == 0
    }

    func isHelperCurrent() -> Bool {
        let res = runHelper(args: ["version"])
        return Self.isCurrentVersion(exitCode: res.exitCode, output: res.output)
    }

    /// Helpers from before versioning reject the command.
    static func isCurrentVersion(exitCode: Int32, output: String) -> Bool {
        guard exitCode == 0, let version = Int(output.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        return version >= requiredHelperVersion
    }

    static func helperArguments(
        for action: SMCAction,
        limitPercent: Int = 80,
        allowAdapterCutoff: Bool = true,
        ownerPID: pid_t? = nil
    ) -> [String]? {
        // The helper undoes a pause or discharge if this process goes away without doing so.
        let owner = ownerPID.map { ["--owner", "\($0)"] } ?? []
        switch action {
        case .none:
            return nil
        case .enableCharging:
            return ["charge-on"]
        case .pauseCharging:
            var cmdArgs = ["charge-off", "\(min(100, max(50, limitPercent)))"]
            if !allowAdapterCutoff {
                cmdArgs.append("--no-adapter-cutoff")
            }
            return cmdArgs + owner
        case .forceDischarge:
            return ["discharge-on"] + owner
        }
    }

    @discardableResult
    func applySMCAction(
        _ action: SMCAction,
        limitPercent: Int = 80,
        allowAdapterCutoff: Bool = true
    ) -> SMCApplyResult {
        guard let args = Self.helperArguments(
            for: action,
            limitPercent: limitPercent,
            allowAdapterCutoff: allowAdapterCutoff,
            ownerPID: getpid()
        ) else {
            return SMCApplyResult(ok: true, error: nil, deferredForExternalDisplay: false)
        }
        let res = runHelper(args: args)
        if res.exitCode == 0 {
            return SMCApplyResult(ok: true, error: nil, deferredForExternalDisplay: false)
        }
        if res.exitCode == Self.adapterCutoffRequiredExitCode {
            return SMCApplyResult(ok: true, error: nil, deferredForExternalDisplay: true)
        }
        let msg = res.output.trimmingCharacters(in: .whitespacesAndNewlines)
        return SMCApplyResult(
            ok: false,
            error: msg.isEmpty ? "Helper exited with status \(res.exitCode)" : msg,
            deferredForExternalDisplay: false
        )
    }

    /// Clears a forced discharge so the Mac runs from the adapter again.
    func restoreAdapter() {
        _ = runHelper(args: ["discharge-off"])
    }

    @discardableResult
    func runMemoryPurge() -> Bool {
        runHelper(args: ["purge"]).exitCode == 0
    }

    private func runHelper(args: [String]) -> (exitCode: Int32, output: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        proc.arguments = ["-n", Self.helperPath] + args
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            return (proc.terminationStatus, String(data: data, encoding: .utf8) ?? "")
        } catch {
            return (-1, error.localizedDescription)
        }
    }
}
