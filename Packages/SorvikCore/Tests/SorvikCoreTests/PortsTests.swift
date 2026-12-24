import Darwin
import Foundation
import os
import Testing
@testable import SorvikCore

@Suite struct PortsTests {
    static let node = "/opt/homebrew/bin/node"

    func listen(_ pid: Int32, _ address: String, _ port: Int, proto: String = "TCP", command: String = "x") -> NetworkSocket {
        NetworkSocket(pid: pid, command: command, uid: 501, proto: proto, localAddress: address, localPort: "\(port)", state: proto == "TCP" ? "LISTEN" : nil)
    }

    func process(_ pid: Int32, parent: Int32 = 50, uid: UInt32 = 501, _ path: String? = PortsTests.node) -> LiveProcess {
        LiveProcess(pid: pid, parentPID: parent, uid: uid, name: "x", path: path)
    }

    func entries(_ sockets: [NetworkSocket], _ processes: [LiveProcess], jobs: [Int32: String] = [:], ownPID: Int32 = 9999) -> [PortEntry] {
        let scanner = PortScanner(
            runLsof: { nil }, runLaunchctl: { nil },
            identify: { pid in
                processes.first { $0.pid == pid && $0.uid == 501 }.map {
                    ProcessIdentity(pid: pid, parentPID: $0.parentPID, uid: $0.uid, startedAt: 1000, path: $0.path)
                }
            },
            processes: FakeProcessList(processes: processes), folder: { _ in "/Users/me/shop" }, ownUID: 501, ownPID: ownPID)
        return scanner.entries(from: sockets, jobs: jobs)
    }

    @Test func mergesIPv4AndIPv6() {
        let found = entries([listen(10, "127.0.0.1", 6379), listen(10, "::1", 6379)], [process(10)])
        #expect(found.count == 1)
        #expect(found[0].addresses == ["127.0.0.1", "::1"] && !found[0].openToOthers && found[0].block == nil)
        #expect(found[0].usualService == "Redis" && found[0].address == "localhost:6379")
    }

    @Test func keepsTwoProgramsOnOnePortApart() {
        let found = entries([listen(10, "127.0.0.1", 3000), listen(11, "::1", 3000)], [process(10), process(11)])
        #expect(found.map(\.pid) == [10, 11])
    }

    @Test func localNetworkAddressIsOpenToOthers() {
        let found = entries([listen(10, "192.168.1.5", 8080), listen(11, "*", 443)], [process(10), process(11)])
        #expect(found[1].openToOthers && found[1].webURL?.absoluteString == "http://192.168.1.5:8080")
        #expect(found[0].openToOthers && found[0].webURL?.absoluteString == "https://localhost:443")
        #expect(entries([listen(10, "*", 5353, proto: "UDP")], [process(10)])[0].webURL == nil)
    }

    @Test func workersBelongToTheirParent() {
        // 20 and 21 share the port with their parent 10; its own parent, a shell, doesn't hold it
        let found = entries([listen(10, "*", 80), listen(20, "*", 80), listen(21, "*", 80)],
                            [process(5, "/bin/zsh"), process(10, parent: 5), process(20, parent: 10), process(21, parent: 10)])
        #expect(found.count == 1 && found[0].pid == 10 && found[0].processCount == 3)
    }

    @Test func workersOfARootParentCantBeStopped() {
        // lsof shows only the user's own nginx workers, not root's master process
        let nginx = "/opt/homebrew/bin/nginx"
        let found = entries([listen(20, "*", 80), listen(21, "*", 80)],
                            [process(10, parent: 1, uid: 0, nginx), process(20, parent: 10, nginx), process(21, parent: 10, nginx)])
        #expect(found.count == 1 && found[0].pid == 10 && found[0].block == .otherUser)
    }

    @Test func programsReplacedByAnUpdateStillCount() {
        var redis = process(10, parent: 1, nil)
        redis.executableDeleted = true
        redis.launchPath = "/opt/homebrew/opt/redis/bin/redis-server"
        // nginx after an upgrade: no paths at all, only names
        var master = process(20, parent: 1, uid: 0, nil), worker = process(21, parent: 20, nil)
        (master.name, worker.name) = ("nginx", "nginx")
        let found = entries([listen(10, "::1", 6379), listen(21, "*", 80)], [redis, master, worker])
        #expect(found[1].name == "redis-server" && found[1].fileReplaced && found[1].block == nil)
        #expect(found[0].pid == 20 && found[0].block == .otherUser)
    }

    @Test func protectsMacOSButNotToolsTheUserRuns() {
        let control = "/System/Library/CoreServices/ControlCenter.app/Contents/MacOS/ControlCenter"
        let python = "/Applications/Xcode.app/Contents/Developer/Library/Frameworks/Python3.framework/Versions/3.9/Resources/Python.app/Contents/MacOS/Python"
        let found = entries([listen(10, "*", 5000), listen(11, "*", 8000), listen(12, "*", 9000), listen(13, "*", 9001), listen(14, "*", 9002)],
                            [process(10, parent: 1, control), process(11, python), process(12, "/usr/bin/nc"), process(13, nil), process(14)], ownPID: 14)
        #expect(found.map(\.block) == [.system, nil, nil, .unknown, .sorvik])
        #expect(found[0].isSystem && !found[1].isSystem && !found[2].isSystem)
        #expect(found[1].name == "Python" && found[1].partOf == "Xcode")
        #expect(found[0].name == "ControlCenter" && found[0].partOf == nil)
    }

    @Test func leftoverToolsArentMacOS() {
        func found(_ path: String, _ jobs: [Int32: String] = [:]) -> PortEntry {
            entries([listen(10, "*", 8000)], [process(10, parent: 1, path)], jobs: jobs)[0]
        }
        #expect(found("/usr/bin/nc").block == nil && !found("/usr/bin/nc").isSystem)
        #expect(found("/System/Library/Frameworks/Ruby.framework/Versions/2.6/usr/bin/ruby").block == nil)
        #expect(found("/usr/bin/nc", [10: "com.apple.something"]).block == .system)
        #expect(found("/usr/libexec/rapportd").block == .system)
    }

    @Test func aFailedCheckIsNeverSuccess() async {
        let entry = entries([listen(10, "*", 3000)], [process(10)])[0]
        let broken = PortList(entries: [], problem: "x")
        let id = entry.identity
        let signals = Signals()
        #expect(await stopper([broken], identity: { _ in id }, signals: signals).stop(entry) == .failed("x"))
        #expect(signals.sent.withLock { $0 }.isEmpty)
        #expect(await stopper([PortList(entries: [entry]), broken], identity: { _ in id }, signals: signals).stop(entry) == .stillRunning)
    }

    @Test func readsLaunchctlJobs() {
        let jobs = PortScanner.jobs(fromLaunchctl: "PID\tStatus\tLabel\n-\t0\tcom.idle\n10\t0\thomebrew.mxcl.redis\n11\t0\tapplication.com.docker.1.2\n")
        #expect(jobs == [10: "homebrew.mxcl.redis"])
        #expect(entries([listen(10, "::1", 6379)], [process(10, parent: 1)], jobs: jobs)[0].isHomebrewService)
    }

    @Test func searchLooksThroughHiddenRows() {
        let list = PortList(entries: entries(
            [listen(10, "*", 5000), listen(11, "127.0.0.1", 3000), listen(11, "127.0.0.1", 13000), listen(12, "*", 5353, proto: "UDP")],
            [process(10, parent: 1, "/usr/libexec/rapportd"), process(11), process(12)]))
        func ports(_ search: String, openOnly: Bool = false) -> [Int] {
            list.shown(search: search, openOnly: openOnly, hideSystem: true, hideUDP: true).map(\.port)
        }
        #expect(ports("") == [3000, 13000])
        #expect(ports("", openOnly: true) == [])
        #expect(ports("5000") == [5000])
        #expect(ports("3000", openOnly: true) == [3000, 13000])
        #expect(ports("5353") == [5353])
        #expect(ports("SHOP").count == 4)
        #expect(ports("node").count == 3)
        #expect(list.otherPorts(of: list.entries[0]) == [13000])
    }

    // MARK: stopping, with fake signals

    final class Signals: Sendable {
        let sent = OSAllocatedUnfairLock(initialState: [Int32]())
    }

    func stopper(_ lists: [PortList], identity: @escaping @Sendable (Bool) -> ProcessIdentity?, signals: Signals, result: Int32 = 0, quits: Bool = false) -> PortStopper {
        let scans = OSAllocatedUnfairLock(initialState: 0)
        return PortStopper(
            scan: { scans.withLock { n in defer { n += 1 }; return lists[min(n, lists.count - 1)] } },
            identify: { _ in identity(signals.sent.withLock { !$0.isEmpty }) },
            send: { _, signal in signals.sent.withLock { $0.append(signal) }; return result },
            quitApp: { _ in quits },
            patience: .milliseconds(150), settle: .zero)
    }

    @Test func stopsAndNoticesARestart() async {
        let entry = entries([listen(10, "*", 3000)], [process(10)])[0]
        let again = entries([listen(77, "*", 3000)], [process(77)])[0]
        let here = PortList(entries: [entry])
        let id = entry.identity
        let one = Signals()
        #expect(await stopper([here, PortList(entries: [])], identity: { $0 ? nil : id }, signals: one).stop(entry) == .stopped)
        #expect(one.sent.withLock { $0 } == [SIGTERM])
        #expect(await stopper([here, PortList(entries: [again])], identity: { $0 ? nil : id }, signals: Signals()).stop(entry) == .startedAgain(name: "node", pid: 77))
    }

    @Test func neverForcesByItself() async {
        let entry = entries([listen(10, "*", 3000)], [process(10)])[0]
        let here = PortList(entries: [entry])
        let id = entry.identity
        let signals = Signals()
        #expect(await stopper([here], identity: { _ in id }, signals: signals).stop(entry) == .stillRunning)
        #expect(signals.sent.withLock { $0 } == [SIGTERM])
        // it kept running but let go of the port
        #expect(await stopper([here, PortList(entries: [])], identity: { _ in id }, signals: Signals()).stop(entry) == .stopped)
        // a normal app is asked to quit instead of being signalled
        let app = Signals()
        #expect(await stopper([here], identity: { _ in id }, signals: app, quits: true).stop(entry) == .stillRunning)
        #expect(app.sent.withLock { $0 }.isEmpty)
        let forced = Signals()
        _ = await stopper([here], identity: { _ in id }, signals: forced, quits: true).stop(entry, force: true)
        #expect(forced.sent.withLock { $0 } == [SIGKILL])
    }

    @Test func sendsNothingWhenThingsChanged() async {
        let entry = entries([listen(10, "*", 3000)], [process(10)])[0]
        let signals = Signals()
        var reused = entry.identity!
        reused.startedAt += 1
        let other = reused
        #expect(await stopper([PortList(entries: [entry])], identity: { _ in other }, signals: signals).stop(entry) == .changed)
        #expect(await stopper([PortList(entries: [])], identity: { _ in entry.identity }, signals: signals).stop(entry) == .changed)
        for block in [PortStopBlock.system, .otherUser, .sorvik, .unknown] {
            var blocked = entry
            blocked.block = block
            #expect(await stopper([PortList(entries: [entry])], identity: { _ in entry.identity }, signals: signals).stop(blocked) == .refused(block.reason))
        }
        #expect(signals.sent.withLock { $0 }.isEmpty)
    }

    // MARK: real sockets and processes, all started by the test

    /// A listening socket on a free port.
    func openPort(_ address: String) -> (fd: Int32, port: UInt16) {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var target = sockaddr_in()
        target.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        target.sin_family = sa_family_t(AF_INET)
        inet_pton(AF_INET, address, &target.sin_addr)
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &target) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                _ = bind(fd, $0, size)
                _ = Darwin.listen(fd, 1)
                _ = getsockname(fd, $0, &size)
            }
        }
        return (fd, UInt16(bigEndian: target.sin_port))
    }

    @Test(arguments: ["127.0.0.1", "0.0.0.0"]) func tellsFreePortsFromBusyOnes(address: String) {
        let (fd, port) = openPort(address)
        #expect(PortAvailability.check(port) == .inUse)
        close(fd)
        #expect(PortAvailability.check(port) == .free)
    }

    @Test(arguments: [false, true]) func stopsARealProgram(stubborn: Bool) async throws {
        let perl = URL(fileURLWithPath: "/usr/bin/perl")
        guard FileManager.default.isExecutableFile(atPath: perl.path) else { return }
        let child = Process()
        let pipe = Pipe()
        child.executableURL = perl
        child.arguments = ["-MIO::Socket::INET", "-e",
                           "$SIG{TERM}='IGNORE' if $ARGV[0]; $s=IO::Socket::INET->new(Listen=>1,LocalAddr=>'127.0.0.1') or die; $|=1; print $s->sockport.\"\\n\"; sleep 60",
                           stubborn ? "1" : "0"]
        child.standardOutput = pipe
        try child.run()
        defer { if child.isRunning { kill(child.processIdentifier, SIGKILL) } }
        let line = String(decoding: pipe.fileHandleForReading.availableData, as: UTF8.self)
        let port = try #require(Int(line.trimmingCharacters(in: .whitespacesAndNewlines)))

        let entry = try #require(await PortScanner().run().entries.first { $0.port == port && $0.proto == "TCP" })
        #expect(entry.pid == child.processIdentifier && entry.block == nil && !entry.openToOthers)
        let stopper = PortStopper(patience: .seconds(stubborn ? 1 : 5), settle: .zero)
        if stubborn {
            #expect(await stopper.stop(entry) == .stillRunning)
            #expect(child.isRunning)
        }
        #expect(await stopper.stop(entry, force: stubborn) == .stopped)
        #expect(PortAvailability.check(UInt16(port)) == .free)
    }

    /// Read-only: `SORVIK_PORTS_PROBE=1 swift test --filter realPortsProbe`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SORVIK_PORTS_PROBE"] == "1"))
    func realPortsProbe() async {
        let list = await PortScanner().run()
        for e in list.entries {
            print(e.proto, e.port, e.name, e.partOf ?? "-", e.pid, "x\(e.processCount)", e.openToOthers ? "open" : "local",
                  e.isSystem ? "macOS" : "", e.job ?? "", e.block.map { "\($0)" } ?? "can stop", e.folder ?? "")
        }
        for port: UInt16 in [22, 80, 81, 5000, 3000, 48731] { print(port, PortAvailability.check(port)) }
    }
}
