import Foundation
import IOKit.pwr_mgt
@testable import LookoutCore
import Testing

private func energyCounter(_ pid: Int32 = 1, started: UInt64 = 1, energy: UInt64, at time: Double) -> EnergyProcessCounter {
    EnergyProcessCounter(id: EnergyProcessID(pid: pid, started: started), name: "Process \(pid)", nanojoules: energy, uptime: time)
}
@Test func processEnergyUsesNanojouleDeltaAndActualElapsedTime() {
    let baseline = energyCounter(energy: 2_000_000_000, at: 10)
    #expect(energyCounter(energy: 7_000_000_000, at: 12.5).watts(since: baseline) == 2)
    #expect(energyCounter(energy: 2_000_000_000, at: 12).watts(since: baseline) == 0)
    #expect(energyCounter(energy: 1, at: 12).watts(since: baseline) == nil)
    #expect(energyCounter(energy: 7_000_000_000, at: 10).watts(since: baseline) == nil)
    #expect(energyCounter(energy: 7_000_000_000, at: .infinity).watts(since: baseline) == nil)
    #expect(energyCounter(2, energy: 7_000_000_000, at: 12).watts(since: baseline) == nil)
    #expect(energyCounter(started: 2, energy: 7_000_000_000, at: 12).watts(since: baseline) == nil)
}
@Test func energyRanksMeasuredProcessesWithoutDoubleCountingOrInventingNewProcessRates() {
    var state = EnergySamplingState()
    let initial = (1...7).map { energyCounter(Int32($0), energy: 1_000_000_000, at: 10) }
    #expect(state.sample(counters: initial, totalCount: 10, sleepPreventers: []).watts == nil)
    let current = (1...7).map { energyCounter(Int32($0), energy: UInt64($0 + 1) * 1_000_000_000, at: 12) }
    let first = state.sample(counters: current + [current[0], energyCounter(8, energy: 99_000_000_000, at: 12)], totalCount: 10, sleepPreventers: [])
    #expect(first.watts == 14)
    #expect(first.measuredCount == 7)
    #expect(first.readableCount == 8)
    #expect(first.totalCount == 10)
    #expect(first.processes.map(\.id.pid) == [7, 6, 5, 4, 3])
    #expect(first.sleepPreventers?.isEmpty == true)
}
@Test func energyMissingProcessesAndResetBreakTheirBaselinesButKeepValidZero() {
    var state = EnergySamplingState()
    _ = state.sample(counters: [energyCounter(energy: 1_000_000_000, at: 0)], totalCount: 1, sleepPreventers: nil)
    let idle = state.sample(counters: [energyCounter(energy: 1_000_000_000, at: 2)], totalCount: 1, sleepPreventers: nil)
    #expect(idle.watts == 0 && idle.processes.isEmpty && idle.sleepPreventers == nil)
    #expect(state.sample(counters: [], totalCount: 1, sleepPreventers: []).watts == nil)
    #expect(state.sample(counters: [energyCounter(energy: 9_000_000_000, at: 4)], totalCount: 1, sleepPreventers: []).watts == nil)
    state.reset()
    #expect(state.sample(counters: [energyCounter(energy: 10_000_000_000, at: 6)], totalCount: 1, sleepPreventers: []).watts == nil)
    let unsupported = state.sample(counters: [energyCounter(energy: 11_000_000_000, at: 8)], totalCount: 1, sleepPreventers: [], supported: false)
    #expect(unsupported.watts == nil && unsupported.message != nil)
    #expect(unsupported.sleepPreventers?.isEmpty == true)
}
@Test func sleepPreventionExcludesDisplayAndInactiveAssertions() {
    #expect(EnergyCollector.isSleepPreventingAssertion(type: "PreventUserIdleSystemSleep", level: 255))
    #expect(EnergyCollector.isSleepPreventingAssertion(type: "PreventSystemSleep", level: 255))
    #expect(EnergyCollector.isSleepPreventingAssertion(type: "NoIdleSleepAssertion", level: 255))
    #expect(!EnergyCollector.isSleepPreventingAssertion(type: "PreventUserIdleDisplaySleep", level: 255))
    #expect(!EnergyCollector.isSleepPreventingAssertion(type: "PreventSystemSleep", level: 0))
    #expect(!EnergyCollector.isSleepPreventingAssertion(type: nil, level: 255))
    #expect(!EnergyCollector.isSleepPreventingAssertion(type: "PreventSystemSleep", level: nil))
}
@Test func sleepPreventionKeepsTheFullListAndSafeIconIdentityWithoutEnergyCounters() {
    let preventers = (1...7).map { SleepPreventer(pid: Int32($0), name: "Process \($0)", started: UInt64($0 * 10)) }
    var state = EnergySamplingState()
    let reading = state.sample(counters: [], totalCount: 7, sleepPreventers: preventers, supported: false)
    #expect(reading.sleepPreventers?.map(\.pid) == Array(1...7).map(Int32.init))
    #expect(reading.sleepPreventers?.map(\.processID) == preventers.map(\.processID))
    let reused = SleepPreventer(pid: 1, name: "New process", started: 999)
    #expect(reused.processID != preventers[0].processID)
    #expect(SleepPreventer(pid: 1, name: "Unreadable process").processID.started == 0)
    #expect(state.sample(counters: [], totalCount: 7, sleepPreventers: nil).sleepPreventers == nil)
    #expect(state.sample(counters: [], totalCount: 7, sleepPreventers: []).sleepPreventers?.isEmpty == true)
}
@Test func energyHistoryUsesWattsWithAutomaticScaleAndMissingSamples() {
    var history = HistoryBuffer()
    let date = Date()
    history.append(MetricReading(metric: .power, date: date, value: .power(PowerReading(watts: 125))), interval: 2)
    history.append(MetricReading(metric: .power, date: date.addingTimeInterval(2), value: .power(PowerReading(watts: nil))), interval: 2)
    history.append(MetricReading(metric: .power, date: date.addingTimeInterval(4), value: .power(PowerReading(watts: 0))), interval: 2)
    #expect(history.points.first?.primary == 125)
    #expect(history.points[1].primary == nil)
    #expect(history.points.last?.primary == 0)
    #expect(history.points.first?.segment != history.points.last?.segment)
    #expect(ChartData.energyUpperBound(history: history.points) == 200)
    #expect(ChartData.energyUpperBound(history: [], current: .nan) == 1)
    #expect(ChartStyle.automatic.resolved(for: .power) == .line)
    #expect(ValueFormat.watts(1.23) == "1.2 W")
    #expect(ValueFormat.watts(0.01) == "<0.1 W")
    #expect(ValueFormat.watts(0) == "0.0 W")
}

@Test func sleepPreventerOutsideEnergyRankingHasItsOwnProcessIdentity() throws {
    let pid = ProcessInfo.processInfo.processIdentifier
    let found = EnergyCollector.sleepPreventers(in: [
        NSNumber(value: pid): [[kIOPMAssertionTypeKey: kIOPMAssertionTypePreventUserIdleSystemSleep,
                                kIOPMAssertionLevelKey: kIOPMAssertionLevelOn]]
    ])
    let process = try #require(found.first)
    #expect(process.pid == pid && (process.started ?? 0) > 0)
    #expect(!process.name.isEmpty)
}

@Test func openingEnergyDetailsCompletesTheSameSampleAndKeepsProcessIdentity() async throws {
    let pid = ProcessInfo.processInfo.processIdentifier
    let assertions: [NSNumber: [[String: Any]]] = [
        NSNumber(value: pid): [[kIOPMAssertionTypeKey: kIOPMAssertionTypePreventUserIdleSystemSleep,
                                kIOPMAssertionLevelKey: kIOPMAssertionLevelOn]]
    ]
    let current = try #require(EnergyCollector.sleepPreventers(in: assertions).first)
    let reused = EnergyProcessID(pid: pid, started: current.processID.started + 1)
    let processes = [EnergyProcessReading(id: current.processID, name: "", watts: 1.5),
                     EnergyProcessReading(id: reused, name: "", watts: 0.5)]
    let summary = PowerReading(watts: 2, processes: processes, measuredCount: 2, readableCount: 2,
                               totalCount: 3, detailsPending: true)
    let reading = MetricReading(metric: .power, date: Date(), value: .power(summary))
    let sampler = MetricSampler()
    let detailed = await sampler.enrichEnergyDetails(reading)
    guard case .power(let energy) = detailed.value else { Issue.record("Missing power reading"); return }
    #expect(detailed.date == reading.date && energy.watts == summary.watts)
    #expect(!energy.detailsPending && energy.processes.map(\.watts) == processes.map(\.watts))
    #expect(energy.processes.map(\.name) == [current.name, "PID \(pid)"])
    #expect(await sampler.invocationCounts().isEmpty)
}
