import AppKit
import AudioToolbox
import CoreAudio

// macOS shows a bar in the top corner when the volume or brightness changes, but no number. This puts one on it. macOS
// has no way to ask for that, so the number is a small window of its own, held over the bar for as long as it shows.
// None of it needs a permission, which is also why the bar's contents have to be worked out from what just changed.

// MARK: - What the bar is about

enum LevelKind: Equatable, Sendable {
    case volume, brightness
}

/// Works out what the bar is showing. Times are in seconds.
struct LevelTracker {
    private struct Change {
        let kind: LevelKind
        let time: TimeInterval
    }

    private var lastChange: Change?
    private var lastKeyboardLightChange: TimeInterval?
    private var appeared: TimeInterval?

    /// A change and its bar come this close together.
    static let window: TimeInterval = 0.6
    /// How long after the bar appears a change may still be reported.
    private static let patience: TimeInterval = 0.12

    mutating func changed(_ kind: LevelKind, at time: TimeInterval) { lastChange = Change(kind: kind, time: time) }

    /// The keyboard light has the same bar, which gets no percentage.
    mutating func keyboardLightChanged(at time: TimeInterval) { lastKeyboardLightChange = time }

    mutating func barHidden() { appeared = nil }

    /// Call for as long as the bar is visible. Nil if it is about something else, or it is too early to tell.
    mutating func kind(at now: TimeInterval, volume: Double?, brightness: Double?) -> LevelKind? {
        let start = appeared ?? now
        appeared = start
        return currentKind(since: start, now: now, volume: volume, brightness: brightness)
    }

    /// How clearly to show the percentage, to come and go along with the bar. Its window can't be used for that: what is
    /// in it has faded half a second before the window itself does.
    func opacity(at now: TimeInterval, lastKeyPress: TimeInterval?) -> Double {
        guard let appeared else { return 0 }
        let fadingIn = (now - appeared) / 0.2
        let lastUsed = max(appeared, lastChange?.time ?? 0, lastKeyPress ?? 0)
        let fadingOut = 1 - (now - lastUsed - Self.timeShown) / 0.26
        return min(1, max(0, min(fadingIn, fadingOut)))
    }

    /// How long macOS keeps the bar after the last key press.
    static let timeShown: TimeInterval = 1.03

    private func currentKind(since start: TimeInterval, now: TimeInterval, volume: Double?, brightness: Double?) -> LevelKind? {
        let earliest = start - Self.window
        let keyboardLight = lastKeyboardLightChange.flatMap { $0 >= earliest ? $0 : nil }
        if let lastChange, lastChange.time >= earliest {
            // The light also comes on by itself when any key is pressed, at about the same time.
            if let keyboardLight, keyboardLight > lastChange.time + 0.5 { return nil }
            return lastChange.kind
        }
        guard keyboardLight == nil, now - start >= Self.patience else { return nil }
        // Nothing changed, so a key was pressed for something that is already as high or low as it goes.
        // Without a volume it could still be the bar for the volume, which macOS can't change on some monitors.
        guard let volume else { return nil }
        switch (Self.isAtLimit(volume), Self.isAtLimit(brightness)) {
        case (true, false): return .volume
        case (false, true): return .brightness
        case (true, true): return volume.rounded() == brightness?.rounded() ? .volume : nil // The same number for both
        case (false, false): return nil
        }
    }

    static func isAtLimit(_ level: Double?) -> Bool { level.map { $0 < 0.005 || $0 > 0.995 } ?? false }
}

// MARK: - Where the bar is

/// The window macOS 26 shows the bar in, which belongs to Control Center.
struct LevelBarWindow: Equatable {
    let number: CGWindowID
    let layer: Int
    /// From the top left of the main screen.
    let bounds: CGRect

    private static let size = CGSize(width: 352, height: 149)
    /// From the window's edges to the end of the bar, and to the line the name of the speaker or display is on.
    private static let trailingInset: CGFloat = 43
    private static let baseline: CGFloat = 66

    /// Nil for other windows, and if a future macOS changes the size: no percentage is better than a misplaced one.
    init?(_ info: [String: Any], controlCenter: pid_t) {
        guard info[kCGWindowOwnerPID as String] as? pid_t == controlCenter,
              let number = info[kCGWindowNumber as String] as? CGWindowID,
              let layer = info[kCGWindowLayer as String] as? Int, layer > Int(CGWindowLevelForKey(.popUpMenuWindow)),
              let dictionary = info[kCGWindowBounds as String] as? NSDictionary,
              let bounds = CGRect(dictionaryRepresentation: dictionary),
              // It shrinks a little as it fades away.
              (0.9...1.01).contains(bounds.width / Self.size.width), (0.9...1.01).contains(bounds.height / Self.size.height)
        else { return nil }
        self.number = number
        self.layer = layer
        self.bounds = bounds
    }

    /// The bar itself. The rest of the window is empty.
    var visibleBounds: CGRect { CGRect(x: bounds.minX + 30, y: bounds.minY + 43, width: 292, height: 64) }

    /// Where the text ends, on its baseline, in AppKit's coordinates, which start at the bottom of the main screen.
    func textEnd(mainScreenHeight: CGFloat) -> CGPoint {
        CGPoint(x: bounds.maxX - Self.trailingInset, y: mainScreenHeight - bounds.minY - Self.baseline)
    }

    static func find(onScreenOnly: Bool) -> LevelBarWindow? {
        guard let controlCenter = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.controlcenter").first,
              let windows = CGWindowListCopyWindowInfo(onScreenOnly ? .optionOnScreenOnly : .optionAll, kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        return windows.lazy.compactMap { LevelBarWindow($0, controlCenter: controlCenter.processIdentifier) }.first
    }
}

// MARK: - Text

enum LevelText {
    static func percentage(_ level: Double) -> String { "\(Int((min(1, max(0, level)) * 100).rounded()))%" }
}

@MainActor
private final class LevelLabelPanel {
    /// A new one for each bar: macOS can come to keep a hidden window on a single desktop, even one that is set to be on
    /// all of them, and the percentage would then be missing on the others.
    private var panel: NSPanel?
    private let label = NSTextField(labelWithString: "")

    init() {
        label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        label.textColor = NSColor(white: 0.95, alpha: 1) // Like the name beside it, which is white in light mode too
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = label
        return panel
    }

    func show(_ text: String, on bar: LevelBarWindow, opacity: Double) {
        guard let screen = NSScreen.screens.first else { return }
        let panel = self.panel ?? makePanel()
        self.panel = panel
        if label.stringValue != text { label.stringValue = text }
        let size = label.fittingSize
        let end = bar.textEnd(mainScreenHeight: screen.frame.height)
        let frame = NSRect(
            x: (end.x - size.width).rounded(), y: (end.y - (size.height - label.firstBaselineOffsetFromTop)).rounded(),
            width: size.width, height: size.height
        )
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        panel.alphaValue = opacity
        panel.level = NSWindow.Level(rawValue: bar.layer + 1)
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    func hide() {
        panel?.contentView = nil
        panel?.close()
        panel = nil
    }
}

// MARK: - Levels

/// The volume of whatever is playing sound now.
@MainActor
private final class VolumeMonitor {
    private var device = AudioDeviceID(kAudioObjectUnknown)

    private static let watched = [kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyMute]
    /// A function, as listeners given as closures can't be removed from Swift.
    private static let listener: AudioObjectPropertyListenerProc = { _, _, _, _ in
        DispatchQueue.main.async { MainActor.assumeIsolated { LevelPercentageController.current?.volumeChanged() } }
        return noErr
    }

    init() {
        var address = Self.address(kAudioHardwarePropertyDefaultOutputDevice, scope: kAudioObjectPropertyScopeGlobal)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.followDevice() }
        }
        followDevice()
    }

    /// Nil if the Mac can't set it, as with most monitors' speakers.
    var level: Double? {
        guard let volume: Float32 = read(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, initial: 0) else { return nil }
        let isMuted: UInt32 = read(kAudioDevicePropertyMute, initial: 0) ?? 0
        return isMuted == 0 ? Double(volume) : 0
    }

    private func followDevice() {
        var address = Self.address(kAudioHardwarePropertyDefaultOutputDevice, scope: kAudioObjectPropertyScopeGlobal)
        var current = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &current)
        guard current != device else { return }
        for selector in Self.watched {
            var address = Self.address(selector)
            if device != kAudioObjectUnknown { AudioObjectRemovePropertyListener(device, &address, Self.listener, nil) }
            if current != kAudioObjectUnknown { AudioObjectAddPropertyListener(current, &address, Self.listener, nil) }
        }
        device = current
    }

    private func read<T: BitwiseCopyable>(_ selector: AudioObjectPropertySelector, initial: T) -> T? {
        var address = Self.address(selector)
        guard device != kAudioObjectUnknown, AudioObjectHasProperty(device, &address) else { return nil }
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    private static func address(
        _ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioDevicePropertyScopeOutput
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
}

/// The brightness of the displays macOS controls itself. Private, as macOS has no public way to read it.
private enum SystemBrightness {
    typealias Get = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    typealias Callback = @convention(c) (UnsafeRawPointer?, UnsafeRawPointer?, UnsafeRawPointer?, UnsafeRawPointer?, UnsafeRawPointer?) -> Void
    typealias Register = @convention(c) (CGDirectDisplayID, UnsafeRawPointer?, Callback) -> Int32
    typealias Unregister = @convention(c) (CGDirectDisplayID, UnsafeRawPointer?) -> Int32

    private static let library = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
    private static let get = PrivateSymbol.find("DisplayServicesGetBrightness", in: library, as: Get.self)
    private static let register = PrivateSymbol.find("DisplayServicesRegisterForBrightnessChangeNotifications", in: library, as: Register.self)
    private static let unregister = PrivateSymbol.find("DisplayServicesUnregisterForBrightnessChangeNotifications", in: library, as: Unregister.self)

    /// Nil for displays macOS doesn't control.
    static func level(of display: CGDirectDisplayID) -> Double? {
        var value: Float = -1
        guard let get, get(display, &value) == 0, value >= 0 else { return nil }
        return Double(value)
    }

    static func watch(_ display: CGDirectDisplayID) {
        _ = register?(display, observer(display)) { _, observer, _, _, info in // Not on the main thread
            let display = CGDirectDisplayID(truncatingIfNeeded: UInt(bitPattern: observer))
            // The level as it was at this change: by the time the main thread gets to it, there may have been another.
            let reported = info.flatMap { Unmanaged<AnyObject>.fromOpaque($0).takeUnretainedValue() as? [String: Any] }?["value"]
            guard let level = (reported as? NSNumber)?.doubleValue ?? SystemBrightness.level(of: display) else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { LevelPercentageController.current?.brightnessChanged(to: level, on: display) }
            }
        }
    }

    static func stopWatching(_ display: CGDirectDisplayID) { _ = unregister?(display, observer(display)) }

    /// Handed back with each change, to tell which display it is about.
    private static func observer(_ display: CGDirectDisplayID) -> UnsafeRawPointer? { UnsafeRawPointer(bitPattern: UInt(display)) }
}

/// Tells when the keyboard light changes. Private too. Without it, its bar could be taken for that of a muted speaker.
@MainActor
private enum KeyboardLight {
    private static var client: NSObject?

    static func watch() {
        guard client == nil,
              dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LAZY) != nil,
              let type = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type else { return }
        let client = type.init()
        let copyIDs = NSSelectorFromString("copyKeyboardBacklightIDs")
        let register = NSSelectorFromString("registerNotificationForKeys:keyboardID:block:")
        guard client.responds(to: copyIDs), client.responds(to: register),
              let keyboards = client.perform(copyIDs)?.takeRetainedValue() as? [NSNumber] else { return }
        typealias Register = @convention(c) (NSObject, Selector, NSArray, UInt64, Any) -> Void
        let call = unsafeBitCast(client.method(for: register), to: Register.self)
        let block: @convention(block) (AnyObject?, AnyObject?) -> Void = { _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { LevelPercentageController.current?.keyboardLightChanged() } }
        }
        for keyboard in keyboards { call(client, register, ["KeyboardBacklightBrightness"], keyboard.uint64Value, block as Any) }
        self.client = client
    }
}

/// Tells when a window of another app appears. Private as well. Without it, the percentage is missing only when a key
/// is pressed for something already at its limit.
private enum WindowAppearance {
    typealias Connection = @convention(c) () -> Int32
    typealias Handler = @convention(c) (UInt32, UnsafeMutableRawPointer?, Int, UnsafeMutableRawPointer?, Int32) -> Void
    typealias Register = @convention(c) (Int32, Handler, UInt32, UnsafeMutableRawPointer?) -> Int32
    typealias Request = @convention(c) (Int32, UnsafePointer<CGWindowID>, Int32) -> Int32

    private static let library = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"
    private static let connection = PrivateSymbol.find("SLSMainConnectionID", in: library, as: Connection.self)
    private static let request = PrivateSymbol.find("SLSRequestNotificationsForWindows", in: library, as: Request.self)
    private static let becameVisible: UInt32 = 815
    private static let isRegistered: Bool = {
        guard let connection, let register = PrivateSymbol.find("SLSRegisterConnectionNotifyProc", in: library, as: Register.self) else { return false }
        return register(connection(), { _, data, length, _, _ in
            guard let data, length >= MemoryLayout<CGWindowID>.size else { return }
            let window = data.loadUnaligned(as: CGWindowID.self)
            DispatchQueue.main.async { MainActor.assumeIsolated { LevelPercentageController.current?.windowAppeared(window) } }
        }, becameVisible, nil) == 0
    }()

    static func watch(_ window: CGWindowID) {
        guard isRegistered, let connection, let request else { return }
        var window = window
        _ = request(connection(), &window, 1)
    }
}

// MARK: - Controller

@MainActor
final class LevelPercentageController {
    /// Older versions of macOS show a square in the middle of the screen instead.
    static var isSupported: Bool {
        if #available(macOS 26, *) { return true }
        return false
    }

    /// For callbacks from macOS that can't carry a reference.
    fileprivate private(set) static weak var current: LevelPercentageController?

    var isEnabled = false {
        didSet {
            guard isEnabled != oldValue else { return }
            if isEnabled { start() } else { stopFollowing() }
        }
    }

    private var tracker = LevelTracker()
    private var volume: VolumeMonitor?
    private var label: LevelLabelPanel?
    private var timer: Timer?
    private var giveUpAt: TimeInterval = 0
    private var barNumber: CGWindowID?
    /// The last brightness of each display macOS controls.
    private var brightness: [CGDirectDisplayID: Double] = [:]
    private var lastChangedDisplay: CGDirectDisplayID?

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private func start() {
        guard Self.isSupported, volume == nil else { return }
        Self.current = self
        label = LevelLabelPanel()
        volume = VolumeMonitor()
        KeyboardLight.watch()
        watchDisplays()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.watchDisplays() }
        }
        if let bar = LevelBarWindow.find(onScreenOnly: false) { watch(bar) }
    }

    private func watchDisplays() {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(UInt32(ids.count), &ids, &count) == .success else { return }
        for id in brightness.keys { SystemBrightness.stopWatching(id) }
        brightness = [:]
        for id in ids.prefix(Int(count)) {
            guard let level = SystemBrightness.level(of: id) else { continue }
            brightness[id] = level
            SystemBrightness.watch(id)
        }
    }

    private func watch(_ bar: LevelBarWindow) {
        guard bar.number != barNumber else { return }
        barNumber = bar.number
        WindowAppearance.watch(bar.number)
    }

    // MARK: Changes

    private func levelChanged(_ kind: LevelKind) {
        guard isEnabled else { return }
        tracker.changed(kind, at: now)
        follow()
    }

    fileprivate func volumeChanged() { levelChanged(.volume) }

    fileprivate func brightnessChanged(to level: Double, on display: CGDirectDisplayID) {
        guard let previous = brightness.updateValue(level, forKey: display) else { return }
        // Smaller steps than the keys can make are the Mac adapting to the light in the room.
        guard abs(level - previous) > 0.01 else { return }
        lastChangedDisplay = display
        levelChanged(.brightness)
    }

    fileprivate func keyboardLightChanged() { tracker.keyboardLightChanged(at: now) }

    fileprivate func windowAppeared(_ window: CGWindowID) {
        if isEnabled, window == barNumber { follow() }
    }

    // MARK: Following the bar

    /// Keeps the percentage on the bar until it is gone, or gives up if none appears. Nothing runs the rest of the time.
    private func follow() {
        giveUpAt = now + LevelTracker.window
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        update()
    }

    private func stopFollowing() {
        timer?.invalidate()
        timer = nil
        tracker.barHidden()
        lastChangedDisplay = nil
        label?.hide()
    }

    private func update() {
        guard let bar = LevelBarWindow.find(onScreenOnly: true) else {
            tracker.barHidden()
            label?.hide()
            if now > giveUpAt { stopFollowing() }
            return
        }
        watch(bar)
        let levels = (volume: volume?.level, brightness: brightnessLevel(for: bar))
        switch tracker.kind(at: now, volume: levels.volume, brightness: levels.brightness) {
        case .volume: show(levels.volume, on: bar)
        case .brightness: show(levels.brightness, on: bar)
        case nil: label?.hide()
        }
    }

    private func show(_ level: Double?, on bar: LevelBarWindow) {
        guard let level else { label?.hide(); return }
        label?.show(LevelText.percentage(level), on: bar, opacity: tracker.opacity(at: now, lastKeyPress: lastKeyPress(level, on: bar)))
    }

    /// Only for what changes don't tell: the pointer on the bar keeps it open, and so do keys that can't go any further.
    private func lastKeyPress(_ level: Double, on bar: LevelBarWindow) -> TimeInterval? {
        if let pointer = CGEvent(source: nil)?.location, bar.visibleBounds.contains(pointer) { return now }
        guard LevelTracker.isAtLimit(level), let specialKey = CGEventType(rawValue: UInt32(NSEvent.EventType.systemDefined.rawValue)) else { return nil }
        return now - CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: specialKey)
    }

    /// Of the display that was just changed, or else the one the bar is on.
    private func brightnessLevel(for bar: LevelBarWindow) -> Double? {
        if let lastChangedDisplay, let level = brightness[lastChangedDisplay] { return level }
        var id = CGDirectDisplayID(0)
        var count: UInt32 = 0
        CGGetDisplaysWithRect(bar.bounds, 1, &id, &count)
        return (count > 0 ? brightness[id] : nil) ?? brightness.first?.value
    }
}
