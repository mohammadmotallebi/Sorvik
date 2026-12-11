import AppKit
import SorvikCore
import Observation

/// State for the Monitor section: live CPU, memory, GPU, network and disk use, and the busiest apps.
/// Only measures while the section is open. Read-only.
@MainActor
@Observable
final class MonitorModel {
    enum AppSort: String, CaseIterable, Identifiable {
        case cpu = "CPU", memory = "Memory"
        var id: String { rawValue }
    }

    /// Seconds of history the charts show.
    static let historyLength = 60

    private(set) var samples: [MonitorSample] = []
    private(set) var apps: [AppUsage] = []
    let hardware = MonitorHardware.read()
    var sort: AppSort = .cpu
    var hideSystem = false

    var latest: MonitorSample? { samples.last }

    @ObservationIgnored private let monitor = SystemMonitor()
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var primed = false
    @ObservationIgnored private var iconCache: [String: NSImage] = [:]

    func start() {
        guard task == nil else { return }
        // a fresh chart each time; the old one would jump across the time the section was closed
        samples = []
        primed = false
        task = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                guard let self else { return }
                let sample = await monitor.sample()
                append(sample)
                // ps is a bit heavier, so apps update every 3 seconds
                if tick % 3 == 0 {
                    let apps = await AppUsageReader().read()
                    if !Task.isCancelled { self.apps = apps }
                }
                tick += 1
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    private func append(_ sample: MonitorSample) {
        // the very first reading has nothing to compare with, so its CPU and speeds are 0
        guard primed else { primed = true; return }
        samples.append(sample)
        if samples.count > Self.historyLength { samples.removeFirst(samples.count - Self.historyLength) }
    }

    var topApps: [AppUsage] {
        let list = hideSystem ? apps.filter { !$0.isSystem } : apps
        switch sort {
        case .cpu: return list.sorted { $0.cpu > $1.cpu }.prefix(12).filter { $0.cpu >= 0.1 }
        case .memory: return Array(list.sorted { $0.memory > $1.memory }.prefix(12))
        }
    }

    func reveal(_ app: AppUsage) {
        guard let path = app.path else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func icon(for path: String) -> NSImage {
        if let icon = iconCache[path] { return icon }
        let icon = NSWorkspace.shared.icon(forFile: path)
        iconCache[path] = icon
        return icon
    }
}
