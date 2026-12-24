import Darwin
import Foundation

/// The facts that tell one process from another, even after macOS reuses its ID.
public struct ProcessIdentity: Hashable, Sendable {
    public var pid: Int32
    public var parentPID: Int32
    public var uid: UInt32
    /// Microseconds since 1970.
    public var startedAt: UInt64
    public var path: String?

    public init(pid: Int32, parentPID: Int32, uid: UInt32, startedAt: UInt64, path: String?) {
        self.pid = pid
        self.parentPID = parentPID
        self.uid = uid
        self.startedAt = startedAt
        self.path = path
    }

    /// nil when the process is gone (or a zombie), or belongs to someone macOS won't let us look at.
    public static func read(_ pid: Int32) -> ProcessIdentity? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_status != UInt32(SZOMB) else { return nil }
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let hasPath = proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0
        return ProcessIdentity(pid: pid, parentPID: Int32(info.pbi_ppid), uid: info.pbi_uid,
                               startedAt: info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec,
                               path: hasPath ? String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self) : nil)
    }

    /// The folder a process works in.
    public static func workingFolder(_ pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return path.isEmpty ? nil : path
    }
}

/// Why Sorvik won't stop the program on a port.
public enum PortStopBlock: Hashable, Sendable {
    case system, otherUser, sorvik, unknown

    public var reason: String {
        switch self {
        case .system: "This is part of macOS, so Sorvik won't stop it."
        case .otherUser: "It was started by another user or an administrator, so Sorvik can't stop it."
        case .sorvik: "This is Sorvik itself."
        case .unknown: "Sorvik couldn't tell which program this is, so it won't stop it."
        }
    }
}

/// One port that a program is listening on.
public struct PortEntry: Identifiable, Hashable, Sendable {
    public var id: String { "\(proto)|\(port)|\(pid)" }
    /// "TCP" or "UDP".
    public var proto: String
    public var port: Int
    public var addresses: [String]
    /// The process to stop: the topmost one when several share the port.
    public var pid: Int32
    /// How many processes share the port.
    public var processCount: Int
    public var name: String
    /// The app this program belongs to, when it isn't the app itself.
    public var partOf: String?
    public var identity: ProcessIdentity?
    /// The program file. For one replaced since it started (an update), where it was started from.
    public var path: String?
    /// The program file was replaced or deleted after it started.
    public var fileReplaced: Bool
    public var folder: String?
    /// Part of macOS and started by macOS.
    public var isSystem: Bool
    /// The launchd job that keeps it running, if there is one.
    public var job: String?
    public var block: PortStopBlock?

    public var fileName: String? { path.map { ($0 as NSString).lastPathComponent } }
    /// Reachable from other computers, unless a firewall blocks it.
    public var openToOthers: Bool { addresses.contains { NetworkScope.of($0) != .thisMac } }
    /// What usually runs on this port. A guess from the number alone.
    public var usualService: String? { Self.usualServices[port] }
    public var isHomebrewService: Bool { job?.hasPrefix("homebrew.mxcl.") == true }

    /// The host to use from this Mac.
    var host: String {
        if addresses.contains(where: { ["*", "0.0.0.0", "::"].contains($0) || NetworkScope.of($0) == .thisMac }) { return "localhost" }
        guard let address = addresses.first else { return "localhost" }
        return address.contains(":") ? "[\(address)]" : address
    }
    public var address: String { "\(host):\(port)" }
    /// The page to open in a browser; nil for UDP.
    public var webURL: URL? {
        guard proto == "TCP" else { return nil }
        return URL(string: "\([443, 8443].contains(port) ? "https" : "http")://\(address)")
    }

    static let usualServices: [Int: String] = [
        21: "FTP", 22: "SSH", 25: "Mail", 53: "DNS", 80: "Web", 88: "Kerberos", 443: "Web (HTTPS)", 445: "File Sharing", 548: "File Sharing",
        631: "Printing", 1433: "SQL Server", 1521: "Oracle", 2181: "ZooKeeper", 3000: "Dev server", 3306: "MySQL", 4200: "Angular",
        5000: "AirPlay or dev server", 5173: "Vite", 5353: "Bonjour", 5432: "PostgreSQL", 5672: "RabbitMQ", 5900: "Screen Sharing",
        6379: "Redis", 7000: "AirPlay", 8000: "Dev server", 8080: "Web", 8443: "Web (HTTPS)", 8888: "Jupyter", 9092: "Kafka",
        9200: "Elasticsearch", 11211: "Memcached", 11434: "Ollama", 27017: "MongoDB",
    ]

    /// Matches part of a port number, or part of a name, folder or service. An exact process ID matches too.
    public func matches(_ search: String) -> Bool {
        let text = search.trimmingCharacters(in: .whitespaces)
        if text.isEmpty { return true }
        if let number = Int(text) { return String(port).contains(text) || Int(pid) == number }
        return [name, partOf, fileName, folder, usualService, proto].contains { $0?.localizedCaseInsensitiveContains(text) == true }
    }
}

public struct PortList: Sendable {
    public var entries: [PortEntry]
    public var takenAt: Date
    public var problem: String?

    public init(entries: [PortEntry], takenAt: Date = Date(), problem: String? = nil) {
        self.entries = entries
        self.takenAt = takenAt
        self.problem = problem
    }

    /// What to show. A search looks through everything, so a port is never "missing" because of a filter.
    public func shown(search: String, openOnly: Bool, hideSystem: Bool, hideUDP: Bool) -> [PortEntry] {
        let text = search.trimmingCharacters(in: .whitespaces)
        if text.isEmpty {
            return entries.filter { (!openOnly || $0.openToOthers) && (!hideSystem || !$0.isSystem) && (!hideUDP || $0.proto != "UDP") }
        }
        let found = entries.filter { $0.matches(text) }
        guard let number = Int(text) else { return found }
        return found.filter { $0.port == number } + found.filter { $0.port != number }
    }

    /// The other ports that close along with this one.
    public func otherPorts(of entry: PortEntry) -> [Int] {
        Set(entries.filter { $0.pid == entry.pid && $0.port != entry.port }.map(\.port)).sorted()
    }
}

/// Lists the ports programs are listening on. Read-only, and never goes online.
public struct PortScanner: Sendable {
    public typealias Launchctl = @Sendable () async -> String?

    var runLsof: NetworkScanner.LsofRunner
    var runLaunchctl: Launchctl
    var identify: @Sendable (Int32) -> ProcessIdentity?
    /// Paths and owners of processes `identify` can't read, such as root's.
    var processes: any ProcessListing
    var folder: @Sendable (Int32) -> String?
    var ownUID: UInt32
    var ownPID: Int32

    public init(runLsof: @escaping NetworkScanner.LsofRunner = NetworkScanner.systemLsof,
                runLaunchctl: @escaping Launchctl = { await SecurityPosture.systemRunner("/bin/launchctl", ["list"])?.text },
                identify: @escaping @Sendable (Int32) -> ProcessIdentity? = { ProcessIdentity.read($0) },
                processes: any ProcessListing = SystemProcessList(),
                folder: @escaping @Sendable (Int32) -> String? = { ProcessIdentity.workingFolder($0) },
                ownUID: UInt32 = getuid(), ownPID: Int32 = getpid()) {
        self.runLsof = runLsof
        self.runLaunchctl = runLaunchctl
        self.identify = identify
        self.processes = processes
        self.folder = folder
        self.ownUID = ownUID
        self.ownPID = ownPID
    }

    public func run() async -> PortList {
        async let jobsText = runLaunchctl()
        guard let output = await runLsof() else { return PortList(entries: [], problem: "Sorvik couldn't run lsof.") }
        let sockets = NetworkSocket.parse(lsof: output.text)
        // lsof exits 1 when it finds nothing
        if sockets.isEmpty, output.exitCode > 1 {
            return PortList(entries: [], problem: output.text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return PortList(entries: entries(from: sockets, jobs: Self.jobs(fromLaunchctl: await jobsText ?? "")))
    }

    /// PID to label. Apps opened by the user show up as "application.…" and aren't restarted by launchd.
    static func jobs(fromLaunchctl text: String) -> [Int32: String] {
        var result: [Int32: String] = [:]
        for line in text.split(separator: "\n") {
            let fields = line.split(separator: "\t")
            guard fields.count == 3, let pid = Int32(fields[0]), !fields[2].hasPrefix("application.") else { continue }
            result[pid] = String(fields[2])
        }
        return result
    }

    func entries(from sockets: [NetworkSocket], jobs: [Int32: String]) -> [PortEntry] {
        struct Key: Hashable { var proto: String; var port: Int }
        var byPort: [Key: [NetworkSocket]] = [:]
        for socket in sockets where socket.isListening {
            guard let port = Int(socket.localPort) else { continue }
            byPort[Key(proto: socket.proto, port: port), default: []].append(socket)
        }
        let live = Dictionary(processes.runningProcesses().map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })

        var result: [PortEntry] = []
        for (key, sockets) in byPort {
            let holders = Set(sockets.map(\.pid))
            // nginx, php-fpm and node clusters share one port: stopping a worker only makes the parent start a new one
            let owners = Dictionary(grouping: sockets) { owner(of: $0.pid, holders: holders, live: live) }
            for (pid, group) in owners {
                result.append(entry(key.proto, key.port, pid: pid, sockets: group, live: live[pid], jobs: jobs))
            }
        }
        return result.sorted { ($0.port, $0.proto, $0.pid) < ($1.port, $1.proto, $1.pid) }
    }

    private func owner(of pid: Int32, holders: Set<Int32>, live: [Int32: LiveProcess]) -> Int32 {
        var current = pid
        var seen: Set<Int32> = [pid]
        while let process = live[current], process.parentPID > 1, seen.insert(process.parentPID).inserted {
            let parent = process.parentPID
            // lsof doesn't show other users' sockets, so a root parent running the same program counts as the owner
            let hiddenOwner = live[parent].map { $0.uid != process.uid && Self.isSameProgram($0, process) } ?? false
            guard holders.contains(parent) || hiddenOwner else { break }
            current = parent
        }
        return current
    }

    /// Falls back to the name when a file was replaced while running and macOS gives no path.
    private static func isSameProgram(_ a: LiveProcess, _ b: LiveProcess) -> Bool {
        if let first = a.path, let second = b.path { return first == second }
        return a.name == b.name
    }

    private func entry(_ proto: String, _ port: Int, pid: Int32, sockets: [NetworkSocket], live: LiveProcess?, jobs: [Int32: String]) -> PortEntry {
        let identity = identify(pid) ?? live.map { ProcessIdentity(pid: pid, parentPID: $0.parentPID, uid: $0.uid, startedAt: 0, path: $0.path) }
        let replaced = identity?.path == nil && live?.executableDeleted == true
        let path = identity?.path ?? live?.launchPath
        let isSystem = identity?.parentPID == 1 && path.map { Self.isMacOS($0, job: jobs[pid]) } == true
        var name = sockets.first?.command.replacingOccurrences(of: "\\x20", with: " ") ?? "Unknown"
        var partOf: String?
        if let path {
            let bundle = Self.ownBundle(of: path)
            name = NetworkScanner.displayName(bundle ?? path)
            if let app = PersistenceScanner.enclosingApp(of: path)?.path, app != bundle { partOf = NetworkScanner.displayName(app) }
        }
        let block: PortStopBlock? =
            pid == ownPID ? .sorvik
            : pid <= 1 ? .system
            : identity.map { $0.uid != ownUID } == true ? .otherUser
            : isSystem ? .system
            : identity == nil || identity?.startedAt == 0 || (path == nil && !replaced) ? .unknown
            : nil
        let folder = folder(pid).flatMap { $0 == "/" ? nil : $0 }
        return PortEntry(proto: proto, port: port, addresses: Set(sockets.map(\.localAddress)).sorted(), pid: pid,
                         processCount: Set(sockets.map(\.pid)).count, name: name, partOf: partOf, identity: identity, path: path, fileReplaced: replaced, folder: folder,
                         isSystem: isSystem, job: jobs[pid] ?? identity.flatMap { jobs[$0.parentPID] }, block: block)
    }

    /// For a program whose parent is launchd. Command-line tools such as ruby or nc also end up there when the
    /// Terminal window that started them closes, so those only count when they run as an Apple job.
    static func isMacOS(_ path: String, job: String?) -> Bool {
        if path.hasPrefix("/bin/") || path.contains("/usr/bin/") { return job?.hasPrefix("com.apple.") == true }
        return ProcessScanner.isSealedSystemPath(path) || path.hasPrefix("/Library/Apple/")
    }

    /// The innermost app whose Contents/MacOS holds this file: Python.app inside Xcode.app, not Xcode.
    static func ownBundle(of path: String) -> String? {
        let macOS = URL(fileURLWithPath: path).deletingLastPathComponent()
        let contents = macOS.deletingLastPathComponent()
        let bundle = contents.deletingLastPathComponent()
        guard macOS.lastPathComponent == "MacOS", contents.lastPathComponent == "Contents", bundle.pathExtension.lowercased() == "app" else { return nil }
        return bundle.path
    }
}
