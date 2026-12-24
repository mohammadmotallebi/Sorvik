import AppKit
import Darwin
import Foundation

public enum PortStopOutcome: Hashable, Sendable {
    case stopped
    /// It stopped, but the port was taken again right away.
    case startedAgain(name: String, pid: Int32)
    /// It ignored the request. Force Stop is the next step.
    case stillRunning
    /// The program or port isn't what the list showed any more. Nothing was stopped.
    case changed
    case refused(String)
    case failed(String)
}

/// Stops the one process that owns a port. Never a process group, and never forced unless asked.
public struct PortStopper: Sendable {
    var scan: @Sendable () async -> PortList
    var identify: @Sendable (Int32) -> ProcessIdentity?
    /// Returns 0 or an errno.
    var send: @Sendable (Int32, Int32) -> Int32
    /// Asks a normal app to quit; false when the process isn't one.
    var quitApp: @Sendable (Int32) -> Bool
    var patience: Duration
    var settle: Duration

    public init(scan: @escaping @Sendable () async -> PortList = { await PortScanner().run() },
                identify: @escaping @Sendable (Int32) -> ProcessIdentity? = { ProcessIdentity.read($0) },
                send: @escaping @Sendable (Int32, Int32) -> Int32 = { kill($0, $1) == 0 ? 0 : errno },
                quitApp: @escaping @Sendable (Int32) -> Bool = { pid in
                    guard let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular else { return false }
                    return app.terminate()
                },
                patience: Duration = .seconds(5), settle: Duration = .milliseconds(1500)) {
        self.scan = scan
        self.identify = identify
        self.send = send
        self.quitApp = quitApp
        self.patience = patience
        self.settle = settle
    }

    public func stop(_ entry: PortEntry, force: Bool = false) async -> PortStopOutcome {
        if let block = entry.block { return .refused(block.reason) }
        guard let expected = entry.identity, expected.pid == entry.pid, entry.pid > 1, entry.pid != getpid() else {
            return .refused(PortStopBlock.unknown.reason)
        }
        // the list may be minutes old: look again, and check who the process is right before the signal
        let now = await scan()
        if let problem = now.problem { return .failed(problem) }
        guard let current = now.entries.first(where: { $0.id == entry.id }) else { return .changed }
        if let block = current.block { return .refused(block.reason) }
        guard isSame(identify(entry.pid), expected) else { return .changed }

        if force || !quitApp(entry.pid) {
            let error = send(entry.pid, force ? SIGKILL : SIGTERM)
            if error == EPERM { return .refused("macOS didn't let Sorvik stop it.") }
            if error != 0, error != ESRCH { return .failed(String(cString: strerror(error))) }
        }

        let clock = ContinuousClock()
        let deadline = clock.now + patience
        while isSame(identify(entry.pid), expected) {
            if clock.now >= deadline {
                // still open, but it may have let go of the port
                let late = await scan()
                return late.problem == nil && !late.entries.contains { $0.id == entry.id } ? .stopped : .stillRunning
            }
            try? await Task.sleep(for: .milliseconds(100))
        }

        try? await Task.sleep(for: settle)
        let after = await scan()
        if let again = after.entries.first(where: { $0.port == entry.port && $0.proto == entry.proto && !Set($0.addresses).isDisjoint(with: entry.addresses) }) {
            return .startedAgain(name: again.name, pid: again.pid)
        }
        return .stopped
    }

    /// The parent can change while a process runs, so it isn't compared.
    private func isSame(_ a: ProcessIdentity?, _ b: ProcessIdentity) -> Bool {
        guard let a else { return false }
        return a.pid == b.pid && a.startedAt == b.startedAt && a.uid == b.uid && a.path == b.path
    }
}

public enum PortAvailability: Hashable, Sendable {
    case free, inUse, unknown

    /// Tries to take a TCP port for a moment, without listening on it. This also finds ports held by other users,
    /// which lsof doesn't show.
    public static func check(_ port: UInt16) -> PortAvailability {
        let first = checkOnce(port)
        guard first == .inUse else { return first }
        // a port that just closed can stay taken for a few ms while some program is being launched
        usleep(50_000)
        return checkOnce(port)
    }

    private static func checkOnce(_ port: UInt16) -> PortAvailability {
        let wide = ["0.0.0.0", "127.0.0.1", "::", "::1"]
        let first = wide.map { tryBind($0, port, reuse: false) }
        if first.contains(EADDRINUSE) {
            // A connection that just closed also blocks a plain bind. With SO_REUSEADDR only a real listener does,
            // but then every address has to be tried on its own.
            let second = (wide + ownAddresses()).map { tryBind($0, port, reuse: true) }
            return second.allSatisfy { $0 == 0 || $0 == EADDRNOTAVAIL } ? .free : .inUse
        }
        // low ports: macOS allows the wildcard address but not a specific one
        return first[0] == 0 ? .free : .unknown
    }

    private static func tryBind(_ address: String, _ port: UInt16, reuse: Bool) -> Int32 {
        let isIPv6 = address.contains(":")
        let fd = socket(isIPv6 ? AF_INET6 : AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return errno }
        defer { close(fd) }
        var on: Int32 = 1
        let size = socklen_t(MemoryLayout<Int32>.size)
        if reuse { setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, size) }
        if isIPv6 {
            setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &on, size)
            var target = sockaddr_in6()
            target.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            target.sin6_family = sa_family_t(AF_INET6)
            target.sin6_port = port.bigEndian
            inet_pton(AF_INET6, address, &target.sin6_addr)
            return bindSocket(fd, &target)
        }
        var target = sockaddr_in()
        target.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        target.sin_family = sa_family_t(AF_INET)
        target.sin_port = port.bigEndian
        inet_pton(AF_INET, address, &target.sin_addr)
        return bindSocket(fd, &target)
    }

    private static func bindSocket<T>(_ fd: Int32, _ target: inout T) -> Int32 {
        let size = socklen_t(MemoryLayout<T>.size)
        return withUnsafePointer(to: &target) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, size) == 0 ? 0 : errno }
        }
    }

    /// This Mac's IPv4 addresses on its networks.
    private static func ownAddresses() -> [String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        var result: Set<String> = []
        for item in sequence(first: list, next: { $0?.pointee.ifa_next }) {
            guard let address = item?.pointee.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(address.pointee.sa_len), &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0 {
                result.insert(String(decoding: text.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
            }
        }
        return result.subtracting(["127.0.0.1"]).sorted()
    }
}
