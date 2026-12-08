import Darwin
import Foundation
import IOKit.pwr_mgt

public struct EnergyProcessID: Hashable, Sendable {
    public let pid: Int32
    public let started: UInt64
    public init(pid: Int32, started: UInt64) { self.pid = pid; self.started = started }
}
public struct EnergyProcessCounter: Sendable {
    public let id: EnergyProcessID
    public let name: String
    public let nanojoules: UInt64
    public let uptime: Double
    public init(id: EnergyProcessID, name: String, nanojoules: UInt64, uptime: Double) {
        self.id = id; self.name = name; self.nanojoules = nanojoules; self.uptime = uptime
    }
    public func watts(since previous: EnergyProcessCounter) -> Double? {
        let elapsed = uptime - previous.uptime
        guard id == previous.id, elapsed.isFinite, elapsed > 0, nanojoules >= previous.nanojoules else { return nil }
        return Double(nanojoules - previous.nanojoules) / 1e9 / elapsed
    }
}
public struct EnergyProcessReading: Identifiable, Sendable {
    public let id: EnergyProcessID
    public let name: String
    public let watts: Double
    public init(id: EnergyProcessID, name: String, watts: Double) { self.id = id; self.name = name; self.watts = watts }
}
public struct SleepPreventer: Identifiable, Sendable {
    public let pid: Int32
    public let name: String
    public let started: UInt64?
    public var id: Int32 { pid }
    /// Unknown start time uses the fallback icon; never reuse an icon based on PID alone.
    public var processID: EnergyProcessID { EnergyProcessID(pid: pid, started: started ?? 0) }
    public init(pid: Int32, name: String, started: UInt64? = nil) {
        self.pid = pid; self.name = name; self.started = started
    }
}
public struct PowerReading: Sendable {
    public let watts: Double?
    public let processes: [EnergyProcessReading]
    public let measuredCount: Int
    public let readableCount: Int
    public let totalCount: Int
    public let detailsPending: Bool
    /// When details are loaded, nil means the assertions API failed and an empty list means no active assertion.
    public let sleepPreventers: [SleepPreventer]?
    public let message: String?
    public init(watts: Double?, processes: [EnergyProcessReading] = [], measuredCount: Int = 0,
                readableCount: Int = 0, totalCount: Int = 0, sleepPreventers: [SleepPreventer]? = nil,
                message: String? = nil, detailsPending: Bool = false) {
        self.watts = watts; self.processes = processes; self.measuredCount = measuredCount
        self.readableCount = readableCount; self.totalCount = totalCount
        self.sleepPreventers = sleepPreventers; self.message = message; self.detailsPending = detailsPending
    }
}

public struct EnergySamplingState: Sendable {
    private var previous: [EnergyProcessID: EnergyProcessCounter] = [:]
    public init() {}
    public mutating func reset() { previous.removeAll() }
    public mutating func sample(counters: [EnergyProcessCounter], totalCount: Int,
                                sleepPreventers: [SleepPreventer]?, supported: Bool = true, detailsPending: Bool = false) -> PowerReading {
        let unique = Dictionary(counters.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        let rates = supported ? unique.values.compactMap { counter -> EnergyProcessReading? in
            guard let prior = previous[counter.id], let watts = counter.watts(since: prior) else { return nil }
            return EnergyProcessReading(id: counter.id, name: counter.name, watts: watts)
        } : []
        previous = supported ? unique : [:]
        let sorted = rates.sorted { $0.watts == $1.watts ? $0.id.pid < $1.id.pid : $0.watts > $1.watts }
        return PowerReading(watts: rates.isEmpty ? nil : rates.reduce(0) { $0 + $1.watts },
                            processes: Array(sorted.filter { $0.watts > 0 }.prefix(5)), measuredCount: rates.count,
                            readableCount: unique.count, totalCount: totalCount, sleepPreventers: sleepPreventers,
                            message: !supported ? L10n.text("이 Mac에서 프로세스 에너지 통계를 제공하지 않습니다.") :
                                rates.isEmpty ? L10n.text("다음 에너지 측정을 기다리는 중") : nil, detailsPending: detailsPending)
    }
}

/// Public libproc counters, limited to processes this app is permitted to inspect.
/// This is not Activity Monitor's relative Energy Impact score or whole-device wall power.
struct EnergyCollector {
    private var state = EnergySamplingState()
    mutating func reset() { state.reset() }
    mutating func collect(includeDetails: Bool = true) throws -> PowerReading {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { state.reset(); throw CollectionError.system(L10n.text("프로세스 목록을 읽을 수 없습니다.")) }
        var pids = [Int32](repeating: 0, count: Int(count) + 128)
        let actual = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        guard actual > 0, actual <= pids.count else { state.reset(); throw CollectionError.system(L10n.text("프로세스 목록을 읽을 수 없습니다.")) }
        let uptime = ProcessInfo.processInfo.systemUptime
        var counters: [EnergyProcessCounter] = []
        counters.reserveCapacity(Int(actual))
        var totalCount = 0
        for pid in pids.prefix(Int(actual)) where pid > 0 {
            totalCount += 1
            var info = rusage_info_v6()
            let result = withUnsafeMutablePointer(to: &info) { pointer in
                // libproc's historical rusage_info_t typedef imports as a pointer-to-pointer;
                // the C function actually writes the rusage struct into this buffer.
                pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
            }
            guard result == 0 else { continue }
            let id = EnergyProcessID(pid: pid, started: info.ri_proc_start_abstime)
            // Defer proc_name/sysctl lookups until the top processes are selected.
            counters.append(EnergyProcessCounter(id: id, name: "", nanojoules: info.ri_energy_nj, uptime: uptime))
        }
        // Intel/unsupported counters can return zero-filled fields. Do not present them as measured zero W.
        #if arch(arm64)
        let supported = counters.contains { $0.nanojoules > 0 }
        #else
        let supported = false
        #endif
        let reading = state.sample(counters: counters, totalCount: totalCount,
                                   sleepPreventers: nil, supported: supported, detailsPending: true)
        return includeDetails ? Self.enrich(reading) : reading
    }

    static func enrich(_ reading: PowerReading) -> PowerReading {
        guard reading.detailsPending else { return reading }
        let named = reading.processes.map { process in
            let pid = process.id.pid
            let name = startTime(of: pid) == process.id.started ? processName(pid) : "PID \(pid)"
            return EnergyProcessReading(id: process.id, name: name, watts: process.watts)
        }
        return PowerReading(watts: reading.watts, processes: named, measuredCount: reading.measuredCount,
                            readableCount: reading.readableCount, totalCount: reading.totalCount,
                            sleepPreventers: sleepPreventers(), message: reading.message)
    }

    private static func startTime(of pid: Int32) -> UInt64? {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return status == 0 ? info.ri_proc_start_abstime : nil
    }
    static func processName(_ pid: Int32) -> String {
        var bytes = [CChar](repeating: 0, count: 256)
        let count = bytes.withUnsafeMutableBytes { proc_name(pid, $0.baseAddress, UInt32($0.count)) }
        if count > 0 { return String(decoding: bytes.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self) }
        // proc_name may deny another user's process; public sysctl still exposes its short name.
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.size
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        if sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0, size == MemoryLayout<kinfo_proc>.size {
            let name = withUnsafeBytes(of: info.kp_proc.p_comm) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
            if !name.isEmpty { return name }
        }
        return "PID \(pid)"
    }
    static func isSleepPreventingAssertion(type: String?, level: Int?) -> Bool {
        guard level == Int(kIOPMAssertionLevelOn), let type else { return false }
        return [kIOPMAssertionTypePreventUserIdleSystemSleep as String,
                kIOPMAssertionTypePreventSystemSleep as String, "NoIdleSleepAssertion"].contains(type)
    }
    private static func sleepPreventers() -> [SleepPreventer]? {
        var values: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&values) == kIOReturnSuccess,
              let assertions = values?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return nil }
        return sleepPreventers(in: assertions)
    }

    static func sleepPreventers(in assertions: [NSNumber: [[String: Any]]]) -> [SleepPreventer] {
        assertions.compactMap { pid, entries in
            guard entries.contains(where: { isSleepPreventingAssertion(type: $0[kIOPMAssertionTypeKey] as? String,
                level: ($0[kIOPMAssertionLevelKey] as? NSNumber)?.intValue) }) else { return nil }
            return SleepPreventer(pid: pid.int32Value, name: processName(pid.int32Value),
                                  started: startTime(of: pid.int32Value))
        }.sorted { $0.pid < $1.pid }
    }
}
