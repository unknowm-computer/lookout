import Darwin
import Foundation
import IOKit

public struct DiskDeviceCounter: Sendable {
    public let id: UInt64
    public let read: UInt64
    public let write: UInt64
    public let readOperations: UInt64?
    public let writeOperations: UInt64?
    public init(id: UInt64, read: UInt64, write: UInt64, readOperations: UInt64? = nil, writeOperations: UInt64? = nil) {
        self.id = id; self.read = read; self.write = write
        self.readOperations = readOperations; self.writeOperations = writeOperations
    }
}

public struct DiskCounter: Sendable {
    public let devices: [DiskDeviceCounter]
    public let uptime: Double
    public init(devices: [DiskDeviceCounter], uptime: Double) { self.devices = devices; self.uptime = uptime }
    public func rate(since old: DiskCounter, basis: ActivityRateBasis = .data) -> DiskActivityReading? {
        let elapsed = uptime - old.uptime
        let current = devices.sorted { $0.id < $1.id }, previous = old.devices.sorted { $0.id < $1.id }
        guard elapsed.isFinite, elapsed > 0, !current.isEmpty,
              Set(current.map(\.id)).count == current.count,
              current.map(\.id) == previous.map(\.id) else { return nil }
        var read = 0.0, write = 0.0
        for (now, prior) in zip(current, previous) {
            let currentRead = basis == .data ? now.read : now.readOperations
            let currentWrite = basis == .data ? now.write : now.writeOperations
            let priorRead = basis == .data ? prior.read : prior.readOperations
            let priorWrite = basis == .data ? prior.write : prior.writeOperations
            guard let currentRead, let currentWrite, let priorRead, let priorWrite,
                  currentRead >= priorRead, currentWrite >= priorWrite else { return nil }
            read += Double(currentRead - priorRead); write += Double(currentWrite - priorWrite)
        }
        return DiskActivityReading(read: read / elapsed, write: write / elapsed, basis: basis)
    }
}

/// Shared storage capacity and optional activity can fail independently. No extra timer.
public struct DiskSamplingState: Sendable {
    private var previous: DiskCounter?
    private var capacity: DiskCapacityReading?
    private var capacityAttempt: Double?
    private var capacityMessage: String?
    private var capacityInterval: Int?
    public init() {}
    public mutating func reset() { self = DiskSamplingState() }
    public mutating func sample(uptime: Double, date: Date,
                                readCapacity: () throws -> DiskReading,
                                readCounters: () throws -> DiskCounter,
                                collectActivity: Bool = true, collectCapacity: Bool = true,
                                capacityInterval: Int = 30, basis: ActivityRateBasis = .data) -> DiskReading {
        let period = StoragePollingInterval(rawValue: capacityInterval)?.rawValue ?? 30
        if !collectCapacity || self.capacityInterval != period {
            capacityAttempt = nil; capacity = nil; capacityMessage = nil
        }
        self.capacityInterval = period
        if collectCapacity && (capacityAttempt.map({ uptime < $0 || uptime - $0 >= Double(period) }) ?? true) {
            capacityAttempt = uptime
            do {
                let value = try readCapacity()
                guard value.total > 0, value.total.isFinite, value.available.isFinite else {
                    throw CollectionError.system(L10n.text("저장공간 정보를 읽을 수 없습니다."))
                }
                capacity = DiskCapacityReading(name: value.name, total: value.total, available: value.available,
                                               sampledAt: date, uptime: uptime, pollingInterval: period)
                capacityMessage = nil
            } catch {
                capacity = nil; capacityMessage = error.localizedDescription
            }
        }
        guard collectActivity else {
            previous = nil
            return DiskReading(capacity: capacity, activity: nil, capacityMessage: capacityMessage)
        }
        var activity: DiskActivityReading?, message: String?
        do {
            let counter = try readCounters()
            activity = previous.flatMap { counter.rate(since: $0, basis: basis) }
            previous = counter
            if activity == nil { message = L10n.text("다음 디스크 측정을 기다리는 중") }
        } catch {
            previous = nil; message = error.localizedDescription
        }
        return DiskReading(capacity: capacity, activity: activity,
                           activityMessage: message, capacityMessage: capacityMessage)
    }
}

/// Holds resolved IOBlockStorageDriver handles for the startup disk so periodic sampling avoids
/// re-walking the IOKit parent registry on every tick. Confined to MetricSampler's actor.
final class DiskDriverCache {
    private var drivers: [(id: UInt64, service: io_service_t)] = []
    deinit { reset() }

    func reset() {
        for entry in drivers { IOObjectRelease(entry.service) }
        drivers.removeAll()
    }

    func counters(basis: ActivityRateBasis = .data) throws -> DiskCounter {
        if !drivers.isEmpty, let cached = try? readCachedDrivers(basis: basis) {
            return cached
        }
        reset()
        try resolveDrivers()
        do {
            return try readCachedDrivers(basis: basis)
        } catch {
            reset()
            throw error
        }
    }

    private func resolveDrivers() throws {
        var fs = statfs()
        guard statfs(SystemMetrics.startupDataPath, &fs) == 0 else {
            throw CollectionError.system(L10n.text("시작 디스크 장치를 찾을 수 없습니다."))
        }
        let device = withUnsafePointer(to: &fs.f_mntfromname) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: Int(MNAMELEN)) { String(cString: $0) }
        }
        guard device.hasPrefix("/dev/") else {
            throw CollectionError.system(L10n.text("시작 디스크 I/O를 지원하지 않습니다."))
        }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOBSDNameMatching(kIOMainPortDefault, 0, String(device.dropFirst(5))))
        guard service != 0 else {
            throw CollectionError.system(L10n.text("시작 디스크 I/O 장치를 찾을 수 없습니다."))
        }
        defer { IOObjectRelease(service) }
        var iterator: io_iterator_t = 0
        guard IORegistryEntryCreateIterator(service, kIOServicePlane,
            IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents), &iterator) == KERN_SUCCESS else {
            throw CollectionError.system(L10n.text("시작 디스크 I/O 통계를 읽을 수 없습니다."))
        }
        defer { IOObjectRelease(iterator) }
        var resolved: [UInt64: io_service_t] = [:]
        while case let parent = IOIteratorNext(iterator), parent != 0 {
            guard IOObjectConformsTo(parent, "IOBlockStorageDriver") != 0 else {
                IOObjectRelease(parent)
                continue
            }
            var id: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(parent, &id) == KERN_SUCCESS else {
                IOObjectRelease(parent)
                continue
            }
            if resolved[id] == nil {
                resolved[id] = parent
            } else {
                IOObjectRelease(parent)
            }
        }
        guard IOIteratorIsValid(iterator) != 0, !resolved.isEmpty else {
            for handle in resolved.values { IOObjectRelease(handle) }
            throw CollectionError.system(L10n.text("이 Mac에서 시작 디스크 I/O 통계를 제공하지 않습니다."))
        }
        drivers = resolved.sorted { $0.key < $1.key }.map { (id: $0.key, service: $0.value) }
    }

    private func readCachedDrivers(basis: ActivityRateBasis) throws -> DiskCounter {
        var devices: [DiskDeviceCounter] = []
        devices.reserveCapacity(drivers.count)
        for entry in drivers {
            guard let stats = IORegistryEntryCreateCFProperty(entry.service, "Statistics" as CFString, nil, 0)?.takeRetainedValue() as? [String: Any],
                  let read = stats["Bytes (Read)"] as? NSNumber, let write = stats["Bytes (Write)"] as? NSNumber,
                  read.doubleValue >= 0, write.doubleValue >= 0 else {
                throw CollectionError.system(L10n.text("시작 디스크 I/O 통계가 제공되지 않습니다."))
            }
            let reads = stats["Operations (Read)"] as? NSNumber
            let writes = stats["Operations (Write)"] as? NSNumber
            if basis == .count {
                guard let reads, let writes, reads.doubleValue >= 0, writes.doubleValue >= 0 else {
                    throw CollectionError.system(L10n.text("이 Mac에서 디스크 IO 횟수를 제공하지 않습니다."))
                }
            }
            devices.append(DiskDeviceCounter(id: entry.id, read: read.uint64Value, write: write.uint64Value,
                                             readOperations: reads?.uint64Value, writeOperations: writes?.uint64Value))
        }
        return DiskCounter(devices: devices, uptime: ProcessInfo.processInfo.systemUptime)
    }
}

extension SystemMetrics {
    static let startupDataPath: String = FileManager.default.fileExists(atPath: "/System/Volumes/Data") ? "/System/Volumes/Data" : "/"
    /// Walk the mounted Data volume's service ancestors. Count each backing driver once;
    /// do not sum APFS volumes, unrelated external devices, or mounted disk images.
    public static func diskCounters(basis: ActivityRateBasis = .data) throws -> DiskCounter {
        let cache = DiskDriverCache()
        return try cache.counters(basis: basis)
    }
}
