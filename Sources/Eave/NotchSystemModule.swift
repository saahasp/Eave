import AppKit
import EaveDomain
import SwiftUI

// Owner: media and system stream (Eave 2.6 · Notch Platform). The System module: CPU, memory, network, disk,
// battery and thermal readings from SystemStats.swift, with sparklines of the last 60 samples, and a Processes view
// with the five busiest and five largest processes.

extension NotchModuleLayout {
    static let system = NotchModuleLayout(naturalSize: CGSize(width: 480, height: 270))
}

struct NotchSystemModule: View {
    let controller: NotchController
    let nowPlaying: Bool

    var body: some View {
        NotchSystemView(stats: controller.systemStats)
    }
}

struct NotchSystemView: View {
    let stats: SystemStats
    @State private var pane: Pane

    init(stats: SystemStats) {
        self.stats = stats
        _pane = State(initialValue: stats.galleryShowsProcesses ? .processes : .overview)
    }

    enum Pane: String, CaseIterable, Identifiable {
        case overview = "Overview"
        case processes = "Processes"
        var id: Self { self }
    }

    private let columns = Array(repeating: GridItem(.flexible(), spacing: JSpace.s, alignment: .top), count: 3)

    var body: some View {
        VStack(alignment: .leading, spacing: JSpace.s) {
            NotchModuleHeader(title: "System") {
                Picker("View", selection: $pane) {
                    ForEach(Pane.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
                .accessibilityLabel("System view")
                Button {
                    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.ActivityMonitor") {
                        NSWorkspace.shared.openApplication(at: url, configuration: .init())
                    }
                } label: { Image(systemName: "arrow.up.right.square") }
                    .buttonStyle(NotchIconButtonStyle.quiet(size: 26))
                    .accessibilityLabel("Open Activity Monitor")
                    .help("Open Activity Monitor")
            }
            switch pane {
            case .overview:
                LazyVGrid(columns: columns, spacing: JSpace.s) {
                    cpuTile
                    memoryTile
                    networkTile
                    batteryTile
                    diskTile
                    thermalTile
                }
            case .processes:
                NotchProcessesView(stats: stats)
            }
        }
        // Top-aligned, so switching views never moves the header.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear(perform: stats.moduleAppeared)
        .onDisappear(perform: stats.moduleDisappeared)
    }

    private var cpuTile: some View {
        NotchStatTile(title: "CPU", symbol: "cpu", value: stats.cpu.map(SystemFormat.percent) ?? "–",
                      detail: "All cores", spokenValue: stats.cpu.map { "\(SystemFormat.percent($0)) in use" }) {
            NotchSparkline(values: stats.cpuHistory.values, ceiling: 1, color: JColor.focus)
        }
    }

    private var memoryTile: some View {
        let value = stats.memoryUsed.flatMap { used in stats.memoryTotal.map { SystemFormat.used(used, of: $0) } }
        let color: Color = switch stats.pressure {
        case .normal: JColor.complete
        case .warning: JColor.caution
        case .critical: JColor.overdue
        }
        return NotchStatTile(title: "Memory", symbol: "memorychip", value: value ?? "–",
                             detail: "Pressure: \(stats.pressure.rawValue)", detailTint: stats.pressure == .normal ? nil : color,
                             spokenValue: value.map { "\($0) used, pressure \(stats.pressure.rawValue)" }) {
            NotchSparkline(values: stats.memoryHistory.values, ceiling: 1, color: color)
        }
    }

    private var networkTile: some View {
        let down = stats.network.map { SystemFormat.rate($0.down) }
        let up = stats.network.map { SystemFormat.rate($0.up) }
        return NotchStatTile(title: "Network", symbol: "arrow.up.arrow.down", value: down.map { "↓ \($0)" } ?? "–",
                             detail: up.map { "↑ \($0)" } ?? "Measuring…",
                             spokenValue: down.flatMap { down in up.map { "\(down) down, \($0) up" } }) {
            let ceiling = max(1, (stats.downHistory.values + stats.upHistory.values).max() ?? 1)
            ZStack {
                NotchSparkline(values: stats.upHistory.values, ceiling: ceiling, color: .gray, filled: false)
                NotchSparkline(values: stats.downHistory.values, ceiling: ceiling, color: JColor.accent)
            }
        }
    }

    @ViewBuilder private var batteryTile: some View {
        if let battery = stats.battery {
            let low = battery.percent <= 20 && battery.source == .battery
            let symbol = battery.charging ? "battery.100percent.bolt"
                : battery.percent >= 88 ? "battery.100percent" : battery.percent >= 63 ? "battery.75percent"
                : battery.percent >= 38 ? "battery.50percent" : battery.percent >= 13 ? "battery.25percent" : "battery.0percent"
            let health = battery.condition ?? battery.health.map { "Health: \($0)" }
            let power = battery.powerSummary
            // A condition such as "Check Battery" outranks the power line; otherwise power, then health.
            let second = battery.condition ?? power ?? health
            NotchStatTile(title: "Battery", symbol: symbol, symbolTint: low ? JColor.overdue : battery.charging ? JColor.complete : nil,
                          value: "\(battery.percent)%", detail: SystemFormat.batteryTime(battery), secondDetail: second,
                          spokenValue: "\(battery.percent) percent, \(SystemFormat.battery(battery))"
                              + (power.map { ", \($0)" } ?? "") + (health.map { ", \($0)" } ?? "")) { EmptyView() }
                .help([power, health].compactMap { $0 }.joined(separator: "\n"))
        } else {
            NotchStatTile(title: "Power", symbol: "powerplug", value: "Adapter", detail: "No battery",
                          spokenValue: "On power adapter, no battery") { EmptyView() }
        }
    }

    private var diskTile: some View {
        let free = stats.disk.map { SystemFormat.bytes($0.free) }
        let total = stats.disk.map { SystemFormat.bytes($0.total) }
        return NotchStatTile(title: "Startup disk", symbol: "internaldrive", value: free.map { "\($0) free" } ?? "–",
                             detail: total.map { "of \($0)" } ?? "Unavailable",
                             spokenValue: free.flatMap { free in total.map { "\(free) free of \($0)" } }) {
            if let disk = stats.disk, disk.total > 0 {
                NotchUsageBar(fraction: 1 - disk.free / disk.total)
            }
        }
    }

    private var thermalTile: some View {
        let state = SystemFormat.thermal(stats.thermal)
        let tint: Color? = switch stats.thermal {
        case 2: JColor.attention
        case 3: JColor.overdue
        default: nil
        }
        return NotchStatTile(title: "Thermal", symbol: "thermometer.medium", symbolTint: tint, value: state,
                             detail: stats.thermal >= 2 ? "macOS may slow things down" : "No throttling",
                             spokenValue: "Thermal state \(state)") { EmptyView() }
    }
}

/// The five busiest processes by CPU since the last reading and the five holding the most memory. Reading starts when
/// this view appears and stops when it goes, at the module's 2-second cadence.
private struct NotchProcessesView: View {
    let stats: SystemStats

    var body: some View {
        HStack(alignment: .top, spacing: JSpace.s) {
            column(title: "CPU", symbol: "cpu", rows: stats.topCPU, measuring: !stats.processesMeasured,
                   value: { TopProcesses.percent($0.cpu) },
                   share: { min(1, $0.cpu) },
                   spoken: { "\(TopProcesses.percent($0.cpu)) of one core" },
                   color: JColor.focus)
            column(title: "Memory", symbol: "memorychip", rows: stats.topMemory, measuring: stats.topMemory.isEmpty,
                   value: { SystemFormat.bytes(Double($0.residentBytes)) },
                   share: { row in
                       let total = stats.memoryTotal ?? 0
                       return total > 0 ? min(1, Double(row.residentBytes) / total) : 0
                   },
                   spoken: { SystemFormat.bytes(Double($0.residentBytes)) },
                   color: JColor.complete)
        }
        .onAppear(perform: stats.processesAppeared)
        .onDisappear(perform: stats.processesDisappeared)
    }

    private func column(title: String, symbol: String, rows: [ProcessUsage], measuring: Bool,
                        value: @escaping (ProcessUsage) -> String, share: @escaping (ProcessUsage) -> Double,
                        spoken: @escaping (ProcessUsage) -> String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(title, systemImage: symbol)
                .font(JFont.caption.weight(.medium)).foregroundStyle(.notchSecondary)
                .labelStyle(NotchStatLabelStyle(tint: nil))
                .accessibilityAddTraits(.isHeader)
            if rows.isEmpty {
                Text(measuring ? "Measuring…" : "Nothing busy").font(JFont.caption).foregroundStyle(.notchTertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                ForEach(rows) { row in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: JSpace.xs) {
                            Text(row.name).font(.system(size: 12)).foregroundStyle(.notchPrimary)
                                .lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: JSpace.xs)
                            Text(value(row)).font(.system(size: 11, weight: .medium)).monospacedDigit()
                                .foregroundStyle(.notchSecondary).lineLimit(1).fixedSize()
                        }
                        GeometryReader { proxy in
                            ZStack(alignment: .leading) {
                                Capsule().fill(.notchHairline)
                                Capsule().fill(color.opacity(0.85))
                                    .frame(width: max(2, proxy.size.width * share(row)))
                            }
                        }
                        .frame(height: 3)
                        .accessibilityHidden(true)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(row.name)
                    .accessibilityValue(spoken(row))
                }
                Spacer(minLength: 0)
            }
        }
        .padding(JSpace.s + 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .notchCard()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title == "CPU" ? "Busiest processes" : "Largest processes")
    }
}

/// One reading: a title row, the value, a detail line and an optional chart.
private struct NotchStatTile<Chart: View>: View {
    let title: String
    let symbol: String
    var symbolTint: Color?
    let value: String
    let detail: String
    var detailTint: Color?
    var secondDetail: String?
    let spokenValue: String?
    @ViewBuilder let chart: () -> Chart

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(title, systemImage: symbol)
                .font(JFont.caption.weight(.medium))
                .foregroundStyle(.notchSecondary)
                .labelStyle(NotchStatLabelStyle(tint: symbolTint))
            Text(value).font(.system(.callout, design: .rounded, weight: .semibold)).monospacedDigit()
                .foregroundStyle(.notchPrimary).lineLimit(1).minimumScaleFactor(0.75)
            Text(detail).font(JFont.caption)
                .foregroundStyle(detailTint.map(AnyShapeStyle.init) ?? AnyShapeStyle(NotchTone.notchSecondary))
                .lineLimit(1).minimumScaleFactor(0.8)
            if let secondDetail {
                Text(secondDetail).font(JFont.caption).foregroundStyle(.notchTertiary).lineLimit(1)
            }
            Spacer(minLength: 0)
            chart().frame(height: 16)
        }
        .padding(JSpace.s + 2)
        .frame(maxWidth: .infinity, minHeight: 76, alignment: .topLeading)
        .notchCard()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(spokenValue ?? "Unavailable")
    }
}

private struct NotchStatLabelStyle: LabelStyle {
    let tint: Color?

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: JSpace.xs) {
            configuration.icon.foregroundStyle(tint.map(AnyShapeStyle.init) ?? AnyShapeStyle(NotchTone.notchSecondary))
            configuration.title
        }
    }
}

/// A line of the last samples, oldest at the left. A flat line until two samples exist.
struct NotchSparkline: View {
    let values: [Double]
    let ceiling: Double
    let color: Color
    var filled = true
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        GeometryReader { proxy in
            let points = points(in: proxy.size)
            ZStack {
                if filled, points.count > 1 {
                    Path { path in
                        path.move(to: CGPoint(x: points[0].x, y: proxy.size.height))
                        points.forEach { path.addLine(to: $0) }
                        path.addLine(to: CGPoint(x: points[points.count - 1].x, y: proxy.size.height))
                        path.closeSubpath()
                    }
                    .fill(color.opacity(0.18))
                }
                Path { path in
                    guard let first = points.first else { return }
                    path.move(to: first)
                    points.dropFirst().forEach { path.addLine(to: $0) }
                }
                .stroke(color, style: StrokeStyle(lineWidth: contrast == .increased ? 2 : 1.25, lineCap: .round,
                                                  lineJoin: .round))
            }
        }
        .accessibilityHidden(true)
    }

    /// Spread across the full width for a full history, right-aligned while it fills.
    private func points(in size: CGSize) -> [CGPoint] {
        guard !values.isEmpty, ceiling > 0 else { return [] }
        let step = size.width / CGFloat(max(1, SystemStats.historyLength - 1))
        let start = size.width - step * CGFloat(values.count - 1)
        return values.enumerated().map { index, value in
            CGPoint(x: start + step * CGFloat(index),
                    y: size.height - size.height * CGFloat(min(1, max(0, value / ceiling))))
        }
    }
}

/// The startup volume's used share.
private struct NotchUsageBar: View {
    let fraction: Double

    var body: some View {
        VStack {
            Spacer(minLength: 0)
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(.notchHairline)
                    Capsule().fill(fraction > 0.9 ? JColor.attention : JColor.accent)
                        .frame(width: proxy.size.width * min(1, max(0, fraction)))
                }
            }
            .frame(height: 4)
        }
        .accessibilityHidden(true)
    }
}
