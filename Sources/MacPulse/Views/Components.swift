import AppKit
import SwiftUI

// MARK: - Overview

/// The live trace from the app icon, drawn from recent CPU load.
struct PulseTraceView: View {
    let samples: [CPUSample]
    /// The colour it ends in: green, or the warning colour when something is wrong.
    var tint: Color = PulseTheme.emerald

    var body: some View {
        Canvas { ctx, size in
            let values = samples.count > 1 ? samples.map(\.total) : [0, 0]
            let peak = max(values.max() ?? 0, 40) // Keeps an idle Mac's trace calm
            let inset: CGFloat = 5
            let points = values.enumerated().map { index, value in
                CGPoint(
                    x: inset + (size.width - 2 * inset) * CGFloat(index) / CGFloat(values.count - 1),
                    y: size.height - inset - (size.height - 2 * inset) * CGFloat(value / peak)
                )
            }
            var line = Path()
            line.addLines(points)
            let gradient = GraphicsContext.Shading.linearGradient(
                Gradient(colors: [PulseTheme.blue.opacity(0.15), PulseTheme.blue, tint]),
                startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0)
            )
            let style = StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
            ctx.drawLayer { glow in
                glow.addFilter(.blur(radius: 6))
                glow.opacity = 0.55
                glow.stroke(line, with: gradient, style: style)
            }
            ctx.stroke(line, with: gradient, style: style)
            if let last = points.last {
                ctx.fill(Path(ellipseIn: CGRect(x: last.x - 3, y: last.y - 3, width: 6, height: 6)), with: .color(tint))
            }
        }
        .contentShape(Rectangle())
        .help("Recent CPU load")
        .accessibilityHidden(true) // The CPU card says the same
    }
}

struct IconButton: View {
    let systemImage: String
    let label: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(hovering ? PulseTheme.textPrimary : PulseTheme.textSecondary)
                .frame(width: 28, height: 28)
                .background(Circle().fill(hovering ? PulseTheme.cardHover : PulseTheme.cardFill))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}

struct CardTitle: View {
    let systemImage: String
    let title: String
    var showsChevron = true

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(PulseTheme.textSecondary)
                .frame(width: 17, height: 14)
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(PulseTheme.textSecondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(PulseTheme.textMuted)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// One of the four main readings: a value, how full it is, and what that means.
struct ReadingCard: View {
    let systemImage: String
    let title: String
    let value: String
    let unit: String
    var trailing: String? = nil
    let fraction: Double
    var level: HealthSummary.Level = .good
    let caption: String
    let action: () -> Void

    private var meterColor: Color {
        level.tint ?? PulseTheme.blue
    }

    var body: some View {
        PulseCard(isClickable: true) {
            VStack(alignment: .leading, spacing: 8) {
                CardTitle(systemImage: systemImage, title: title)
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(value)
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(PulseTheme.textPrimary)
                    Text(unit)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(PulseTheme.textSecondary)
                    Spacer(minLength: 4)
                    if let trailing {
                        Text(trailing)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(PulseTheme.textSecondary)
                    }
                }
                .monospacedDigit()
                MiniMeterBar(fraction: fraction, color: meterColor)
                Text(caption)
                    .font(.system(size: 11))
                    .foregroundStyle(level.tint ?? PulseTheme.textMuted)
                    .monospacedDigit()
                    .lineLimit(1)
            }
        }
        .cardButton([title, "\(value) \(unit)", trailing, caption].compactMap { $0 }.joined(separator: ", "), action: action)
    }
}

extension HealthSummary.Level {
    /// Only set when something needs attention.
    var tint: Color? {
        switch self {
        case .critical: PulseTheme.coral
        case .warning: PulseTheme.amber
        case .good, .checking: nil
        }
    }
}

extension View {
    /// Makes a whole card a button.
    func cardButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { self }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
    }
}

// MARK: - Detail pages

struct SectionTitle: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(PulseTheme.textPrimary)
            .accessibilityAddTraits(.isHeader)
    }
}

struct StatTile: View {
    let systemImage: String
    let title: String
    let value: String
    var valueColor: Color = PulseTheme.textPrimary
    let caption: String

    var body: some View {
        PulseCard {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Image(systemName: systemImage)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(PulseTheme.textSecondary)
                        .frame(width: 15, height: 15)
                    Text(title)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(PulseTheme.textSecondary)
                    Spacer(minLength: 4)
                    Text(value)
                        .font(.system(size: 13, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(valueColor)
                }
                Text(caption)
                    .font(.system(size: 11))
                    .foregroundStyle(PulseTheme.textMuted)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Extra readings that stay folded away until asked for. Remembers its state per page.
struct DetailsSection<Extra: View>: View {
    let rows: [(label: String, value: String)]
    let extra: Extra
    @AppStorage private var isExpanded: Bool
    @State private var hovering = false

    init(page: String, rows: [(label: String, value: String)], @ViewBuilder extra: () -> Extra = { EmptyView() }) {
        self.rows = rows
        self.extra = extra()
        _isExpanded = AppStorage(wrappedValue: false, "showDetails.\(page)")
    }

    var body: some View {
        PulseCard(padding: 0) {
            VStack(alignment: .leading, spacing: 0) {
                Button { isExpanded.toggle() } label: {
                    HStack {
                        SectionTitle(text: "Details")
                        Spacer()
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(hovering ? PulseTheme.textPrimary : PulseTheme.textMuted)
                            .rotationEffect(.degrees(isExpanded ? 180 : 0))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering = $0 }
                .accessibilityLabel(isExpanded ? "Hide details" : "Show details")

                if isExpanded {
                    VStack(alignment: .leading, spacing: 10) {
                        extra
                        VStack(spacing: 6) {
                            ForEach(rows, id: \.label) { row in
                                HStack(alignment: .firstTextBaseline) {
                                    Text(row.label).foregroundStyle(PulseTheme.textSecondary)
                                    Spacer(minLength: 12)
                                    Text(row.value)
                                        .fontWeight(.medium)
                                        .foregroundStyle(PulseTheme.textPrimary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .textSelection(.enabled)
                                }
                                .font(.system(size: 11.5))
                                .monospacedDigit()
                                .accessibilityElement(children: .combine)
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 11)
                }
            }
        }
    }
}

struct CoreLoadView: View {
    let cores: [CoreLoad]

    var body: some View {
        HStack(alignment: .bottom, spacing: 14) {
            group("Efficiency", cores.filter(\.isEfficiency))
            group("Performance", cores.filter { !$0.isEfficiency })
        }
    }

    @ViewBuilder
    private func group(_ name: String, _ cores: [CoreLoad]) -> some View {
        if !cores.isEmpty {
            let average = cores.reduce(0) { $0 + $1.percent } / Double(cores.count)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 4) {
                    ForEach(cores) { core in
                        GeometryReader { geo in
                            ZStack(alignment: .bottom) {
                                RoundedRectangle(cornerRadius: 3).fill(Color.white.opacity(0.07))
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(PulseTheme.blue)
                                    .frame(height: max(3, geo.size.height * min(1, core.percent / 100)))
                            }
                        }
                        .frame(maxWidth: 28)
                    }
                }
                .frame(height: 38)
                Text("\(name) cores, \(Int(average.rounded()))%")
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(PulseTheme.textMuted)
                    .lineLimit(1)
                    .fixedSize()
            }
            .accessibilityElement(children: .combine)
        }
    }
}

/// The five heaviest apps, or on request everything that is running.
struct ProcessListView: View {
    let title: String
    let state: AppState
    let processes: [ProcessConsumer]
    let metric: (_ cpuPercent: Double, _ memoryBytes: UInt64) -> (text: String, isHigh: Bool)
    /// The app opened up to show what is running inside it.
    @State var expanded: pid_t?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionTitle(text: state.showsAllProcesses ? "Everything running" : title)
                Spacer()
                if state.showsAllProcesses || processes.count >= 5 {
                    InlineActionButton(title: state.showsAllProcesses ? "Show top 5" : "Show all") {
                        state.toggleAllProcesses()
                    }
                }
            }
            PulseCard(padding: 6) {
                if processes.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Reading running apps…")
                            .font(.system(size: 11.5))
                            .foregroundStyle(PulseTheme.textSecondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                } else if state.showsAllProcesses {
                    ScrollView {
                        LazyVStack(spacing: 1) { rows } // Can be several hundred
                    }
                        .frame(height: min(275, listHeight)) // Cuts a row in half, to show there is more
                } else {
                    VStack(spacing: 1) { rows } // Not lazy: that guesses its height, leaving a gap when an app is opened up
                }
            }
        }
        .padding(.top, 2)
    }

    /// Collapsing or reopening a page leaves the long list in place until the next reading, and drawing all of it
    /// outside a scroll view would freeze the window.
    private var shown: [ProcessConsumer] { state.showsAllProcesses ? processes : Array(processes.prefix(5)) }

    private var listHeight: CGFloat {
        let parts = processes.first { $0.id == expanded }?.parts.count ?? 0
        return CGFloat(processes.count) * 29 - 1 + (parts > 0 ? CGFloat(parts) * 20 + 7 : 0)
    }

    private var rows: some View {
        ForEach(shown) { process in
            let reading = metric(process.cpuPercent, process.memoryBytes)
            let isExpanded = expanded == process.id && !process.parts.isEmpty
            VStack(spacing: 0) {
                ProcessRow(process: process, metricText: reading.text, isHigh: reading.isHigh, isExpanded: isExpanded) {
                    expanded = isExpanded ? nil : process.id
                } onQuit: {
                    state.quitProcess(process)
                }
                if isExpanded {
                    ForEach(process.parts) { part in
                        partRow(part)
                    }
                    Color.clear.frame(height: 6)
                }
            }
        }
    }
}

extension ProcessListView {
    private func partRow(_ part: ProcessPart) -> some View {
        HStack(spacing: 5) {
            Text(part.name)
                .foregroundStyle(PulseTheme.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
            if part.count > 1 {
                Text("×\(part.count)")
                    .foregroundStyle(PulseTheme.textMuted)
                    .accessibilityLabel("\(part.count) processes")
            }
            Spacer(minLength: 8)
            Text(metric(part.cpuPercent, part.memoryBytes).text)
                .foregroundStyle(PulseTheme.textMuted)
        }
        .font(.system(size: 11.5))
        .monospacedDigit()
        .frame(height: 20)
        .padding(.leading, 35) // Under the app's name
        .padding(.trailing, 6)
        .accessibilityElement(children: .combine)
    }
}

private struct ProcessRow: View {
    let process: ProcessConsumer
    let metricText: String
    let isHigh: Bool
    let isExpanded: Bool
    let onToggle: () -> Void
    let onQuit: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 9) {
            Image(nsImage: appIcon(for: process))
                .resizable()
                .frame(width: 20, height: 20)
            Text(process.name)
                .font(.system(size: 12, weight: process.isApp ? .medium : .regular))
                .foregroundStyle(process.isApp ? PulseTheme.textPrimary : PulseTheme.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
            if !process.parts.isEmpty {
                Image(systemName: "chevron.right")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(hovering ? PulseTheme.textPrimary : PulseTheme.textMuted)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .padding(.leading, -3)
                    .accessibilityHidden(true)
            }
            Spacer(minLength: 8)
            if process.canQuit {
                Button("Quit", action: onQuit)
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(hovering ? PulseTheme.coral : PulseTheme.textMuted)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(PulseTheme.coral.opacity(hovering ? 0.15 : 0)))
                    .contentShape(Capsule())
            }
            Text(metricText)
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(isHigh ? PulseTheme.amber : PulseTheme.textSecondary)
                .frame(minWidth: 56, alignment: .trailing)
        }
        .frame(height: 22)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.white.opacity(hovering ? 0.06 : 0))
        )
        .contentShape(Rectangle())
        .onTapGesture { if !process.parts.isEmpty { onToggle() } }
        .onHover { hovering = $0 }
        .help(process.parts.isEmpty ? "" : (isExpanded ? "Hide what's running inside" : "Show what's running inside"))
        .contextMenu {
            if process.canQuit { Button("Quit \(process.name)", action: onQuit) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityActions {
            if !process.parts.isEmpty {
                Button(isExpanded ? "Hide what's running inside" : "Show what's running inside", action: onToggle)
            }
            if process.canQuit { Button("Quit", action: onQuit) }
        }
    }
}
