import AppKit
import SwiftUI

// MARK: - Design Tokens

/// Indigo and the blue-to-green pulse come from the app icon. Amber and coral only ever mean something needs attention.
enum PulseTheme {
    static let bgTop = Color(hex: "#1B1D31")
    static let bgBottom = Color(hex: "#121322")

    static let cardFill = Color.white.opacity(0.055)
    static let cardHover = Color.white.opacity(0.095)
    static let cardBorder = Color.white.opacity(0.07)
    static let cardRadius: CGFloat = 13

    static let textPrimary = Color(hex: "#F3F4FA")
    static let textSecondary = Color(hex: "#B4B8CE")
    static let textMuted = Color(hex: "#9A9FB8")

    static let emerald = Color(hex: "#3DDBA3")
    static let blue = Color(hex: "#5C95FF")
    /// Blue for text on a blue tint, where the plain one is too dark to read easily.
    static let blueText = Color(hex: "#94B9FF")
    static let coral = Color(hex: "#FF7480")
    static let amber = Color(hex: "#F5BF5C")
    static let purple = Color(hex: "#A08CFF")

    static let popoverWidth: CGFloat = 400
}

extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        let int = UInt64(cleaned, radix: 16) ?? 0
        let r = Double((int >> 16) & 0xFF) / 255.0
        let g = Double((int >> 8) & 0xFF) / 255.0
        let b = Double(int & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b)
    }
}

// MARK: - Formatting Helpers

enum Formatters {
    /// About three digits, and none after the point for round numbers: 5.42, 38.4, 168, 16.
    private static func short(_ value: Double) -> String {
        let text = String(format: value >= 99.95 ? "%.0f" : value >= 9.995 ? "%.1f" : "%.2f", value)
        guard let point = text.firstIndex(of: "."), text[point...].dropFirst().allSatisfy({ $0 == "0" }) else { return text }
        return String(text[..<point])
    }

    static func bytes(_ count: UInt64) -> String {
        let gb = Double(count) / 1_000_000_000.0
        if gb >= 1.0 {
            return "\(short(gb)) GB"
        }
        let mb = Double(count) / 1_000_000.0
        if mb >= 1.0 {
            return "\(short(mb)) MB"
        }
        let kb = Double(count) / 1_000.0
        if kb >= 1.0 {
            return String(format: "%.0f KB", kb)
        }
        return "\(count) B"
    }

    static func memoryBytes(_ count: UInt64) -> String {
        let gib = Double(count) / 1_073_741_824.0
        if gib >= 1.0 {
            return "\(short(gib)) GB"
        }
        let mib = Double(count) / 1_048_576.0
        return String(format: "%.0f MB", mib)
    }

    /// "5.42 GB" as its number and unit, so they can be styled apart.
    static func split(_ text: String) -> (value: String, unit: String) {
        let parts = text.split(separator: " ", maxSplits: 1)
        return parts.count == 2 ? (String(parts[0]), String(parts[1])) : (text, "")
    }

    static func speed(_ bytesPerSec: Double) -> String {
        if bytesPerSec >= 1_000_000 {
            return String(format: "%.1f MB/s", bytesPerSec / 1_000_000)
        } else if bytesPerSec >= 1_000 {
            return String(format: "%.0f KB/s", bytesPerSec / 1_000)
        }
        return String(format: "%.0f B/s", max(0, bytesPerSec))
    }

    static func temperature(_ celsius: Double?, useFahrenheit: Bool) -> String {
        guard let c = celsius else { return "—" }
        if useFahrenheit {
            let f = c * 9.0 / 5.0 + 32.0
            return String(format: "%.0f°F", f)
        }
        return String(format: "%.0f°C", c)
    }

    static func uptime(_ seconds: TimeInterval) -> String {
        let totalMins = Int(seconds) / 60
        let days = totalMins / (60 * 24)
        let hours = (totalMins % (60 * 24)) / 60
        let mins = totalMins % 60
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(mins)m" }
        return "\(mins)m"
    }
}

// MARK: - Reusable Surfaces & Controls

struct PulseCard<Content: View>: View {
    var padding: CGFloat = 12
    var isClickable: Bool = false
    @ViewBuilder let content: () -> Content
    @State private var hovering = false

    var body: some View {
        content()
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: PulseTheme.cardRadius, style: .continuous)
                    .fill(hovering && isClickable ? PulseTheme.cardHover : PulseTheme.cardFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: PulseTheme.cardRadius, style: .continuous)
                    .strokeBorder(PulseTheme.cardBorder, lineWidth: 1)
            )
            .contentShape(Rectangle())
            .animation(.easeOut(duration: 0.14), value: hovering)
            .onHover { isInside in
                if isClickable { hovering = isInside }
            }
    }
}

struct MiniMeterBar: View {
    let fraction: Double
    let color: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.08))
                Capsule()
                    .fill(color)
                    .frame(width: max(4, geo.size.width * CGFloat(min(1, max(0, fraction)))))
            }
        }
        .frame(height: 4)
    }
}

struct PillActionButton: View {
    let title: String
    var systemImage: String? = nil
    var tint: Color = PulseTheme.textPrimary
    var active: Bool = false
    var disabled: Bool = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 11, weight: .semibold))
                }
            }
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(disabled ? PulseTheme.textMuted : (active ? tint : PulseTheme.textPrimary))
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                Capsule()
                    .fill(
                        active
                            ? tint.opacity(hovering ? 0.28 : 0.20)
                            : Color.white.opacity(hovering && !disabled ? 0.13 : 0.075)
                    )
            )
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .onHover { hovering = $0 }
    }
}

struct InlineActionButton: View {
    let title: String
    var tint: Color = PulseTheme.textPrimary
    var active: Bool = false
    var disabled: Bool = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .lineLimit(1)
                .fixedSize()
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(disabled ? PulseTheme.textMuted : (hovering || active ? tint : tint.opacity(0.88)))
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(
                    Capsule().fill(active || (hovering && !disabled) ? tint.opacity(hovering ? 0.26 : 0.18) : Color.white.opacity(0.06))
                )
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .onHover { hovering = $0 }
    }
}

/// Delete and Cancel for an inline confirmation. Delete ignores clicks at first, so that a double-click on
/// the button this replaces can't confirm by itself.
struct ConfirmDeleteButtons: View {
    var compact = false
    let onDelete: () -> Void
    let onCancel: () -> Void
    @State private var isArmed = false

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if compact {
                    InlineActionButton(title: "Delete", tint: PulseTheme.coral, active: true, action: onDelete)
                } else {
                    PillActionButton(title: "Delete", tint: PulseTheme.coral, active: true, action: onDelete)
                }
            }
            .allowsHitTesting(isArmed)
            if compact {
                InlineActionButton(title: "Cancel", action: onCancel)
            } else {
                PillActionButton(title: "Cancel", action: onCancel)
            }
        }
        .task {
            try? await Task.sleep(for: .seconds(max(0.6, NSEvent.doubleClickInterval)))
            isArmed = true
        }
    }
}

struct ChargeLimitSlider: View {
    @Binding var value: Int
    let currentBatteryPercent: Int
    let isEnabled: Bool
    /// macOS only accepts limits from 80%, the helper from 50%.
    var minVal = 50
    private let maxVal = 100

    var body: some View {
        VStack(spacing: 2) {
            slider
            HStack {
                Text("\(minVal)%")
                Spacer()
                Text("\(maxVal)%")
            }
            .font(.system(size: 10))
            .monospacedDigit()
            .foregroundStyle(PulseTheme.textMuted)
            .padding(.horizontal, 6)
        }
        .opacity(isEnabled ? 1.0 : 0.55)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Charge limit")
        .accessibilityValue("\(value)%")
        .accessibilityAdjustableAction { direction in
            guard isEnabled else { return }
            value = min(maxVal, max(minVal, value + (direction == .increment ? 5 : -5)))
        }
    }

    private var slider: some View {
        GeometryReader { geo in
            let trackWidth = max(1, geo.size.width - 16)
            let progress = CGFloat(value - minVal) / CGFloat(maxVal - minVal)
            let thumbX = 8 + trackWidth * min(1, max(0, progress))

            // Current battery position marker on the 50..100 scale
            let batClamped = min(maxVal, max(minVal, currentBatteryPercent))
            let batX = 8 + trackWidth * (CGFloat(batClamped - minVal) / CGFloat(maxVal - minVal))

            ZStack(alignment: .leading) {
                // Base track
                Capsule()
                    .fill(Color.white.opacity(0.11))
                    .frame(height: 6)
                    .padding(.horizontal, 8)

                // Active filled track
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: isEnabled ? [PulseTheme.blue, PulseTheme.emerald] : [Color.white.opacity(0.25), Color.white.opacity(0.25)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: max(6, thumbX - 8), height: 6)
                    .padding(.leading, 8)

                // Live battery level notch
                if currentBatteryPercent >= minVal {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Color.white.opacity(0.55))
                        .frame(width: 2, height: 10)
                        .position(x: batX, y: geo.size.height / 2)
                }

                // Thumb
                Circle()
                    .fill(Color.white)
                    .frame(width: 16, height: 16)
                    .shadow(color: Color.black.opacity(0.35), radius: 3, x: 0, y: 1)
                    .overlay(
                        Circle().stroke(isEnabled ? PulseTheme.blue.opacity(0.5) : Color.clear, lineWidth: 1.5)
                    )
                    .position(x: thumbX, y: geo.size.height / 2)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        guard isEnabled else { return }
                        let raw = (drag.location.x - 8) / trackWidth
                        let clamped = min(1, max(0, raw))
                        let exact = Double(minVal) + Double(clamped) * Double(maxVal - minVal)
                        let stepped = Int((exact / 5.0).rounded()) * 5
                        if stepped != value {
                            value = min(maxVal, max(minVal, stepped))
                        }
                    }
            )
        }
        .frame(height: 20)
    }
}

struct BrightnessSlider: View {
    let name: String
    let level: Double
    /// Where the monitor is as dim as it goes, and the picture is darkened instead.
    let mark: Double?
    let onChange: (Double) -> Void

    var body: some View {
        GeometryReader { geo in
            let trackWidth = max(1, geo.size.width - 16)
            let thumbX = 8 + trackWidth * min(1, max(0, level))
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.11))
                    .frame(height: 6)
                Capsule()
                    .fill(PulseTheme.blue)
                    .frame(width: thumbX, height: 6)
                if let mark {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Color.white.opacity(0.55))
                        .frame(width: 2, height: 10)
                        .position(x: 8 + trackWidth * mark, y: geo.size.height / 2)
                }
                Circle()
                    .fill(Color.white)
                    .frame(width: 16, height: 16)
                    .shadow(color: Color.black.opacity(0.35), radius: 3, x: 0, y: 1)
                    .position(x: thumbX, y: geo.size.height / 2)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0).onChanged { drag in
                    let new = (min(1, max(0, (drag.location.x - 8) / trackWidth)) * 100).rounded() / 100
                    if new != level { onChange(new) }
                }
            )
        }
        .frame(height: 20)
        .help(mark == nil ? "Darkens the picture. This monitor can't be controlled directly." : "Below the mark, the picture is darkened further")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name) brightness")
        .accessibilityValue("\(Int((level * 100).rounded()))%")
        .accessibilityAdjustableAction { direction in
            onChange(min(1, max(0, level + (direction == .increment ? 0.05 : -0.05))))
        }
    }
}

struct DetailHeader: View {
    let title: String
    var subtitle: String? = nil
    let onBack: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            IconButton(systemImage: "chevron.left", label: "Back to overview", action: onBack)
                .keyboardShortcut(.cancelAction)
            Text(title)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(PulseTheme.textPrimary)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(PulseTheme.textSecondary)
                    .padding(.trailing, 2)
            }
        }
        .padding(.bottom, 2)
    }
}

// MARK: - Pure SwiftUI Charts & Gauges

struct CPUSparklineView: View {
    let samples: [CPUSample]

    var body: some View {
        Canvas { ctx, size in
            // Combined measurement grid in a single Path
            var grid = Path()
            for i in 1..<4 {
                let y = size.height * CGFloat(i) / 4.0
                grid.move(to: CGPoint(x: 0, y: y))
                grid.addLine(to: CGPoint(x: size.width, y: y))
            }
            ctx.stroke(grid, with: .color(Color.white.opacity(0.055)), lineWidth: 0.65)

            let pts = samples.isEmpty ? [CPUSample(user: 0, system: 0)] : samples
            let count = max(pts.count - 1, 1)

            func point(at idx: Int, val: Double) -> CGPoint {
                let x = (size.width - 6) * CGFloat(idx) / CGFloat(count)
                let clamped = min(100, max(0, val))
                let y = size.height * (1.0 - CGFloat(clamped) / 100.0)
                return CGPoint(x: x, y: y)
            }

            var totalLine = Path()
            var sysLine = Path()
            for (idx, s) in pts.enumerated() {
                let ptT = point(at: idx, val: s.total)
                let ptS = point(at: idx, val: s.system)
                if idx == 0 {
                    totalLine.move(to: ptT)
                    sysLine.move(to: ptS)
                } else {
                    totalLine.addLine(to: ptT)
                    sysLine.addLine(to: ptS)
                }
            }

            var totalArea = totalLine
            totalArea.addLine(to: CGPoint(x: size.width - 6, y: size.height))
            totalArea.addLine(to: CGPoint(x: 0, y: size.height))
            totalArea.closeSubpath()

            var sysArea = sysLine
            sysArea.addLine(to: CGPoint(x: size.width - 6, y: size.height))
            sysArea.addLine(to: CGPoint(x: 0, y: size.height))
            sysArea.closeSubpath()

            ctx.fill(
                totalArea,
                with: .linearGradient(
                    Gradient(colors: [PulseTheme.blue.opacity(0.32), PulseTheme.blue.opacity(0.02)]),
                    startPoint: CGPoint(x: 0, y: 0),
                    endPoint: CGPoint(x: 0, y: size.height)
                )
            )
            ctx.stroke(totalLine, with: .color(PulseTheme.blue), lineWidth: 1.75)

            ctx.fill(
                sysArea,
                with: .linearGradient(
                    Gradient(colors: [PulseTheme.purple.opacity(0.34), PulseTheme.purple.opacity(0.02)]),
                    startPoint: CGPoint(x: 0, y: 0),
                    endPoint: CGPoint(x: 0, y: size.height)
                )
            )
            ctx.stroke(sysLine, with: .color(PulseTheme.purple), lineWidth: 1.5)

            if let last = pts.last {
                let ptTotal = point(at: pts.count - 1, val: last.total)
                let ptSys = point(at: pts.count - 1, val: last.system)
                ctx.fill(Path(ellipseIn: CGRect(x: ptTotal.x - 3, y: ptTotal.y - 3, width: 6, height: 6)), with: .color(PulseTheme.blue))
                ctx.fill(Path(ellipseIn: CGRect(x: ptSys.x - 2.5, y: ptSys.y - 2.5, width: 5, height: 5)), with: .color(PulseTheme.purple))
            }
        }
        .background(Color.black.opacity(0.24))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.white.opacity(0.09), lineWidth: 1))
    }
}

struct SingleLineSparklineView: View {
    let values: [Double]
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            let pts = values.isEmpty ? [0.0, 0.0] : (values.count == 1 ? [0.0, values[0]] : values)
            let maxVal = max(pts.max() ?? 1.0, 1024.0) // Floor at 1 KB/s so idle stays flat near bottom
            let count = max(pts.count - 1, 1)
            let padTop: CGFloat = 6
            let padBottom: CGFloat = 4
            let usableH = max(1, size.height - padTop - padBottom)
            let usableW = size.width - 3 // Room for the end dot

            func point(at idx: Int, val: Double) -> CGPoint {
                let x = usableW * CGFloat(idx) / CGFloat(count)
                let norm = min(1.0, max(0.0, val / maxVal))
                let y = size.height - padBottom - usableH * CGFloat(norm)
                return CGPoint(x: x, y: y)
            }

            var line = Path()
            for (i, v) in pts.enumerated() {
                let pt = point(at: i, val: v)
                if i == 0 { line.move(to: pt) } else { line.addLine(to: pt) }
            }

            var area = line
            area.addLine(to: CGPoint(x: usableW, y: size.height))
            area.addLine(to: CGPoint(x: 0, y: size.height))
            area.closeSubpath()

            ctx.fill(
                area,
                with: .linearGradient(
                    Gradient(colors: [color.opacity(0.30), color.opacity(0.02)]),
                    startPoint: CGPoint(x: 0, y: 0),
                    endPoint: CGPoint(x: 0, y: size.height)
                )
            )
            ctx.stroke(line, with: .color(color), lineWidth: 1.6)

            if let last = pts.last {
                let endPt = point(at: pts.count - 1, val: last)
                ctx.fill(Path(ellipseIn: CGRect(x: endPt.x - 3, y: endPt.y - 3, width: 6, height: 6)), with: .color(color))
            }
        }
        .frame(height: 54)
    }
}

struct SegmentedBatteryRingView: View {
    let percentage: Int
    let accentColor: Color
    private let segments = 40

    var body: some View {
        ZStack {
            Canvas { ctx, size in
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let outerR = min(size.width, size.height) / 2 - 4
                let innerR = outerR - 14
                let litCount = Int(round(Double(percentage) / 100.0 * Double(segments)))

                for i in 0..<segments {
                    let startAngle = Angle.degrees(Double(i) / Double(segments) * 360.0 - 90.0 + 1.5)
                    let endAngle = Angle.degrees(Double(i + 1) / Double(segments) * 360.0 - 90.0 - 1.5)
                    var seg = Path()
                    seg.addArc(center: center, radius: outerR, startAngle: startAngle, endAngle: endAngle, clockwise: false)
                    seg.addArc(center: center, radius: innerR, startAngle: endAngle, endAngle: startAngle, clockwise: true)
                    seg.closeSubpath()
                    let isLit = i < litCount
                    ctx.fill(seg, with: .color(isLit ? accentColor : Color.white.opacity(0.09)))
                }
            }

            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text("\(percentage)")
                    .font(.system(size: 32, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(PulseTheme.textPrimary)
                Text("%")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(PulseTheme.textSecondary)
            }
        }
        .frame(width: 132, height: 132)
    }
}

struct StorageDonutView: View {
    let totalBytes: UInt64
    let availableBytes: UInt64
    let categories: [StorageCategory]

    var body: some View {
        ZStack {
            Canvas { ctx, size in
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let radius = min(size.width, size.height) / 2 - 10
                let lineWidth: CGFloat = 14

                var bg = Path()
                bg.addArc(center: center, radius: radius, startAngle: .degrees(0), endAngle: .degrees(360), clockwise: false)
                ctx.stroke(bg, with: .color(Color.white.opacity(0.09)), lineWidth: lineWidth)

                guard totalBytes > 0 else { return }
                var startDeg = -90.0
                if categories.isEmpty, totalBytes > availableBytes {
                    // Breakdown still being measured: show used space without splitting it up.
                    let used = Double(totalBytes - availableBytes) / Double(totalBytes)
                    var arc = Path()
                    arc.addArc(
                        center: center,
                        radius: radius,
                        startAngle: .degrees(startDeg),
                        endAngle: .degrees(startDeg + used * 360.0),
                        clockwise: false
                    )
                    ctx.stroke(arc, with: .color(PulseTheme.textMuted), style: StrokeStyle(lineWidth: lineWidth, lineCap: .butt))
                }
                for cat in categories {
                    let frac = Double(cat.bytes) / Double(totalBytes)
                    let sweep = frac * 360.0
                    guard sweep > 0.6 else { continue }
                    var arc = Path()
                    arc.addArc(
                        center: center,
                        radius: radius,
                        startAngle: .degrees(startDeg),
                        endAngle: .degrees(startDeg + sweep - 1.2),
                        clockwise: false
                    )
                    ctx.stroke(arc, with: .color(Color(hex: cat.colorHex)), style: StrokeStyle(lineWidth: lineWidth, lineCap: .butt))
                    startDeg += sweep
                }
            }

            VStack(spacing: 1) {
                Text(Formatters.bytes(availableBytes))
                    .font(.system(size: 15.5, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(PulseTheme.textPrimary)
                Text("of \(Formatters.bytes(totalBytes))")
                    .font(.system(size: 10))
                    .monospacedDigit()
                    .foregroundStyle(PulseTheme.textSecondary)
                Text("available")
                    .font(.system(size: 10))
                    .foregroundStyle(PulseTheme.textMuted)
            }
        }
        .frame(width: 138, height: 138)
    }
}

@MainActor
private enum AppIconCache {
    static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 64
        return c
    }()
    static let defaultExecutableIcon = NSWorkspace.shared.icon(for: .unixExecutable)
}

@MainActor
func appIcon(for consumer: ProcessConsumer) -> NSImage {
    let key = (consumer.appBundlePath ?? "pid:\(consumer.id)") as NSString
    if let cached = AppIconCache.cache.object(forKey: key) {
        return cached
    }
    let resolved: NSImage
    if let path = consumer.appBundlePath {
        resolved = NSWorkspace.shared.icon(forFile: path)
    } else if let app = NSRunningApplication(processIdentifier: consumer.id), let icon = app.icon {
        resolved = icon
    } else {
        resolved = AppIconCache.defaultExecutableIcon
    }
    AppIconCache.cache.setObject(resolved, forKey: key)
    return resolved
}
