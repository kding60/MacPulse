import Foundation

/// The one-line answer to "is my Mac all right?", worst problem first.
struct HealthSummary: Equatable, Sendable {
    enum Level: Equatable, Sendable { case checking, good, warning, critical }

    let level: Level
    let title: String
    let detail: String

    /// Shared with the cards, so a card is never coloured while the headline says all is well.
    static func batteryLevel(_ battery: BatterySnapshot) -> Level {
        guard battery != .empty, !battery.isPluggedIn else { return .good }
        return battery.percentage <= 10 ? .critical : (battery.percentage <= 20 ? .warning : .good)
    }

    static func storageLevel(_ storage: StorageSnapshot) -> Level {
        guard storage.totalBytes > 0 else { return .good }
        let free = Double(storage.availableBytes) / Double(storage.totalBytes)
        return free < 0.05 ? .critical : (free < 0.1 ? .warning : .good)
    }

    static func evaluate(
        cpu: CPUSnapshot,
        memory: MemorySnapshot,
        battery: BatterySnapshot,
        storage: StorageSnapshot,
        devices: [BluetoothDeviceItem]
    ) -> HealthSummary {
        guard memory.totalBytes > 0 else {
            return HealthSummary(level: .checking, title: "Checking your Mac…", detail: "This takes a moment")
        }
        let batteryLevel = batteryLevel(battery)
        let storageLevel = storageLevel(storage)

        if memory.pressure == .critical {
            return HealthSummary(level: .critical, title: "Memory pressure is high", detail: "Your Mac may slow down. Quit an app you aren't using.")
        }
        if batteryLevel == .critical {
            return HealthSummary(level: .critical, title: "Battery is almost empty", detail: "\(battery.percentage)% left, plug in soon")
        }
        if cpu.isThrottledByHeat {
            return HealthSummary(level: .critical, title: "Your Mac is too hot", detail: "macOS is slowing it down to cool off")
        }
        if storageLevel == .critical {
            return HealthSummary(level: .critical, title: "Storage is almost full", detail: "\(Formatters.bytes(storage.availableBytes)) left")
        }
        if memory.pressure == .warning {
            return HealthSummary(level: .warning, title: "Memory is getting tight", detail: "Quitting a large app will help")
        }
        if batteryLevel == .warning {
            return HealthSummary(level: .warning, title: "Battery is low", detail: "\(battery.percentage)% left")
        }
        if let temperature = battery.temperatureCelsius, temperature >= BatterySnapshot.hotCelsius {
            return HealthSummary(level: .warning, title: "Battery is hot", detail: "Move your Mac somewhere cooler")
        }
        if cpu.totalPercent >= 85 {
            return HealthSummary(level: .warning, title: "CPU is working hard", detail: "Open CPU to see which app is responsible")
        }
        if storageLevel == .warning {
            return HealthSummary(level: .warning, title: "Storage is filling up", detail: "\(Formatters.bytes(storage.availableBytes)) left")
        }
        if let device = devices.first(where: { ($0.batteryPercent ?? 100) <= 15 }), let percent = device.batteryPercent {
            return HealthSummary(level: .warning, title: "A device needs charging", detail: "\(percent)% left on \(device.name)")
        }
        return HealthSummary(
            level: .good, title: "Running smoothly",
            detail: "Up \(Formatters.uptime(cpu.uptimeSeconds)) since the last restart"
        )
    }
}
