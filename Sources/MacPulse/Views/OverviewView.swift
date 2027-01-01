import AppKit
import SwiftUI

struct OverviewView: View {
    let state: AppState
    @State private var footerHover = false
    @AppStorage("showBrightness") private var showsBrightness = true
    @State private var brightnessHover = false

    private var health: HealthSummary {
        HealthSummary.evaluate(
            cpu: state.cpu, memory: state.memory, battery: state.battery,
            storage: state.storage, devices: state.bluetoothDevices
        )
    }

    var body: some View {
        VStack(spacing: 10) {
            header
            HStack(spacing: 10) {
                cpuCard
                memoryCard
            }
            HStack(spacing: 10) {
                if state.hasBattery { batteryCard }
                storageCard
            }
            HStack(alignment: .top, spacing: 10) {
                networkCard
                devicesCard
            }
            if !state.displays.displays.isEmpty { brightnessCard }
            junkButton
        }
    }

    // MARK: Header

    private var header: some View {
        ZStack(alignment: .topLeading) {
            PulseTraceView(samples: state.cpu.history, tint: health.level.tint ?? PulseTheme.emerald)
                .frame(height: 46)
                .padding(.top, 38)
            HStack(alignment: .top) {
                Text(health.title)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(headlineColor)
                    .lineLimit(1)
                    .padding(.top, 2) // Level with the button
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                IconButton(systemImage: "gearshape", label: "Settings") { state.navigate(to: .settings) }
            }
        }
        .padding(.horizontal, 2)
        .padding(.bottom, 2)
    }

    private var headlineColor: Color {
        health.level.tint ?? PulseTheme.textPrimary
    }

    // MARK: Readings

    private var cpuCard: some View {
        ReadingCard(
            systemImage: "cpu", title: "CPU",
            value: String(format: "%.0f", state.cpu.totalPercent), unit: "%",
            trailing: Formatters.temperature(state.cpu.temperatureCelsius, useFahrenheit: state.useFahrenheit),
            fraction: state.cpu.totalPercent / 100,
            level: state.cpu.isThrottledByHeat ? .critical : (state.cpu.totalPercent >= 85 ? .warning : .good),
            caption: state.cpu.isThrottledByHeat ? "Slowed down by heat" : (state.cpu.totalPercent >= 85 ? "Working hard" : "Plenty to spare")
        ) { state.navigate(to: .cpu) }
    }

    private var memoryCard: some View {
        let available = Formatters.split(Formatters.memoryBytes(state.memory.availableBytes))
        return ReadingCard(
            systemImage: "memorychip", title: "Memory",
            value: available.value, unit: "\(available.unit) available",
            fraction: state.memory.usedPercent / 100,
            level: state.memory.pressure.level,
            caption: state.memory.pressure.label
        ) { state.navigate(to: .memory) }
    }

    private var batteryCard: some View {
        ReadingCard(
            systemImage: batteryIconName, title: "Battery",
            value: "\(state.battery.percentage)", unit: "%",
            trailing: state.battery.timeRemainingText,
            fraction: Double(state.battery.percentage) / 100,
            level: state.dischargeRequested || (state.needsHelperUpdate && state.limiterEnabled) ? .warning : HealthSummary.batteryLevel(state.battery),
            caption: state.batteryStatusText
        ) { state.navigate(to: .battery) }
    }

    private var storageCard: some View {
        let free = Formatters.split(Formatters.bytes(state.storage.availableBytes))
        let total = Double(max(state.storage.totalBytes, 1))
        let usedFraction = Double(state.storage.usedBytes) / total
        return ReadingCard(
            systemImage: "internaldrive", title: "Storage",
            value: free.value, unit: "\(free.unit) free",
            fraction: usedFraction,
            level: HealthSummary.storageLevel(state.storage),
            caption: HealthSummary.storageLevel(state.storage) != .good
                ? String(format: "Almost full, %.0f%% used", min(99, usedFraction * 100))
                : "of \(Formatters.bytes(state.storage.totalBytes))"
        ) { state.navigate(to: .storage) }
    }

    private var batteryIconName: String {
        if state.battery.isCharging { return "battery.100.bolt" }
        switch state.battery.percentage {
        case ..<13: return "battery.0"
        case ..<38: return "battery.25"
        case ..<63: return "battery.50"
        case ..<88: return "battery.75"
        default: return "battery.100"
        }
    }

    // MARK: Network and devices

    private var networkCard: some View {
        PulseCard(isClickable: true) {
            VStack(alignment: .leading, spacing: 8) {
                CardTitle(
                    systemImage: state.network.isConnected ? "wifi" : "wifi.slash",
                    title: state.network.interfaceLabel
                )
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(state.network.interfaceLabel), network details")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { state.navigate(to: .network) }
                VStack(alignment: .leading, spacing: 4) {
                    speedRow("arrow.down", state.network.downloadBytesPerSec, "Download")
                    speedRow("arrow.up", state.network.uploadBytesPerSec, "Upload")
                }
                Spacer(minLength: 0)
                HStack {
                    InlineActionButton(
                        title: state.isTestingSpeed ? "Testing…" : "Test speed",
                        disabled: state.isTestingSpeed || !state.network.isConnected
                    ) { state.runSpeedTest() }
                    Spacer(minLength: 4)
                    if let result = state.speedTestResult, !state.isTestingSpeed {
                        Text(String(format: "↓ %.0f Mbps", result.downloadMbps))
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .foregroundStyle(PulseTheme.textMuted)
                            .help("Download speed in your last test")
                            .accessibilityLabel(String(format: "Last test %.0f megabits per second down", result.downloadMbps))
                    }
                }
            }
            .frame(height: 94, alignment: .top)
        }
        .onTapGesture { state.navigate(to: .network) }
        .accessibilityElement(children: .contain)
    }

    private func speedRow(_ icon: String, _ bytesPerSecond: Double, _ label: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(PulseTheme.textMuted)
                .frame(width: 12)
            Text(Formatters.speed(bytesPerSecond))
                .font(.system(size: 13, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(PulseTheme.textPrimary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label) \(Formatters.speed(bytesPerSecond))")
    }

    private var devicesCard: some View {
        PulseCard {
            VStack(alignment: .leading, spacing: 8) {
                CardTitle(systemImage: "dot.radiowaves.left.and.right", title: "Devices", showsChevron: false)
                if state.bluetoothDevices.isEmpty {
                    Text("Bluetooth devices you connect appear here with their battery level.")
                        .font(.system(size: 11))
                        .foregroundStyle(PulseTheme.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(state.bluetoothDevices.prefix(4)) { device in
                            HStack(spacing: 7) {
                                Image(systemName: device.deviceType)
                                    .font(.system(size: 11))
                                    .foregroundStyle(PulseTheme.textMuted)
                                    .frame(width: 17)
                                Text(device.name)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(PulseTheme.textPrimary)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                if let percent = device.batteryPercent {
                                    Text("\(percent)%")
                                        .font(.system(size: 11.5, weight: .medium))
                                        .monospacedDigit()
                                        .foregroundStyle(percent <= 15 ? PulseTheme.amber : PulseTheme.textSecondary)
                                }
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            }
            .frame(height: 94, alignment: .top)
        }
    }

    // MARK: Brightness

    private var brightnessCard: some View {
        PulseCard(padding: 0) {
            VStack(alignment: .leading, spacing: 0) {
                Button { showsBrightness.toggle() } label: {
                    HStack(spacing: 8) {
                        CardTitle(systemImage: "sun.max", title: "Brightness", showsChevron: false)
                        if !showsBrightness {
                            Text(brightnessSummary)
                                .font(.system(size: 12, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(PulseTheme.textMuted)
                        }
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(brightnessHover ? PulseTheme.textPrimary : PulseTheme.textMuted)
                            .rotationEffect(.degrees(showsBrightness ? 180 : 0))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { brightnessHover = $0 }
                .accessibilityLabel(showsBrightness ? "Hide brightness" : "Show brightness")

                if showsBrightness {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(state.displays.displays) { brightnessRow($0) }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
                }
            }
        }
    }

    /// Shown while the sliders are folded away.
    private var brightnessSummary: String {
        let displays = state.displays.displays
        return displays.count == 1 ? percent(displays[0].level) : "\(displays.count) monitors"
    }

    private func percent(_ level: Double) -> String {
        "\(Int((level * 100).rounded()))%"
    }

    private func brightnessRow(_ display: ExternalDisplay) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                Text(display.name)
                    .foregroundStyle(PulseTheme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                if display.controlsMonitor, display.level < BrightnessLevel.hardwareFloor {
                    Text("Extra dim")
                        .foregroundStyle(PulseTheme.textMuted)
                }
                Text(percent(display.level))
                    .monospacedDigit()
                    .foregroundStyle(PulseTheme.textSecondary)
            }
            .font(.system(size: 12, weight: .medium))
            .accessibilityHidden(true) // The slider says the same
            BrightnessSlider(
                name: display.name, level: display.level,
                mark: display.controlsMonitor ? BrightnessLevel.hardwareFloor : nil
            ) { state.displays.setLevel($0, for: display.id) }
        }
    }

    // MARK: Junk

    private var junkButton: some View {
        Button { state.navigate(to: .junkCleaner) } label: {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(PulseTheme.textSecondary)
                    .frame(width: 17)
                Text(junkTitle)
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(PulseTheme.textPrimary)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(PulseTheme.textMuted)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: PulseTheme.cardRadius, style: .continuous)
                    .fill(footerHover ? PulseTheme.cardHover : PulseTheme.cardFill)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { footerHover = $0 }
    }

    private var junkTitle: String {
        if state.isScanningJunk { return "Looking for junk files…" }
        if state.totalReclaimableJunkBytes > 0 {
            return "Review \(Formatters.bytes(state.totalReclaimableJunkBytes)) of junk files"
        }
        return "Find junk files"
    }
}
