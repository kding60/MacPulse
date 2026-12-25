import AppKit

/// Menu bar icon: a gauge with a pulse trace for its needle. Drawn as a template so macOS tints it for the bar.
/// `filled` marks that MacPulse is running the battery down on purpose.
@MainActor
enum MenuBarIcon {
    static let outline = make(filled: false)
    static let filled = make(filled: true)

    private static func make(filled: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.set()
            let gauge = NSBezierPath()
            gauge.appendArc(withCenter: NSPoint(x: 9, y: 8.6), radius: 7.1, startAngle: 222, endAngle: -42, clockwise: true)
            gauge.lineWidth = 1.6
            gauge.lineCapStyle = .round
            gauge.lineJoinStyle = .round
            if filled {
                gauge.close()
                gauge.fill()
            }
            gauge.stroke()
            if filled { NSGraphicsContext.current?.compositingOperation = .destinationOut }

            let pulse = NSBezierPath()
            pulse.move(to: NSPoint(x: 4.9, y: 7.2))
            for (x, y) in [(7, 7.2), (8.6, 11.6), (10.4, filled ? 4.6 : 4), (11.6, 7.2), (13.1, 7.2)] {
                pulse.line(to: NSPoint(x: x, y: y))
            }
            pulse.lineWidth = 1.6
            pulse.lineCapStyle = .round
            pulse.lineJoinStyle = .round
            pulse.stroke()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = filled ? "MacPulse, discharging the battery" : "MacPulse"
        return image
    }
}
