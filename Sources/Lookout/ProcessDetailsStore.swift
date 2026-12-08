import Combine
import Foundation
import LookoutCore

@MainActor final class ProcessDetailsStore: ObservableObject {
    private enum CollectionGroup: CaseIterable {
        case resources, network

        func metrics(in requested: Set<Metric>) -> Set<Metric> {
            switch self {
            case .resources: requested.intersection([.cpu, .memory, .disk, .gpu])
            case .network: requested.intersection([.network])
            }
        }
    }

    @Published private(set) var readings: [Metric: ProcessListReading] = [:]
    private var requests: [UUID: Metric] = [:]
    private var config: MonitorConfiguration
    private var tasks: [CollectionGroup: Task<Void, Never>] = [:]
    private var sleeping = false
    init(configuration: MonitorConfiguration) { config = configuration }
    func setExpanded(_ expanded: Bool, metric: Metric, owner: UUID) {
        let before = requested
        if expanded { requests[owner] = metric } else { requests.removeValue(forKey: owner) }
        if before != requested { updateCollection() }
    }
    func configure(_ configuration: MonitorConfiguration) {
        let before = requested
        config = configuration
        if before != requested { updateCollection() }
    }
    func suspend() { sleeping = true; stop() }
    func resume() { sleeping = false; updateCollection() }
    func stop() {
        tasks.values.forEach { $0.cancel() }
        tasks.removeAll()
        if !readings.isEmpty { readings.removeAll() }
    }
    private var requested: Set<Metric> {
        guard !sleeping else { return [] }
        // Energy uses its main reading; SSD and cooling have no process list.
        return Set(requests.values).intersection(config.enabled).subtracting([.power, .ssd, .cooling])
    }
    private func updateCollection() {
        let metrics = requested
        if readings.keys.contains(where: { !metrics.contains($0) }) {
            readings = readings.filter { metrics.contains($0.key) }
        }
        for group in CollectionGroup.allCases {
            if group.metrics(in: metrics).isEmpty {
                tasks.removeValue(forKey: group)?.cancel()
            } else if tasks[group] == nil {
                tasks[group] = collect(group)
            }
        }
    }

    private func collect(_ group: CollectionGroup) -> Task<Void, Never> {
        // Keep the resource sampler alive as requests change. nettop waits for two samples,
        // so give network its own task to avoid delaying other process lists.
        let sampler = ProcessDetailSampler()
        return Task { [weak self] in
            while !Task.isCancelled {
                guard let requested = self?.requested else { return }
                let metrics = group.metrics(in: requested)
                guard !metrics.isEmpty else { return }
                let start = ProcessInfo.processInfo.systemUptime
                let result = await sampler.collect(metrics)
                guard !Task.isCancelled, let interval = self?.config.interval else { return }
                self?.publish(result)
                let elapsed = ProcessInfo.processInfo.systemUptime - start
                do { try await Task.sleep(for: .seconds(max(0.1, Double(interval) - elapsed))) }
                catch { return }
            }
        }
    }

    private func publish(_ result: [Metric: ProcessListReading]) {
        let current = requested
        let visible = result.filter { current.contains($0.key) }
        if !visible.isEmpty { readings.merge(visible) { _, latest in latest } }
    }
}
