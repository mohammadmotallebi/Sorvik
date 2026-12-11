import Foundation
import Testing
@testable import SorvikCore

@Suite struct MonitorTests {
    @Test func cpuLoadBetweenTwoReadings() {
        let old = [CoreTicks(user: 100, system: 50, idle: 850, nice: 0), CoreTicks(user: 0, system: 0, idle: 0, nice: 0)]
        let new = [CoreTicks(user: 160, system: 70, idle: 870, nice: 0), CoreTicks(user: 0, system: 0, idle: 100, nice: 0)]
        let load = CPULoad.between(old, new)
        #expect(load.cores == [0.8, 0])
        #expect(abs(load.total - 0.4) < 0.0001)
        #expect(abs(load.user - 0.3) < 0.0001)
        #expect(abs(load.system - 0.1) < 0.0001)
    }

    @Test func cpuTicksThatWrapStillCount() {
        let old = [CoreTicks(user: UInt32.max - 9, system: 0, idle: 0, nice: 0)]
        let new = [CoreTicks(user: 10, system: 0, idle: 20, nice: 0)]
        #expect(CPULoad.between(old, new).cores == [0.5])
    }

    @Test func cpuLoadWithMismatchedCoresIsZero() {
        #expect(CPULoad.between([], [CoreTicks(user: 1, system: 1, idle: 1, nice: 0)]) == .zero)
    }

    @Test func memoryLikeActivityMonitor() {
        let pages = MemoryUsage.Pages(internal: 1000, external: 300, purgeable: 100, wired: 200, compressor: 50)
        let memory = MemoryUsage.make(pages: pages, pageSize: 16384, total: 2000 * 16384, swapUsed: 0, pressure: .normal)
        #expect(memory.app == 900 * 16384)
        #expect(memory.wired == 200 * 16384)
        #expect(memory.compressed == 50 * 16384)
        #expect(memory.cached == 400 * 16384)
        #expect(memory.used == 1150 * 16384)
        #expect(memory.free == 450 * 16384)
    }

    @Test func ratesIgnoreCountersThatReset() {
        let old = ByteCounters(netIn: 1000, netOut: 500, diskRead: 4000, diskWrite: 100)
        let new = ByteCounters(netIn: 3000, netOut: 100, diskRead: 8000, diskWrite: 100)
        let rates = ByteCounters.rates(from: old, to: new, seconds: 2)
        #expect(rates == ByteRates(netIn: 1000, netOut: 0, diskRead: 2000, diskWrite: 0))
        #expect(ByteCounters.rates(from: old, to: new, seconds: 0) == ByteRates())
    }

    @Test func psLines() {
        let text = "  425  24.7 222368\n84404   6.3 504704\nbad line\n"
        #expect(PSLine.parse(text) == [PSLine(pid: 425, cpu: 24.7, rss: 222368), PSLine(pid: 84404, cpu: 6.3, rss: 504704)])
    }

    @Test func appsAddUpTheirHelpers() {
        let list = FixedProcessList([
            LiveProcess(pid: 10, uid: 501, name: "Google Chrome", path: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"),
            LiveProcess(pid: 11, uid: 501, name: "Google Chrome He",
                        path: "/Applications/Google Chrome.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper"),
            LiveProcess(pid: 20, uid: 88, name: "WindowServer", path: "/System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer"),
            LiveProcess(pid: 30, uid: 501, name: "com.apple.Virtu",
                        path: "/System/Library/Frameworks/Virtualization.framework/XPCServices/VM.xpc/Contents/MacOS/VM"),
            LiveProcess(pid: 31, uid: 501, name: "Docker", path: "/Applications/Docker.app/Contents/MacOS/Docker"),
        ])
        let reader = AppUsageReader(run: { _, _ in nil }, processes: list, responsible: { $0 == 30 ? 31 : nil })
        let apps = reader.group([
            PSLine(pid: 10, cpu: 5, rss: 100), PSLine(pid: 11, cpu: 15, rss: 300),
            PSLine(pid: 20, cpu: 20, rss: 50), PSLine(pid: 30, cpu: 40, rss: 1000),
            PSLine(pid: 99, cpu: 1, rss: 1),   // ps itself, already gone
        ])
        let byName = Dictionary(uniqueKeysWithValues: apps.map { ($0.name, $0) })
        #expect(apps.count == 3)
        #expect(byName["Google Chrome"]?.cpu == 20)
        #expect(byName["Google Chrome"]?.memory == 400 * 1024)
        #expect(byName["Google Chrome"]?.pids.sorted() == [10, 11])
        #expect(byName["Docker"]?.cpu == 40)
        #expect(byName["WindowServer"]?.isSystem == true)
        #expect(byName["Google Chrome"]?.isSystem == false)
    }

    /// Read-only probe of the real Mac: `SORVIK_MONITOR_PROBE=1 swift test --filter realMonitorProbe`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SORVIK_MONITOR_PROBE"] == "1"))
    func realMonitorProbe() async throws {
        let monitor = SystemMonitor()
        _ = await monitor.sample()
        try await Task.sleep(for: .seconds(1))
        let sample = await monitor.sample()
        let gb = { (bytes: UInt64) in String(format: "%.1f GB", Double(bytes) / 1_073_741_824) }
        print("CPU \(Int(sample.cpu.total * 100))% over \(sample.cpu.cores.count) cores:", sample.cpu.cores.map { Int($0 * 100) })
        print("Memory used \(gb(sample.memory.used)) of \(gb(sample.memory.total)), app \(gb(sample.memory.app)), wired \(gb(sample.memory.wired)), compressed \(gb(sample.memory.compressed)), cached \(gb(sample.memory.cached)), swap \(gb(sample.memory.swapUsed)), pressure \(sample.memory.pressure)")
        print("GPU", sample.gpu.map { "\(Int($0.utilization * 100))% mem \($0.memoryInUse.map(gb) ?? "-")" } ?? "none")
        print("Rates", sample.rates)
        print("Hardware", MonitorHardware.read())
        let apps = await AppUsageReader().read()
        for app in apps.sorted(by: { $0.cpu > $1.cpu }).prefix(6) {
            print("  \(app.name): \(app.cpu)% \(gb(app.memory)) pids \(app.pids.count)\(app.isSystem ? " macOS" : "")")
        }
        #expect(sample.memory.total > 0)
        #expect(!sample.cpu.cores.isEmpty)
    }
}

private struct FixedProcessList: ProcessListing {
    let list: [LiveProcess]
    init(_ list: [LiveProcess]) { self.list = list }
    func runningProcesses() -> [LiveProcess] { list }
}
