import Foundation

/// The subset of PowerUI's private `PowerUISmartChargeClient` that backs System Settings → Battery → Charge Limit.
/// Every method is optional so a selector removed by a macOS update degrades to "unsupported" instead of crashing.
@objc private protocol SmartChargeClient {
    @objc(isMCLSupported) optional func isMCLSupported() -> Bool
    @objc(isMCLCurrentlyEnabled:) optional func mclMode(_ error: NSErrorPointer) -> UInt
    @objc(getMCLLimitWithError:) optional func mclLimit(_ error: NSErrorPointer) -> UInt8
    @objc(availableChargeLimitsWithError:) optional func availableLimits(_ error: NSErrorPointer) -> [NSNumber]?
    @objc(setMCLLimit:error:) optional func setMCLLimit(_ limit: UInt8, error: NSErrorPointer) -> Bool
}

/// Pure decision logic for the macOS-managed limit (unit-testable).
struct NativeChargeLimitPolicy: Sendable {
    /// Nearest limit macOS accepts; ties go to the lower value.
    static func snap(_ percent: Int, to available: [Int]) -> Int {
        available.sorted().min { abs($0 - percent) < abs($1 - percent) } ?? percent
    }

    struct Settings: Equatable, Sendable {
        var limiterEnabled: Bool
        var limitPercent: Int
        var topUpRequested: Bool

        /// The limit macOS should hold for these settings; 100 means no limit.
        var targetLimit: Int { limiterEnabled && !topUpRequested ? limitPercent : 100 }
    }

    /// macOS owns the limit, so a value that differs from ours was set in System Settings and wins.
    static func adopt(_ systemLimit: SystemChargeLimit, into settings: Settings) -> Settings {
        guard case .limit(let percent) = systemLimit, percent != settings.targetLimit else { return settings }
        if percent >= 100 {
            // Keep limitPercent so switching the limiter back on restores the last choice.
            return Settings(limiterEnabled: false, limitPercent: settings.limitPercent, topUpRequested: false)
        }
        return Settings(limiterEnabled: true, limitPercent: percent, topUpRequested: false)
    }
}

enum SystemChargeLimit: Equatable, Sendable {
    case limit(Int) // 100 when macOS has no limit
    case temporarilyOverridden // "Charge to Full Now"; the underlying limit can't be read
    case unreadable
}

protocol ChargeLimitDevice {
    func readSystemLimit() -> SystemChargeLimit
    /// Sets the limit, ending any "Charge to Full Now". Returns an error message, or nil on success.
    func apply(limit: Int) -> String?
}

/// Keeps MacPulse and the macOS charge limit in step. macOS is the source of truth: MacPulse writes only for
/// something the user asked it to do, and re-reads the limit first so a change made in System Settings is not lost.
/// Not thread-safe: confine to one serial queue.
final class NativeLimitManager: @unchecked Sendable {
    enum Request: Sendable {
        case sync(batteryPercent: Int)
        case setEnabled(Bool)
        case setLimit(Int)
        case startTopUp
        case cancelTopUp
        case quit
    }

    enum WriteResult: Equatable, Sendable {
        case notNeeded
        case succeeded
        case failed(String)
    }

    /// The limit to go back to. Present only during a Top Up, so one cut short by a crash is still ended.
    static let topUpRestoreKey = "topUpRestoreLimit"
    static let adoptedKey = "nativeLimitAdopted"

    private(set) var settings: NativeChargeLimitPolicy.Settings
    private let device: any ChargeLimitDevice
    private let defaults: UserDefaults
    /// A limit MacPulse enforced through the SMC helper that macOS has not been given yet.
    private var carryOverPending: Bool

    init(
        device: any ChargeLimitDevice,
        limiterEnabled: Bool,
        limitPercent: Int,
        wasUsingHelper: Bool,
        defaults: UserDefaults = .standard
    ) {
        self.device = device
        self.defaults = defaults
        let restoreLimit = defaults.integer(forKey: Self.topUpRestoreKey)
        settings = restoreLimit > 0
            ? .init(limiterEnabled: true, limitPercent: restoreLimit, topUpRequested: true)
            : .init(limiterEnabled: limiterEnabled, limitPercent: limitPercent, topUpRequested: false)
        carryOverPending = wasUsingHelper && limiterEnabled && !defaults.bool(forKey: Self.adoptedKey)
    }

    func handle(_ request: Request) -> WriteResult {
        switch request {
        case .sync(let batteryPercent):
            let system = device.readSystemLimit()
            if system == .limit(100) {
                if settings.topUpRequested {
                    return batteryPercent >= 100 ? endTopUp() : .notNeeded
                }
                if carryOverPending { return write(settings) }
            }
            adopt(system)
            return .notNeeded

        case .setEnabled(let enabled):
            return write(.init(limiterEnabled: enabled, limitPercent: settings.limitPercent, topUpRequested: false))

        case .setLimit(let percent):
            var new = settings
            new.limitPercent = percent
            if settings.limiterEnabled && !settings.topUpRequested { return write(new) }
            commit(new) // Takes effect when the Top Up ends or the limiter is switched on
            return .notNeeded

        case .startTopUp:
            let system = device.readSystemLimit()
            if system == .temporarilyOverridden { return .notNeeded } // Already charging to full
            if system == .unreadable { return .failed("Could not read the macOS charge limit.") }
            adopt(system)
            guard settings.limiterEnabled, !settings.topUpRequested else { return .notNeeded }
            // Save the limit first: a crash after the write must not lose it.
            defaults.set(settings.limitPercent, forKey: Self.topUpRestoreKey)
            var new = settings
            new.topUpRequested = true
            return write(new)

        case .cancelTopUp:
            guard settings.topUpRequested else { return .notNeeded }
            let system = device.readSystemLimit()
            if case .limit(let percent) = system, percent < 100 {
                adopt(system)
                return .notNeeded
            }
            return endTopUp()

        case .quit:
            // macOS keeps enforcing its own limit after we quit; just don't leave a Top Up behind.
            guard settings.topUpRequested, device.readSystemLimit() == .limit(100) else { return .notNeeded }
            return endTopUp()
        }
    }

    /// On failure the Top Up stays active, so the next sync tries again.
    private func endTopUp() -> WriteResult {
        var new = settings
        new.topUpRequested = false
        return write(new)
    }

    private func write(_ new: NativeChargeLimitPolicy.Settings) -> WriteResult {
        if let error = device.apply(limit: new.targetLimit) {
            let system = device.readSystemLimit()
            if new.topUpRequested && system == .unreadable {
                // It may have taken effect: keep the limit to restore and let the next sync settle it.
                commit(new)
                return .failed(error)
            }
            if system != .limit(new.targetLimit) {
                adopt(system)
                commit(settings)
                return .failed(error)
            }
            // The write landed and only its reply was lost
        }
        carryOverPending = false
        defaults.set(true, forKey: Self.adoptedKey)
        commit(new)
        return .succeeded
    }

    private func adopt(_ system: SystemChargeLimit) {
        guard case .limit(let percent) = system, !(carryOverPending && percent == 100) else { return }
        carryOverPending = false
        defaults.set(true, forKey: Self.adoptedKey)
        commit(NativeChargeLimitPolicy.adopt(system, into: settings))
    }

    private func commit(_ new: NativeChargeLimitPolicy.Settings) {
        settings = new
        if new.topUpRequested {
            defaults.set(new.limitPercent, forKey: Self.topUpRestoreKey)
        } else {
            defaults.removeObject(forKey: Self.topUpRestoreKey)
        }
    }
}

/// Uses macOS's own charge limit (macOS 26.4+, Apple silicon). Unlike the CHIE SMC key, it stops charging while the
/// adapter stays connected, so external displays and clamshell mode keep working. Needs no root helper.
/// Calls are synchronous XPC: use from a background queue only.
final class NativeChargeLimiter: ChargeLimitDevice, @unchecked Sendable {
    private static let modeOff: UInt = 0
    private static let modeTemporarilyOverridden: UInt = 3 // "Charge to Full Now"

    private let object: NSObject
    private let client: SmartChargeClient
    let availableLimits: [Int]

    /// Returns nil when this Mac or macOS version has no native charge limit.
    init?() {
        guard dlopen("/System/Library/PrivateFrameworks/PowerUI.framework/PowerUI", RTLD_NOW) != nil,
              let cls = NSClassFromString("PowerUISmartChargeClient") as? NSObject.Type else { return nil }
        let initializer = NSSelectorFromString("initWithClientName:")
        guard cls.instancesRespond(to: initializer),
              let allocated = (cls as AnyObject).perform(NSSelectorFromString("alloc")),
              // init consumes alloc's +1 and returns its own +1
              let object = allocated.takeUnretainedValue()
                  .perform(initializer, with: "MacPulse" as NSString)?.takeRetainedValue() as? NSObject
        else { return nil }

        let client = unsafeBitCast(object, to: SmartChargeClient.self)
        // A failed XPC call also reads as unsupported, so ask twice before falling back to the SMC helper.
        var isSupported = client.isMCLSupported?() == true
        if !isSupported {
            Thread.sleep(forTimeInterval: 0.5)
            isSupported = client.isMCLSupported?() == true
        }
        guard isSupported else { return nil }
        var error: NSError?
        let limits = (client.availableLimits?(&error) ?? nil)?.map(\.intValue) ?? []
        guard error == nil, !limits.isEmpty else { return nil }

        self.object = object
        self.client = client
        self.availableLimits = limits.sorted()
    }

    func readSystemLimit() -> SystemChargeLimit {
        var error: NSError?
        guard let mode = client.mclMode?(&error), error == nil else { return .unreadable }
        if mode == Self.modeTemporarilyOverridden { return .temporarilyOverridden }
        if mode == Self.modeOff { return .limit(100) }
        guard let limit = client.mclLimit?(&error), error == nil, limit > 0 else { return .unreadable }
        return .limit(Int(limit))
    }

    /// Setting a limit also switches it on. PowerUI's separate `enableMCL:` is not used: it resets the limit to 80%.
    func apply(limit: Int) -> String? {
        if readSystemLimit() == .limit(limit) { return nil }
        var error: NSError?
        guard client.setMCLLimit?(UInt8(clamping: limit), error: &error) == true, error == nil else {
            return "macOS rejected the \(limit)% charge limit. \(error?.localizedDescription ?? "")"
        }
        // macOS accepted it, so only a readable value that differs counts as a failure.
        let result = readSystemLimit()
        return result == .limit(limit) || result == .unreadable ? nil : "macOS did not apply the \(limit)% charge limit."
    }
}
