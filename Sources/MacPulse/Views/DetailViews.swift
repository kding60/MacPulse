import AppKit
import SwiftUI

// MARK: - Process Row with Hover Quit Affordance

private struct ConsumerRow: View {
    let proc: ProcessConsumer
    let metricText: String
    let highlightMetric: Bool
    let onQuit: () -> Void
    @State private var rowHover = false
    @State private var quitHover = false

    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: appIcon(for: proc))
                .resizable()
                .frame(width: 18, height: 18)
            Text(proc.name)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(PulseTheme.textPrimary)
                .lineLimit(1)
            Spacer()
            Text(metricText)
                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(highlightMetric ? PulseTheme.amber : PulseTheme.textSecondary)
                .frame(minWidth: 54, alignment: .trailing)

            Button("Quit", action: onQuit)
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(quitHover ? PulseTheme.coral : PulseTheme.textSecondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(
                    Capsule().fill(quitHover ? PulseTheme.coral.opacity(0.18) : Color.white.opacity(rowHover ? 0.08 : 0.0))
                )
                .onHover { quitHover = $0 }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(rowHover ? Color.white.opacity(0.05) : Color.clear)
        )
        .onHover { rowHover = $0 }
    }
}

// MARK: - CPU Detail View

struct CPUDetailView: View {
    let state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            DetailHeader(title: state.cpu.chipName) {
                state.navigate(to: .overview)
            }

            // Live Sparkline + Legend
            HStack(spacing: 12) {
                CPUSparklineView(samples: state.cpu.history)
                    .frame(height: 96)

                VStack(alignment: .leading, spacing: 9) {
                    legendRow(color: Color.white.opacity(0.32), value: state.cpu.availablePercent, label: "Available")
                    legendRow(color: PulseTheme.blue, value: state.cpu.userPercent, label: "User")
                    legendRow(color: PulseTheme.coral, value: state.cpu.systemPercent, label: "System")
                }
                .frame(width: 90, alignment: .leading)
            }

            // Uptime + Temperature Cards
            HStack(spacing: 10) {
                PulseCard {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Label("Uptime", systemImage: "clock")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(PulseTheme.textPrimary)
                            Spacer()
                            Text(Formatters.uptime(state.cpu.uptimeSeconds))
                                .font(.system(size: 12.5, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(PulseTheme.textPrimary)
                        }
                        Text("Time since last system boot.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(PulseTheme.textSecondary)
                    }
                }

                PulseCard {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Label("Temp", systemImage: "thermometer.medium")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(PulseTheme.textPrimary)
                            Spacer()
                            Text(Formatters.temperature(state.cpu.temperatureCelsius, useFahrenheit: state.useFahrenheit))
                                .font(.system(size: 12.5, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(tempColor(state.cpu.temperatureCelsius))
                        }
                        Text(tempSummary(state.cpu.temperatureCelsius))
                            .font(.system(size: 10.5))
                            .foregroundStyle(PulseTheme.textSecondary)
                    }
                }
            }

            // Top CPU Consumers
            Text("Top Consumers")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(PulseTheme.textPrimary)
                .padding(.top, 2)

            PulseCard(padding: 8) {
                if state.topCPUConsumers.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Sampling processes…")
                            .font(.system(size: 11.5))
                            .foregroundStyle(PulseTheme.textSecondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 14)
                } else {
                    VStack(spacing: 3) {
                        HStack {
                            Text("Process name")
                            Spacer()
                            Text("CPU %")
                                .frame(width: 54, alignment: .trailing)
                            Text("")
                                .frame(width: 44)
                        }
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(PulseTheme.textMuted)
                        .padding(.horizontal, 6)
                        .padding(.bottom, 2)

                        ForEach(state.topCPUConsumers) { proc in
                            ConsumerRow(
                                proc: proc,
                                metricText: String(format: "%.1f%%", proc.cpuPercent),
                                highlightMetric: proc.cpuPercent > 40
                            ) {
                                state.quitProcess(proc)
                            }
                        }
                    }
                }
            }
        }
    }

    private func legendRow(color: Color, value: Double, label: String) -> some View {
        HStack(spacing: 7) {
            RoundedRectangle(cornerRadius: 2)
                .fill(color)
                .frame(width: 3, height: 22)
            VStack(alignment: .leading, spacing: 0) {
                Text(String(format: "%.1f%%", value))
                    .font(.system(size: 12, weight: .bold, design: .rounded))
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
        return PulseTheme.emerald
    }

    private func tempSummary(_ c: Double?) -> String {
        guard let c else { return "Sensor reading unavailable." }
        if c >= 85 { return "Running hot under heavy load." }
        if c >= 70 { return "Warm under active workload." }
        return "Within ideal working range."
    }
}

// MARK: - Battery Detail View

struct BatteryDetailView: View {
    let state: AppState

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
            DetailHeader(title: "Battery & Power") {
                state.navigate(to: .overview)
            }

            HStack(spacing: 16) {
                SegmentedBatteryRingView(
                    percentage: state.battery.percentage,
                    accentColor: state.dischargeRequested ? PulseTheme.amber : PulseTheme.emerald
                )

                VStack(alignment: .leading, spacing: 6) {
                    Text(state.battery.statusLabel)
                        .font(.system(size: 14.5, weight: .bold))
                        .foregroundStyle(PulseTheme.textPrimary)

                    Text(state.battery.isPluggedIn ? "Running from power adapter" : "Running on battery")
                        .font(.system(size: 11.5))
                        .foregroundStyle(PulseTheme.textSecondary)

                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(state.battery.cycleCount) / \(state.battery.maxCycleCount)")
                            .font(.system(size: 13.5, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(PulseTheme.textPrimary)
                        Text("charge cycles")
                            .font(.system(size: 10.5))
                            .foregroundStyle(PulseTheme.textSecondary)
                    }
                    .padding(.top, 2)

                    let w = state.battery.watts
                    if abs(w) > 0.2 {
                        Text(String(format: "%+.1f W live draw", w))
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(w >= 0 ? PulseTheme.emerald : PulseTheme.amber)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background((w >= 0 ? PulseTheme.emerald : PulseTheme.amber).opacity(0.14), in: Capsule())
                    }
                }
                Spacer()
            }
            .padding(.vertical, 4)

            // Health + Temperature Cards
            HStack(spacing: 10) {
                PulseCard {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Label("Health", systemImage: "heart.fill")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(PulseTheme.textPrimary)
                            Spacer()
                            Text("\(state.battery.healthPercent)%")
                                .font(.system(size: 12.5, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(state.battery.healthPercent >= 80 ? PulseTheme.emerald : PulseTheme.amber)
                        }
                        Text(state.battery.healthPercent >= 80
                             ? "Battery is in good condition."
                             : "Capacity is degraded.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(PulseTheme.textSecondary)
                    }
                }

                PulseCard {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Label("Temp", systemImage: "thermometer.medium")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(PulseTheme.textPrimary)
                            Spacer()
                            Text(Formatters.temperature(state.battery.temperatureCelsius, useFahrenheit: state.useFahrenheit))
                                .font(.system(size: 12.5, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(PulseTheme.textPrimary)
                        }
                        Text("Within safe thermal range.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(PulseTheme.textSecondary)
                    }
                }
            }

            // Charge Limiter Controls Card
            PulseCard {
                VStack(alignment: .leading, spacing: 9) {
                    Toggle(isOn: Binding(
                        get: { state.limiterEnabled },
                        set: { state.setLimiterEnabled($0) }
                    )) {
                        Text("Charge Limiter (\(state.chargeLimitPercent)%)")
                            .font(.system(size: 12.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(PulseTheme.textPrimary)
                    }
                    .toggleStyle(.switch)
                    .controlSize(.small)

                    ChargeLimitSlider(
                        value: Binding(
                            get: { state.chargeLimitPercent },
                            set: { state.setChargeLimit($0) }
                        ),
                        currentBatteryPercent: state.battery.percentage,
                        isEnabled: state.limiterEnabled
                    )

                    HStack(spacing: 8) {
                        // macOS drains to its own limit by itself, with the adapter still connected.
                        if !state.usesNativeLimit {
                            PillActionButton(
                                title: state.dischargeRequested ? "Stop Discharge" : "Discharge to \(state.chargeLimitPercent)%",
                                systemImage: state.dischargeRequested ? "stop.circle.fill" : "minus.circle",
                                tint: PulseTheme.amber,
                                active: state.dischargeRequested,
                                disabled: !state.helperInstalled || state.battery.percentage <= ChargeGovernorPolicy.safetyFloorPercent
                            ) {
                                state.toggleDischarge()
                            }
                        }

                        PillActionButton(
                            title: state.topUpRequested ? "Cancel Top Up" : "Top Up 100%",
                            systemImage: state.topUpRequested ? "xmark.circle.fill" : "plus.circle",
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
                    } else if !state.helperInstalled {
                        HStack(spacing: 8) {
                            Image(systemName: "bolt.shield")
                                .foregroundStyle(PulseTheme.amber)
                                .font(.system(size: 12))
                            Text(state.helperInstallError ?? "SMC helper required for charge limiting.")
                                .font(.system(size: 10.5))
                                .foregroundStyle(PulseTheme.textSecondary)
                                .lineLimit(2)
                            Spacer()
                            InlineActionButton(
                                title: state.isInstallingHelper ? "Installing…" : "Install Helper…",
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
                            Text("External display connected — AC kept on so displays don't disconnect. Use System Settings → Battery for native 80% limit.")
                                .font(.system(size: 10.5))
                                .foregroundStyle(PulseTheme.textSecondary)
                        }
                    } else if state.limiterEnabled && !state.topUpRequested && state.battery.percentage > state.chargeLimitPercent + 1 {
                        HStack(spacing: 6) {
                            Image(systemName: "info.circle")
                                .foregroundStyle(PulseTheme.blue)
                                .font(.system(size: 11))
                            Text("Charged above \(state.chargeLimitPercent)% limit. Click Discharge to drop back down.")
                                .font(.system(size: 10.5))
                                .foregroundStyle(PulseTheme.textSecondary)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Storage Detail View

struct StorageDetailView: View {
    let state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            DetailHeader(title: "Macintosh HD") {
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
                                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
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
                            Label("Trash", systemImage: "trash")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(PulseTheme.textPrimary)
                            Spacer()
                            Text(state.storage.trashAccessDenied ? "Locked" : state.storage.trashBytes.map(Formatters.bytes) ?? "–")
                                .font(.system(size: 12, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(state.storage.trashAccessDenied ? PulseTheme.amber : PulseTheme.textPrimary)
                        }
                        HStack {
                            Spacer()
                            if state.storage.trashAccessDenied {
                                InlineActionButton(title: "Grant Access", tint: PulseTheme.amber) {
                                    state.openFullDiskAccessSettings()
                                }
                            } else {
                                InlineActionButton(
                                    title: "Empty Trash",
                                    tint: PulseTheme.amber,
                                    disabled: (state.storage.trashBytes ?? 0) == 0
                                ) {
                                    state.emptyTrash()
                                }
                            }
                        }
                    }
                }

                PulseCard {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Label("Junk", systemImage: "sparkles")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(PulseTheme.textPrimary)
                            Spacer()
                            Text(Formatters.bytes(state.totalReclaimableJunkBytes))
                                .font(.system(size: 12, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(PulseTheme.emerald)
                        }
                        HStack {
                            Spacer()
                            InlineActionButton(title: "Review & Clean", tint: PulseTheme.emerald) {
                                state.navigate(to: .junkCleaner)
                            }
                        }
                    }
                }
            }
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
                                Text("\(Formatters.memoryBytes(state.memory.availableBytes)) Available")
                                    .font(.system(size: 15, weight: .bold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(PulseTheme.textPrimary)
                                Text(String(format: "%.0f%% used", state.memory.usedPercent))
                                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(state.memory.usedPercent > 82 ? PulseTheme.coral : PulseTheme.blue)
                            }
                            Text("of \(Formatters.memoryBytes(state.memory.totalBytes)) unified memory")
                                .font(.system(size: 11))
                                .foregroundStyle(PulseTheme.textSecondary)
                        }
                        Spacer()
                        PillActionButton(
                            title: state.isPurgingMemory ? "Freeing…" : "Free Up",
                            tint: PulseTheme.blue,
                            active: true,
                            disabled: state.isPurgingMemory || !state.helperInstalled
                        ) {
                            state.purgeMemory()
                        }
                    }

                    // Segmented breakdown bar
                    GeometryReader { geo in
                        let total = max(Double(state.memory.totalBytes), 1)
                        let appW = geo.size.width * CGFloat(Double(state.memory.appBytes) / total)
                        let wiredW = geo.size.width * CGFloat(Double(state.memory.wiredBytes) / total)
                        let compW = geo.size.width * CGFloat(Double(state.memory.compressedBytes) / total)
                        HStack(spacing: 1.5) {
                            Rectangle().fill(PulseTheme.blue).frame(width: appW)
                            Rectangle().fill(PulseTheme.coral).frame(width: wiredW)
                            Rectangle().fill(PulseTheme.amber).frame(width: compW)
                            Spacer(minLength: 0)
                        }
                        .background(Color.white.opacity(0.09))
                        .clipShape(Capsule())
                    }
                    .frame(height: 8)

                    HStack(spacing: 12) {
                        memPill("App", state.memory.appBytes, PulseTheme.blue)
                        memPill("Wired", state.memory.wiredBytes, PulseTheme.coral)
                        memPill("Compressed", state.memory.compressedBytes, PulseTheme.amber)
                    }
                }
            }

            Text("Top Memory Consumers")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(PulseTheme.textPrimary)

            PulseCard(padding: 8) {
                if state.topMemoryConsumers.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Sampling memory usage…")
                            .font(.system(size: 11.5))
                            .foregroundStyle(PulseTheme.textSecondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 14)
                } else {
                    VStack(spacing: 3) {
                        ForEach(state.topMemoryConsumers) { proc in
                            ConsumerRow(
                                proc: proc,
                                metricText: Formatters.memoryBytes(proc.memoryBytes),
                                highlightMetric: proc.memoryBytes > 2_000_000_000
                            ) {
                                state.quitProcess(proc)
                            }
                        }
                    }
                }
            }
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
                            Text(state.network.connectionType)
                                .font(.system(size: 11))
                                .foregroundStyle(PulseTheme.textSecondary)
                        }

                        Spacer()

                        if let ip = state.network.localIP {
                            Text(ip)
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundStyle(PulseTheme.textSecondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.white.opacity(0.07), in: Capsule())
                        }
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
                        if let rssi = state.network.rssi {
                            Text("\(rssi) dBm")
                                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(PulseTheme.textMuted)
                        }
                    }
                }
            }

            // Download & Upload Live Sparkline Cards
            HStack(spacing: 10) {
                PulseCard(padding: 10) {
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
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(PulseTheme.blue)
                        }
                        SingleLineSparklineView(values: state.network.downloadHistory, color: PulseTheme.blue)
                    }
                }

                PulseCard(padding: 10) {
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
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(PulseTheme.coral)
                        }
                        SingleLineSparklineView(values: state.network.uploadHistory, color: PulseTheme.coral)
                    }
                }
            }

            // Test Your Connection Section
            Text("Test Your Connection")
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
                            Text("Latest Speed Test")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(PulseTheme.textPrimary)
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("Download")
                                        .font(.system(size: 10))
                                        .foregroundStyle(PulseTheme.textMuted)
                                    Text(String(format: "%.0f Mbps", res.downloadMbps))
                                        .font(.system(size: 13.5, weight: .bold, design: .rounded))
                                        .monospacedDigit()
                                        .foregroundStyle(PulseTheme.blue)
                                }
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("Upload")
                                        .font(.system(size: 10))
                                        .foregroundStyle(PulseTheme.textMuted)
                                    Text(String(format: "%.0f Mbps", res.uploadMbps))
                                        .font(.system(size: 13.5, weight: .bold, design: .rounded))
                                        .monospacedDigit()
                                        .foregroundStyle(PulseTheme.coral)
                                }
                            }
                            if res.latencyMs > 0 {
                                Text(String(format: "Latency: %.0f ms", res.latencyMs))
                                    .font(.system(size: 10.5))
                                    .monospacedDigit()
                                    .foregroundStyle(PulseTheme.textSecondary)
                            }
                        } else {
                            Text("How it works")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(PulseTheme.textPrimary)
                            Text("Uses Apple's built-in networkQuality tool to measure real download, upload, and responsiveness.")
                                .font(.system(size: 11))
                                .foregroundStyle(PulseTheme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private var securitySummary: String {
        if !state.network.isConnected { return "No active network connection." }
        if state.network.securityIsStrong {
            return "Security: Strong (\(state.network.securityLabel))."
        }
        return "Security: \(state.network.securityLabel)."
    }
}
