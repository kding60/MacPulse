import AppKit
import SwiftUI

struct OverviewView: View {
    let state: AppState
    @State private var footerHover = false
    @State private var settingsHover = false

    var body: some View {
        VStack(spacing: 10) {
            // 2x2 Balanced Interactive Overview Grid (non-lazy HStacks avoid multi-pass popover jitter)
            HStack(spacing: 10) {
                // Storage Card
                PulseCard(isClickable: true) {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 6) {
                            Image(systemName: "internaldrive")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(PulseTheme.amber)
                            Text("Macintosh HD")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(PulseTheme.textPrimary)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(PulseTheme.textMuted)
                        }

                        Text(Formatters.bytes(state.storage.availableBytes))
                            .font(.system(size: 15, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(PulseTheme.amber)

                        MiniMeterBar(
                            fraction: state.storage.totalBytes > 0
                                ? Double(state.storage.usedBytes) / Double(state.storage.totalBytes)
                                : 0,
                            color: PulseTheme.amber
                        )

                        HStack {
                            Text("Available")
                                .font(.system(size: 10.5))
                                .foregroundStyle(PulseTheme.textMuted)
                            Spacer()
                            InlineActionButton(title: "Free Up", tint: PulseTheme.amber) {
                                state.navigate(to: .junkCleaner)
                            }
                        }
                    }
                }
                .onTapGesture { state.navigate(to: .storage) }

                // Memory Card
                PulseCard(isClickable: true) {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 6) {
                            Image(systemName: "memorychip")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(PulseTheme.blue)
                            Text("Memory")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(PulseTheme.textPrimary)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(PulseTheme.textMuted)
                        }

                        Text(Formatters.memoryBytes(state.memory.availableBytes))
                            .font(.system(size: 15, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(PulseTheme.textPrimary)

                        MiniMeterBar(
                            fraction: state.memory.usedPercent / 100.0,
                            color: state.memory.usedPercent > 82 ? PulseTheme.coral : PulseTheme.blue
                        )

                        HStack {
                            Text("Available")
                                .font(.system(size: 10.5))
                                .foregroundStyle(PulseTheme.textMuted)
                            Spacer()
                            InlineActionButton(
                                title: state.isPurgingMemory ? "Freeing…" : "Free Up",
                                tint: PulseTheme.blue,
                                disabled: state.isPurgingMemory || !state.helperInstalled
                            ) {
                                state.purgeMemory()
                            }
                        }
                    }
                }
                .onTapGesture { state.navigate(to: .memory) }
            }

            HStack(spacing: 10) {
                // Battery Card
                PulseCard(isClickable: true) {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 6) {
                            Image(systemName: batteryIconName)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(batteryAccent)
                            Text("Battery")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(PulseTheme.textPrimary)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(PulseTheme.textMuted)
                        }

                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("\(state.battery.percentage)%")
                                .font(.system(size: 15, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(batteryAccent)
                            if abs(state.battery.watts) > 0.2 {
                                Text(String(format: "%+.0fW", state.battery.watts))
                                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                    .foregroundStyle(PulseTheme.textMuted)
                            }
                        }

                        MiniMeterBar(
                            fraction: Double(state.battery.percentage) / 100.0,
                            color: batteryAccent
                        )

                        Text(batterySubtitle)
                            .font(.system(size: 10.5))
                            .foregroundStyle(PulseTheme.textSecondary)
                            .lineLimit(1)
                    }
                }
                .onTapGesture { state.navigate(to: .battery) }

                // CPU Card
                PulseCard(isClickable: true) {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 6) {
                            Image(systemName: "cpu")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(PulseTheme.purple)
                            Text("CPU")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(PulseTheme.textPrimary)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(PulseTheme.textMuted)
                        }

                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(String(format: "%.0f%%", state.cpu.totalPercent))
                                .font(.system(size: 15, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(PulseTheme.textPrimary)
                            Spacer()
                            Text(Formatters.temperature(state.cpu.temperatureCelsius, useFahrenheit: state.useFahrenheit))
                                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(PulseTheme.textSecondary)
                        }

                        MiniMeterBar(
                            fraction: state.cpu.totalPercent / 100.0,
                            color: state.cpu.totalPercent > 75 ? PulseTheme.coral : PulseTheme.purple
                        )

                        Text("Load · \(Formatters.uptime(state.cpu.uptimeSeconds)) up")
                            .font(.system(size: 10.5))
                            .monospacedDigit()
                            .foregroundStyle(PulseTheme.textSecondary)
                            .lineLimit(1)
                    }
                }
                .onTapGesture { state.navigate(to: .cpu) }
            }

            // Network + Connected Devices Row
            HStack(alignment: .top, spacing: 10) {
                // Network Card
                PulseCard(isClickable: true) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Image(systemName: state.network.isConnected ? "wifi" : "wifi.slash")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(state.network.isConnected ? PulseTheme.emerald : PulseTheme.textMuted)
                            Text(state.network.interfaceLabel)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(PulseTheme.textPrimary)
                                .lineLimit(1)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(PulseTheme.textMuted)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 5) {
                                Image(systemName: "arrow.up")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundStyle(PulseTheme.blue)
                                Text(Formatters.speed(state.network.uploadBytesPerSec))
                                    .font(.system(size: 11, design: .monospaced))
                                    .monospacedDigit()
                                    .foregroundStyle(PulseTheme.textSecondary)
                            }
                            HStack(spacing: 5) {
                                Image(systemName: "arrow.down")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundStyle(PulseTheme.emerald)
                                Text(Formatters.speed(state.network.downloadBytesPerSec))
                                    .font(.system(size: 11, design: .monospaced))
                                    .monospacedDigit()
                                    .foregroundStyle(PulseTheme.textSecondary)
                            }
                        }
                        if let res = state.speedTestResult {
                            Text(String(format: "↓%.0f / ↑%.0f Mbps", res.downloadMbps, res.uploadMbps))
                                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(PulseTheme.emerald)
                        }
                        Spacer(minLength: 2)
                        HStack {
                            Spacer()
                            InlineActionButton(
                                title: state.isTestingSpeed ? "Testing…" : "Test Speed",
                                tint: PulseTheme.emerald,
                                disabled: state.isTestingSpeed || !state.network.isConnected
                            ) {
                                state.runSpeedTest()
                            }
                        }
                    }
                    .frame(minHeight: 88, alignment: .top)
                }
                .onTapGesture { state.navigate(to: .network) }

                // Connected Devices Card
                PulseCard {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Connected Devices")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(PulseTheme.textPrimary)

                        if state.bluetoothDevices.isEmpty {
                            Text("No Bluetooth devices")
                                .font(.system(size: 11))
                                .foregroundStyle(PulseTheme.textMuted)
                                .padding(.top, 10)
                        } else {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(state.bluetoothDevices.prefix(4)) { dev in
                                    HStack(spacing: 6) {
                                        Image(systemName: dev.deviceType)
                                            .font(.system(size: 11))
                                            .foregroundStyle(PulseTheme.blue)
                                            .frame(width: 14)
                                        Text(dev.name)
                                            .font(.system(size: 11))
                                            .foregroundStyle(PulseTheme.textPrimary)
                                            .lineLimit(1)
                                        Spacer()
                                        if let pct = dev.batteryPercent {
                                            Text("\(pct)%")
                                                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                                                .monospacedDigit()
                                                .foregroundStyle(pct <= 20 ? PulseTheme.coral : PulseTheme.textSecondary)
                                        }
                                    }
                                }
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: 88, alignment: .top)
                }
            }

            // Bottom Junk Cleaner & Settings Footer
            HStack(spacing: 8) {
                Button {
                    state.navigate(to: .junkCleaner)
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(PulseTheme.emerald)
                        if state.isScanningJunk {
                            Text("Scanning junk…")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(PulseTheme.textSecondary)
                        } else if state.totalReclaimableJunkBytes > 0 {
                            Text("Clean up to \(Formatters.bytes(state.totalReclaimableJunkBytes)) of Junk")
                                .font(.system(size: 12, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(PulseTheme.textPrimary)
                        } else {
                            Text("Scan & Clean Junk")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(PulseTheme.textPrimary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(PulseTheme.textMuted)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .fill(footerHover ? PulseTheme.cardHover : PulseTheme.cardFill)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .stroke(PulseTheme.cardBorderTop.opacity(0.7), lineWidth: 0.8)
                    )
                }
                .buttonStyle(.plain)
                .onHover { footerHover = $0 }

                Button {
                    state.navigate(to: .settings)
                } label: {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 13.5))
                        .foregroundStyle(settingsHover ? PulseTheme.textPrimary : PulseTheme.textSecondary)
                        .frame(width: 34, height: 34)
                        .background(
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .fill(settingsHover ? PulseTheme.cardHover : PulseTheme.cardFill)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .stroke(PulseTheme.cardBorderTop.opacity(0.7), lineWidth: 0.8)
                        )
                }
                .buttonStyle(.plain)
                .onHover { settingsHover = $0 }
                .help("Settings")
            }
        }
    }

    private var batteryIconName: String {
        if state.dischargeRequested { return "battery.50" }
        if state.battery.isCharging { return "battery.100.bolt" }
        return "battery.100"
    }

    private var batteryAccent: Color {
        if state.dischargeRequested { return PulseTheme.amber }
        if state.battery.percentage <= 20 { return PulseTheme.coral }
        return PulseTheme.emerald
    }

    private var batterySubtitle: String {
        if state.dischargeRequested { return "Discharging to \(state.chargeLimitPercent)%" }
        if state.topUpRequested { return "Topping up to 100%" }
        if state.limiterDeferredForExternalDisplay && state.limiterEnabled {
            return "AC kept on (external display)"
        }
        if state.limiterEnabled && state.battery.isPluggedIn && !state.battery.isCharging
            && state.battery.percentage >= state.chargeLimitPercent {
            if state.usesNativeLimit && state.battery.percentage > state.chargeLimitPercent {
                return "Easing down to \(state.chargeLimitPercent)%"
            }
            return "Paused at \(state.chargeLimitPercent)% limit"
        }
        return state.battery.statusLabel
    }
}
