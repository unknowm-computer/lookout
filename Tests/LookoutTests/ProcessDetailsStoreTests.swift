import Foundation
import LookoutCore
import Testing
@testable import Lookout

@Test @MainActor func changingExpandedProcessListsKeepsExistingReadings() async throws {
    let config = MonitorConfiguration(enabled: [.memory, .disk], interval: 1)
    let store = ProcessDetailsStore(configuration: config)
    let memoryOwner = UUID()
    let diskOwner = UUID()
    defer { store.stop() }

    store.setExpanded(true, metric: .memory, owner: memoryOwner)
    let baseline = try await waitForProcessReading(.memory, in: store)
    store.setExpanded(true, metric: .disk, owner: diskOwner)
    #expect(store.readings[.memory]?.processes.map(\.id) == baseline.processes.map(\.id))
    _ = try await waitForProcessReading(.disk, in: store)

    store.setExpanded(false, metric: .disk, owner: diskOwner)
    #expect(store.readings[.disk] == nil)
    #expect(store.readings[.memory] != nil)

    store.setExpanded(false, metric: .memory, owner: memoryOwner)
    #expect(store.readings.isEmpty)
}

@MainActor private func waitForProcessReading(_ metric: Metric, in store: ProcessDetailsStore) async throws -> ProcessListReading {
    for _ in 0..<200 {
        if let reading = store.readings[metric] { return reading }
        try await Task.sleep(for: .milliseconds(20))
    }
    return try #require(store.readings[metric])
}
