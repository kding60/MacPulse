import AppKit
import ColorSync
import CoreGraphics
import IOKit
import Observation

// MARK: - Levels

/// One slider for two things: its upper half is the monitor's own brightness. Below that the monitor is already as
/// dim as it goes, so the picture itself is darkened.
struct BrightnessLevel: Equatable, Sendable {
    /// Where the monitor's own brightness reaches its minimum.
    static let hardwareFloor = 0.5
    /// Never fully black, or there would be no way to see the slider.
    static let darkestPicture = 0.15

    /// 0...1 of the monitor's own range. Nil when it can't be controlled.
    let hardware: Double?
    /// What the picture is multiplied by.
    let picture: Double

    init(slider: Double, controlsMonitor: Bool) {
        let slider = min(1, max(0, slider))
        let floor = controlsMonitor ? Self.hardwareFloor : 1
        hardware = controlsMonitor ? max(0, (slider - floor) / (1 - floor)) : nil
        picture = slider >= floor ? 1 : Self.darkestPicture + (1 - Self.darkestPicture) * slider / floor
    }

    /// What the slider was set to, and what the monitor reported afterwards: some round it, or don't go down to zero.
    struct Saved: Equatable, Sendable {
        var slider: Double
        var reported: UInt16?
    }

    /// The monitor may have been changed with its own buttons, so what it reports wins over what was saved.
    static func slider(saved: Saved?, reading: DDC.Reading?) -> Double {
        guard let reading, reading.maximum > 0 else { return saved?.slider ?? 1 }
        if let saved, let hardware = BrightnessLevel(slider: saved.slider, controlsMonitor: true).hardware,
           reading.current == saved.reported || reading.current == reading.value(for: hardware) { return saved.slider }
        return hardwareFloor + (1 - hardwareFloor) * min(1, Double(reading.current) / Double(reading.maximum))
    }
}

// MARK: - DDC

/// The messages monitors accept over the video cable, limited to brightness.
enum DDC {
    struct Reading: Equatable, Sendable {
        let current: UInt16
        let maximum: UInt16

        func value(for fraction: Double) -> UInt16 { UInt16((Double(maximum) * min(1, max(0, fraction))).rounded()) }
    }

    static let brightness: UInt8 = 0x10
    private static let monitorAddress: UInt8 = 0x6E
    private static let hostAddress: UInt8 = 0x51

    /// Leaves out the host address from the checksum if asked, as some monitors only answer to that.
    static func readRequest(includesHostInChecksum: Bool) -> [UInt8] {
        withChecksum([0x82, 0x01, brightness], seed: includesHostInChecksum ? monitorAddress ^ hostAddress : monitorAddress)
    }

    static func writeRequest(_ value: UInt16) -> [UInt8] {
        withChecksum([0x84, 0x03, brightness, UInt8(value >> 8), UInt8(value & 0xFF)], seed: monitorAddress ^ hostAddress)
    }

    /// Nil unless it is an intact answer about brightness: a busy monitor sends zeros or an old answer.
    static func parse(reply: [UInt8]) -> Reading? {
        var reply = reply
        if reply.count > 1, reply[1] == hostAddress { reply[1] = 0x88 } // Some LG monitors send this in place of the length
        guard reply.count == 11, reply[2] == 0x02, reply[3] == 0, reply[4] == brightness,
              reply.dropLast().reduce(0x50, ^) == reply[10] else { return nil }
        let maximum = UInt16(reply[6]) << 8 | UInt16(reply[7])
        let current = UInt16(reply[8]) << 8 | UInt16(reply[9])
        return maximum > 0 ? Reading(current: min(current, maximum), maximum: maximum) : nil
    }

    private static func withChecksum(_ bytes: [UInt8], seed: UInt8) -> [UInt8] { bytes + [bytes.reduce(seed, ^)] }
}

/// A way to reach one monitor. Slow, and only one message may be under way, so use it only on DisplayController's queue.
protocol MonitorLink: AnyObject, Sendable {
    func readBrightness() -> DDC.Reading?
    func writeBrightness(_ value: UInt16) -> Bool
}

/// The connection over the video cable.
final class MonitorChannel: MonitorLink, @unchecked Sendable {
    private typealias Create = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
    private typealias Transfer = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn

    // Private, as macOS has no public way to do this on Apple Silicon. Nil if a future macOS drops them.
    private static let create = PrivateSymbol.find("IOAVServiceCreateWithService", as: Create.self)
    private static let read = PrivateSymbol.find("IOAVServiceReadI2C", as: Transfer.self)
    private static let write = PrivateSymbol.find("IOAVServiceWriteI2C", as: Transfer.self)
    private static let offset: UInt32 = 0x51

    private let service: CFTypeRef
    private let chip: UInt32

    private init?(_ entry: io_service_t) {
        guard let service = Self.create?(kCFAllocatorDefault, entry)?.takeRetainedValue() else { return nil }
        self.service = service
        chip = Self.isBehindHDMIConverter(entry) ? 0xB7 : 0x37
    }

    /// The HDMI port of M1 Macs is fed by a converter chip, which has its own address for passing messages on.
    private static func isBehindHDMIConverter(_ entry: io_service_t) -> Bool {
        var parent: io_registry_entry_t = 0
        guard IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent) == KERN_SUCCESS else { return false }
        defer { IOObjectRelease(parent) }
        let provider = IORegistryEntryCreateCFProperty(parent, "EPICProviderClass" as CFString, kCFAllocatorDefault, 0)
        return provider?.takeRetainedValue() as? String == "AppleDCPMCDP29XX"
    }

    /// Alternates between two ways of asking, as each suits some monitors.
    func readBrightness() -> DDC.Reading? {
        guard let read = Self.read else { return nil }
        for attempt in 0..<4 {
            let isStandard = attempt % 2 == 1
            guard send(DDC.readRequest(includesHostInChecksum: isStandard)) else { continue }
            usleep(50_000) // Monitors need this long to answer
            var reply = [UInt8](repeating: 0, count: 11)
            if read(service, chip, isStandard ? Self.offset : 0, &reply, UInt32(reply.count)) == KERN_SUCCESS,
               let reading = DDC.parse(reply: reply) { return reading }
        }
        return nil
    }

    func writeBrightness(_ value: UInt16) -> Bool {
        (0..<3).contains { _ in send(DDC.writeRequest(value)) }
    }

    /// Twice, as monitors miss some messages.
    private func send(_ message: [UInt8]) -> Bool {
        guard let write = Self.write else { return false }
        var message = message
        var sent = false
        for _ in 0..<2 {
            usleep(10_000)
            if write(service, chip, Self.offset, &message, UInt32(message.count)) == KERN_SUCCESS { sent = true }
        }
        return sent
    }

    /// The channel for each display, given where each is in the I/O Registry.
    static func find(for locations: [CGDirectDisplayID: String]) -> [CGDirectDisplayID: MonitorChannel] {
        var services: [(path: String, channel: MonitorChannel)] = []
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &iterator) == KERN_SUCCESS else { return [:] }
        defer { IOObjectRelease(iterator) }
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            guard IORegistryEntryCreateCFProperty(entry, "Location" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String == "External",
                  let path = IORegistryEntryCopyPath(entry, kIOServicePlane)?.takeRetainedValue() as String?,
                  let channel = MonitorChannel(entry) else { continue }
            services.append((path, channel))
        }
        let matches = match(displays: locations, services: services.map(\.path))
        return matches.mapValues { services[$0].channel }
    }

    /// A display at ".../dispext0@88000000/AppleCLCD2" is reached through ".../dispext0:dcpav-service-epic:0/...".
    static func match(displays: [CGDirectDisplayID: String], services: [String]) -> [CGDirectDisplayID: Int] {
        var result: [CGDirectDisplayID: Int] = [:]
        for (id, location) in displays {
            guard let unit = location.split(separator: "/").first(where: { $0.hasPrefix("disp") && $0.contains("@") })?
                .prefix(while: { $0 != "@" }) else { continue }
            let found = services.indices.filter { services[$0].contains("/\(unit):") }
            if found.count == 1 { result[id] = found[0] } // Two would risk changing the wrong monitor
        }
        // If the names ever change, a lone monitor can still only be the one.
        if result.isEmpty, displays.count == 1, services.count == 1, let id = displays.keys.first { result[id] = 0 }
        return result
    }
}

enum PrivateSymbol {
    static func find<T>(_ name: String, in library: String = "/System/Library/Frameworks/IOKit.framework/IOKit", as type: T.Type) -> T? {
        guard let handle = dlopen(library, RTLD_LAZY), let symbol = dlsym(handle, name) else { return nil }
        return unsafeBitCast(symbol, to: type)
    }
}

// MARK: - Darkening the picture

/// Scales a display's colour table. macOS puts the original back if the app quits or crashes.
@MainActor
final class PictureDimmer {
    struct Table: Equatable {
        var red, green, blue: [CGGammaValue]

        var peak: CGGammaValue { max(red.last ?? 0, green.last ?? 0, blue.last ?? 0) }

        static let linear: Table = {
            let ramp = (0..<256).map { CGGammaValue($0) / 255 }
            return Table(red: ramp, green: ramp, blue: ramp)
        }()

        func scaled(by factor: Double) -> Table {
            let factor = CGGammaValue(factor)
            return Table(red: red.map { $0 * factor }, green: green.map { $0 * factor }, blue: blue.map { $0 * factor })
        }
    }

    /// Each dimmed display's own table, read just before it was first dimmed, so dimming never adds up.
    private var originals: [CGDirectDisplayID: Table] = [:]

    func apply(_ factor: Double, to id: CGDirectDisplayID) {
        guard factor < 1 else {
            if let original = originals.removeValue(forKey: id) { Self.write(original, to: id) }
            return
        }
        if originals[id] == nil {
            // A darker one is another app's dimming, which must not become permanent.
            originals[id] = Self.read(id).flatMap { $0.peak > 0.95 ? $0 : nil } ?? .linear
        }
        guard let target = originals[id]?.scaled(by: factor) else { return }
        // Skipping what is already in place means a change notice can't lead to another change.
        if let current = Self.read(id), abs(current.peak - target.peak) < 0.004 { return }
        Self.write(target, to: id)
    }

    func forget(except connected: Set<CGDirectDisplayID>) {
        originals = originals.filter { connected.contains($0.key) }
    }

    private static func read(_ id: CGDirectDisplayID) -> Table? {
        let capacity = max(256, CGDisplayGammaTableCapacity(id))
        var table = Table(
            red: Array(repeating: 0, count: Int(capacity)), green: Array(repeating: 0, count: Int(capacity)),
            blue: Array(repeating: 0, count: Int(capacity))
        )
        var count: UInt32 = 0
        guard CGGetDisplayTransferByTable(id, capacity, &table.red, &table.green, &table.blue, &count) == .success, count > 1 else { return nil }
        let used = Int(count)
        return Table(red: Array(table.red.prefix(used)), green: Array(table.green.prefix(used)), blue: Array(table.blue.prefix(used)))
    }

    private static func write(_ table: Table, to id: CGDirectDisplayID) {
        CGSetDisplayTransferByTable(id, UInt32(table.red.count), table.red, table.green, table.blue)
    }
}

// MARK: - Controller

struct ExternalDisplay: Identifiable, Equatable, Sendable {
    let id: CGDirectDisplayID
    /// The same for a monitor each time it is connected, unlike its ID.
    let key: String
    let name: String
    /// The slider, 0...1.
    var level: Double
    /// False if only the picture can be darkened.
    var controlsMonitor: Bool
    /// The top of the monitor's own scale, nearly always 100.
    var maximum: UInt16 = 100
}

struct ConnectedDisplay: Sendable {
    let id: CGDirectDisplayID
    let key: String
    let name: String
    /// Where it is in the I/O Registry.
    let location: String
}

/// The parts of the Mac that DisplayController uses, so tests can stand in for them.
struct DisplaySystem {
    var connected: @MainActor () -> [ConnectedDisplay]
    var links: @Sendable (_ locations: [CGDirectDisplayID: String]) -> [CGDirectDisplayID: any MonitorLink]
    var darken: @MainActor (_ picture: Double, CGDirectDisplayID) -> Void
    var forget: @MainActor (_ except: Set<CGDirectDisplayID>) -> Void
    var defaults: UserDefaults
    /// How long a monitor may take to report a new value.
    var settleTime: Duration = .milliseconds(500)

    @MainActor static func real() -> DisplaySystem {
        let dimmer = PictureDimmer()
        return DisplaySystem(
            connected: ConnectedDisplay.all, links: { MonitorChannel.find(for: $0) },
            darken: { dimmer.apply($0, to: $1) }, forget: { dimmer.forget(except: $0) }, defaults: .standard
        )
    }
}

@Observable
@MainActor
final class DisplayController {
    var displays: [ExternalDisplay] = []

    @ObservationIgnored private let system: DisplaySystem
    @ObservationIgnored private let queue = DispatchQueue(label: "com.macpulse.displays", qos: .userInitiated)
    @ObservationIgnored private var locations: [CGDirectDisplayID: String] = [:]
    @ObservationIgnored private var links: [CGDirectDisplayID: any MonitorLink] = [:]
    /// The latest value for each monitor while an earlier one is still being sent.
    @ObservationIgnored private var waiting: [CGDirectDisplayID: UInt16] = [:]
    @ObservationIgnored private var sending: Set<CGDirectDisplayID> = []
    /// Checks of what a monitor made of the last value it was sent.
    @ObservationIgnored private var confirming: [CGDirectDisplayID: Task<Void, Never>] = [:]
    /// Monitors that took no commands when last tried.
    @ObservationIgnored private var refusing: Set<CGDirectDisplayID> = []
    @ObservationIgnored private var pendingRefresh: Task<Void, Never>?
    /// Bumped by every change of the slider and every refresh, so an older reading can't undo it.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var hasStarted = false

    private static let savedKey = "displayBrightness"

    init(system: DisplaySystem? = nil) {
        self.system = system ?? .real()
    }

    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        // Monitors take a moment to answer after connecting or waking.
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.connectionsChanged() }
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.connectionsChanged() }
            }
        }
        refresh()
    }

    private func connectionsChanged() {
        refusing = []
        refresh(after: 1.5, checksAgain: true)
    }

    /// Finds the monitors and reads their brightness. Does nothing until started, so tests leave real monitors alone.
    /// Checking again catches macOS resetting the picture a little later.
    func refresh(after seconds: Double = 0, retries: Int = 2, checksAgain: Bool = false) {
        guard hasStarted else { return }
        pendingRefresh?.cancel()
        pendingRefresh = Task { [weak self] in
            if seconds > 0 { try? await Task.sleep(for: .seconds(seconds)) }
            guard !Task.isCancelled else { return }
            await self?.readDisplays(retries: retries, checksAgain: checksAgain)
        }
    }

    func readDisplays(retries: Int = 0, checksAgain: Bool = false) async {
        let found = system.connected()
        let connected = Set(found.map(\.id))
        system.forget(connected)
        refusing.formIntersection(connected)
        waiting = waiting.filter { connected.contains($0.key) }
        for id in confirming.keys where !connected.contains(id) { confirming.removeValue(forKey: id)?.cancel() }
        locations = Dictionary(uniqueKeysWithValues: found.map { ($0.id, $0.location) })
        generation += 1
        guard !found.isEmpty else {
            links = [:]
            if !displays.isEmpty { displays = [] }
            return
        }

        let started = generation
        let (links, readings) = await onQueue { [findLinks = system.links, locations] in
            let links = findLinks(locations)
            return (links, links.compactMapValues { $0.readBrightness() })
        }
        guard started == generation else {
            if !Task.isCancelled { refresh(after: 1, retries: retries, checksAgain: checksAgain) } // The slider was moved meanwhile
            return
        }

        self.links = links
        refusing.subtract(readings.keys)
        let updated = found.map { item in
            let previous = displays.first { $0.key == item.key }
            // A connection can turn up a little later than its display. Giving up on it at once would dim the picture.
            let mayTurnUp = retries > 0 && previous?.controlsMonitor != false
            let controlsMonitor = !refusing.contains(item.id) && (links[item.id] != nil || mayTurnUp)
            let isSettled = waiting[item.id] == nil && !sending.contains(item.id) && confirming[item.id] == nil
            return ExternalDisplay(
                id: item.id, key: item.key, name: item.name,
                level: BrightnessLevel.slider(
                    saved: saved(item.key) ?? previous.map { .init(slider: $0.level) },
                    reading: isSettled && controlsMonitor ? readings[item.id] : nil
                ),
                controlsMonitor: controlsMonitor,
                maximum: readings[item.id]?.maximum ?? previous?.maximum ?? 100
            )
        }
        if displays != updated { displays = updated }
        for display in updated {
            darkenPicture(of: display)
            sendNext(to: display.id)
        }
        if retries > 0, readings.count < found.count {
            refresh(after: 3, retries: retries - 1)
        } else if checksAgain {
            refresh(after: 4, retries: 0)
        }
    }

    func setLevel(_ level: Double, for id: CGDirectDisplayID) {
        guard let index = displays.firstIndex(where: { $0.id == id }) else { return }
        generation += 1
        displays[index].level = min(1, max(0, level))
        guard hasStarted else { return }
        let display = displays[index]
        save(.init(slider: display.level), for: display.key)
        confirming.removeValue(forKey: id)?.cancel()
        darkenPicture(of: display)
        waiting[id] = BrightnessLevel(slider: display.level, controlsMonitor: display.controlsMonitor).hardware
            .map { DDC.Reading(current: 0, maximum: display.maximum).value(for: $0) }
        sendNext(to: id)
    }

    private func darkenPicture(of display: ExternalDisplay) {
        system.darken(BrightnessLevel(slider: display.level, controlsMonitor: display.controlsMonitor).picture, display.id)
    }

    /// Skips values the slider has already moved on from.
    private func sendNext(to id: CGDirectDisplayID) {
        guard !sending.contains(id), let link = links[id], let value = waiting.removeValue(forKey: id) else { return }
        sending.insert(id)
        Task { [findLinks = system.links, locations] in
            let used: (any MonitorLink)? = await onQueue {
                if link.writeBrightness(value) { return link }
                // Connections are replaced when a display sleeps, so look for a newer one before giving up.
                guard let newer = findLinks(locations)[id], newer.writeBrightness(value) else { return nil }
                return newer
            }
            sending.remove(id)
            guard locations[id] != nil else { return }
            if let used {
                links[id] = used
                if waiting[id] == nil { confirm(id) }
            } else if let index = displays.firstIndex(where: { $0.id == id }) {
                // It doesn't take commands after all, so darken the picture over the whole slider instead.
                waiting[id] = nil
                refusing.insert(id)
                displays[index].controlsMonitor = false
                darkenPicture(of: displays[index])
            }
            sendNext(to: id)
        }
    }

    /// Notes what the monitor reports once it has settled, to tell later changes with its own buttons from its rounding.
    private func confirm(_ id: CGDirectDisplayID) {
        confirming[id]?.cancel()
        confirming[id] = Task {
            try? await Task.sleep(for: system.settleTime)
            guard !Task.isCancelled else { return }
            let link = links[id]
            let reading = await onQueue { link?.readBrightness() }
            guard !Task.isCancelled else { return }
            confirming[id] = nil
            if let reading, let display = displays.first(where: { $0.id == id }) {
                save(.init(slider: display.level, reported: reading.current), for: display.key)
            }
        }
    }

    private func onQueue<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }

    // MARK: Saved levels

    private func saved(_ key: String) -> BrightnessLevel.Saved? {
        guard let entry = (system.defaults.dictionary(forKey: Self.savedKey)?[key]) as? [String: Double],
              let slider = entry["slider"] else { return nil }
        return .init(slider: slider, reported: entry["reported"].flatMap { UInt16(exactly: $0) })
    }

    private func save(_ value: BrightnessLevel.Saved, for key: String) {
        var all = system.defaults.dictionary(forKey: Self.savedKey) ?? [:]
        var entry = ["slider": value.slider]
        entry["reported"] = value.reported.map(Double.init)
        all[key] = entry
        system.defaults.set(all, forKey: Self.savedKey)
    }
}

// MARK: - Finding displays

extension ConnectedDisplay {
    private typealias CreateInfo = @convention(c) (CGDirectDisplayID) -> Unmanaged<CFDictionary>?
    private typealias CanChange = @convention(c) (CGDirectDisplayID) -> Bool
    private static let createInfo = PrivateSymbol.find(
        "CoreDisplay_DisplayCreateInfoDictionary", in: "/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay", as: CreateInfo.self
    )
    private static let macOSCanChange = PrivateSymbol.find(
        "DisplayServicesCanChangeBrightness", in: "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", as: CanChange.self
    )

    /// Leaves out the built-in screen and Apple monitors, which macOS already controls, and virtual screens such as
    /// Sidecar, which have no place in the I/O Registry and can't be darkened.
    @MainActor static func all() -> [ConnectedDisplay] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(UInt32(ids.count), &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).filter { CGDisplayIsBuiltin($0) == 0 && macOSCanChange?($0) != true }.compactMap { id in
            let info = createInfo?(id)?.takeRetainedValue() as? [String: Any]
            guard let location = info?["IODisplayLocation"] as? String, !location.isEmpty else { return nil }
            let screen = NSScreen.screens.first { $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID == id }
            // Tells two of the same model apart, which often share a serial number
            let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue()
            return ConnectedDisplay(
                id: id,
                key: uuid.flatMap { CFUUIDCreateString(nil, $0) as String? } ?? "\(CGDisplayVendorNumber(id))-\(CGDisplayModelNumber(id))",
                name: screen?.localizedName ?? "External display",
                location: location
            )
        }
    }
}
