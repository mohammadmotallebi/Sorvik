import Foundation

/// CPU and memory of one app, all its helper processes added up.
public struct AppUsage: Identifiable, Hashable, Sendable {
    /// The app bundle or program path, or "pid:N" when the path can't be read.
    public var id: String
    public var name: String
    public var path: String?
    public var pids: [Int32]
    public var isSystem: Bool
    /// Percent of one core, so a busy app can go over 100.
    public var cpu: Double
    /// Resident memory in bytes.
    public var memory: UInt64

    public init(id: String, name: String, path: String?, pids: [Int32], isSystem: Bool, cpu: Double, memory: UInt64) {
        self.id = id
        self.name = name
        self.path = path
        self.pids = pids
        self.isSystem = isSystem
        self.cpu = cpu
        self.memory = memory
    }
}

/// One line of `ps -axo pid=,pcpu=,rss=`.
struct PSLine: Hashable, Sendable {
    var pid: Int32
    var cpu: Double
    /// Kilobytes.
    var rss: UInt64

    static func parse(_ text: String) -> [PSLine] {
        text.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count >= 3, let pid = Int32(parts[0]), let cpu = Double(parts[1]), let rss = UInt64(parts[2]) else { return nil }
            return PSLine(pid: pid, cpu: cpu, rss: rss)
        }
    }
}

/// Which apps use the most CPU and memory. Uses `ps` because it can read every process without admin.
/// Read-only: it never quits or slows anything.
public struct AppUsageReader: Sendable {
    public typealias Runner = @Sendable (String, [String]) async -> PostureCommandOutput?

    var run: Runner
    var processes: any ProcessListing
    var responsible: @Sendable (Int32) -> Int32?

    public init(run: @escaping Runner = SecurityPosture.systemRunner,
                processes: any ProcessListing = SystemProcessList(),
                responsible: @escaping @Sendable (Int32) -> Int32? = BatteryScanner.systemResponsible) {
        self.run = run
        self.processes = processes
        self.responsible = responsible
    }

    public func read() async -> [AppUsage] {
        guard let output = await run("/bin/ps", ["-axo", "pid=,pcpu=,rss="]), output.exitCode == 0 else { return [] }
        return group(PSLine.parse(output.text))
    }

    func group(_ lines: [PSLine]) -> [AppUsage] {
        let live = Dictionary(processes.runningProcesses().map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        var groups: [String: AppUsage] = [:]
        for line in lines {
            // ps itself has already quit by now.
            guard var process = live[line.pid] else { continue }
            // a macOS helper started for an app (a VM, a web view) counts for that app
            if let path = process.path, ProcessScanner.isSealedSystemPath(path), process.uid != 0,
               let owner = responsible(line.pid), owner != line.pid, let ownerProcess = live[owner],
               let ownerPath = ownerProcess.path, !ProcessScanner.isSealedSystemPath(ownerPath) {
                process = ownerProcess
            }
            let unit = process.path.map { PersistenceScanner.enclosingApp(of: $0)?.path ?? $0 }
            let key = unit ?? "pid:\(line.pid)"
            if groups[key] == nil {
                let isSystem = unit.map(ProcessScanner.isSealedSystemPath) ?? (process.uid == 0)
                var name = unit.map(NetworkScanner.displayName) ?? process.name
                // some tools live in a file named after their version, e.g. ".../versions/2.1.3"
                if !name.contains(where: \.isLetter) { name = process.name }
                groups[key] = AppUsage(id: key, name: name, path: unit,
                                       pids: [], isSystem: isSystem, cpu: 0, memory: 0)
            }
            groups[key]!.pids.append(line.pid)
            groups[key]!.cpu += line.cpu
            groups[key]!.memory += line.rss * 1024
        }
        return Array(groups.values)
    }
}
