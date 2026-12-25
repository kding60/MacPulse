import AppKit
import SwiftUI
import CoreWLAN
import XCTest
@testable import MacPulse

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
    }

    func testFormatters() {
        XCTAssertEqual(Formatters.bytes(1_500_000_000), "1.50 GB")
        XCTAssertEqual(Formatters.speed(512_000), "512 KB/s")
        XCTAssertEqual(Formatters.temperature(40.0, useFahrenheit: true), "104°F")
        XCTAssertEqual(Formatters.temperature(40.0, useFahrenheit: false), "40°C")
        XCTAssertEqual(Formatters.uptime(4 * 86400 + 3600), "4d 1h")
    }

    @MainActor
    func testRenderHeadlessScreenshots() throws {
        guard ProcessInfo.processInfo.environment["MACPULSE_RENDER_SCREENSHOTS"] == "1" else { return }

        let outDir = URL(fileURLWithPath: "/Users/krding/Projects/MacPulse/Assets/Screenshots")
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
            }
        )
        state.memory = MemorySnapshot(
            totalBytes: 16 * 1_073_741_824,
            availableBytes: UInt64(5.42 * 1_073_741_824),
            appBytes: UInt64(6.1 * 1_073_741_824),
            wiredBytes: UInt64(2.8 * 1_073_741_824),
            compressedBytes: UInt64(1.68 * 1_073_741_824),
            usedPercent: 66.1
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
            timeRemainingMinutes: nil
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
                StorageCategory(id: "apps", name: "Applications", bytes: 38_400_000_000, colorHex: "#FF5A79"),
                StorageCategory(id: "docs", name: "Documents", bytes: 24_200_000_000, colorHex: "#5B8CFF"),
                StorageCategory(id: "media", name: "Media", bytes: 19_600_000_000, colorHex: "#2EE59D"),
                StorageCategory(id: "dev", name: "Developer", bytes: 42_800_000_000, colorHex: "#B56BFF"),
                StorageCategory(id: "other", name: "System & Other", bytes: 206_600_000_000, colorHex: "#D8D6E8")
            ],
            hasBreakdown: true
        )
        state.network = NetworkSnapshot(
            isConnected: true,
            interfaceLabel: "Wi-Fi",
            connectionType: "Wi-Fi connection",
            securityLabel: "WPA3 Personal",
            securityIsStrong: true,
            localIP: "192.168.1.42",
            rssi: -42,
            uploadBytesPerSec: 1_240_000,
            downloadBytesPerSec: 18_600_000,
            totalDownloadBytes: 2_480_000_000,
            totalUploadBytes: 860_000_000,
            downloadHistory: [2, 5, 14, 28, 19, 12, 8, 22, 35, 18, 9, 6, 15, 24, 18.6].map { $0 * 1_000_000 },
            uploadHistory: [0.4, 0.8, 2.1, 1.5, 0.9, 3.2, 1.8, 0.7, 1.1, 2.4, 1.6, 0.9, 1.4, 1.24].map { $0 * 1_000_000 }
        )
        state.speedTestResult = SpeedTestResult(downloadMbps: 412, uploadMbps: 185, latencyMs: 14)
        state.bluetoothDevices = [
            BluetoothDeviceItem(id: "1", name: "MX Keys Mini", batteryPercent: 95, deviceType: "keyboard"),
            BluetoothDeviceItem(id: "2", name: "MX Anywhere 2", batteryPercent: 50, deviceType: "computermouse")
        ]
        state.topCPUConsumers = [
            ProcessConsumer(id: 1, name: "Safari", cpuPercent: 11.4, memoryBytes: 1_800_000_000, bundleIdentifier: nil, appBundlePath: "/Applications/Safari.app", isApp: true),
            ProcessConsumer(id: 2, name: "Xcode", cpuPercent: 5.2, memoryBytes: 2_400_000_000, bundleIdentifier: nil, appBundlePath: "/Applications/Xcode.app", isApp: true),
            ProcessConsumer(id: 3, name: "Terminal", cpuPercent: 1.8, memoryBytes: 180_000_000, bundleIdentifier: nil, appBundlePath: "/System/Applications/Utilities/Terminal.app", isApp: true)
        ]
        state.junkCategories = [
            JunkCategory(id: "caches", name: "User App Caches", subtitle: "~/Library/Caches (non-Apple)", paths: [], bytes: 14_200_000_000, isSelected: true),
            JunkCategory(id: "logs", name: "Application Logs", subtitle: "~/Library/Logs", paths: [], bytes: 1_120_000_000, isSelected: true)
        ]

        func render<V: View>(_ view: V, name: String) throws {
            let framed = view
                .padding(14)
                .frame(width: PulseTheme.popoverWidth)
                .background(
                    ZStack {
                        LinearGradient(
                            colors: [PulseTheme.bgTop, PulseTheme.bgMid, PulseTheme.bgBottom],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        RadialGradient(
                            colors: [PulseTheme.purple.opacity(0.14), Color.clear],
                            center: .topTrailing,
                            startRadius: 10,
                            endRadius: 240
                        )
                    }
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

        try render(OverviewView(state: state), name: "overview")
        try render(BatteryDetailView(state: state), name: "battery")
        try render(CPUDetailView(state: state), name: "cpu")
        try render(NetworkDetailView(state: state), name: "network")
    }
}
