//
//  Performance.swift
//  LUMORA
//
//  Real-time system sampling using mach host statistics, libproc, getifaddrs,
//  IOKit power sources, and ProcessInfo. Sampling runs in an actor so the main
//  thread only renders already-computed values.
//

import Foundation
import Darwin
import IOKit.ps
import IOKit
import Combine

// MARK: - Metrics

struct BatterySnapshot: Sendable, Equatable {
    var chargeFraction: Double?
    var isCharging: Bool
    var isPluggedIn: Bool
    var minutesRemaining: Int?
    var cycleCount: Int?
    var healthFraction: Double?
    var condition: String?
    var isPresent: Bool

    static let unavailable = BatterySnapshot(
        chargeFraction: nil,
        isCharging: false,
        isPluggedIn: false,
        minutesRemaining: nil,
        cycleCount: nil,
        healthFraction: nil,
        condition: nil,
        isPresent: false
    )
}

struct ProcessSample: Identifiable, Sendable, Hashable {
    let pid: Int32
    let name: String
    let cpuPercent: Double
    let memoryBytes: UInt64

    var id: Int32 { pid }
}

struct PerformanceMetrics: Sendable {
    var timestamp: Date
    var cpuPercent: Double
    var cpuUserPercent: Double
    var cpuSystemPercent: Double
    var memoryTotal: UInt64
    var memoryApp: UInt64
    var memoryWired: UInt64
    var memoryCompressed: UInt64
    var memoryCached: UInt64
    var memoryFree: UInt64
    var memorySwapUsed: UInt64
    var networkDownBytesPerSecond: Double
    var networkUpBytesPerSecond: Double
    var battery: BatterySnapshot
    var thermalState: String
    var lowPowerMode: Bool
    var processCount: Int
    var topProcesses: [ProcessSample]

    var memoryUsed: UInt64 {
        min(memoryTotal, memoryApp &+ memoryWired &+ memoryCompressed)
    }

    var memoryUsedFraction: Double {
        guard memoryTotal > 0 else { return 0 }
        return min(1, Double(memoryUsed) / Double(memoryTotal))
    }

    static let empty = PerformanceMetrics(
        timestamp: .distantPast,
        cpuPercent: 0,
        cpuUserPercent: 0,
        cpuSystemPercent: 0,
        memoryTotal: 0,
        memoryApp: 0,
        memoryWired: 0,
        memoryCompressed: 0,
        memoryCached: 0,
        memoryFree: 0,
        memorySwapUsed: 0,
        networkDownBytesPerSecond: 0,
        networkUpBytesPerSecond: 0,
        battery: .unavailable,
        thermalState: "Nominal",
        lowPowerMode: false,
        processCount: 0,
        topProcesses: []
    )
}

// MARK: - Sampler

actor PerformanceSampler {
    private struct CPUSnapshot {
        var user: UInt64
        var system: UInt64
        var idle: UInt64
        var nice: UInt64
    }

    private struct NetworkCounters {
        var received: UInt64
        var sent: UInt64
    }

    private var previousCPU: [CPUSnapshot]?
    private var previousNetwork: [String: NetworkCounters] = [:]
    private var previousNetworkTime: TimeInterval = 0
    private var previousProcessTimes: [Int32: UInt64] = [:]
    private var previousProcessTime: TimeInterval = 0
    private var cachedTopProcesses: [ProcessSample] = []
    private var cachedProcessCount = 0
    private var processTick = 0
    private let timebase: mach_timebase_info_data_t

    init() {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        timebase = info
    }

    func sample() -> PerformanceMetrics {
        let now = Date()
        let cpu = sampleCPU()
        let memory = sampleMemory()
        let network = sampleNetwork()
        processTick += 1
        if processTick % 2 == 1 || cachedTopProcesses.isEmpty {
            sampleProcesses()
        }
        return PerformanceMetrics(
            timestamp: now,
            cpuPercent: cpu.total,
            cpuUserPercent: cpu.user,
            cpuSystemPercent: cpu.system,
            memoryTotal: memory.total,
            memoryApp: memory.app,
            memoryWired: memory.wired,
            memoryCompressed: memory.compressed,
            memoryCached: memory.cached,
            memoryFree: memory.free,
            memorySwapUsed: memory.swap,
            networkDownBytesPerSecond: network.down,
            networkUpBytesPerSecond: network.up,
            battery: sampleBattery(),
            thermalState: Self.thermalTitle(ProcessInfo.processInfo.thermalState),
            lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
            processCount: cachedProcessCount,
            topProcesses: cachedTopProcesses
        )
    }

    private func sampleCPU() -> (total: Double, user: Double, system: Double) {
        var cpuCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        let result = host_processor_info(
            mach_host_self(),
            PROCESSOR_CPU_LOAD_INFO,
            &cpuCount,
            &info,
            &infoCount
        )
        guard result == KERN_SUCCESS, let info else { return (0, 0, 0) }
        defer {
            vm_deallocate(
                mach_task_self_,
                vm_address_t(bitPattern: info),
                vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.size)
            )
        }

        let stride = Int(CPU_STATE_MAX)
        var snapshots: [CPUSnapshot] = []
        snapshots.reserveCapacity(Int(cpuCount))
        for cpu in 0..<Int(cpuCount) {
            let offset = cpu * stride
            let user = UInt64(UInt32(bitPattern: info[offset + Int(CPU_STATE_USER)]))
            let system = UInt64(UInt32(bitPattern: info[offset + Int(CPU_STATE_SYSTEM)]))
            let idle = UInt64(UInt32(bitPattern: info[offset + Int(CPU_STATE_IDLE)]))
            let nice = UInt64(UInt32(bitPattern: info[offset + Int(CPU_STATE_NICE)]))
            snapshots.append(CPUSnapshot(user: user, system: system, idle: idle, nice: nice))
        }

        defer { previousCPU = snapshots }
        guard let previous = previousCPU, previous.count == snapshots.count else {
            return (0, 0, 0)
        }

        var userDelta: UInt64 = 0
        var systemDelta: UInt64 = 0
        var idleDelta: UInt64 = 0
        var niceDelta: UInt64 = 0
        for (old, new) in zip(previous, snapshots) {
            userDelta &+= new.user &- old.user
            systemDelta &+= new.system &- old.system
            idleDelta &+= new.idle &- old.idle
            niceDelta &+= new.nice &- old.nice
        }
        let busy = userDelta &+ systemDelta &+ niceDelta
        let total = busy &+ idleDelta
        guard total > 0 else { return (0, 0, 0) }
        let totalDouble = Double(total)
        return (
            total: Double(busy) / totalDouble * 100,
            user: Double(userDelta) / totalDouble * 100,
            system: Double(systemDelta &+ niceDelta) / totalDouble * 100
        )
    }

    private func sampleMemory() -> (total: UInt64, app: UInt64, wired: UInt64, compressed: UInt64, cached: UInt64, free: UInt64, swap: UInt64) {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size
        )
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, rebound, &count)
            }
        }
        var pageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &pageSize)
        let page = UInt64(pageSize)
        let total = ProcessInfo.processInfo.physicalMemory
        guard result == KERN_SUCCESS, page > 0 else {
            return (total, 0, 0, 0, 0, 0, 0)
        }

        let free = UInt64(stats.free_count) * page
        let wired = UInt64(stats.wire_count) * page
        let compressed = UInt64(stats.compressor_page_count) * page
        let app = UInt64(stats.internal_page_count) * page
        let cached = (UInt64(stats.external_page_count) + UInt64(stats.purgeable_count)) * page

        var swapUsed: UInt64 = 0
        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0) == 0 {
            swapUsed = swap.xsu_used
        }
        return (total, app, wired, compressed, cached, free, swapUsed)
    }

    private func sampleNetwork() -> (down: Double, up: Double) {
        var addressList: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addressList) == 0, let first = addressList else { return (0, 0) }
        defer { freeifaddrs(addressList) }

        var current: [String: NetworkCounters] = [:]
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let pointer = cursor {
            let entry = pointer.pointee
            cursor = entry.ifa_next
            guard let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_LINK),
                  let data = entry.ifa_data else { continue }
            let name = String(cString: entry.ifa_name)
            if name == "lo0" { continue }
            let stats = data.assumingMemoryBound(to: if_data.self).pointee
            current[name] = NetworkCounters(
                received: UInt64(stats.ifi_ibytes),
                sent: UInt64(stats.ifi_obytes)
            )
        }

        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = max(0.001, now - previousNetworkTime)
        var receivedDelta: UInt64 = 0
        var sentDelta: UInt64 = 0
        for (name, counters) in current {
            guard let old = previousNetwork[name] else { continue }
            receivedDelta &+= counters.received &- old.received
            sentDelta &+= counters.sent &- old.sent
        }
        previousNetwork = current
        previousNetworkTime = now
        guard processTick > 1 else { return (0, 0) }
        return (Double(receivedDelta) / elapsed, Double(sentDelta) / elapsed)
    }

    private func sampleProcesses() {
        var pids = [pid_t](repeating: 0, count: 4096)
        let count = pids.withUnsafeMutableBytes { buffer in
            proc_listallpids(buffer.baseAddress, Int32(buffer.count))
        }
        guard count > 0 else { return }
        cachedProcessCount = max(0, Int(count) - 1)

        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - previousProcessTime
        guard elapsed > 0.2 else { return }
        let elapsedNanoseconds = elapsed * 1_000_000_000
        var newTimes: [Int32: UInt64] = [:]
        var samples: [ProcessSample] = []
        samples.reserveCapacity(32)
        let infoSize = Int32(MemoryLayout<proc_taskinfo>.size)
        let tickToNanoseconds = Double(timebase.numer) / Double(max(1, timebase.denom))

        for index in 0..<min(Int(count), pids.count) {
            let pid = pids[index]
            guard pid > 0 else { continue }
            var info = proc_taskinfo()
            let filled = withUnsafeMutablePointer(to: &info) { pointer in
                proc_pidinfo(pid, PROC_PIDTASKINFO, 0, pointer, infoSize)
            }
            guard filled == infoSize else { continue }
            let totalTime = info.pti_total_user &+ info.pti_total_system
            newTimes[pid] = totalTime
            guard let previous = previousProcessTimes[pid] else { continue }
            let delta = totalTime &- previous
            let deltaNanoseconds = Double(delta) * tickToNanoseconds
            let cpu = elapsedNanoseconds > 0 ? deltaNanoseconds / elapsedNanoseconds * 100 : 0
            let memory = info.pti_resident_size
            if cpu < 0.05 && memory < 80 * 1024 * 1024 { continue }
            samples.append(ProcessSample(
                pid: pid,
                name: processName(for: pid),
                cpuPercent: min(cpu, Double(ProcessInfo.processInfo.processorCount) * 100),
                memoryBytes: memory
            ))
        }

        previousProcessTimes = newTimes
        previousProcessTime = now
        let top = samples.sorted { lhs, rhs in
            if lhs.cpuPercent != rhs.cpuPercent { return lhs.cpuPercent > rhs.cpuPercent }
            return lhs.memoryBytes > rhs.memoryBytes
        }
        cachedTopProcesses = Array(top.prefix(14))
    }

    private func processName(for pid: pid_t) -> String {
        var buffer = [CChar](repeating: 0, count: 512)
        let length = proc_name(pid, &buffer, UInt32(buffer.count))
        if length > 0 {
            return String(decodingCChars: buffer)
        }
        var pathBuffer = [CChar](repeating: 0, count: 4096)
        let pathLength = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
        if pathLength > 0 {
            return URL(fileURLWithPath: String(decodingCChars: pathBuffer)).lastPathComponent
        }
        return "Process \(pid)"
    }

    private func sampleBattery() -> BatterySnapshot {
        var snapshot = BatterySnapshot.unavailable
        if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef],
           let first = list.first,
           let description = IOPSGetPowerSourceDescription(info, first)?.takeUnretainedValue() as? [String: Any] {
            snapshot.isPresent = true
            let current = description[kIOPSCurrentCapacityKey as String] as? Int
            let maximum = description[kIOPSMaxCapacityKey as String] as? Int
            if let current, let maximum, maximum > 0 {
                snapshot.chargeFraction = min(1, max(0, Double(current) / Double(maximum)))
            }
            snapshot.isCharging = description[kIOPSIsChargingKey as String] as? Bool ?? false
            let state = description[kIOPSPowerSourceStateKey as String] as? String
            snapshot.isPluggedIn = state == (kIOPSACPowerValue as String)
            if let minutes = description[kIOPSTimeToEmptyKey as String] as? Int, minutes > 0 {
                snapshot.minutesRemaining = minutes
            }
            if let condition = description[kIOPSBatteryHealthConditionKey as String] as? String {
                snapshot.condition = condition
            }
        }

        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        if service != 0 {
            defer { IOObjectRelease(service) }
            var propertiesRef: Unmanaged<CFMutableDictionary>?
            if IORegistryEntryCreateCFProperties(service, &propertiesRef, kCFAllocatorDefault, 0) == KERN_SUCCESS,
               let properties = propertiesRef?.takeRetainedValue() as? [String: Any] {
                snapshot.isPresent = true
                if let cycles = properties["CycleCount"] as? Int {
                    snapshot.cycleCount = cycles
                }
                if let maxCapacity = properties["MaxCapacity"] as? Int,
                   let designCapacity = properties["DesignCapacity"] as? Int,
                   designCapacity > 0 {
                    snapshot.healthFraction = min(1, max(0, Double(maxCapacity) / Double(designCapacity)))
                }
                if let condition = properties["Condition"] as? String {
                    snapshot.condition = condition
                }
            }
        }
        return snapshot
    }

    private static func thermalTitle(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "Nominal"
        case .fair: return "Fair"
        case .serious: return "Serious"
        case .critical: return "Critical"
        @unknown default: return "Unknown"
        }
    }
}

// MARK: - Store

@MainActor
final class PerformanceStore: ObservableObject {
    @Published private(set) var latest: PerformanceMetrics = .empty
    @Published private(set) var history: [PerformanceMetrics] = []
    @Published var isPaused = false {
        didSet {
            if !isPaused { startIfNeeded() }
        }
    }

    private let sampler = PerformanceSampler()
    private var task: Task<Void, Never>?

    init() {
        startIfNeeded()
    }

    func startIfNeeded() {
        guard task == nil else { return }
        task = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                if self.isPaused {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    continue
                }
                let metrics = await self.sampler.sample()
                if Task.isCancelled { break }
                self.latest = metrics
                self.history.append(metrics)
                if self.history.count > 120 {
                    self.history.removeFirst(self.history.count - 120)
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            self.task = nil
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    deinit {
        task?.cancel()
    }
}
