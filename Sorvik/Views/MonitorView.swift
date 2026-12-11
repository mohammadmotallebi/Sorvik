import Charts
import SorvikCore
import SwiftUI

/// The Monitor section: live CPU, memory, GPU, network and disk use, and which apps use the most.
/// Measures once a second, only while it's open.
struct MonitorView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let model = state.monitor
        VStack(spacing: 0) {
            header(model)
            Divider()
            if let sample = model.latest {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 330), spacing: 16)], spacing: 16) {
                            cpuCard(sample, model: model)
                            memoryCard(sample, model: model)
                            gpuCard(sample, model: model)
                            ioCard(sample, model: model)
                        }
                        appsCard(model)
                    }
                    .padding(20)
                }
                Divider()
                SectionFootnote(text: "Updates every second while this section is open. CPU for an app is a share of one core, so busy apps can pass 100%.")
            } else {
                SectionEmptyState(symbol: "gauge.with.dots.needle.67percent", color: .red, title: "Measuring…",
                                  message: "Shows how busy your CPU, memory and GPU are, right now and over the last minute.",
                                  isBusy: true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("Monitor")
        .onAppear { model.start() }
        .onDisappear { model.stop() }
    }

    // MARK: Header

    private func header(_ model: MonitorModel) -> some View {
        @Bindable var model = model
        var chips: [CountChip] = []
        if let s = model.latest {
            chips.append(CountChip(symbol: "cpu", text: "CPU \(Self.percent(s.cpu.total))", color: Self.loadColor(s.cpu.total)))
            chips.append(CountChip(symbol: "memorychip", text: "Memory \(Self.bytes(s.memory.used)) of \(Self.bytes(s.memory.total))",
                                   color: Self.pressureColor(s.memory.pressure)))
            if let gpu = s.gpu {
                chips.append(CountChip(symbol: "square.stack.3d.up.fill", text: "GPU \(Self.percent(gpu.utilization))", color: Self.loadColor(gpu.utilization)))
            }
        }
        return SectionHeader(title: "Monitor", subtitle: "How hard your Mac is working right now.",
                             symbol: "gauge.with.dots.needle.67percent", color: .red, chips: chips) {
            Toggle("Hide macOS", isOn: $model.hideSystem)
                .toggleStyle(.switch)
                .controlSize(.small)
                .help("Hide macOS's own services from the app list")
        }
    }

    // MARK: Cards

    private func cpuCard(_ s: MonitorSample, model: MonitorModel) -> some View {
        MonitorCard(title: "CPU", symbol: "cpu", color: .blue,
                    value: Self.percent(s.cpu.total),
                    detail: "User \(Self.percent(s.cpu.user)) · System \(Self.percent(s.cpu.system))") {
            HistoryChart(series: [("CPU", .blue, model.samples.map(\.cpu.total))], maxY: 1, percent: true)
            CoreBars(cores: s.cpu.cores, efficiency: model.hardware.efficiencyCores ?? 0)
            if let p = model.hardware.performanceCores, let e = model.hardware.efficiencyCores {
                Text("\(p) performance and \(e) efficiency cores").font(.caption).foregroundStyle(.secondary)
            } else {
                Text("\(model.hardware.logicalCores) cores").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func memoryCard(_ s: MonitorSample, model: MonitorModel) -> some View {
        let m = s.memory
        return MonitorCard(title: "Memory", symbol: "memorychip", color: .green,
                           value: Self.bytes(m.used), detail: "used of \(Self.bytes(m.total))",
                           badge: (Self.pressureText(m.pressure), Self.pressureColor(m.pressure))) {
            HistoryChart(series: [("Used", .green, model.samples.map(\.memory.fraction))], maxY: 1, percent: true)
            MemoryBar(memory: m)
            if m.swapUsed > 0 {
                Text("Swap: \(Self.bytes(m.swapUsed)) moved to disk").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func gpuCard(_ s: MonitorSample, model: MonitorModel) -> some View {
        MonitorCard(title: "GPU", symbol: "square.stack.3d.up.fill", color: .purple,
                    value: s.gpu.map { Self.percent($0.utilization) } ?? "–",
                    detail: s.gpu?.memoryInUse.map { "Using \(Self.bytes($0)) of memory" } ?? (s.gpu == nil ? "macOS doesn't report this GPU" : "")) {
            HistoryChart(series: [("GPU", .purple, model.samples.map { $0.gpu?.utilization ?? 0 })], maxY: 1, percent: true)
        }
    }

    private func ioCard(_ s: MonitorSample, model: MonitorModel) -> some View {
        let r = s.rates
        let peak = model.samples.map { max($0.rates.netIn, $0.rates.netOut) }.max() ?? 0
        return MonitorCard(title: "Network & Disk", symbol: "arrow.up.arrow.down", color: .orange,
                           value: "↓ \(Self.rate(r.netIn))", detail: "↑ \(Self.rate(r.netOut))") {
            HistoryChart(series: [("Download", .orange, model.samples.map(\.rates.netIn)),
                                  ("Upload", .pink, model.samples.map(\.rates.netOut))],
                         maxY: max(peak * 1.15, 1024), percent: false)
            HStack(spacing: 16) {
                legend("Download", .orange)
                legend("Upload", .pink)
                Spacer()
                Label("Read \(Self.rate(r.diskRead))", systemImage: "internaldrive").font(.caption).monospacedDigit()
                Label("Write \(Self.rate(r.diskWrite))", systemImage: "square.and.pencil").font(.caption).monospacedDigit()
            }
            .foregroundStyle(.secondary)
        }
    }

    private func appsCard(_ model: MonitorModel) -> some View {
        @Bindable var model = model
        let apps = model.topApps
        let top = model.sort == .cpu ? max(apps.first?.cpu ?? 1, 1) : Double(max(apps.first?.memory ?? 1, 1))
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Busiest apps").font(.title3.weight(.semibold))
                    Text("Each app with its helper processes added up.").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Picker("Sort by", selection: $model.sort) {
                    ForEach(MonitorModel.AppSort.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 160)
            }
            .padding(.horizontal, 4)
            VStack(alignment: .leading, spacing: 0) {
                if apps.isEmpty {
                    Text(model.apps.isEmpty ? "Reading apps…" : "Nothing busy right now.")
                        .font(.callout).foregroundStyle(.secondary).padding(14)
                }
                ForEach(Array(apps.enumerated()), id: \.element.id) { index, app in
                    if index > 0 { Divider().padding(.leading, 50) }
                    AppUsageRow(app: app, model: model,
                                fraction: model.sort == .cpu ? app.cpu / top : Double(app.memory) / top)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard(radius: 16)
        }
    }

    private func legend(_ title: String, _ color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(title).font(.caption)
        }
    }

    // MARK: Formatting

    static func percent(_ value: Double) -> String { "\(Int((value * 100).rounded()))%" }

    static func bytes(_ value: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: value), countStyle: .memory)
    }

    static func rate(_ perSecond: Double) -> String {
        perSecond < 1024 ? "0 KB/s" : ByteCountFormatter.string(fromByteCount: Int64(perSecond), countStyle: .file) + "/s"
    }

    static func loadColor(_ value: Double) -> Color { value >= 0.85 ? .red : value >= 0.6 ? .orange : .green }

    static func pressureText(_ p: MemoryPressure) -> String {
        switch p {
        case .normal: "Pressure normal"
        case .warning: "Pressure high"
        case .critical: "Pressure critical"
        }
    }

    static func pressureColor(_ p: MemoryPressure) -> Color {
        switch p {
        case .normal: .green
        case .warning: .orange
        case .critical: .red
        }
    }
}

/// A card with a title, a big number, and whatever goes under it.
private struct MonitorCard<Content: View>: View {
    let title: String
    let symbol: String
    let color: Color
    let value: String
    let detail: String
    var badge: (String, Color)?
    @ViewBuilder var content: Content

    init(title: String, symbol: String, color: Color, value: String, detail: String, badge: (String, Color)? = nil,
         @ViewBuilder content: () -> Content) {
        self.title = title
        self.symbol = symbol
        self.color = color
        self.value = value
        self.detail = detail
        self.badge = badge
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                IconTile(symbol: symbol, color: color, size: 28)
                Text(title).font(.headline)
                Spacer()
                if let badge {
                    Text(badge.0)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(badge.1.opacity(0.15), in: Capsule())
                        .foregroundStyle(badge.1)
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(value)
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                Text(detail).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(radius: 16)
    }
}

/// The last minute as a filled line. Newest on the right.
private struct HistoryChart: View {
    let series: [(name: String, color: Color, values: [Double])]
    let maxY: Double
    let percent: Bool

    var body: some View {
        let length = MonitorModel.historyLength
        Chart {
            ForEach(series, id: \.name) { s in
                let offset = length - s.values.count
                ForEach(Array(s.values.enumerated()), id: \.offset) { index, value in
                    AreaMark(x: .value("Second", offset + index), y: .value(s.name, min(value, maxY)),
                             series: .value("Series", s.name), stacking: .unstacked)
                        .foregroundStyle(s.color.opacity(series.count > 1 ? 0.12 : 0.2).gradient)
                        .interpolationMethod(.monotone)
                    LineMark(x: .value("Second", offset + index), y: .value(s.name, min(value, maxY)),
                             series: .value("Series", s.name))
                        .foregroundStyle(s.color)
                        .lineStyle(StrokeStyle(lineWidth: 1.5))
                        .interpolationMethod(.monotone)
                }
            }
        }
        .chartXScale(domain: 0...(length - 1))
        .chartYScale(domain: 0...maxY)
        .chartXAxis(.hidden)
        .chartYAxis {
            AxisMarks(position: .trailing, values: [0, maxY / 2, maxY]) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                AxisValueLabel {
                    if let v = value.as(Double.self) {
                        Text(percent ? MonitorView.percent(v) : MonitorView.rate(v)).font(.caption2)
                    }
                }
            }
        }
        .animation(.linear(duration: 0.3), value: series.first?.values.count)
        .frame(height: 90)
    }
}

/// One small bar per core. Efficiency cores come first on Apple silicon.
private struct CoreBars: View {
    let cores: [Double]
    let efficiency: Int

    var body: some View {
        HStack(alignment: .bottom, spacing: 3) {
            ForEach(Array(cores.enumerated()), id: \.offset) { index, load in
                VStack(spacing: 2) {
                    GeometryReader { geo in
                        ZStack(alignment: .bottom) {
                            RoundedRectangle(cornerRadius: 2).fill(.quaternary)
                            RoundedRectangle(cornerRadius: 2)
                                .fill(MonitorView.loadColor(load).gradient)
                                .frame(height: max(2, geo.size.height * load))
                        }
                    }
                    .frame(height: 34)
                    Text(index < efficiency ? "E" : "P").font(.system(size: 8)).foregroundStyle(.tertiary)
                }
                .help("Core \(index + 1)\(index < efficiency ? " (efficiency)" : ""): \(MonitorView.percent(load))")
            }
        }
        .animation(.easeOut(duration: 0.3), value: cores)
    }
}

/// Used memory split into its parts, plus free.
private struct MemoryBar: View {
    let memory: MemoryUsage

    var body: some View {
        let parts: [(String, UInt64, Color)] = [
            ("App", memory.app, .green), ("Wired", memory.wired, .orange), ("Compressed", memory.compressed, .purple),
            ("Cached files", memory.cached, .blue), ("Free", memory.free, .gray.opacity(0.35)),
        ]
        let total = Double(max(memory.total, 1))
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geo in
                HStack(spacing: 1) {
                    ForEach(parts, id: \.0) { part in
                        Rectangle().fill(part.2).frame(width: geo.size.width * Double(part.1) / total)
                    }
                }
                .clipShape(Capsule())
            }
            .frame(height: 8)
            HStack(spacing: 10) {
                ForEach(parts, id: \.0) { part in
                    HStack(spacing: 4) {
                        Circle().fill(part.2).frame(width: 7, height: 7)
                        Text("\(part.0) \(MonitorView.bytes(part.1))").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .help(Self.hint(part.0))
                }
            }
        }
    }

    static func hint(_ name: String) -> String {
        switch name {
        case "App": "Memory your apps are using"
        case "Wired": "Memory macOS itself needs and can't free"
        case "Compressed": "Memory squeezed to make room"
        case "Cached files": "Recently used files kept in memory. Apps get it back when they need it"
        default: "Not used at all"
        }
    }
}

private struct AppUsageRow: View {
    let app: AppUsage
    let model: MonitorModel
    let fraction: Double

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let path = app.path {
                    Image(nsImage: model.icon(for: path)).resizable()
                } else {
                    Image(systemName: app.isSystem ? "gearshape.fill" : "questionmark.app.dashed").resizable().scaledToFit()
                        .padding(3).foregroundStyle(.secondary)
                }
            }
            .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(app.name).font(.body.weight(.medium)).lineLimit(1)
                    if app.isSystem {
                        Text("macOS")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Color.secondary.opacity(0.15), in: Capsule())
                            .foregroundStyle(.secondary)
                    }
                    if app.pids.count > 1 {
                        Text("\(app.pids.count) processes").font(.caption).foregroundStyle(.tertiary)
                    }
                }
                GeometryReader { geo in
                    Capsule().fill(.quaternary)
                        .overlay(alignment: .leading) {
                            Capsule().fill((model.sort == .cpu ? Color.blue : Color.green).gradient)
                                .frame(width: max(4, geo.size.width * min(1, fraction)))
                        }
                }
                .frame(height: 5)
                .frame(maxWidth: 300)
            }
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 1) {
                Text(String(format: "%.1f%%", app.cpu))
                    .font(model.sort == .cpu ? .callout.weight(.semibold) : .caption)
                    .foregroundStyle(model.sort == .cpu ? .primary : .secondary)
                Text(MonitorView.bytes(app.memory))
                    .font(model.sort == .memory ? .callout.weight(.semibold) : .caption)
                    .foregroundStyle(model.sort == .memory ? .primary : .secondary)
            }
            .monospacedDigit()
            .frame(minWidth: 70, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .contentShape(Rectangle())
        .help(app.path ?? app.name)
        .contextMenu {
            if app.path != nil { Button("Reveal in Finder") { model.reveal(app) } }
            Button("Copy Process IDs") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(app.pids.map(String.init).joined(separator: " "), forType: .string)
            }
        }
    }
}
