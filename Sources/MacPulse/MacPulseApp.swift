import AppKit
import IOKit.ps
import Observation
import ServiceManagement
import SwiftUI

enum PopoverRoute: Equatable {
    case overview
    case cpu
    case battery
    case storage
    case memory
    case network
    case junkCleaner
    case settings
}

enum MenuBarStyle: String, CaseIterable {
    case iconOnly
    case minimalDot
}

// MARK: - Power Source RunLoop Callback (Zero-Wakeup Battery Governor)

private func powerSourceChangedCallback(_ context: UnsafeMutableRawPointer?) {
    guard let context else { return }
    let state = Unmanaged<AppState>.fromOpaque(context).takeUnretainedValue()
    Task { @MainActor in
        state.refreshBatteryAndGovern(forceApply: false)
    }
}

@Observable
@MainActor
final class AppState {
    // Navigation
    var activeRoute: PopoverRoute = .overview

    // Telemetry snapshots
    var cpu: CPUSnapshot = .empty
    var memory: MemorySnapshot = .empty
    var network: NetworkSnapshot = .empty
    var battery: BatterySnapshot = .empty
    /// False once a reading finds no battery, as on a desktop Mac.
    var hasBattery = true
    var storage: StorageSnapshot = .empty
    var bluetoothDevices: [BluetoothDeviceItem] = []
    var topCPUConsumers: [ProcessConsumer] = []
    var topMemoryConsumers: [ProcessConsumer] = []
    /// Lists every running process on the CPU and Memory pages instead of the top five apps.
    var showsAllProcesses = false

    /// Brightness of external monitors.
    let displays = DisplayController()
    /// Puts a percentage on the volume and brightness bar macOS shows.
    @ObservationIgnored private let levelPercentage = LevelPercentageController()

    // Actions & async states
    var isTestingSpeed = false
    var speedTestResult: SpeedTestResult?
    var isPurgingMemory = false

    // Junk Cleaner
    var junkCategories: [JunkCategory] = []
    var isScanningJunk = false
    var isCleaningJunk = false
    var lastFreedBytes: UInt64?

    // Battery Charge Limiter
    var helperInstalled = false
    /// Too old to pause or discharge safely. Memory Free Up still works.
    var helperOutdated = false
    var isInstallingHelper = false
    var helperInstallError: String?
    var smcLastError: String?
    var limiterEnabled: Bool {
        didSet { UserDefaults.standard.set(limiterEnabled, forKey: "limiterEnabled") }
    }
    var chargeLimitPercent: Int {
        didSet { UserDefaults.standard.set(chargeLimitPercent, forKey: "chargeLimitPercent") }
    }
    var dischargeRequested = false
    var topUpRequested = false
    var limiterDeferredForExternalDisplay = false
    /// Limits offered by macOS's own charge limit; empty when this Mac needs the SMC helper instead.
    var nativeChargeLimits: [Int] = []
    var usesNativeLimit: Bool { !nativeChargeLimits.isEmpty }
    var needsHelperUpdate: Bool { helperOutdated && !usesNativeLimit }

    /// What the battery is doing, including anything MacPulse is making it do.
    var batteryStatusText: String {
        if limiterEnabled && needsHelperUpdate { return "Update the helper to limit" }
        if dischargeRequested { return "Discharging to \(chargeLimitPercent)%" }
        if topUpRequested { return "Topping up to 100%" }
        if limiterDeferredForExternalDisplay && limiterEnabled { return "Power kept on for your display" }
        if canControlCharging && limiterEnabled && battery.isPluggedIn && !battery.isCharging
            && battery.percentage >= chargeLimitPercent {
            return usesNativeLimit && battery.percentage > chargeLimitPercent
                ? "Easing down to \(chargeLimitPercent)%" : "Held at your \(chargeLimitPercent)% limit"
        }
        return battery.statusLabel
    }

    var canControlCharging: Bool { usesNativeLimit || (helperInstalled && !helperOutdated) }
    /// Set once at first detection. Use only on nativeLimitQueue.
    @ObservationIgnored private var nativeLimit: NativeLimitManager?
    @ObservationIgnored private let nativeLimitQueue = DispatchQueue(label: "com.macpulse.native-limit", qos: .userInitiated)
    /// Bumped on every user action so the result of an earlier request can't undo it on screen.
    @ObservationIgnored private var nativeRequestGeneration = 0
    @ObservationIgnored private var holdACAboveLimit = true
    @ObservationIgnored private var isAsleep = false

    // Preferences
    var useFahrenheit: Bool {
        didSet { UserDefaults.standard.set(useFahrenheit, forKey: "useFahrenheit") }
    }
    var menuBarStyle: MenuBarStyle {
        didSet { UserDefaults.standard.set(menuBarStyle.rawValue, forKey: "menuBarStyle") }
    }
    var showsLevelPercentage: Bool {
        didSet {
            UserDefaults.standard.set(showsLevelPercentage, forKey: "showsLevelPercentage")
            levelPercentage.isEnabled = showsLevelPercentage
        }
    }
    var launchAtLogin: Bool = false

    // Internal services & synchronization (ignored by @Observable)
    @ObservationIgnored private let telemetry = SystemTelemetryCollector()
    @ObservationIgnored private let batteryService = BatteryService()
    @ObservationIgnored private let storageService = StorageCleanerService()
    @ObservationIgnored private let telemetryQueue = DispatchQueue(label: "com.macpulse.telemetry", qos: .utility)
    /// Every helper command runs here, in order. Nothing on it may wait for the main thread, which waits for it
    /// before sleep and on quit.
    @ObservationIgnored private let smcQueue = DispatchQueue(label: "com.macpulse.smc", qos: .userInitiated)
    /// Disk scans take seconds, so they must not hold up charging commands on telemetryQueue, or each other.
    @ObservationIgnored private let storageQueue = DispatchQueue(label: "com.macpulse.storage", qos: .utility, attributes: .concurrent)

    @ObservationIgnored private var popoverTimer: Timer?
    @ObservationIgnored private var powerSourceRunLoopSource: CFRunLoopSource?
    @ObservationIgnored private var lastAppliedSMCAction: SMCAction?
    @ObservationIgnored private var lastAppliedAllowAdapterCutoff = true
    @ObservationIgnored private var lastAppliedLimitPercent: Int?
    @ObservationIgnored private var isPopoverOpen = false
    @ObservationIgnored private var isRefreshingTelemetry = false
    @ObservationIgnored private var lastStorageBreakdownAt: Date?
    var isRefreshingStorageBreakdown = false
    @ObservationIgnored private var storageChangedDuringRefresh = false
    @ObservationIgnored private var hasRestoredOnQuit = false

    var totalReclaimableJunkBytes: UInt64 {
        junkCategories.reduce(0) { $0 + $1.bytes }
    }

    var selectedJunkBytes: UInt64 {
        junkCategories.filter(\.isSelected).reduce(0) { $0 + $1.bytes }
    }

    init() {
        let defaults = UserDefaults.standard
        self.limiterEnabled = defaults.object(forKey: "limiterEnabled") as? Bool ?? true
        let savedLimit = defaults.integer(forKey: "chargeLimitPercent")
        self.chargeLimitPercent = (50...100).contains(savedLimit) ? savedLimit : 80
        self.useFahrenheit = defaults.object(forKey: "useFahrenheit") as? Bool ?? true
        self.menuBarStyle = MenuBarStyle(rawValue: defaults.string(forKey: "menuBarStyle") ?? "") ?? .iconOnly
        self.showsLevelPercentage = defaults.object(forKey: "showsLevelPercentage") as? Bool ?? true
        self.launchAtLogin = SMAppService.mainApp.status == .enabled

        // Chain initial battery governance after helper check so startup never races
        refreshHelperStatus(governAfter: true)
        registerPowerSourceObserver()
        registerSystemNotifications()
    }

    // MARK: - Navigation & Native Admin Helper Setup

    func navigate(to route: PopoverRoute) {
        withAnimation(.easeOut(duration: 0.16)) {
            activeRoute = route
        }
        showsAllProcesses = false
        switch route {
        case .cpu, .memory, .network, .battery, .overview:
            refreshFastTelemetry(forceImmediate: true)
        case .storage:
            refreshStorageBreakdownIfNeeded(force: false)
        case .junkCleaner, .settings:
            break
        }
    }

    func installHelperWithAdminPrompt() {
        guard !isInstallingHelper else { return }
        isInstallingHelper = true
        helperInstallError = nil

        let scriptPath: String
        if let resPath = Bundle.main.resourcePath,
           FileManager.default.fileExists(atPath: "\(resPath)/install-helper.sh") {
            scriptPath = "\(resPath)/install-helper.sh"
        } else {
            scriptPath = "/Users/krding/Projects/MacPulse/Scripts/install-helper.sh"
        }

        let currentUser = NSUserName()
        let appleScript = "do shell script \"SUDO_USER=\(currentUser) bash '\(scriptPath)'\" with administrator privileges"

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            proc.arguments = ["-e", appleScript]
            let errPipe = Pipe()
            proc.standardError = errPipe
            proc.standardOutput = FileHandle.nullDevice
            do {
                try proc.run()
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isInstallingHelper = false
                    if proc.terminationStatus == 0 {
                        self.refreshHelperStatus(governAfter: true)
                    } else if let errText, !errText.contains("User canceled") {
                        self.helperInstallError = errText
                    }
                }
            } catch {
                Task { @MainActor [weak self] in
                    self?.isInstallingHelper = false
                    self?.helperInstallError = error.localizedDescription
                }
            }
        }
    }

    func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Popover Lifecycle (Zero-Waste Polling)

    func popoverOpened() {
        guard !isPopoverOpen else { return }
        isPopoverOpen = true
        refreshVolumeCapacityInstant()
        refreshFastTelemetry(forceImmediate: true)
        displays.refresh() // Their own buttons may have been used
        if usesNativeLimit {
            smcLastError = nil
            sendNative(.sync(batteryPercent: battery.percentage))
        }

        popoverTimer?.invalidate()
        let timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshFastTelemetry(forceImmediate: false)
            }
        }
        // Allow macOS timer coalescing to save battery on Apple Silicon
        timer.tolerance = 0.4
        popoverTimer = timer
    }

    func popoverClosed() {
        guard isPopoverOpen else { return }
        isPopoverOpen = false
        popoverTimer?.invalidate()
        popoverTimer = nil
        activeRoute = .overview
        showsAllProcesses = false
    }

    func toggleAllProcesses() {
        showsAllProcesses.toggle()
        refreshFastTelemetry(forceImmediate: true)
    }

    private func refreshFastTelemetry(forceImmediate: Bool) {
        let route = activeRoute
        // Skip polling entirely on static utility routes
        if !forceImmediate && (route == .settings || route == .junkCleaner || route == .storage) {
            return
        }
        guard !isRefreshingTelemetry else { return }
        isRefreshingTelemetry = true

        let telemetryRef = telemetry
        let batService = batteryService
        let showsAll = showsAllProcesses

        telemetryQueue.async { [weak self] in
            let needCPU = (route == .overview || route == .cpu)
            let needMem = (route == .overview || route == .memory)
            let needNet = (route == .overview || route == .network)
            let needBat = (route == .overview || route == .battery)
            let needBT = (route == .overview)

            let cpuSnap = needCPU ? telemetryRef.collectCPU(includeDetails: route == .cpu) : nil
            let memSnap = needMem ? telemetryRef.collectMemory() : nil
            let netSnap = needNet ? telemetryRef.collectNetwork(includeDetails: route == .network) : nil
            let batSnap = needBat ? batService.readBattery() : nil
            let bt = needBT ? telemetryRef.collectBluetoothDevices(forceRefresh: forceImmediate) : nil
            let topCPU = (route == .cpu) ? telemetryRef.collectTopConsumers(sortByCPU: true, includeAll: showsAll) : nil
            let topMem = (route == .memory) ? telemetryRef.collectTopConsumers(sortByCPU: false, includeAll: showsAll) : nil

            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isRefreshingTelemetry = false
                guard self.isPopoverOpen else { return }

                if let cpuSnap, self.cpu != cpuSnap { self.cpu = cpuSnap }
                if let memSnap, self.memory != memSnap { self.memory = memSnap }
                if let netSnap, self.network != netSnap { self.network = netSnap }
                if let batSnap, self.hasBattery != (batSnap != .empty) { self.hasBattery = batSnap != .empty }
                if let batSnap, self.battery != batSnap {
                    self.battery = batSnap
                    self.evaluateChargeGovernor(forceApply: false)
                }
                if let bt, self.bluetoothDevices != bt { self.bluetoothDevices = bt }
                if showsAll != self.showsAllProcesses {
                    // Toggled while this was being read
                    self.refreshFastTelemetry(forceImmediate: true)
                    return
                }
                if let topCPU, self.topCPUConsumers != topCPU { self.topCPUConsumers = topCPU }
                if let topMem, self.topMemoryConsumers != topMem { self.topMemoryConsumers = topMem }
            }
        }
    }

    private func refreshVolumeCapacityInstant() {
        let updated = storageService.collectVolumeCapacity(preserving: storage)
        if storage != updated {
            storage = updated
        }
    }

    func refreshStorageBreakdownIfNeeded(force: Bool) {
        if !force, let last = lastStorageBreakdownAt, Date().timeIntervalSince(last) < 300, storage.hasBreakdown {
            refreshVolumeCapacityInstant()
            return
        }
        guard !isRefreshingStorageBreakdown else { return }
        isRefreshingStorageBreakdown = true
        storageChangedDuringRefresh = false
        let svc = storageService
        storageQueue.async { [weak self] in
            // Quick to measure, so show it before the folder scan finishes.
            let trash = svc.measureTrash()
            Task { @MainActor [weak self] in
                guard let self, !self.storageChangedDuringRefresh else { return }
                self.storage.trashBytes = trash.bytes
                self.storage.trashAccessDenied = trash.accessDenied
            }
            let snap = svc.collectStorageOverview(trash: trash)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isRefreshingStorageBreakdown = false
                if self.storageChangedDuringRefresh {
                    self.refreshStorageBreakdownIfNeeded(force: true)
                    return
                }
                self.lastStorageBreakdownAt = Date()
                if self.storage != snap {
                    self.storage = snap
                }
            }
        }
    }

    /// Call after deleting files: discards the cached breakdown and any scan already under way.
    private func invalidateStorageBreakdown() {
        lastStorageBreakdownAt = nil
        storageChangedDuringRefresh = true
    }

    // MARK: - Event-Driven Battery Governor (Zero Idle Timer Wakeups)

    private func registerPowerSourceObserver() {
        let context = Unmanaged.passUnretained(self).toOpaque()
        if let source = IOPSNotificationCreateRunLoopSource(powerSourceChangedCallback, context)?.takeRetainedValue() {
            powerSourceRunLoopSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
    }

    private func registerSystemNotifications() {
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            // Must finish before returning: macOS sleeps once observers are done.
            MainActor.assumeIsolated { self?.reconnectAdapterForSleep() }
        }
        ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.isAsleep = false
                if !self.dischargeRequested {
                    self.holdACAboveLimit = true
                }
                self.refreshBatteryAndGovern(forceApply: true)
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.refreshBatteryAndGovern(forceApply: true)
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.restoreChargingOnQuitIfNeeded()
            }
        }
    }

    /// Nothing can stop a drain at the safety floor during sleep, so stay on AC and pick up again on wake.
    /// Until then the governor keeps running in dark wakes, but never cuts the adapter off.
    private func reconnectAdapterForSleep() {
        isAsleep = true
        guard !usesNativeLimit, helperInstalled, !helperOutdated, lastAppliedSMCAction != .enableCharging else { return }
        let svc = batteryService
        guard lastAppliedSMCAction != nil else {
            // The last command failed, so an earlier one may still have the adapter cut off
            waitForSMCQueue { svc.restoreAdapter() }
            return
        }
        let limitPercent = chargeLimitPercent
        waitForSMCQueue {
            if !svc.applySMCAction(.pauseCharging, limitPercent: limitPercent, allowAdapterCutoff: false).ok {
                svc.restoreAdapter()
            }
        }
        lastAppliedSMCAction = .pauseCharging
        lastAppliedAllowAdapterCutoff = false
        lastAppliedLimitPercent = limitPercent
    }

    /// Runs `work` after everything already queued and waits for it. Not `sync`: that would run it on the main
    /// thread, where waiting for a helper can deliver a sleep or quit notification that ends up back here.
    private func waitForSMCQueue(_ work: @escaping @Sendable () -> Void) {
        let done = DispatchSemaphore(value: 0)
        smcQueue.async {
            work()
            done.signal()
        }
        done.wait()
    }

    private static func hasExternalDisplay() -> Bool {
        NSScreen.screens.contains { screen in
            guard let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                return false
            }
            return CGDisplayIsBuiltin(CGDirectDisplayID(num.uint32Value)) == 0
        }
    }

    private func restoreChargingOnQuitIfNeeded() {
        guard !hasRestoredOnQuit else { return }
        hasRestoredOnQuit = true
        if let nativeLimit {
            // sync lets changes that are still queued finish first
            nativeLimitQueue.sync { _ = nativeLimit.handle(.quit) }
            return
        }
        guard helperInstalled else { return }
        if lastAppliedSMCAction != .enableCharging {
            let svc = batteryService
            waitForSMCQueue { svc.applySMCAction(.enableCharging) }
            lastAppliedSMCAction = .enableCharging
        }
    }

    func refreshHelperStatus(governAfter: Bool = false) {
        let svc = batteryService
        let alreadyNative = usesNativeLimit
        let pausedBySMC = lastAppliedSMCAction == .pauseCharging
        smcQueue.async { [weak self] in
            let ok = svc.isHelperInstalled()
            let outdated = ok && !svc.isHelperCurrent()
            let native = alreadyNative ? nil : NativeChargeLimiter()
            if native != nil && ok {
                // Undo what the SMC helper did, so only macOS controls charging from here on.
                if pausedBySMC {
                    svc.applySMCAction(.enableCharging)
                } else {
                    // An earlier session's discharge may have left the adapter cut off
                    svc.restoreAdapter()
                }
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.helperInstalled = ok
                self.helperOutdated = outdated
                if let native, self.nativeLimit == nil {
                    self.dischargeRequested = false
                    self.nativeChargeLimits = native.availableLimits
                    let manager = NativeLimitManager(
                        device: native,
                        limiterEnabled: self.limiterEnabled,
                        limitPercent: NativeChargeLimitPolicy.snap(self.chargeLimitPercent, to: native.availableLimits),
                        wasUsingHelper: ok
                    )
                    self.showNativeSettings(manager.settings)
                    self.nativeLimit = manager
                }
                if governAfter {
                    self.refreshBatteryAndGovern(forceApply: true)
                }
            }
        }
    }

    func refreshBatteryAndGovern(forceApply: Bool) {
        let svc = batteryService
        telemetryQueue.async { [weak self] in
            let snap = svc.readBattery()
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.hasBattery != (snap != .empty) { self.hasBattery = snap != .empty }
                if self.battery != snap { self.battery = snap }
                self.evaluateChargeGovernor(forceApply: forceApply)
            }
        }
    }

    private func showNativeSettings(_ settings: NativeChargeLimitPolicy.Settings) {
        if limiterEnabled != settings.limiterEnabled { limiterEnabled = settings.limiterEnabled }
        if chargeLimitPercent != settings.limitPercent { chargeLimitPercent = settings.limitPercent }
        if topUpRequested != settings.topUpRequested { topUpRequested = settings.topUpRequested }
    }

    private func sendNative(_ request: NativeLimitManager.Request) {
        guard let nativeLimit else { return }
        if case .sync = request {} else { nativeRequestGeneration += 1 }
        let generation = nativeRequestGeneration
        nativeLimitQueue.async { [weak self] in
            let result = nativeLimit.handle(request)
            let settings = nativeLimit.settings
            Task { @MainActor [weak self] in
                guard let self, self.nativeRequestGeneration == generation else { return }
                self.showNativeSettings(settings)
                switch result {
                case .notNeeded: break
                case .succeeded: self.smcLastError = nil
                case .failed(let message): self.smcLastError = message
                }
            }
        }
    }

    private func evaluateChargeGovernor(forceApply: Bool) {
        if usesNativeLimit {
            sendNative(.sync(batteryPercent: battery.percentage))
            return
        }
        guard helperInstalled else { return }
        if battery.percentage <= chargeLimitPercent {
            holdACAboveLimit = false
        }
        let decision = ChargeGovernorPolicy.decideAction(
            percentage: battery.percentage,
            // Cutting the adapter off reads as unplugged; that must not end the discharge it belongs to
            isPluggedIn: battery.isPluggedIn || lastAppliedSMCAction == .forceDischarge,
            limiterEnabled: limiterEnabled,
            limitPercent: chargeLimitPercent,
            dischargeRequested: dischargeRequested,
            topUpRequested: topUpRequested,
            holdACAboveLimit: holdACAboveLimit
        )

        if decision.shouldCancelDischarge && dischargeRequested {
            dischargeRequested = false
        }
        if decision.shouldCancelTopUp && topUpRequested {
            topUpRequested = false
            if battery.percentage > chargeLimitPercent {
                holdACAboveLimit = true
            }
        }

        // An outdated helper may only undo what it did before.
        var action = helperOutdated ? .enableCharging : decision.action
        if isAsleep && action == .forceDischarge { action = .pauseCharging }
        guard action != .none else { return }
        let hasExternalDisplay = Self.hasExternalDisplay()
        // Above the limit, only pause in ways that keep AC connected; draining needs an explicit Discharge.
        let holdingAboveLimit = holdACAboveLimit && battery.percentage > chargeLimitPercent
        let allowAdapterCutoff = !hasExternalDisplay && !holdingAboveLimit && !isAsleep
        let limitPercent = chargeLimitPercent
        let pauseConfigChanged = action == .pauseCharging &&
            (allowAdapterCutoff != lastAppliedAllowAdapterCutoff || limitPercent != lastAppliedLimitPercent)
        if !forceApply && action == lastAppliedSMCAction && !pauseConfigChanged { return }

        lastAppliedSMCAction = action
        if action == .pauseCharging {
            lastAppliedAllowAdapterCutoff = allowAdapterCutoff
            lastAppliedLimitPercent = limitPercent
        } else {
            limiterDeferredForExternalDisplay = false
        }

        let svc = batteryService
        smcQueue.async { [weak self, action] in
            let res = svc.applySMCAction(
                action,
                limitPercent: limitPercent,
                allowAdapterCutoff: allowAdapterCutoff
            )
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.smcLastError = res.ok ? nil : res.error
                self.limiterDeferredForExternalDisplay = res.deferredForExternalDisplay && hasExternalDisplay
                if !res.ok {
                    // Allow retry on next user click if write failed
                    self.lastAppliedSMCAction = nil
                }
            }
        }
    }

    func setLimiterEnabled(_ enabled: Bool) {
        limiterEnabled = enabled
        if usesNativeLimit {
            topUpRequested = false
            sendNative(.setEnabled(enabled))
            return
        }
        if !enabled {
            dischargeRequested = false
            topUpRequested = false
        } else if battery.percentage > chargeLimitPercent {
            holdACAboveLimit = true
        }
        evaluateChargeGovernor(forceApply: true)
    }

    func setChargeLimit(_ limit: Int) {
        let clamped = min(100, max(50, limit))
        if usesNativeLimit {
            let snapped = NativeChargeLimitPolicy.snap(clamped, to: nativeChargeLimits)
            guard snapped != chargeLimitPercent else { return }
            chargeLimitPercent = snapped
            sendNative(.setLimit(snapped))
            return
        }
        chargeLimitPercent = clamped
        if battery.percentage > chargeLimitPercent && !dischargeRequested {
            holdACAboveLimit = true
        }
        evaluateChargeGovernor(forceApply: true)
    }

    func toggleDischarge() {
        dischargeRequested.toggle()
        if dischargeRequested {
            topUpRequested = false
            holdACAboveLimit = false
        } else if battery.percentage > chargeLimitPercent {
            // Restore AC immediately instead of immediately re-engaging CHIE=08 above limit
            holdACAboveLimit = true
        }
        evaluateChargeGovernor(forceApply: true)
    }

    func toggleTopUp() {
        topUpRequested.toggle()
        if usesNativeLimit {
            sendNative(topUpRequested ? .startTopUp : .cancelTopUp)
            // Ends the Top Up straight away if the battery is already full
            sendNative(.sync(batteryPercent: battery.percentage))
            return
        }
        if topUpRequested {
            dischargeRequested = false
            holdACAboveLimit = false
        }
        evaluateChargeGovernor(forceApply: true)
    }

    // MARK: - Actions (Speed Test, Memory Purge, Junk Cleaner, Process Quit)

    func runSpeedTest() {
        guard !isTestingSpeed else { return }
        isTestingSpeed = true
        let tel = telemetry
        Task {
            defer { isTestingSpeed = false }
            if let res = try? await tel.runSpeedTest() {
                speedTestResult = res
            }
        }
    }

    func purgeMemory() {
        guard !isPurgingMemory, helperInstalled else { return }
        isPurgingMemory = true
        let svc = batteryService
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            _ = svc.runMemoryPurge()
            Task { @MainActor [weak self] in
                self?.isPurgingMemory = false
                self?.refreshFastTelemetry(forceImmediate: true)
            }
        }
    }

    func quitProcess(_ proc: ProcessConsumer) {
        guard proc.canQuit else { return }
        NSRunningApplication(processIdentifier: proc.id)?.terminate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            self?.refreshFastTelemetry(forceImmediate: true)
        }
    }

    func scanJunk() {
        guard !isScanningJunk else { return }
        isScanningJunk = true
        lastFreedBytes = nil
        let svc = storageService
        storageQueue.async { [weak self] in
            let cats = svc.scanJunkCategories()
            Task { @MainActor [weak self] in
                self?.junkCategories = cats
                self?.isScanningJunk = false
            }
        }
    }

    func cleanSelectedJunk() {
        guard !isCleaningJunk else { return }
        isCleaningJunk = true
        let selected = junkCategories
        let svc = storageService
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let freed = svc.cleanCategories(selected)
            let updated = svc.scanJunkCategories()
            Task { @MainActor [weak self] in
                self?.lastFreedBytes = freed
                self?.junkCategories = updated
                self?.isCleaningJunk = false
                self?.invalidateStorageBreakdown()
                self?.refreshVolumeCapacityInstant()
            }
        }
    }

    func emptyTrash() {
        let svc = storageService
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            _ = svc.emptyTrash()
            let trash = svc.measureTrash()
            Task { @MainActor [weak self] in
                // Show the result now; the full rescan takes several seconds.
                self?.storage.trashBytes = trash.bytes
                self?.storage.trashAccessDenied = trash.accessDenied
                self?.refreshVolumeCapacityInstant()
                self?.invalidateStorageBreakdown()
                self?.refreshStorageBreakdownIfNeeded(force: true)
            }
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = SMAppService.mainApp.status == .enabled
        } catch {
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }

    /// Separate from init, so tests don't put anything on the screen.
    func startLevelPercentage() { levelPercentage.isEnabled = showsLevelPercentage }

    func quitApp() {
        restoreChargingOnQuitIfNeeded()
        NSApplication.shared.terminate(nil)
    }
}

// MARK: - Native NSPanel Height Resizer & Window Lifecycle Observer

private struct PopoverHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 { value = next }
    }
}

private struct PopoverWindowResizer: NSViewRepresentable {
    let targetHeight: CGFloat
    let onWindowBecomeKey: @MainActor @Sendable () -> Void
    let onWindowResignKey: @MainActor @Sendable () -> Void

    final class Coordinator {
        var lastAppliedHeight: CGFloat = 0
        weak var observedWindow: NSWindow?
        var becomeObserver: NSObjectProtocol?
        var resignObserver: NSObjectProtocol?

        deinit {
            if let b = becomeObserver { NotificationCenter.default.removeObserver(b) }
            if let r = resignObserver { NotificationCenter.default.removeObserver(r) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let v = NSView(frame: .zero)
        v.translatesAutoresizingMaskIntoConstraints = false
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        let desiredHeight = ceil(targetHeight)
        let coord = context.coordinator

        // Attach window key-state observers once per NSPanel so popoverClosed() never leaks the timer
        if let win = nsView.window, coord.observedWindow !== win {
            if let b = coord.becomeObserver { NotificationCenter.default.removeObserver(b) }
            if let r = coord.resignObserver { NotificationCenter.default.removeObserver(r) }
            coord.observedWindow = win
            let become = onWindowBecomeKey
            let resign = onWindowResignKey
            coord.becomeObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didBecomeKeyNotification, object: win, queue: .main
            ) { _ in MainActor.assumeIsolated { become() } }
            coord.resignObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification, object: win, queue: .main
            ) { _ in MainActor.assumeIsolated { resign() } }
        }

        guard desiredHeight > 40, abs(coord.lastAppliedHeight - desiredHeight) > 1.0 else { return }
        coord.lastAppliedHeight = desiredHeight

        DispatchQueue.main.async {
            guard let window = nsView.window else { return }
            let currentFrame = window.frame
            guard abs(currentFrame.height - desiredHeight) > 1.0 else { return }
            let topY = currentFrame.maxY
            let newFrame = NSRect(
                x: currentFrame.origin.x,
                y: topY - desiredHeight,
                width: PulseTheme.popoverWidth,
                height: desiredHeight
            )
            window.setFrame(newFrame, display: true, animate: false)
        }
    }
}

// MARK: - Root Popover Container

struct PopoverRootView: View {
    let state: AppState
    @State private var contentHeight: CGFloat = 340

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch state.activeRoute {
                case .overview:
                    OverviewView(state: state)
                case .cpu:
                    CPUDetailView(state: state)
                case .battery:
                    BatteryDetailView(state: state)
                case .storage:
                    StorageDetailView(state: state)
                case .memory:
                    MemoryDetailView(state: state)
                case .network:
                    NetworkDetailView(state: state)
                case .junkCleaner:
                    JunkCleanerView(state: state)
                case .settings:
                    SettingsView(state: state)
                }
            }
            .padding(14)
        }
        .frame(width: PulseTheme.popoverWidth)
        .fixedSize(horizontal: false, vertical: true)
        .background(
            GeometryReader { geo in
                Color.clear.preference(key: PopoverHeightKey.self, value: geo.size.height)
            }
        )
        .onPreferenceChange(PopoverHeightKey.self) { h in
            if h > 40, abs(contentHeight - h) > 0.5 {
                contentHeight = h
            }
        }
        .background(
            PopoverWindowResizer(
                targetHeight: contentHeight,
                onWindowBecomeKey: { state.popoverOpened() },
                onWindowResignKey: { state.popoverClosed() }
            )
        )
        .background(
            LinearGradient(colors: [PulseTheme.bgTop, PulseTheme.bgBottom], startPoint: .top, endPoint: .bottom)
        )
        .preferredColorScheme(.dark)
        .onAppear { state.popoverOpened() }
        .onDisappear { state.popoverClosed() }
    }
}

// MARK: - App Entry Point

@main
struct MacPulseApp: App {
    @State private var state: AppState

    init() {
        let state = AppState()
        state.displays.start()
        Task { @MainActor in state.startLevelPercentage() } // Once the app is ready to have windows
        _state = State(initialValue: state)
    }

    var body: some Scene {
        MenuBarExtra {
            PopoverRootView(state: state)
        } label: {
            menuBarLabel
        }
        .menuBarExtraStyle(.window)
    }

    @ViewBuilder
    private var menuBarLabel: some View {
        switch state.menuBarStyle {
        case .iconOnly:
            Image(nsImage: state.dischargeRequested ? MenuBarIcon.filled : MenuBarIcon.outline)
        case .minimalDot:
            Image(systemName: "circle.fill")
                .font(.system(size: 7))
        }
    }
}
