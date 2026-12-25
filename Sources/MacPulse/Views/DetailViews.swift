import AppKit
import SwiftUI

// MARK: - CPU Detail View

struct CPUDetailView: View {
    let state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            DetailHeader(title: "CPU", subtitle: state.cpu.chipName) {
                state.navigate(to: .overview)
            }

            // Live Sparkline + Legend
            HStack(spacing: 12) {
                CPUSparklineView(samples: state.cpu.history)
                    .frame(height: 96)

                VStack(alignment: .leading, spacing: 9) {
                    legendRow(color: Color.white.opacity(0.32), value: state.cpu.availablePercent, label: "Available")
                    legendRow(color: PulseTheme.blue, value: state.cpu.userPercent, label: "User")
                    legendRow(color: PulseTheme.purple, value: state.cpu.systemPercent, label: "System")
                }
                .frame(width: 90, alignment: .leading)
            }

            HStack(spacing: 10) {
                StatTile(
                    systemImage: "thermometer.medium", title: "Temperature",
                    value: Formatters.temperature(state.cpu.temperatureCelsius, useFahrenheit: state.useFahrenheit),
                    valueColor: tempColor(state.cpu.temperatureCelsius),
                    caption: tempSummary(state.cpu.temperatureCelsius)
                )
                StatTile(
                    systemImage: "clock", title: "Uptime",
                    value: Formatters.uptime(state.cpu.uptimeSeconds),
                    caption: "Since the last restart"
                )
            }

            ProcessListView(title: "Using the most CPU", state: state, processes: state.topCPUConsumers) {
                (String(format: "%.1f%%", $0.cpuPercent), $0.cpuPercent > 80)
            }

            DetailsSection(page: "cpu", rows: detailRows) {
                if !state.cpu.cores.isEmpty { CoreLoadView(cores: state.cpu.cores) }
            }
        }
    }

    private var detailRows: [(label: String, value: String)] {
        var rows: [(label: String, value: String)] = []
        if let gpu = state.cpu.gpuPercent { rows.append(("Graphics (GPU)", "\(gpu)%")) }
        if state.cpu.loadAverages.count == 3 {
            rows.append(("Load average (1, 5, 15 min)", state.cpu.loadAverages.map { String(format: "%.2f", $0) }.joined(separator: ", ")))
        }
        rows.append(("Cooling", state.cpu.thermalLabel))
        return rows
    }

    private func legendRow(color: Color, value: Double, label: String) -> some View {
        HStack(spacing: 7) {
            RoundedRectangle(cornerRadius: 2)
                .fill(color)
                .frame(width: 3, height: 22)
            VStack(alignment: .leading, spacing: 0) {
                Text(String(format: "%.1f%%", value))
                    .font(.system(size: 12, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(PulseTheme.textPrimary)
                Text(label)
                    .font(.system(size: 10))
                    .foregroundStyle(PulseTheme.textSecondary)
            }
        }
    }

    private func tempColor(_ c: Double?) -> Color {
        guard let c else { return PulseTheme.textSecondary }
        if c >= 85 { return PulseTheme.coral }
        if c >= 70 { return PulseTheme.amber }
        return PulseTheme.textPrimary
    }

    private func tempSummary(_ c: Double?) -> String {
        guard let c else { return "No sensor reading" }
        if c >= 85 { return "Hot under heavy load" }
        if c >= 70 { return "Warm from the current load" }
        return "Normal"
    }
}

// MARK: - Battery Detail View

struct BatteryDetailView: View {
    let state: AppState

    private var isHot: Bool { (state.battery.temperatureCelsius ?? 0) >= BatterySnapshot.hotCelsius }

    private var temperatureCaption: String {
        guard let celsius = state.battery.temperatureCelsius else { return "No sensor reading" }
        if isHot { return "Too hot, let it cool down" }
        return celsius >= 35 ? "Warm" : "Normal"
    }

    /// Where the power comes from, unless the headline already says so.
    private var powerSource: String? {
        let battery = state.battery
        guard battery.isPluggedIn else { return state.batteryStatusText == battery.statusLabel ? nil : battery.statusLabel }
        if let watts = battery.adapterWatts { return "\(watts) W power adapter" }
        return state.batteryStatusText == "On power adapter" ? nil : "On power adapter"
    }

    private var detailRows: [(label: String, value: String)] {
        let battery = state.battery
        var rows: [(label: String, value: String)] = [("Charge cycles", "\(battery.cycleCount.formatted()) of \(battery.maxCycleCount.formatted())")]
        if let capacity = battery.capacityMAh, let design = battery.designCapacityMAh {
            rows.append(("Capacity", "\(capacity.formatted()) of \(design.formatted()) mAh"))
        }
        if let volts = battery.voltage { rows.append(("Voltage", String(format: "%.2f V", volts))) }
        return rows
    }

    private var nativeLimitNote: String {
        let limit = state.chargeLimitPercent
        if state.limiterEnabled && !state.topUpRequested && state.battery.isPluggedIn && state.battery.percentage > limit {
            return state.battery.isCharging
                ? "Limit set to \(limit)%. macOS can take a minute or more to stop charging."
                : "Not charging. macOS is easing down to \(limit)% with the adapter still connected."
        }
        let low = state.nativeChargeLimits.first ?? 80
        return "Uses the macOS charge limit (\(low)–100% in fixed steps). The adapter stays connected."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            DetailHeader(title: "Battery") {
                state.navigate(to: .overview)
            }

            HStack(spacing: 18) {
                SegmentedBatteryRingView(
                    percentage: state.battery.percentage,
                    accentColor: state.dischargeRequested ? PulseTheme.amber : (HealthSummary.batteryLevel(state.battery).tint ?? PulseTheme.emerald)
                )

                VStack(alignment: .leading, spacing: 6) {
                    Text(state.batteryStatusText)
                        .font(.system(size: 14.5, weight: .bold))
                        .foregroundStyle(PulseTheme.textPrimary)

                    if let powerSource {
                        Text(powerSource)
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(PulseTheme.textSecondary)
                    }
                    if let time = state.battery.timeRemainingText {
                        Text(time)
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(PulseTheme.textSecondary)
                    }
                    if abs(state.battery.watts) > 0.2 {
                        Text(String(format: state.battery.watts > 0 ? "Charging at %.1f W" : "Using %.1f W", abs(state.battery.watts)))
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(PulseTheme.textSecondary)
                    }
                }
                Spacer()
            }
            .padding(.vertical, 4)

            HStack(spacing: 10) {
                StatTile(
                    systemImage: "heart", title: "Health",
                    value: "\(state.battery.healthPercent)%",
                    valueColor: state.battery.healthPercent >= 80 ? PulseTheme.textPrimary : PulseTheme.amber,
                    caption: state.battery.healthPercent >= 80 ? "Good condition" : "Holds less than it used to"
                )
                StatTile(
                    systemImage: "thermometer.medium", title: "Temperature",
                    value: Formatters.temperature(state.battery.temperatureCelsius, useFahrenheit: state.useFahrenheit),
                    valueColor: isHot ? PulseTheme.amber : PulseTheme.textPrimary,
                    caption: temperatureCaption
                )
            }

            // Charge Limiter Controls Card
            PulseCard {
                VStack(alignment: .leading, spacing: 9) {
                    Toggle(isOn: Binding(
                        get: { state.limiterEnabled },
                        set: { state.setLimiterEnabled($0) }
                    )) {
                        HStack {
                            Text("Charge limit")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(PulseTheme.textPrimary)
                            Spacer()
                            Text("\(state.chargeLimitPercent)%")
                                .font(.system(size: 12.5, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(PulseTheme.textSecondary)
                        }
                    }
                    .toggleStyle(.switch)
                    .controlSize(.small)

                    ChargeLimitSlider(
                        value: Binding(
                            get: { state.chargeLimitPercent },
                            set: { state.setChargeLimit($0) }
                        ),
                        currentBatteryPercent: state.battery.percentage,
                        isEnabled: state.limiterEnabled,
                        minVal: state.nativeChargeLimits.first.map { min($0, 95) } ?? 50
                    )

                    HStack(spacing: 8) {
                        // macOS drains to its own limit by itself, with the adapter still connected.
                        if !state.usesNativeLimit {
                            PillActionButton(
                                title: state.dischargeRequested ? "Stop discharging" : "Discharge to \(state.chargeLimitPercent)%",
                                tint: PulseTheme.amber,
                                active: state.dischargeRequested,
                                disabled: !state.canControlCharging || (!state.dischargeRequested
                                    && state.battery.percentage <= max(state.chargeLimitPercent, ChargeGovernorPolicy.safetyFloorPercent))
                            ) {
                                state.toggleDischarge()
                            }
                        }

                        PillActionButton(
                            title: state.topUpRequested ? "Cancel top up" : "Top up to 100%",
                            tint: PulseTheme.emerald,
                            active: state.topUpRequested,
                            disabled: !state.canControlCharging || (state.usesNativeLimit && !state.limiterEnabled)
                        ) {
                            state.toggleTopUp()
                        }
                    }

                    if let smcErr = state.smcLastError {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(PulseTheme.coral)
                                .font(.system(size: 11))
                            Text(smcErr)
                                .font(.system(size: 10.5))
                                .foregroundStyle(PulseTheme.coral)
                        }
                    } else if state.usesNativeLimit {
                        HStack(spacing: 6) {
                            Image(systemName: "info.circle")
                                .foregroundStyle(PulseTheme.blue)
                                .font(.system(size: 11))
                            Text(nativeLimitNote)
                                .font(.system(size: 10.5))
                                .foregroundStyle(PulseTheme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } else if !state.canControlCharging {
                        HStack(spacing: 8) {
                            Image(systemName: "bolt.shield")
                                .foregroundStyle(PulseTheme.amber)
                                .font(.system(size: 12))
                            Text(state.helperInstallError ?? (state.helperOutdated
                                ? "Update the SMC helper to use charge limiting."
                                : "SMC helper required for charge limiting."))
                                .font(.system(size: 10.5))
                                .foregroundStyle(PulseTheme.textSecondary)
                                .lineLimit(2)
                            Spacer()
                            InlineActionButton(
                                title: state.isInstallingHelper ? "Installing…" : (state.helperOutdated ? "Update helper…" : "Install helper…"),
                                tint: PulseTheme.amber,
                                disabled: state.isInstallingHelper
                            ) {
                                state.installHelperWithAdminPrompt()
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(PulseTheme.amber.opacity(0.09), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    } else if state.limiterDeferredForExternalDisplay && state.limiterEnabled && !state.topUpRequested {
                        HStack(spacing: 6) {
                            Image(systemName: "display")
                                .foregroundStyle(PulseTheme.amber)
                                .font(.system(size: 11))
                            Text("Charging continues so your external display stays connected.")
                                .font(.system(size: 10.5))
                                .foregroundStyle(PulseTheme.textSecondary)
                        }
                    } else if state.limiterEnabled && !state.topUpRequested && state.battery.percentage > state.chargeLimitPercent + 1 {
                        HStack(spacing: 6) {
                            Image(systemName: "info.circle")
                                .foregroundStyle(PulseTheme.blue)
                                .font(.system(size: 11))
                            Text("Charged above \(state.chargeLimitPercent)% limit. Use Discharge to drop back down.")
                                .font(.system(size: 10.5))
                                .foregroundStyle(PulseTheme.textSecondary)
                        }
                    }
                }
            }

            DetailsSection(page: "battery", rows: detailRows)
        }
    }
}

// MARK: - Storage Detail View

struct StorageDetailView: View {
    let state: AppState
    @State var isConfirmingEmptyTrash = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            DetailHeader(title: "Storage") {
                state.navigate(to: .overview)
            }

            PulseCard {
                HStack(spacing: 14) {
                    StorageDonutView(
                        totalBytes: state.storage.totalBytes,
                        availableBytes: state.storage.availableBytes,
                        categories: state.storage.categories
                    )

                    VStack(alignment: .leading, spacing: 7) {
                        if state.isRefreshingStorageBreakdown && !state.storage.hasBreakdown {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("Measuring folders…")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(PulseTheme.textSecondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        ForEach(state.storage.categories) { cat in
                            HStack(spacing: 7) {
                                Circle()
                                    .fill(Color(hex: cat.colorHex))
                                    .frame(width: 7, height: 7)
                                Text(cat.name)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(PulseTheme.textSecondary)
                                    .lineLimit(1)
                                Spacer()
                                Text(Formatters.bytes(cat.bytes))
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(PulseTheme.textPrimary)
                            }
                        }
                    }
                }
            }

            HStack(spacing: 10) {
                PulseCard {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Label(isConfirmingEmptyTrash ? "Delete forever?" : "Trash", systemImage: "trash")
                                .labelStyle(CardLabelStyle(showsIcon: !isConfirmingEmptyTrash))
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(PulseTheme.textPrimary)
                            Spacer()
                            Text(state.storage.trashAccessDenied ? "Locked" : state.storage.trashBytes.map(Formatters.bytes) ?? "–")
                                .font(.system(size: 12, weight: .bold))
                                .monospacedDigit()
                                .foregroundStyle(state.storage.trashAccessDenied ? PulseTheme.amber : PulseTheme.textPrimary)
                        }
                        HStack {
                            Spacer()
                            if state.storage.trashAccessDenied {
                                InlineActionButton(title: "Grant access", tint: PulseTheme.amber) {
                                    state.openFullDiskAccessSettings()
                                }
                            } else if isConfirmingEmptyTrash {
                                ConfirmDeleteButtons(compact: true) {
                                    isConfirmingEmptyTrash = false
                                    state.emptyTrash()
                                } onCancel: {
                                    isConfirmingEmptyTrash = false
                                }
                            } else {
                                InlineActionButton(
                                    title: "Empty Trash",
                                    disabled: (state.storage.trashBytes ?? 0) == 0
                                ) {
                                    isConfirmingEmptyTrash = true
                                }
                            }
                        }
                    }
                }

                PulseCard {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Label("Junk", systemImage: "sparkles")
                                .labelStyle(CardLabelStyle())
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(PulseTheme.textPrimary)
                            Spacer()
                            Text(state.junkCategories.isEmpty ? "–" : Formatters.bytes(state.totalReclaimableJunkBytes))
                                .font(.system(size: 12, weight: .bold))
                                .monospacedDigit()
                                .foregroundStyle(PulseTheme.textPrimary)
                        }
                        HStack {
                            Spacer()
                            InlineActionButton(title: "Review") {
                                state.navigate(to: .junkCleaner)
                            }
                        }
                    }
                }
            }

            DetailsSection(page: "storage", rows: detailRows)
        }
    }

    private var detailRows: [(label: String, value: String)] {
        var rows: [(label: String, value: String)] = [
            ("Used", Formatters.bytes(state.storage.usedBytes)),
            ("Free right now", Formatters.bytes(state.storage.freeNowBytes)),
            ("macOS can clear on demand", Formatters.bytes(state.storage.purgeableBytes))
        ]
        if let health = state.storage.ssdHealthPercent { rows.append(("SSD health", "\(health)%")) }
        return rows
    }
}

/// Icon and text on one line whatever the icon's height, so neighbouring cards line up.
private struct CardLabelStyle: LabelStyle {
    var showsIcon = true

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            if showsIcon { configuration.icon.frame(width: 15, height: 14) }
            configuration.title.lineLimit(1)
        }
    }
}

// MARK: - Memory Detail View

struct MemoryDetailView: View {
    let state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            DetailHeader(title: "Memory") {
                state.navigate(to: .overview)
            }

            PulseCard {
                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text("\(Formatters.memoryBytes(state.memory.availableBytes)) free")
                                    .font(.system(size: 15, weight: .bold))
                                    .monospacedDigit()
                                    .foregroundStyle(PulseTheme.textPrimary)
                                Text(String(format: "%.0f%% used", state.memory.usedPercent))
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(PulseTheme.textSecondary)
                            }
                            Text(state.memory.pressure.label)
                                .font(.system(size: 11))
                                .foregroundStyle(
                                    state.memory.pressure == .critical ? PulseTheme.coral
                                        : state.memory.pressure == .warning ? PulseTheme.amber : PulseTheme.textSecondary
                                )
                        }
                        Spacer()
                        PillActionButton(
                            title: state.isPurgingMemory ? "Freeing up…" : "Free up",
                            tint: PulseTheme.blueText,
                            active: state.memory.pressure != .normal,
                            disabled: state.isPurgingMemory || !state.helperInstalled
                        ) {
                            state.purgeMemory()
                        }
                    }

                    // Segmented breakdown bar
                    GeometryReader { geo in
                        let total = max(Double(state.memory.totalBytes), 1)
                        let appW = (geo.size.width * CGFloat(Double(state.memory.appBytes) / total)).rounded()
                        let wiredW = (geo.size.width * CGFloat(Double(state.memory.wiredBytes) / total)).rounded()
                        let compW = (geo.size.width * CGFloat(Double(state.memory.compressedBytes) / total)).rounded()
                        HStack(spacing: 1) {
                            Rectangle().fill(PulseTheme.blue).frame(width: appW)
                            Rectangle().fill(PulseTheme.purple).frame(width: wiredW)
                            Rectangle().fill(PulseTheme.emerald).frame(width: compW)
                            Spacer(minLength: 0)
                        }
                        .background(Color.white.opacity(0.09))
                        .clipShape(Capsule())
                    }
                    .frame(height: 8)

                    HStack(spacing: 12) {
                        memPill("App", state.memory.appBytes, PulseTheme.blue)
                        memPill("Wired", state.memory.wiredBytes, PulseTheme.purple)
                        memPill("Compressed", state.memory.compressedBytes, PulseTheme.emerald)
                    }
                }
            }

            ProcessListView(title: "Using the most memory", state: state, processes: state.topMemoryConsumers) {
                (Formatters.memoryBytes($0.memoryBytes), $0.memoryBytes > state.memory.totalBytes / 4)
            }

            DetailsSection(page: "memory", rows: [
                ("Cached files", Formatters.memoryBytes(state.memory.cachedBytes)),
                ("Swap used", Formatters.memoryBytes(state.memory.swapUsedBytes)),
                ("Installed", Formatters.memoryBytes(state.memory.totalBytes))
            ])
        }
    }

    private func memPill(_ label: String, _ bytes: UInt64, _ color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text("\(label): \(Formatters.memoryBytes(bytes))")
                .font(.system(size: 10.5))
                .monospacedDigit()
                .foregroundStyle(PulseTheme.textSecondary)
        }
    }
}

// MARK: - Network Detail View

struct NetworkDetailView: View {
    let state: AppState
    @State private var testHover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            DetailHeader(title: "Network") {
                state.navigate(to: .overview)
            }

            // Connection & Security Card
            PulseCard {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        Image(systemName: state.network.isConnected ? "wifi" : "wifi.slash")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(state.network.isConnected ? PulseTheme.emerald : PulseTheme.textMuted)
                            .frame(width: 26)

                        VStack(alignment: .leading, spacing: 1) {
                            Text(state.network.interfaceLabel)
                                .font(.system(size: 13.5, weight: .bold))
                                .foregroundStyle(PulseTheme.textPrimary)
                            Text(connectionSummary)
                                .font(.system(size: 11))
                                .foregroundStyle(PulseTheme.textSecondary)
                        }

                        Spacer()
                    }

                    Divider().opacity(0.16)

                    HStack(spacing: 6) {
                        Image(systemName: state.network.securityIsStrong ? "lock.shield.fill" : "exclamationmark.shield")
                            .font(.system(size: 11.5))
                            .foregroundStyle(state.network.securityIsStrong ? PulseTheme.emerald : PulseTheme.amber)
                        Text(securitySummary)
                            .font(.system(size: 11))
                            .foregroundStyle(PulseTheme.textSecondary)
                        Spacer()
                    }
                }
            }

            // Download & Upload Live Sparkline Cards
            HStack(spacing: 10) {
                PulseCard {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Download")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(PulseTheme.textPrimary)
                        HStack {
                            Text(Formatters.bytes(state.network.totalDownloadBytes))
                                .font(.system(size: 10.5))
                                .monospacedDigit()
                                .foregroundStyle(PulseTheme.textMuted)
                            Spacer()
                            Text(Formatters.speed(state.network.downloadBytesPerSec))
                                .font(.system(size: 11, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(PulseTheme.blue)
                        }
                        SingleLineSparklineView(values: state.network.downloadHistory, color: PulseTheme.blue)
                    }
                }

                PulseCard {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Upload")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(PulseTheme.textPrimary)
                        HStack {
                            Text(Formatters.bytes(state.network.totalUploadBytes))
                                .font(.system(size: 10.5))
                                .monospacedDigit()
                                .foregroundStyle(PulseTheme.textMuted)
                            Spacer()
                            Text(Formatters.speed(state.network.uploadBytesPerSec))
                                .font(.system(size: 11, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(PulseTheme.emerald)
                        }
                        SingleLineSparklineView(values: state.network.uploadHistory, color: PulseTheme.emerald)
                    }
                }
            }

            // Test Your Connection Section
            Text("Connection speed")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(PulseTheme.textPrimary)
                .padding(.top, 2)

            PulseCard {
                HStack(spacing: 16) {
                    Button {
                        state.runSpeedTest()
                    } label: {
                        ZStack {
                            Circle()
                                .fill(Color.white.opacity(testHover ? 0.13 : 0.08))
                                .frame(width: 84, height: 84)
                            Circle()
                                .stroke(
                                    state.isTestingSpeed ? PulseTheme.emerald : Color.white.opacity(0.14),
                                    lineWidth: state.isTestingSpeed ? 2.5 : 1.5
                                )
                                .frame(width: 96, height: 96)

                            if state.isTestingSpeed {
                                ProgressView().controlSize(.small)
                            } else {
                                Text("Test speed")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(PulseTheme.textPrimary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(state.isTestingSpeed || !state.network.isConnected)
                    .onHover { testHover = $0 }

                    VStack(alignment: .leading, spacing: 6) {
                        if let res = state.speedTestResult {
                            Text("Latest result")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(PulseTheme.textPrimary)
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("Download")
                                        .font(.system(size: 10))
                                        .foregroundStyle(PulseTheme.textMuted)
                                    Text(String(format: "%.0f Mbps", res.downloadMbps))
                                        .font(.system(size: 13.5, weight: .bold))
                                        .monospacedDigit()
                                        .foregroundStyle(PulseTheme.blue)
                                }
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("Upload")
                                        .font(.system(size: 10))
                                        .foregroundStyle(PulseTheme.textMuted)
                                    Text(String(format: "%.0f Mbps", res.uploadMbps))
                                        .font(.system(size: 13.5, weight: .bold))
                                        .monospacedDigit()
                                        .foregroundStyle(PulseTheme.emerald)
                                }
                            }
                            if res.latencyMs > 0 {
                                Text(String(format: "Latency: %.0f ms", res.latencyMs))
                                    .font(.system(size: 10.5))
                                    .monospacedDigit()
                                    .foregroundStyle(PulseTheme.textSecondary)
                            }
                        } else {
                            Text("Measure your connection")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(PulseTheme.textPrimary)
                            Text("Runs Apple's network quality test. It takes about 20 seconds and uses some data.")
                                .font(.system(size: 11))
                                .foregroundStyle(PulseTheme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }

            if !detailRows.isEmpty { DetailsSection(page: "network", rows: detailRows) }
        }
    }

    private var detailRows: [(label: String, value: String)] {
        let network = state.network
        var rows: [(label: String, value: String)] = []
        if let channel = network.channel { rows.append(("Channel", channel)) }
        if let mbps = network.linkSpeedMbps { rows.append(("Link speed", String(format: "%.0f Mbps", mbps))) }
        if let rssi = network.rssi { rows.append(("Signal", "\(Self.signalQuality(rssi)) (\(rssi) dBm)")) }
        if let ip = network.localIP { rows.append(("IP address", ip)) }
        if let router = network.router { rows.append(("Router", router)) }
        if !network.dnsServers.isEmpty { rows.append(("DNS", network.dnsServers.prefix(2).joined(separator: ", "))) }
        return rows
    }

    static func signalQuality(_ rssi: Int) -> String {
        if rssi >= -60 { return "Strong" }
        return rssi >= -72 ? "Fair" : "Weak"
    }

    private var connectionSummary: String {
        guard state.network.isConnected, let rssi = state.network.rssi else { return state.network.connectionType }
        return "\(Self.signalQuality(rssi)) signal"
    }

    private var securitySummary: String {
        if !state.network.isConnected { return "No active network connection" }
        if state.network.securityIsStrong {
            return "Security: Strong (\(state.network.securityLabel))"
        }
        return "Security: \(state.network.securityLabel)"
    }
}
