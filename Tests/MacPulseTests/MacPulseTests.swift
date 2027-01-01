import AppKit
import SwiftUI
import CoreWLAN
import XCTest
@testable import MacPulse
@testable import MacPulseSMC

final class MacPulseTests: XCTestCase {
    func testChargeGovernorSafetyFloorOverridesDischargeAndLimit() {
        let result = ChargeGovernorPolicy.decideAction(
            percentage: 20,
            isPluggedIn: true,
            limiterEnabled: true,
            limitPercent: 80,
            dischargeRequested: true,
            topUpRequested: false
        )
        XCTAssertEqual(result.action, .enableCharging)
        XCTAssertTrue(result.shouldCancelDischarge)
    }

    func testChargeGovernorPausesAtLimitAndHysteresis() {
        let atLimit = ChargeGovernorPolicy.decideAction(
            percentage: 80,
            isPluggedIn: true,
            limiterEnabled: true,
            limitPercent: 80,
            dischargeRequested: false,
            topUpRequested: false
        )
        XCTAssertEqual(atLimit.action, .pauseCharging)

        // 79% is within 2% hysteresis band -> no churn
        let hysteresis = ChargeGovernorPolicy.decideAction(
            percentage: 79,
            isPluggedIn: true,
            limiterEnabled: true,
            limitPercent: 80,
            dischargeRequested: false,
            topUpRequested: false
        )
        XCTAssertEqual(hysteresis.action, .none)

        // 78% drops below hysteresis -> re-enable charging
        let below = ChargeGovernorPolicy.decideAction(
            percentage: 78,
            isPluggedIn: true,
            limiterEnabled: true,
            limitPercent: 80,
            dischargeRequested: false,
            topUpRequested: false
        )
        XCTAssertEqual(below.action, .enableCharging)
    }

    func testChargeGovernorDischargeAndTopUpLifecycle() {
        let discharging = ChargeGovernorPolicy.decideAction(
            percentage: 92,
            isPluggedIn: true,
            limiterEnabled: true,
            limitPercent: 80,
            dischargeRequested: true,
            topUpRequested: false
        )
        XCTAssertEqual(discharging.action, .forceDischarge)
        XCTAssertFalse(discharging.shouldCancelDischarge)

        let reachedTarget = ChargeGovernorPolicy.decideAction(
            percentage: 80,
            isPluggedIn: true,
            limiterEnabled: true,
            limitPercent: 80,
            dischargeRequested: true,
            topUpRequested: false
        )
        XCTAssertEqual(reachedTarget.action, .pauseCharging)
        XCTAssertTrue(reachedTarget.shouldCancelDischarge)

        let toppingUp = ChargeGovernorPolicy.decideAction(
            percentage: 85,
            isPluggedIn: true,
            limiterEnabled: true,
            limitPercent: 80,
            dischargeRequested: false,
            topUpRequested: true
        )
        XCTAssertEqual(toppingUp.action, .enableCharging)
        XCTAssertFalse(toppingUp.shouldCancelTopUp)

        let toppedUp = ChargeGovernorPolicy.decideAction(
            percentage: 100,
            isPluggedIn: true,
            limiterEnabled: true,
            limitPercent: 80,
            dischargeRequested: false,
            topUpRequested: true
        )
        XCTAssertEqual(toppedUp.action, .enableCharging)
        XCTAssertTrue(toppedUp.shouldCancelTopUp)

        // Starting or waking above limit (or stopping discharge above limit) pauses; it must never keep charging
        let heldAboveLimit = ChargeGovernorPolicy.decideAction(
            percentage: 100,
            isPluggedIn: true,
            limiterEnabled: true,
            limitPercent: 80,
            dischargeRequested: false,
            topUpRequested: false,
            holdACAboveLimit: true
        )
        XCTAssertEqual(heldAboveLimit.action, .pauseCharging)

        // Once at the limit, holdACAboveLimit does not prevent pausing
        let atLimitWithHoldFlag = ChargeGovernorPolicy.decideAction(
            percentage: 80,
            isPluggedIn: true,
            limiterEnabled: true,
            limitPercent: 80,
            dischargeRequested: false,
            topUpRequested: false,
            holdACAboveLimit: true
        )
        XCTAssertEqual(atLimitWithHoldFlag.action, .pauseCharging)
    }

    func testNativeLimitSnapsToValuesMacOSAccepts() {
        let available = [80, 85, 90, 95, 100]
        XCTAssertEqual(NativeChargeLimitPolicy.snap(50, to: available), 80)
        XCTAssertEqual(NativeChargeLimitPolicy.snap(82, to: available), 80)
        XCTAssertEqual(NativeChargeLimitPolicy.snap(83, to: available), 85)
        XCTAssertEqual(NativeChargeLimitPolicy.snap(100, to: available), 100)
        XCTAssertEqual(NativeChargeLimitPolicy.snap(72, to: []), 72)
    }

    func testNativeLimitTarget() {
        typealias Settings = NativeChargeLimitPolicy.Settings
        XCTAssertEqual(Settings(limiterEnabled: true, limitPercent: 80, topUpRequested: false).targetLimit, 80)
        XCTAssertEqual(Settings(limiterEnabled: true, limitPercent: 80, topUpRequested: true).targetLimit, 100)
        XCTAssertEqual(Settings(limiterEnabled: false, limitPercent: 80, topUpRequested: false).targetLimit, 100)
    }

    func testNativeLimitFollowsSystemSettings() {
        typealias Settings = NativeChargeLimitPolicy.Settings
        let on80 = Settings(limiterEnabled: true, limitPercent: 80, topUpRequested: false)
        let off80 = Settings(limiterEnabled: false, limitPercent: 80, topUpRequested: false)
        let toppingUp = Settings(limiterEnabled: true, limitPercent: 80, topUpRequested: true)
        func adopt(_ limit: Int, _ settings: Settings) -> Settings {
            NativeChargeLimitPolicy.adopt(.limit(limit), into: settings)
        }

        // A limit chosen in System Settings wins, whether or not our limiter was on
        let on90 = Settings(limiterEnabled: true, limitPercent: 90, topUpRequested: false)
        XCTAssertEqual(adopt(90, on80), on90)
        XCTAssertEqual(adopt(90, off80), on90)
        // Limit removed in System Settings: switch off but remember the last choice
        XCTAssertEqual(adopt(100, on80), off80)
        // Our own Top Up holds 100 and must not read as "limit removed"
        XCTAssertEqual(adopt(100, toppingUp), toppingUp)
        // A limit set during Top Up ends it
        XCTAssertEqual(adopt(90, toppingUp), on90)
        // Already matching, or temporarily overridden by macOS: unchanged
        XCTAssertEqual(adopt(80, on80), on80)
        XCTAssertEqual(NativeChargeLimitPolicy.adopt(.temporarilyOverridden, into: on80), on80)
        XCTAssertEqual(NativeChargeLimitPolicy.adopt(.unreadable, into: on80), on80)
    }

    // MARK: Native limit sequences

    private final class FakeLimitDevice: ChargeLimitDevice {
        var system: SystemChargeLimit
        var failWrites = false
        var losesReply = false // the write lands, but is reported as failed
        var writes: [Int] = []
        init(_ system: SystemChargeLimit) { self.system = system }
        func readSystemLimit() -> SystemChargeLimit { system }
        func apply(limit: Int) -> String? {
            if failWrites { return "failed" }
            if system != .limit(limit) { writes.append(limit) }
            system = .limit(limit)
            return losesReply ? "failed" : nil
        }
    }

    private func makeLimitDefaults() -> UserDefaults {
        let name = "MacPulseTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
        return defaults
    }

    private func makeManager(
        _ device: FakeLimitDevice, _ defaults: UserDefaults, enabled: Bool = true, helper: Bool = false
    ) -> NativeLimitManager {
        NativeLimitManager(
            device: device, limiterEnabled: enabled, limitPercent: 80, wasUsingHelper: helper, defaults: defaults
        )
    }

    func testNativeLimitFirstLaunchAdoptsWithoutWriting() {
        let limited = FakeLimitDevice(.limit(90))
        let a = makeManager(limited, makeLimitDefaults())
        XCTAssertEqual(a.handle(.sync(batteryPercent: 60)), .notNeeded)
        XCTAssertEqual(a.settings, .init(limiterEnabled: true, limitPercent: 90, topUpRequested: false))

        let unlimited = FakeLimitDevice(.limit(100))
        let b = makeManager(unlimited, makeLimitDefaults())
        _ = b.handle(.sync(batteryPercent: 60))
        XCTAssertFalse(b.settings.limiterEnabled)
        XCTAssertEqual(limited.writes + unlimited.writes, [])
    }

    func testNativeTopUpRestoresCurrentLimitAndRetriesFailure() {
        let device = FakeLimitDevice(.limit(80))
        let manager = makeManager(device, makeLimitDefaults())
        _ = manager.handle(.sync(batteryPercent: 60))
        // Changed in System Settings, and Top Up clicked before MacPulse noticed
        device.system = .limit(90)
        XCTAssertEqual(manager.handle(.startTopUp), .succeeded)
        XCTAssertEqual(manager.handle(.sync(batteryPercent: 95)), .notNeeded)

        device.failWrites = true
        XCTAssertEqual(manager.handle(.sync(batteryPercent: 100)), .failed("failed"))
        XCTAssertTrue(manager.settings.topUpRequested)
        device.failWrites = false
        XCTAssertEqual(manager.handle(.sync(batteryPercent: 100)), .succeeded)
        XCTAssertEqual(manager.settings, .init(limiterEnabled: true, limitPercent: 90, topUpRequested: false))
        XCTAssertEqual(device.writes, [100, 90])
    }

    func testNativeTopUpKeepsLimitWhenStartIsUncertain() {
        let restored = NativeChargeLimitPolicy.Settings(limiterEnabled: true, limitPercent: 90, topUpRequested: false)
        let device = FakeLimitDevice(.limit(90))
        let manager = makeManager(device, makeLimitDefaults())
        device.losesReply = true
        XCTAssertEqual(manager.handle(.startTopUp), .succeeded)
        XCTAssertTrue(manager.settings.topUpRequested)
        device.losesReply = false
        _ = manager.handle(.sync(batteryPercent: 100))
        XCTAssertEqual(manager.settings, restored)
        XCTAssertEqual(device.system, .limit(90))

        // Neither the write nor the read back got an answer, and macOS turns out to be at 100
        final class DroppingDevice: ChargeLimitDevice {
            var system = SystemChargeLimit.limit(90)
            var isDown = false
            func readSystemLimit() -> SystemChargeLimit { isDown ? .unreadable : system }
            func apply(limit: Int) -> String? {
                system = .limit(limit)
                if limit == 100 { isDown = true; return "failed" }
                return nil
            }
        }
        let dropping = DroppingDevice()
        let other = NativeLimitManager(
            device: dropping, limiterEnabled: true, limitPercent: 80, wasUsingHelper: false, defaults: makeLimitDefaults()
        )
        XCTAssertEqual(other.handle(.startTopUp), .failed("failed"))
        dropping.isDown = false
        XCTAssertEqual(other.handle(.sync(batteryPercent: 100)), .succeeded)
        XCTAssertEqual(other.settings, restored)
        XCTAssertEqual(dropping.system, .limit(90))
    }

    func testNativeTopUpInterruptedByCrash() {
        let device = FakeLimitDevice(.limit(90))
        let defaults = makeLimitDefaults()
        let crashed = makeManager(device, defaults)
        _ = crashed.handle(.startTopUp)

        // Limit untouched since: the Top Up is finished after relaunch
        let relaunched = makeManager(device, defaults)
        XCTAssertTrue(relaunched.settings.topUpRequested)
        XCTAssertEqual(relaunched.handle(.sync(batteryPercent: 100)), .succeeded)
        XCTAssertEqual(device.system, .limit(90))

        // Limit changed in System Settings meanwhile: that wins
        _ = relaunched.handle(.startTopUp)
        device.system = .limit(85)
        let again = makeManager(device, defaults)
        XCTAssertEqual(again.handle(.sync(batteryPercent: 100)), .notNeeded)
        XCTAssertEqual(again.settings, .init(limiterEnabled: true, limitPercent: 85, topUpRequested: false))
        XCTAssertFalse(makeManager(device, defaults).settings.topUpRequested)
        XCTAssertEqual(device.writes, [100, 90, 100])
    }

    func testNativeTopUpCancelQuitAndOverride() {
        let device = FakeLimitDevice(.limit(90))
        let manager = makeManager(device, makeLimitDefaults())
        _ = manager.handle(.startTopUp)
        _ = manager.handle(.cancelTopUp)
        XCTAssertEqual(device.system, .limit(90))
        _ = manager.handle(.startTopUp)
        XCTAssertEqual(manager.handle(.quit), .succeeded)
        XCTAssertEqual(device.system, .limit(90))

        // Quitting must not overwrite a limit set during the Top Up
        _ = manager.handle(.startTopUp)
        device.system = .limit(85)
        XCTAssertEqual(manager.handle(.quit), .notNeeded)
        XCTAssertEqual(device.system, .limit(85))
        _ = manager.handle(.sync(batteryPercent: 95))

        // "Charge to Full Now" is macOS's own top up: leave it alone
        device.system = .temporarilyOverridden
        XCTAssertEqual(manager.handle(.startTopUp), .notNeeded)
        XCTAssertEqual(manager.handle(.sync(batteryPercent: 100)), .notNeeded)
        XCTAssertEqual(device.system, .temporarilyOverridden)
        XCTAssertFalse(manager.settings.topUpRequested)
    }

    func testNativeLimitCarriesOverHelperLimitOnce() {
        let device = FakeLimitDevice(.limit(100))
        let defaults = makeLimitDefaults()
        device.failWrites = true
        XCTAssertEqual(makeManager(device, defaults, helper: true).handle(.sync(batteryPercent: 60)), .failed("failed"))

        // Retried on the next launch
        device.failWrites = false
        let manager = makeManager(device, defaults, helper: true)
        XCTAssertEqual(manager.handle(.sync(batteryPercent: 60)), .succeeded)
        XCTAssertEqual(device.system, .limit(80))

        // Only once: removing the limit in System Settings later sticks
        device.system = .limit(100)
        let later = makeManager(device, defaults, helper: true)
        XCTAssertEqual(later.handle(.sync(batteryPercent: 60)), .notNeeded)
        XCTAssertFalse(later.settings.limiterEnabled)
    }

    func testNativeLimitUserChanges() {
        let device = FakeLimitDevice(.limit(80))
        let manager = makeManager(device, makeLimitDefaults())
        XCTAssertEqual(manager.handle(.setLimit(90)), .succeeded)
        XCTAssertEqual(manager.handle(.setEnabled(false)), .succeeded)
        XCTAssertEqual(device.system, .limit(100))
        XCTAssertEqual(manager.handle(.setLimit(85)), .notNeeded)
        XCTAssertEqual(manager.handle(.setEnabled(true)), .succeeded)
        XCTAssertEqual(device.system, .limit(85))

        // A failed change goes back to showing what macOS has
        device.failWrites = true
        XCTAssertEqual(manager.handle(.setLimit(95)), .failed("failed"))
        XCTAssertEqual(manager.settings, .init(limiterEnabled: true, limitPercent: 85, topUpRequested: false))
        XCTAssertEqual(manager.handle(.startTopUp), .failed("failed"))
        XCTAssertEqual(manager.settings, .init(limiterEnabled: true, limitPercent: 85, topUpRequested: false))
    }

    func testBatteryHealth() {
        let json = """
        {"SPPowerDataType": [
          {"_name": "spbattery_information",
           "sppower_battery_health_info": {"sppower_battery_health": "Good", "sppower_battery_health_maximum_capacity": "87%"}},
          {"_name": "sppower_information"}
        ]}
        """
        XCTAssertEqual(BatteryService.parseMaximumCapacity(Data(json.utf8)), 87)
        XCTAssertNil(BatteryService.parseMaximumCapacity(Data(#"{"SPPowerDataType": []}"#.utf8)))
        XCTAssertNil(BatteryService.parseMaximumCapacity(Data()))

        XCTAssertEqual(BatteryService.estimatedHealthPercent(nominal: 7576, rawMax: 7332, design: 8694), 87)
        XCTAssertEqual(BatteryService.estimatedHealthPercent(nominal: nil, rawMax: 7332, design: 8694), 84)
        XCTAssertEqual(BatteryService.estimatedHealthPercent(nominal: 9000, rawMax: nil, design: 8694), 100)
        XCTAssertEqual(BatteryService.estimatedHealthPercent(nominal: nil, rawMax: nil, design: 8694), 100)
    }

    func testNetworkSpeedIgnoresReconnectedInterfaces() {
        let moved = SystemTelemetryCollector.bytesTransferred(
            from: ["en1": (1_000, 500), "en2": (9_000, 9_000)],
            to: ["en0": (74_000_000_000, 14_000_000_000), "en1": (1_300, 700), "en2": (10, 10)]
        )
        XCTAssertEqual(moved.received, 300)
        XCTAssertEqual(moved.sent, 200)
    }

    func testWiFiSecurityOnlyRatesKnownStrongTypesAsStrong() {
        for strong in [CWSecurity.wpa2Personal, .wpa3Personal, .wpa2Enterprise, .wpa3Enterprise, .OWE] {
            XCTAssertTrue(SystemTelemetryCollector.wifiSecurity(strong).isStrong)
        }
        for weak in [CWSecurity.none, .WEP, .dynamicWEP, .wpaPersonal, .wpaEnterprise, .oweTransition, .unknown] {
            XCTAssertFalse(SystemTelemetryCollector.wifiSecurity(weak).isStrong)
        }
    }

    func testDirectorySizeCountsDeepFilesOnce() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("MacPulseTests-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let deep = (1...12).reduce(root) { $0.appendingPathComponent("d\($1)") }
        try fm.createDirectory(at: deep, withIntermediateDirectories: true)
        let file = deep.appendingPathComponent("payload")
        try Data(repeating: 1, count: 1_000_000).write(to: file)

        let svc = StorageCleanerService()
        let size = svc.directorySize(root)
        XCTAssertGreaterThanOrEqual(size, 1_000_000)
        XCTAssertLessThan(size, 1_100_000)
        XCTAssertEqual(svc.directorySize(file), size)

        try fm.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: file)
        try fm.linkItem(at: file, to: root.appendingPathComponent("hardlink"))
        XCTAssertEqual(svc.directorySize(root), size)
        XCTAssertEqual(svc.directorySize(root.appendingPathComponent("missing")), 0)
    }

    func testHelperArgumentsForDisplaySafeChargingControl() {
        XCTAssertNil(BatteryService.helperArguments(for: .none, limitPercent: 80, allowAdapterCutoff: true))
        XCTAssertEqual(
            BatteryService.helperArguments(for: .enableCharging, limitPercent: 80, allowAdapterCutoff: false),
            ["charge-on"]
        )
        XCTAssertEqual(
            BatteryService.helperArguments(for: .pauseCharging, limitPercent: 80, allowAdapterCutoff: true),
            ["charge-off", "80"]
        )
        XCTAssertEqual(
            BatteryService.helperArguments(for: .pauseCharging, limitPercent: 80, allowAdapterCutoff: false),
            ["charge-off", "80", "--no-adapter-cutoff"]
        )
        XCTAssertEqual(
            BatteryService.helperArguments(for: .pauseCharging, limitPercent: 120, allowAdapterCutoff: false),
            ["charge-off", "100", "--no-adapter-cutoff"]
        )
        XCTAssertEqual(
            BatteryService.helperArguments(for: .forceDischarge, limitPercent: 80, allowAdapterCutoff: true),
            ["discharge-on"]
        )
        XCTAssertEqual(
            BatteryService.helperArguments(for: .pauseCharging, limitPercent: 80, allowAdapterCutoff: false, ownerPID: 42),
            ["charge-off", "80", "--no-adapter-cutoff", "--owner", "42"]
        )
        XCTAssertEqual(BatteryService.helperArguments(for: .forceDischarge, ownerPID: 42), ["discharge-on", "--owner", "42"])
        XCTAssertEqual(BatteryService.helperArguments(for: .enableCharging, ownerPID: 42), ["charge-on"])
    }

    func testHelperVersionCheck() {
        XCTAssertEqual(BatteryService.requiredHelperVersion, helperVersion)
        XCTAssertTrue(BatteryService.isCurrentVersion(exitCode: 0, output: "\(helperVersion)\n"))
        XCTAssertFalse(BatteryService.isCurrentVersion(exitCode: 0, output: "1\n"))
        XCTAssertFalse(BatteryService.isCurrentVersion(exitCode: 2, output: "Unknown command: version\n"))
    }

    // MARK: Charging safety watcher

    private func startProcess(_ path: String, _ arguments: [String]) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        try process.run()
        return process
    }

    func testWatcherReleasesWhenOwnerIsKilled() throws {
        let owner = try startProcess("/bin/sleep", ["30"])
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { kill(owner.processIdentifier, SIGKILL) }
        var held = true
        var attempts = 0
        let start = Date()
        HoldWatcher.run(owner: owner.processIdentifier, retrySeconds: 0, isHeld: { held }, isAtSafetyFloor: { false }) {
            attempts += 1
            if attempts == 3 { held = false } // Two failures are retried
        }
        XCTAssertFalse(held)
        XCTAssertEqual(attempts, 3)
        XCTAssertLessThan(Date().timeIntervalSince(start), 5) // Not left to the 60 s poll
    }

    func testWatcherReleasesForDeadOwnerAndSafetyFloor() throws {
        let gone = try startProcess("/usr/bin/true", [])
        gone.waitUntilExit()
        var releases = 0
        HoldWatcher.run(owner: gone.processIdentifier, isHeld: { releases == 0 }, isAtSafetyFloor: { false }) { releases += 1 }
        XCTAssertEqual(releases, 1)
        HoldWatcher.run(owner: getpid(), isHeld: { releases == 1 }, isAtSafetyFloor: { true }) { releases += 1 }
        XCTAssertEqual(releases, 2)
    }

    func testWatcherStopsAtNewOwnerAndAboveFloor() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("MacPulse-\(UUID().uuidString).owner").path
        defer { unlink(path) }
        let gone = try startProcess("/usr/bin/true", [])
        gone.waitUntilExit()
        XCTAssertFalse(HoldWatcher.isReplaced(owner: getpid(), path: path)) // No record
        HoldWatcher.recordOwner(gone.processIdentifier, path: path)
        XCTAssertFalse(HoldWatcher.isReplaced(owner: gone.processIdentifier, path: path))
        XCTAssertFalse(HoldWatcher.isReplaced(owner: getpid(), path: path)) // Recorded owner is gone too
        HoldWatcher.recordOwner(getpid(), path: path)
        XCTAssertTrue(HoldWatcher.isReplaced(owner: gone.processIdentifier, path: path))

        // A key that never reads clear must not make it fight the app that took over
        var releases = 0
        HoldWatcher.run(
            owner: gone.processIdentifier, retrySeconds: 0, isHeld: { true }, isAtSafetyFloor: { false },
            isReplaced: { releases == 3 }
        ) { releases += 1 }
        XCTAssertEqual(releases, 3)

        // At the floor it keeps releasing, but only until the battery has recovered
        var checks = 0
        releases = 0
        HoldWatcher.run(
            owner: getpid(), pollSeconds: 0, isHeld: { checks += 1; return checks < 12 }, isAtSafetyFloor: { releases < 2 }
        ) { releases += 1 }
        XCTAssertEqual(releases, 2)
    }

    func testWatcherLeavesNormalChargingAlone() throws {
        // The app undid the hold itself, then went on running or quit
        var checks = 0
        HoldWatcher.run(owner: getpid(), pollSeconds: 0, isHeld: { checks += 1; return checks < 3 }, isAtSafetyFloor: { false }) {
            XCTFail("Nothing to release")
        }
        XCTAssertEqual(checks, 3)
    }

    func testWatcherLockAllowsOnePerOwner() {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("MacPulse-\(UUID().uuidString).lock").path
        defer { unlink(path) }
        XCTAssertTrue(HoldWatcher.acquireLock(path: path, attempts: 1))
        XCTAssertFalse(HoldWatcher.acquireLock(path: path, attempts: 1))
    }

    func testWatcherIsDetached() throws {
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("MacPulse-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: output) }
        XCTAssertTrue(HoldWatcher.spawnDetached(
            path: "/bin/sh", arguments: ["-c", "/bin/ps -o pid=,pgid= -p $$ > '\(output.path).tmp'; /bin/mv '\(output.path).tmp' '\(output.path)'"]
        ))
        let deadline = Date().addingTimeInterval(5)
        while !FileManager.default.fileExists(atPath: output.path), Date() < deadline { usleep(50_000) }
        let ids = try String(contentsOf: output, encoding: .utf8).split(whereSeparator: \.isWhitespace)
        XCTAssertEqual(ids.count, 2)
        XCTAssertEqual(ids.first, ids.last) // Leads its own session, so it is not in ours
        XCTAssertFalse(HoldWatcher.spawnDetached(path: "/nonexistent", arguments: []))
    }

    func testHealthSummaryReportsWorstProblemFirst() {
        var memory = MemorySnapshot(
            totalBytes: 16_000_000_000, availableBytes: 1, appBytes: 0, wiredBytes: 0, compressedBytes: 0, usedPercent: 99
        )
        func summary(_ memory: MemorySnapshot, battery: Int = 80, pluggedIn: Bool = true, free: UInt64 = 200) -> HealthSummary {
            HealthSummary.evaluate(
                cpu: .empty,
                memory: memory,
                battery: BatterySnapshot(
                    percentage: battery, isCharging: false, isPluggedIn: pluggedIn, isFullyCharged: false, cycleCount: 1,
                    maxCycleCount: 1000, healthPercent: 90, temperatureCelsius: 30, watts: 0, timeRemainingMinutes: nil
                ),
                storage: StorageSnapshot(
                    totalBytes: 1000, availableBytes: free, usedBytes: 1000 - free, trashBytes: 0, trashAccessDenied: false,
                    ssdHealthPercent: nil, ssdTempCelsius: nil, categories: [], hasBreakdown: false
                ),
                devices: []
            )
        }
        XCTAssertEqual(summary(.empty).level, .checking)
        XCTAssertEqual(summary(memory).level, .good) // Full memory alone is normal
        XCTAssertEqual(summary(memory, battery: 8).level, .good) // Charging
        XCTAssertEqual(summary(memory, battery: 8, pluggedIn: false).title, "Battery is almost empty")
        XCTAssertEqual(summary(memory, free: 20).title, "Storage is almost full")
        XCTAssertEqual(summary(memory, battery: 15, pluggedIn: false).title, "Battery is low")
        XCTAssertEqual(summary(memory, free: 80).title, "Storage is filling up")
        XCTAssertEqual(HealthSummary.batteryLevel(.empty), .good) // No battery, or not read yet
        memory.pressure = .warning
        XCTAssertEqual(summary(memory).level, .warning)
        XCTAssertEqual(summary(memory, free: 20).title, "Storage is almost full")
        memory.pressure = .critical
        XCTAssertEqual(summary(memory, battery: 8, pluggedIn: false, free: 20).title, "Memory pressure is high")
    }

    func testProcessListShowsEverythingButProtectsTheSession() {
        let telemetry = SystemTelemetryCollector()
        let top = telemetry.collectTopConsumers(sortByCPU: false)
        let all = telemetry.collectTopConsumers(sortByCPU: false, includeAll: true)
        XCTAssertLessThanOrEqual(top.count, 5)
        XCTAssertGreaterThan(all.count, top.count)
        XCTAssertEqual(all.map(\.memoryBytes), all.map(\.memoryBytes).sorted(by: >))
        XCTAssertEqual(Set(all.map(\.id)).count, all.count)

        for (policy, path, expected) in [
            (.regular, "/Applications/Safari.app", true),
            (.regular, "/System/Applications/Mail.app", true),
            (.accessory, "/Applications/MacPulse.app", true),
            (.regular, "/System/Library/CoreServices/Finder.app", false),
            (.accessory, "/System/Library/CoreServices/loginwindow.app", false),
            (.accessory, "/System/Library/Input Methods/CharacterPalette.app", false),
            (.accessory, "/Library/Apple/System/Library/CoreServices/XProtect.app", false),
            (.prohibited, "/Applications/Safari.app", false),
            (.accessory, "/Applications/A.app/Contents/PlugIns/B.appex", false),
            (nil, "/System/Applications/Wallet.app", false),
            (.regular, nil, false)
        ] as [(NSApplication.ActivationPolicy?, String?, Bool)] {
            XCTAssertEqual(ProcessConsumer.isSafeToQuit(policy: policy, bundlePath: path), expected, path ?? "no path")
        }
        XCTAssertTrue(all.filter(\.canQuit).allSatisfy { NSRunningApplication(processIdentifier: $0.id)?.bundleURL?.pathExtension == "app" })
    }

    func testProcessBreakdown() {
        for (command, expected) in [
            ("/Applications/cmux.app/Contents/MacOS/cmux", "cmux"),
            ("/Applications/Google Chrome.app/X/Google Chrome Helper (Renderer)", "Google Chrome Helper (Renderer)"),
            ("-/bin/zsh", "zsh"), ("-zsh", "zsh"), ("node", "node"), ("(node)", "node"), ("<defunct>", nil),
            ("npm exec tsc --noEmit -p .", "npm exec tsc"), ("npm exec mcp-remote https://example.com/mcp", "npm exec mcp-remote"),
            ("next-server (v16.4.6)", "next-server (v16.4.6)")
        ] as [(String, String?)] {
            XCTAssertEqual(ProcessPart.name(fromCommand: command), expected)
        }

        let parts = (1...9).map { ProcessPart(name: "p\($0)", count: 2, cpuPercent: Double($0), memoryBytes: UInt64(100 - $0)) }
        XCTAssertEqual(ProcessPart.largest(parts, byCPU: true).map(\.name), ["p9", "p8", "p7", "p6", "p5", "Everything else"])
        XCTAssertEqual(ProcessPart.largest(parts, byCPU: false).first?.name, "p1")
        XCTAssertEqual(ProcessPart.largest(parts, byCPU: true).reduce(0) { $0 + $1.cpuPercent }, 45)
        XCTAssertEqual(ProcessPart.largest(parts, byCPU: true).last?.count, 8)
        XCTAssertTrue(ProcessPart.largest([parts[0]], byCPU: true).isEmpty)

        // Real processes: an app's parts add up to its total
        for app in SystemTelemetryCollector().collectTopConsumers(sortByCPU: false, includeAll: true) where !app.parts.isEmpty {
            XCTAssertEqual(app.parts.reduce(0) { $0 + $1.memoryBytes }, app.memoryBytes, app.name)
            XCTAssertLessThanOrEqual(app.parts.count, 6)
        }
    }

    func testMemoryMatchesActivityMonitor() throws {
        let footprints = SystemTelemetryCollector.parseFootprints("""
        Processes: 713 total
        PID    MEM
        434    1106M
        390    5504K
        715    1.5G
        2      0B
        3      N/A
        """)
        XCTAssertEqual(footprints, [434: 1_159_725_056, 390: 5_636_096, 715: 1_610_612_736, 2: 0])

        // Untouched memory is not counted, memory written to is
        let before = try XCTUnwrap(SystemTelemetryCollector.memoryFootprint(of: getpid()))
        let size = 64 * 1_048_576
        let block = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16_384)
        defer { block.deallocate() }
        memset(block, 1, size)
        let after = try XCTUnwrap(SystemTelemetryCollector.memoryFootprint(of: getpid()))
        XCTAssertGreaterThan(after, before + UInt64(size) * 9 / 10)
        XCTAssertNil(SystemTelemetryCollector.memoryFootprint(of: 1)) // Root's: these come from `top`

        let memory = SystemTelemetryCollector().collectMemory()
        let used = memory.totalBytes - memory.availableBytes
        XCTAssertGreaterThanOrEqual(used, memory.appBytes + memory.wiredBytes + memory.compressedBytes)
        XCTAssertEqual(memory.usedPercent, Double(used) / Double(memory.totalBytes) * 100, accuracy: 0.01)
    }

    func testMonitorBrightnessLevels() {
        for (slider, hardware, picture) in [(1.0, 1.0, 1.0), (0.75, 0.5, 1), (0.5, 0, 1), (0.25, 0, 0.575), (0, 0, 0.15), (-1, 0, 0.15)] {
            let level = BrightnessLevel(slider: slider, controlsMonitor: true)
            XCTAssertEqual(try XCTUnwrap(level.hardware), hardware, accuracy: 0.001)
            XCTAssertEqual(level.picture, picture, accuracy: 0.001)
        }
        XCTAssertNil(BrightnessLevel(slider: 0.5, controlsMonitor: false).hardware)
        XCTAssertEqual(BrightnessLevel(slider: 0.5, controlsMonitor: false).picture, 0.575, accuracy: 0.001)

        func reading(_ current: UInt16) -> DDC.Reading { DDC.Reading(current: current, maximum: 100) }
        XCTAssertEqual(BrightnessLevel.slider(saved: nil, reading: nil), 1)
        XCTAssertEqual(BrightnessLevel.slider(saved: .init(slider: 0.3), reading: nil), 0.3)
        XCTAssertEqual(BrightnessLevel.slider(saved: .init(slider: 0.3), reading: reading(0)), 0.3) // Still dimmed below its minimum
        XCTAssertEqual(BrightnessLevel.slider(saved: nil, reading: reading(0)), 0.5)
        XCTAssertEqual(BrightnessLevel.slider(saved: .init(slider: 0.3), reading: reading(60)), 0.8) // Changed with its buttons
        XCTAssertEqual(BrightnessLevel.slider(saved: .init(slider: 0.77), reading: reading(54)), 0.77)
        XCTAssertEqual(BrightnessLevel.slider(saved: .init(slider: 0.3, reported: 5), reading: reading(5)), 0.3) // Its lowest is 5
    }

    func testMonitorMessages() {
        XCTAssertEqual(DDC.readRequest(includesHostInChecksum: true), [0x82, 0x01, 0x10, 0xAC])
        XCTAssertEqual(DDC.writeRequest(50), [0x84, 0x03, 0x10, 0x00, 0x32, 0x9A])

        var reply: [UInt8] = [0x6E, 0x88, 0x02, 0x00, 0x10, 0x00, 0x00, 0x64, 0x00, 0x32]
        reply.append(reply.reduce(0x50, ^))
        XCTAssertEqual(DDC.parse(reply: reply), DDC.Reading(current: 50, maximum: 100))
        for index in reply.indices {
            var damaged = reply
            damaged[index] ^= 0x04
            XCTAssertNil(DDC.parse(reply: damaged))
        }
        reply[1] = 0x51 // As some LG monitors do
        XCTAssertEqual(DDC.parse(reply: reply)?.current, 50)
        XCTAssertNil(DDC.parse(reply: Array(repeating: 0, count: 11)))
    }

    func testMonitorsMatchTheirOwnConnection() {
        let display = { (unit: Int) in "IOService:/AppleARMPE/arm-io/AppleT600xIO/dispext\(unit)@88000000/AppleCLCD2" }
        let service = { (unit: Int) in "IOService:/AppleARMPE/arm-io/dcpext\(unit)@89C00000/iop/dispext\(unit):dcpav-service-epic:0/DCPAVServiceProxy" }
        XCTAssertEqual(MonitorChannel.match(displays: [7: display(1), 3: display(0)], services: [service(0), service(1)]), [7: 1, 3: 0])
        XCTAssertEqual(MonitorChannel.match(displays: [3: display(0), 7: display(1)], services: [service(1)]), [7: 0])
        XCTAssertEqual(MonitorChannel.match(displays: [3: "new/names"], services: [service(0)]), [3: 0])
        XCTAssertEqual(MonitorChannel.match(displays: [3: "new/names", 7: "new/names"], services: [service(0)]), [:])
        XCTAssertEqual(MonitorChannel.match(displays: [3: display(0)], services: []), [:])
    }

    @MainActor
    func testMonitorBrightnessFollowsTheSlider() async throws {
        let mac = FakeMac()
        defer { mac.defaults.removePersistentDomain(forName: mac.suite) }
        let monitor = FakeMonitor(current: 80)
        mac.monitor = monitor
        var controller = try await mac.startedController()
        XCTAssertEqual(controller.displays.first?.level, 0.9)
        XCTAssertTrue(monitor.written.isEmpty) // Connecting changes nothing

        // A fast drag skips values but ends on the last one
        for step in stride(from: 0.9, through: 0.2, by: -0.01) { controller.setLevel(step, for: 1) }
        controller.setLevel(0.2, for: 1)
        try await mac.wait { monitor.current == 0 }
        XCTAssertLessThan(monitor.written.count, 10)
        XCTAssertEqual(mac.picture, 0.49, accuracy: 0.001)

        // Reading while a value is under way doesn't undo it
        controller.setLevel(0.8, for: 1)
        controller.setLevel(0.3, for: 1)
        await controller.readDisplays()
        XCTAssertEqual(controller.displays.first?.level, 0.3)
        try await mac.settle()

        // Changed with the monitor's own buttons
        monitor.current = 60
        await controller.readDisplays()
        XCTAssertEqual(controller.displays.first?.level, 0.8)
        XCTAssertEqual(mac.picture, 1)

        // Its lowest is 5, which isn't mistaken for its buttons, even after a restart
        monitor.lowest = 5
        controller.setLevel(0.2, for: 1)
        try await mac.wait { monitor.current == 5 }
        try await mac.settle()
        controller = try await mac.startedController()
        XCTAssertEqual(controller.displays.first?.level, 0.2)
        XCTAssertEqual(mac.picture, 0.49, accuracy: 0.001)
    }

    @MainActor
    func testMonitorBrightnessSurvivesLostConnections() async throws {
        let mac = FakeMac()
        defer { mac.defaults.removePersistentDomain(forName: mac.suite) }
        let old = FakeMonitor(current: 80)
        mac.monitor = old
        let controller = try await mac.startedController()

        // Replaced while asleep: the new one is found on the first failure
        old.isBroken = true
        let new = FakeMonitor(current: 80)
        mac.monitor = new
        controller.setLevel(0.7, for: 1)
        try await mac.wait { new.current == 40 }
        XCTAssertEqual(controller.displays.first?.controlsMonitor, true)
        XCTAssertEqual(mac.picture, 1)
        try await mac.settle()

        // Takes no commands: the whole slider darkens the picture
        new.isBroken = true
        controller.setLevel(0.6, for: 1)
        try await mac.wait { controller.displays.first?.controlsMonitor == false }
        XCTAssertEqual(mac.picture, 0.66, accuracy: 0.001)
        controller.setLevel(0.2, for: 1)

        // Answers again: it is back in control, and nothing old is sent to it
        new.isBroken = false
        let written = new.written.count
        await controller.readDisplays()
        XCTAssertEqual(controller.displays.first?.controlsMonitor, true)
        try await mac.settle()
        XCTAssertEqual(new.written.count, written)

        mac.monitor = nil
        await controller.readDisplays()
        XCTAssertTrue(controller.displays.isEmpty)
    }

    func testUptimeCountsSleep() {
        XCTAssertGreaterThanOrEqual(SystemTelemetryCollector.uptime(), ProcessInfo.processInfo.systemUptime - 5)
    }

    /// Going back to the top 5 must not lay out the long list outside its scroll view.
    @MainActor
    func testCollapsedProcessListStaysShort() {
        let state = AppState()
        state.topCPUConsumers = (1...500).map {
            ProcessConsumer(
                id: pid_t($0), name: "p\($0)", cpuPercent: 0, memoryBytes: 0, bundleIdentifier: nil, appBundlePath: nil, isApp: false
            )
        }
        func height() -> CGFloat {
            NSHostingView(rootView: CPUDetailView(state: state).frame(width: PulseTheme.popoverWidth)).fittingSize.height
        }
        XCTAssertLessThan(height(), 700)
        state.showsAllProcesses = true
        XCTAssertLessThan(height(), 900)
    }

    @MainActor
    func testCoreLoadsAndMenuBarIcon() {
        let telemetry = SystemTelemetryCollector()
        _ = telemetry.collectCPU(includeDetails: true)
        usleep(200_000)
        let cpu = telemetry.collectCPU(includeDetails: true)
        XCTAssertEqual(cpu.cores.count, ProcessInfo.processInfo.processorCount)
        XCTAssertTrue(cpu.cores.allSatisfy { (0...100).contains($0.percent) })
        XCTAssertEqual(cpu.loadAverages.count, 3)
        XCTAssertTrue(telemetry.collectCPU().cores.isEmpty)
        XCTAssertTrue(MenuBarIcon.outline.isTemplate && MenuBarIcon.filled.isTemplate)
    }

    func testSafeCacheEntryProtection() {
        XCTAssertFalse(StorageCleanerService.isSafeCacheEntry(name: "com.apple.Safari"))
        XCTAssertFalse(StorageCleanerService.isSafeCacheEntry(name: "CloudKit"))
        XCTAssertFalse(StorageCleanerService.isSafeCacheEntry(name: "GeoServices"))
        XCTAssertFalse(StorageCleanerService.isSafeCacheEntry(name: "Homebrew"))
        XCTAssertFalse(StorageCleanerService.isSafeCacheEntry(name: "pip"))
        XCTAssertFalse(StorageCleanerService.isSafeCacheEntry(name: "ms-playwright"))
        XCTAssertFalse(StorageCleanerService.isSafeCacheEntry(name: ""))
        XCTAssertTrue(StorageCleanerService.isSafeCacheEntry(name: "Google"))
        XCTAssertTrue(StorageCleanerService.isSafeCacheEntry(name: "com.spotify.client"))
        XCTAssertTrue(StorageCleanerService.isCrashReportFolder(name: "DiagnosticReports"))
        XCTAssertTrue(StorageCleanerService.isCrashReportFolder(name: "CrashReporter"))
        XCTAssertFalse(StorageCleanerService.isCrashReportFolder(name: "Homebrew"))
    }

    func testFormatters() {
        XCTAssertEqual(Formatters.bytes(1_500_000_000), "1.50 GB")
        XCTAssertEqual(Formatters.bytes(38_420_000_000), "38.4 GB")
        XCTAssertEqual(Formatters.bytes(168_400_000_000), "168 GB")
        XCTAssertEqual(Formatters.bytes(9_999_000_000), "10 GB")
        XCTAssertEqual(Formatters.bytes(99_990_000_000), "100 GB")
        XCTAssertEqual(Formatters.bytes(860_000_000), "860 MB")
        XCTAssertEqual(Formatters.memoryBytes(16 * 1_073_741_824), "16 GB")
        XCTAssertEqual(Formatters.speed(512_000), "512 KB/s")
        XCTAssertEqual(Formatters.temperature(40.0, useFahrenheit: true), "104°F")
        XCTAssertEqual(Formatters.temperature(40.0, useFahrenheit: false), "40°C")
        XCTAssertEqual(Formatters.uptime(4 * 86400 + 3600), "4d 1h")
    }

    // MARK: - Percentage on the volume and brightness bar

    func testBarShowsWhatJustChanged() {
        var tracker = LevelTracker()
        tracker.changed(.volume, at: 10)
        XCTAssertEqual(tracker.kind(at: 10.05, volume: 0.5, brightness: 0.5), .volume)
        XCTAssertEqual(tracker.kind(at: 11.5, volume: 0.5, brightness: 0.5), .volume, "for as long as the bar shows")
        tracker.changed(.brightness, at: 11.6)
        XCTAssertEqual(tracker.kind(at: 11.6, volume: 0.5, brightness: 0.5), .brightness, "the same bar is reused")
        tracker.barHidden()
        XCTAssertNil(tracker.kind(at: 20, volume: 0.5, brightness: 0.5), "an old change says nothing about a new bar")
        XCTAssertNil(tracker.kind(at: 21, volume: 0.5, brightness: 0.5))
        tracker.changed(.volume, at: 21.1)
        XCTAssertEqual(tracker.kind(at: 21.1, volume: 0.5, brightness: 0.5), .volume, "a change may be reported late")
    }

    func testBarWithoutAChangeIsForWhatIsAtItsLimit() {
        func kind(volume: Double?, brightness: Double?) -> LevelKind? {
            var tracker = LevelTracker()
            XCTAssertNil(tracker.kind(at: 10, volume: volume, brightness: brightness), "too early to tell")
            return tracker.kind(at: 10.2, volume: volume, brightness: brightness)
        }
        XCTAssertEqual(kind(volume: 1, brightness: 0.5), .volume)
        XCTAssertEqual(kind(volume: 0, brightness: nil), .volume)
        XCTAssertEqual(kind(volume: 0.5, brightness: 1), .brightness)
        XCTAssertNotNil(kind(volume: 1, brightness: 1), "100% either way")
        XCTAssertNil(kind(volume: 0, brightness: 1), "could be either")
        XCTAssertNil(kind(volume: nil, brightness: 1), "could be a monitor whose volume can't be changed")
        XCTAssertNil(kind(volume: 0.5, brightness: 0.5))
    }

    func testKeyboardLightBarGetsNoPercentage() {
        var tracker = LevelTracker()
        tracker.keyboardLightChanged(at: 10)
        XCTAssertNil(tracker.kind(at: 10, volume: 0, brightness: 0.5))
        XCTAssertNil(tracker.kind(at: 10.5, volume: 0, brightness: 0.5), "not taken for a muted speaker")
        tracker.barHidden()

        tracker.changed(.volume, at: 20)
        tracker.keyboardLightChanged(at: 20.1)
        XCTAssertEqual(tracker.kind(at: 20.1, volume: 0.5, brightness: 0.5), .volume, "the light coming on by itself")
        tracker.keyboardLightChanged(at: 21)
        XCTAssertNil(tracker.kind(at: 21, volume: 0.5, brightness: 0.5), "the bar moved on to the light")
    }

    func testPercentageFadesWithTheBar() {
        var tracker = LevelTracker()
        XCTAssertEqual(tracker.opacity(at: 10, lastKeyPress: nil), 0, "no bar")
        tracker.changed(.volume, at: 10)
        _ = tracker.kind(at: 10.1, volume: 0.5, brightness: 0.5)
        XCTAssertEqual(tracker.opacity(at: 10.2, lastKeyPress: nil), 0.5, accuracy: 0.01, "fading in")
        XCTAssertEqual(tracker.opacity(at: 11, lastKeyPress: nil), 1)
        XCTAssertEqual(tracker.opacity(at: 11.5, lastKeyPress: nil), 0, "gone, though the bar's window is still there")
        XCTAssertEqual(tracker.opacity(at: 11.5, lastKeyPress: 11), 1, "pressed again at the limit")
        tracker.changed(.volume, at: 11.5)
        XCTAssertEqual(tracker.opacity(at: 11.5, lastKeyPress: nil), 1, "changed again")
    }

    func testFindsOnlyTheBarOfControlCenter() throws {
        func window(pid: pid_t = 7, layer: Int = 2005, size: CGSize = CGSize(width: 352, height: 149)) -> LevelBarWindow? {
            LevelBarWindow([
                kCGWindowOwnerPID as String: NSNumber(value: pid), kCGWindowNumber as String: NSNumber(value: 42),
                kCGWindowLayer as String: NSNumber(value: layer),
                kCGWindowBounds as String: CGRect(origin: CGPoint(x: 1381, y: 0), size: size).dictionaryRepresentation
            ], controlCenter: 7)
        }
        let bar = try XCTUnwrap(window())
        XCTAssertEqual(bar.number, 42)
        XCTAssertEqual(bar.textEnd(mainScreenHeight: 1117), CGPoint(x: 1690, y: 1051))
        XCTAssertNotNil(window(size: CGSize(width: 346, height: 147)), "fading away")
        XCTAssertNil(window(pid: 8))
        XCTAssertNil(window(layer: 25), "a menu bar item")
        XCTAssertNil(window(size: CGSize(width: 352, height: 520)), "an unknown layout")
    }

    func testLevelText() {
        XCTAssertEqual(LevelText.percentage(0), "0%")
        XCTAssertEqual(LevelText.percentage(0.0625), "6%")
        XCTAssertEqual(LevelText.percentage(0.9999), "100%")
        XCTAssertEqual(LevelText.percentage(1.2), "100%")
    }

    @MainActor
    func testRenderHeadlessScreenshots() throws {
        guard ProcessInfo.processInfo.environment["MACPULSE_RENDER_SCREENSHOTS"] == "1" else { return }

        // MACPULSE_SCREENSHOT_DIR renders a preview without touching the README images
        let outDir = ProcessInfo.processInfo.environment["MACPULSE_SCREENSHOT_DIR"].map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Assets/Screenshots").standardized
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let state = AppState()
        state.helperInstalled = true
        state.limiterEnabled = true
        state.chargeLimitPercent = 80
        state.useFahrenheit = true

        state.cpu = CPUSnapshot(
            chipName: "Apple M1 Pro",
            userPercent: 14.2,
            systemPercent: 6.8,
            totalPercent: 21.0,
            availablePercent: 79.0,
            temperatureCelsius: 41.5,
            uptimeSeconds: 4 * 86400 + 6 * 3600,
            history: [12, 15, 18, 14, 22, 19, 16, 25, 29, 21, 18, 14, 17, 24, 20, 18, 16, 23, 21, 19, 15, 20, 26, 22, 19, 21].map {
                CPUSample(user: Double($0) * 0.68, system: Double($0) * 0.32)
            },
            cores: [46, 38, 40, 28, 20, 14, 10, 6, 5, 3].enumerated().map {
                CoreLoad(id: $0.offset, percent: $0.element, isEfficiency: $0.offset < 2)
            },
            loadAverages: [2.14, 2.38, 2.05],
            gpuPercent: 12
        )
        state.memory = MemorySnapshot(
            totalBytes: 16 * 1_073_741_824,
            availableBytes: UInt64(5.42 * 1_073_741_824),
            appBytes: UInt64(6.1 * 1_073_741_824),
            wiredBytes: UInt64(2.8 * 1_073_741_824),
            compressedBytes: UInt64(1.68 * 1_073_741_824),
            usedPercent: 66.1,
            cachedBytes: UInt64(3.2 * 1_073_741_824),
            swapUsedBytes: UInt64(0.4 * 1_073_741_824)
        )
        state.battery = BatterySnapshot(
            percentage: 80,
            isCharging: false,
            isPluggedIn: true,
            isFullyCharged: false,
            cycleCount: 264,
            maxCycleCount: 1000,
            healthPercent: 88,
            temperatureCelsius: 29.4,
            watts: 0.0,
            timeRemainingMinutes: nil,
            adapterWatts: 70,
            voltage: 12.15,
            capacityMAh: 7650,
            designCapacityMAh: 8694
        )
        state.storage = StorageSnapshot(
            totalBytes: 500_000_000_000,
            availableBytes: 168_400_000_000,
            usedBytes: 331_600_000_000,
            trashBytes: 12_400_000,
            trashAccessDenied: false,
            ssdHealthPercent: 96,
            ssdTempCelsius: 31.0,
            categories: [
                StorageCategory(id: "apps", name: "Applications", bytes: 38_400_000_000, colorHex: "#5C95FF"),
                StorageCategory(id: "docs", name: "Documents", bytes: 24_200_000_000, colorHex: "#56C7DE"),
                StorageCategory(id: "media", name: "Media", bytes: 19_600_000_000, colorHex: "#3DDBA3"),
                StorageCategory(id: "dev", name: "Developer", bytes: 42_800_000_000, colorHex: "#A08CFF"),
                StorageCategory(id: "other", name: "System and other", bytes: 206_600_000_000, colorHex: "#7B80A0")
            ],
            hasBreakdown: true,
            freeNowBytes: 121_300_000_000
        )
        // 192.0.2.x is reserved for examples. Never put real addresses in a screenshot.
        state.network = NetworkSnapshot(
            isConnected: true,
            interfaceLabel: "Wi-Fi",
            connectionType: "Connected wirelessly",
            securityLabel: "WPA3 Personal",
            securityIsStrong: true,
            localIP: "192.0.2.42",
            rssi: -42,
            uploadBytesPerSec: 1_240_000,
            downloadBytesPerSec: 18_600_000,
            totalDownloadBytes: 2_480_000_000,
            totalUploadBytes: 860_000_000,
            downloadHistory: [2, 5, 14, 28, 19, 12, 8, 22, 35, 18, 9, 6, 15, 24, 18.6].map { $0 * 1_000_000 },
            uploadHistory: [0.4, 0.8, 2.1, 1.5, 0.9, 3.2, 1.8, 0.7, 1.1, 2.4, 1.6, 0.9, 1.4, 1.24].map { $0 * 1_000_000 },
            channel: "153 (5 GHz)",
            linkSpeedMbps: 866,
            router: "192.0.2.1",
            dnsServers: ["192.0.2.1", "192.0.2.2"]
        )
        state.speedTestResult = SpeedTestResult(downloadMbps: 412, uploadMbps: 185, latencyMs: 14)
        state.bluetoothDevices = [
            BluetoothDeviceItem(id: "1", name: "MX Keys Mini", batteryPercent: 95, deviceType: "keyboard"),
            BluetoothDeviceItem(id: "2", name: "MX Anywhere 2", batteryPercent: 50, deviceType: "computermouse")
        ]
        let processes = [
            ("Safari", 11.4, 1_800_000_000, "/Applications/Safari.app"),
            ("Xcode", 5.2, 2_400_000_000, "/Applications/Xcode.app"),
            ("Terminal", 1.8, 180_000_000, "/System/Applications/Utilities/Terminal.app"),
            ("Mail", 0.9, 420_000_000, "/System/Applications/Mail.app"),
            ("Music", 0.4, 310_000_000, "/System/Applications/Music.app"),
            ("Calendar", 0.3, 290_000_000, "/System/Applications/Calendar.app"),
            ("Notes", 0.3, 260_000_000, "/System/Applications/Notes.app"),
            ("Maps", 0.2, 240_000_000, "/System/Applications/Maps.app"),
            ("Photos", 0.2, 210_000_000, "/System/Applications/Photos.app"),
            ("Reminders", 0.1, 140_000_000, "/System/Applications/Reminders.app"),
            ("An app with a very long name that does not fit on the row", 0.1, 120_000_000, "/System/Applications/Preview.app"),
            ("Clock", 0.0, 90_000_000, "/System/Applications/Clock.app")
        ].enumerated().map { index, item in
            ProcessConsumer(
                id: pid_t(index + 1), name: item.0, cpuPercent: item.1, memoryBytes: UInt64(item.2),
                bundleIdentifier: nil, appBundlePath: item.3, isApp: true, canQuit: true
            )
        }
        let byMemory = processes.sorted { $0.memoryBytes > $1.memoryBytes }
        state.topCPUConsumers = Array(processes.prefix(5))
        state.topMemoryConsumers = Array(byMemory.prefix(5))
        state.junkCategories = [
            JunkCategory(id: "caches", name: "App caches", subtitle: "~/Library/Caches (non-Apple)", paths: [], bytes: 14_200_000_000, isSelected: true),
            JunkCategory(id: "logs", name: "App logs", subtitle: "~/Library/Logs", paths: [], bytes: 1_120_000_000, isSelected: true)
        ]

        func render<V: View>(_ view: V, name: String, minHeight: CGFloat = 0) throws {
            let framed = view
                .padding(14)
                .frame(width: PulseTheme.popoverWidth)
                .frame(minHeight: minHeight, alignment: .top)
                .frame(maxHeight: .infinity, alignment: .top) // No gap where the size is rounded up
                .background(
                    LinearGradient(colors: [PulseTheme.bgTop, PulseTheme.bgBottom], startPoint: .top, endPoint: .bottom)
                )
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(Color.white.opacity(0.14), lineWidth: 1)
                )
                .preferredColorScheme(.dark)

            let hosting = NSHostingView(rootView: framed)
            let fit = hosting.fittingSize
            hosting.frame = NSRect(origin: .zero, size: fit)
            hosting.layoutSubtreeIfNeeded()

            // Render at 2x Retina scale using real AppKit layer/backing so native controls (Toggle switches) render accurately
            let scale: CGFloat = 2.0
            let w = Int(ceil(fit.width * scale))
            let h = Int(ceil(fit.height * scale))
            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
            ) else {
                XCTFail("Failed to create bitmap rep for \(name)")
                return
            }
            rep.size = fit
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            guard let png = rep.representation(using: .png, properties: [:]) else {
                XCTFail("Failed to encode PNG for \(name)")
                return
            }
            try png.write(to: outDir.appendingPathComponent("\(name).png"))
        }

        // The README shows these side by side, two to a row, so match the heights within each row.
        // Network details stay folded, as they list addresses.
        UserDefaults.standard.set(true, forKey: "showDetails.battery")
        defer { UserDefaults.standard.removeObject(forKey: "showDetails.battery") }
        let readme: [(name: String, view: AnyView)] = [
            ("overview", AnyView(OverviewView(state: state))),
            ("battery", AnyView(BatteryDetailView(state: state))),
            ("cpu", AnyView(CPUDetailView(state: state))),
            ("network", AnyView(NetworkDetailView(state: state)))
        ]
        for row in [readme[0...1], readme[2...3]] {
            let tallest = row.map {
                NSHostingView(rootView: $0.view.padding(14).frame(width: PulseTheme.popoverWidth)).fittingSize.height
            }.max() ?? 0
            for shot in row { try render(shot.view, name: shot.name, minHeight: tallest.rounded(.up)) }
        }
        guard ProcessInfo.processInfo.environment["MACPULSE_SCREENSHOT_DIR"] != nil else { return }

        // Other pages and states, for checking the design
        try render(MemoryDetailView(state: state), name: "memory")
        try render(StorageDetailView(state: state), name: "storage")
        try render(StorageDetailView(state: state, isConfirmingEmptyTrash: true), name: "storage-confirm")
        try render(JunkCleanerView(state: state), name: "junk")
        try render(JunkCleanerView(state: state, isConfirmingClean: true), name: "junk-confirm")
        try render(SettingsView(state: state), name: "settings")

        let pages = ["cpu", "battery", "storage", "memory", "network"]
        pages.forEach { UserDefaults.standard.set(true, forKey: "showDetails.\($0)") }
        defer { pages.forEach { UserDefaults.standard.removeObject(forKey: "showDetails.\($0)") } }
        try render(CPUDetailView(state: state), name: "cpu-details")
        try render(NetworkDetailView(state: state), name: "network-details")
        try render(StorageDetailView(state: state), name: "storage-details")
        state.topCPUConsumers[1].parts = [
            ProcessPart(name: "node", count: 12, cpuPercent: 3.1, memoryBytes: 900_000_000),
            ProcessPart(name: "npm exec tsc", count: 1, cpuPercent: 1.4, memoryBytes: 300_000_000),
            ProcessPart(name: "zsh", count: 14, cpuPercent: 0.7, memoryBytes: 90_000_000)
        ]
        state.topCPUConsumers[0].parts = state.topCPUConsumers[1].parts
        try render(ProcessListView(
            title: "Using the most CPU", state: state, processes: state.topCPUConsumers,
            metric: { cpu, _ in (String(format: "%.1f%%", cpu), false) }, expanded: 2
        ), name: "breakdown")

        state.memory = MemorySnapshot(
            totalBytes: 16 * 1_073_741_824,
            availableBytes: UInt64(0.62 * 1_073_741_824),
            appBytes: UInt64(8.4 * 1_073_741_824),
            wiredBytes: UInt64(3.1 * 1_073_741_824),
            compressedBytes: UInt64(3.88 * 1_073_741_824),
            usedPercent: 96.1,
            cachedBytes: UInt64(0.4 * 1_073_741_824),
            swapUsedBytes: UInt64(6.2 * 1_073_741_824)
        )
        state.memory.pressure = .critical
        state.showsAllProcesses = true
        state.topMemoryConsumers = byMemory
        state.bluetoothDevices = [BluetoothDeviceItem(id: "1", name: "Someone's very long headphone name", batteryPercent: 12, deviceType: "headphones")]
        state.storage = StorageSnapshot(
            totalBytes: 500_000_000_000, availableBytes: 38_000_000_000, usedBytes: 462_000_000_000, trashBytes: 0,
            trashAccessDenied: false, ssdHealthPercent: nil, ssdTempCelsius: nil, categories: [], hasBreakdown: false
        )
        try render(OverviewView(state: state), name: "overview-critical")
        state.displays.displays = [
            ExternalDisplay(id: 1, key: "1", name: "Studio Monitor", level: 0.72, controlsMonitor: true),
            ExternalDisplay(id: 2, key: "2", name: "A monitor with a very long name that does not fit on one row", level: 0, controlsMonitor: false),
            ExternalDisplay(id: 3, key: "3", name: "Dimmed Monitor", level: 0.32, controlsMonitor: true)
        ]
        try render(OverviewView(state: state), name: "overview-monitors")
        UserDefaults.standard.set(false, forKey: "showBrightness")
        defer { UserDefaults.standard.removeObject(forKey: "showBrightness") }
        try render(OverviewView(state: state), name: "overview-monitors-folded")
        state.displays.displays.removeLast(2)
        try render(OverviewView(state: state), name: "overview-monitor-folded")
        state.displays.displays = []
        state.battery = .empty
        state.hasBattery = false
        try render(OverviewView(state: state), name: "overview-desktop")
        try render(MemoryDetailView(state: state), name: "memory-all")
    }
}

/// A monitor that remembers what it is sent.
private final class FakeMonitor: MonitorLink, @unchecked Sendable {
    private let lock = NSLock()
    private var state: (current: UInt16, lowest: UInt16, isBroken: Bool, written: [UInt16])

    init(current: UInt16) { state = (current, 0, false, []) }

    var current: UInt16 { get { lock.withLock { state.current } } set { lock.withLock { state.current = newValue } } }
    var lowest: UInt16 { get { lock.withLock { state.lowest } } set { lock.withLock { state.lowest = newValue } } }
    var isBroken: Bool { get { lock.withLock { state.isBroken } } set { lock.withLock { state.isBroken = newValue } } }
    var written: [UInt16] { lock.withLock { state.written } }

    func readBrightness() -> DDC.Reading? {
        usleep(2_000)
        return isBroken ? nil : DDC.Reading(current: current, maximum: 100)
    }

    func writeBrightness(_ value: UInt16) -> Bool {
        usleep(2_000)
        return lock.withLock {
            guard !state.isBroken else { return false }
            state.current = max(state.lowest, value)
            state.written.append(value)
            return true
        }
    }
}

@MainActor
private final class FakeMac {
    let suite = "MacPulseTests.displays.\(UUID().uuidString)"
    lazy var defaults = UserDefaults(suiteName: suite)!
    var picture = 1.0
    private let link = Link()

    private final class Link: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: FakeMonitor?
        var monitor: FakeMonitor? { get { lock.withLock { stored } } set { lock.withLock { stored = newValue } } }
    }

    var monitor: FakeMonitor? {
        get { link.monitor }
        set { link.monitor = newValue }
    }

    func startedController() async throws -> DisplayController {
        let controller = DisplayController(system: DisplaySystem(
            connected: { [link] in link.monitor == nil ? [] : [ConnectedDisplay(id: 1, key: "fake", name: "Fake", location: "")] },
            links: { [link] _ in link.monitor.map { [1: $0] } ?? [:] },
            darken: { [weak self] picture, _ in self?.picture = picture }, forget: { _ in },
            defaults: defaults, settleTime: .milliseconds(20)
        ))
        controller.start()
        try await wait { !controller.displays.isEmpty }
        return controller
    }

    func wait(for condition: () -> Bool) async throws {
        for _ in 0..<300 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), "Timed out")
    }

    /// Long enough for a value to be sent and confirmed.
    func settle() async throws { try await Task.sleep(for: .milliseconds(200)) }
}
