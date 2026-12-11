import Darwin
import Foundation
import IOKit

/// Tick counters of one CPU core, as the kernel counts them.
public struct CoreTicks: Hashable, Sendable {
    public var user: UInt32
    public var system: UInt32
    public var idle: UInt32
    public var nice: UInt32

    public init(user: UInt32, system: UInt32, idle: UInt32, nice: UInt32) {
        self.user = user
        self.system = system
        self.idle = idle
        self.nice = nice
    }
}

/// How busy the CPU was between two readings. Values go from 0 to 1.
public struct CPULoad: Hashable, Sendable {
    public var total: Double
    public var user: Double
    public var system: Double
    public var cores: [Double]

    public static let zero = CPULoad(total: 0, user: 0, system: 0, cores: [])

    public init(total: Double, user: Double, system: Double, cores: [Double]) {
        self.total = total
        self.user = user
        self.system = system
        self.cores = cores
    }

    /// Counters are 32-bit and wrap, so differences use wrapping math.
    public static func between(_ old: [CoreTicks], _ new: [CoreTicks]) -> CPULoad {
        guard old.count == new.count, !new.isEmpty else { return .zero }
        var cores: [Double] = []
        var user = 0.0, system = 0.0, all = 0.0
        for (a, b) in zip(old, new) {
            let u = Double(b.user &- a.user) + Double(b.nice &- a.nice)
            let s = Double(b.system &- a.system)
            let i = Double(b.idle &- a.idle)
            let sum = u + s + i
            cores.append(sum > 0 ? (u + s) / sum : 0)
            user += u
            system += s
            all += sum
        }
        guard all > 0 else { return CPULoad(total: 0, user: 0, system: 0, cores: cores) }
        return CPULoad(total: (user + system) / all, user: user / all, system: system / all, cores: cores)
    }
}

/// How hard macOS is working to find free memory.
public enum MemoryPressure: Int, Sendable {
    case normal = 1, warning = 2, critical = 4
}

/// Memory split the way Activity Monitor shows it. All sizes in bytes.
public struct MemoryUsage: Hashable, Sendable {
    public var total: UInt64
    /// Memory apps are using.
    public var app: UInt64
    /// Memory macOS itself can't move or compress.
    public var wired: UInt64
    public var compressed: UInt64
    /// Recently used files kept around; given back to apps when they need it.
    public var cached: UInt64
    public var swapUsed: UInt64
    public var pressure: MemoryPressure

    public var used: UInt64 { app + wired + compressed }
    public var free: UInt64 { total > used + cached ? total - used - cached : 0 }
    public var fraction: Double { total > 0 ? min(1, Double(used) / Double(total)) : 0 }

    public init(total: UInt64, app: UInt64, wired: UInt64, compressed: UInt64, cached: UInt64, swapUsed: UInt64, pressure: MemoryPressure) {
        self.total = total
        self.app = app
        self.wired = wired
        self.compressed = compressed
        self.cached = cached
        self.swapUsed = swapUsed
        self.pressure = pressure
    }

    /// Page counts from vm_statistics64.
    public struct Pages: Sendable {
        public var `internal`: UInt64
        public var external: UInt64
        public var purgeable: UInt64
        public var wired: UInt64
        public var compressor: UInt64

        public init(internal: UInt64, external: UInt64, purgeable: UInt64, wired: UInt64, compressor: UInt64) {
            self.internal = `internal`
            self.external = external
            self.purgeable = purgeable
            self.wired = wired
            self.compressor = compressor
        }
    }

    public static func make(pages: Pages, pageSize: UInt64, total: UInt64, swapUsed: UInt64, pressure: MemoryPressure) -> MemoryUsage {
        let app = pages.internal > pages.purgeable ? pages.internal - pages.purgeable : 0
        return MemoryUsage(total: total, app: app * pageSize, wired: pages.wired * pageSize,
                           compressed: pages.compressor * pageSize, cached: (pages.external + pages.purgeable) * pageSize,
                           swapUsed: swapUsed, pressure: pressure)
    }
}

/// Byte counters that only go up (network and disk since boot).
public struct ByteCounters: Hashable, Sendable {
    public var netIn: UInt64 = 0
    public var netOut: UInt64 = 0
    public var diskRead: UInt64 = 0
    public var diskWrite: UInt64 = 0

    public init(netIn: UInt64 = 0, netOut: UInt64 = 0, diskRead: UInt64 = 0, diskWrite: UInt64 = 0) {
        self.netIn = netIn
        self.netOut = netOut
        self.diskRead = diskRead
        self.diskWrite = diskWrite
    }

    /// Bytes per second. A counter that went down (interface reset, drive ejected) counts as 0.
    public static func rates(from old: ByteCounters, to new: ByteCounters, seconds: Double) -> ByteRates {
        guard seconds > 0 else { return ByteRates() }
        func rate(_ a: UInt64, _ b: UInt64) -> Double { b >= a ? Double(b - a) / seconds : 0 }
        return ByteRates(netIn: rate(old.netIn, new.netIn), netOut: rate(old.netOut, new.netOut),
                         diskRead: rate(old.diskRead, new.diskRead), diskWrite: rate(old.diskWrite, new.diskWrite))
    }
}

public struct ByteRates: Hashable, Sendable {
    public var netIn: Double = 0
    public var netOut: Double = 0
    public var diskRead: Double = 0
    public var diskWrite: Double = 0

    public init(netIn: Double = 0, netOut: Double = 0, diskRead: Double = 0, diskWrite: Double = 0) {
        self.netIn = netIn
        self.netOut = netOut
        self.diskRead = diskRead
        self.diskWrite = diskWrite
    }
}

public struct GPUUsage: Hashable, Sendable {
    /// 0 to 1.
    public var utilization: Double
    /// Memory the GPU is using right now, in bytes.
    public var memoryInUse: UInt64?

    public init(utilization: Double, memoryInUse: UInt64?) {
        self.utilization = utilization
        self.memoryInUse = memoryInUse
    }
}

/// One reading of the whole Mac.
public struct MonitorSample: Hashable, Sendable {
    public var date: Date
    public var cpu: CPULoad
    public var memory: MemoryUsage
    /// Nil when macOS doesn't report the GPU.
    public var gpu: GPUUsage?
    public var rates: ByteRates

    public init(date: Date, cpu: CPULoad, memory: MemoryUsage, gpu: GPUUsage?, rates: ByteRates) {
        self.date = date
        self.cpu = cpu
        self.memory = memory
        self.gpu = gpu
        self.rates = rates
    }
}

/// Fixed facts used to label the cards.
public struct MonitorHardware: Hashable, Sendable {
    public var performanceCores: Int?
    public var efficiencyCores: Int?
    public var logicalCores: Int

    public static func read() -> MonitorHardware {
        MonitorHardware(performanceCores: sysctlInt("hw.perflevel0.logicalcpu"),
                        efficiencyCores: sysctlInt("hw.perflevel1.logicalcpu"),
                        logicalCores: sysctlInt("hw.logicalcpu") ?? ProcessInfo.processInfo.activeProcessorCount)
    }
}

/// Reads CPU, memory, GPU, network and disk use. Read-only, no admin needed, nothing leaves the Mac.
/// It keeps the last counters, so the first sample after creating it shows 0 for CPU and speeds.
public actor SystemMonitor {
    private var lastTicks: [CoreTicks] = []
    private var lastCounters: ByteCounters?
    private var lastDate: Date?

    public init() {}

    public func sample() -> MonitorSample {
        let now = Date()
        let ticks = Self.readTicks()
        let (netIn, netOut) = Self.readNetwork()
        let (diskRead, diskWrite) = Self.readDisk()
        let counters = ByteCounters(netIn: netIn, netOut: netOut, diskRead: diskRead, diskWrite: diskWrite)
        let cpu = lastTicks.isEmpty ? .zero : CPULoad.between(lastTicks, ticks)
        let rates = lastCounters.flatMap { old in lastDate.map { ByteCounters.rates(from: old, to: counters, seconds: now.timeIntervalSince($0)) } } ?? ByteRates()
        lastTicks = ticks
        lastCounters = counters
        lastDate = now
        return MonitorSample(date: now, cpu: cpu, memory: Self.readMemory(), gpu: Self.readGPU(), rates: rates)
    }

    static func readTicks() -> [CoreTicks] {
        var count: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &count, &info, &infoCount) == KERN_SUCCESS,
              let info else { return [] }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride)) }
        return (0..<Int(count)).map { core in
            let base = core * Int(CPU_STATE_MAX)
            func value(_ state: Int32) -> UInt32 { UInt32(bitPattern: info[base + Int(state)]) }
            return CoreTicks(user: value(CPU_STATE_USER), system: value(CPU_STATE_SYSTEM), idle: value(CPU_STATE_IDLE), nice: value(CPU_STATE_NICE))
        }
    }

    static func readMemory() -> MemoryUsage {
        var stats = vm_statistics64()
        var size = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        _ = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(size)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &size) }
        }
        let pages = MemoryUsage.Pages(internal: UInt64(stats.internal_page_count), external: UInt64(stats.external_page_count),
                                      purgeable: UInt64(stats.purgeable_count), wired: UInt64(stats.wire_count),
                                      compressor: UInt64(stats.compressor_page_count))
        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0)
        let pressure = sysctlInt("kern.memorystatus_vm_pressure_level").flatMap { MemoryPressure(rawValue: $0) } ?? .normal
        var pageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &pageSize)
        return .make(pages: pages, pageSize: UInt64(pageSize), total: ProcessInfo.processInfo.physicalMemory,
                     swapUsed: swap.xsu_used, pressure: pressure)
    }

    /// The busiest GPU, from IOKit's performance numbers (the same ones Activity Monitor shows).
    static func readGPU() -> GPUUsage? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var best: GPUUsage?
        var entry = IOIteratorNext(iterator)
        while entry != 0 {
            if let stats = IORegistryEntryCreateCFProperty(entry, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any],
               let percent = (stats["Device Utilization %"] as? NSNumber)?.doubleValue {
                let memory = (stats["In use system memory"] as? NSNumber)?.uint64Value
                    ?? (stats["vramUsedBytes"] as? NSNumber)?.uint64Value
                if best == nil || percent / 100 > best!.utilization {
                    best = GPUUsage(utilization: min(1, percent / 100), memoryInUse: memory)
                }
            }
            IOObjectRelease(entry)
            entry = IOIteratorNext(iterator)
        }
        return best
    }

    /// 64-bit byte counters of every interface but loopback (getifaddrs only has 32-bit ones, which wrap at 4 GB).
    static func readNetwork() -> (UInt64, UInt64) {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var size = 0
        guard sysctl(&mib, 6, nil, &size, nil, 0) == 0, size > 0 else { return (0, 0) }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 6, &buffer, &size, nil, 0) == 0 else { return (0, 0) }
        var received: UInt64 = 0, sent: UInt64 = 0
        buffer.withUnsafeBytes { raw in
            var offset = 0
            while offset + MemoryLayout<if_msghdr>.size <= size {
                let header = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
                guard header.ifm_msglen > 0 else { break }
                if Int32(header.ifm_type) == RTM_IFINFO2, offset + MemoryLayout<if_msghdr2>.size <= size {
                    let message = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    if message.ifm_flags & IFF_LOOPBACK == 0 {
                        received &+= message.ifm_data.ifi_ibytes
                        sent &+= message.ifm_data.ifi_obytes
                    }
                }
                offset += Int(header.ifm_msglen)
            }
        }
        return (received, sent)
    }

    /// Bytes read and written by every disk since it was connected.
    static func readDisk() -> (UInt64, UInt64) {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator) == KERN_SUCCESS else { return (0, 0) }
        defer { IOObjectRelease(iterator) }
        var read: UInt64 = 0, written: UInt64 = 0
        var entry = IOIteratorNext(iterator)
        while entry != 0 {
            if let stats = IORegistryEntryCreateCFProperty(entry, "Statistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any] {
                read &+= (stats["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0
                written &+= (stats["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
            }
            IOObjectRelease(entry)
            entry = IOIteratorNext(iterator)
        }
        return (read, written)
    }
}

func sysctlInt(_ name: String) -> Int? {
    var value: Int64 = 0
    var size = MemoryLayout<Int64>.size
    guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
    // Some keys are 32-bit; the rest of the 8 bytes stays 0 on little-endian.
    return Int(size == 4 ? Int64(Int32(truncatingIfNeeded: value)) : value)
}
