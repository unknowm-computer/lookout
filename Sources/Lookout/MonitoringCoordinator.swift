import AppKit
import Combine
import LookoutCore

/// Narrow observable slice for SettingsView so periodic metric sampling never re-renders settings.
@MainActor final class SettingsMonitorState: ObservableObject {
    @Published fileprivate(set) var interfaces: [String] = []
    @Published fileprivate(set) var coolingCanControl = false
}

@MainActor final class MonitoringCoordinator: ObservableObject {
    @Published private(set) var readings: [Metric: MetricReading] = [:]
    @Published private(set) var histories: [Metric: HistoryBuffer] = [:]
    @Published private(set) var interfaces: [String] = []
    @Published private(set) var lastUpdate = Date()
    @Published private(set) var activeAlerts: [AlertEvent] = []
    let settings: SettingsStore
    let settingsState = SettingsMonitorState()
    let processDetails: ProcessDetailsStore
    let notifications = NotificationService()
    let loginItem = LoginItemService()
    let coolingControl = CoolingControlService()
    let windowLayout = WindowLayoutClient()
    private let sampler = MetricSampler()
    private var alertEngine: AlertEngine
    private var savedAlertIDs: Set<UUID>
    private var task: Task<Void, Never>?
    private var energyEnrichTask: Task<Void, Never>?
    private var generation: Int = 0
    private var sleeping = false
    private var detailPanels: [UUID: [Metric]] = [:]
    private var needsEnergyDetails: Bool { detailPanels.values.contains { $0.contains(.power) } }
    private var subscriptions: Set<AnyCancellable> = []
    private var previousConfig: MonitorConfiguration

    init(settings: SettingsStore) {
        self.settings = settings; previousConfig = settings.configuration
        processDetails = ProcessDetailsStore(configuration: settings.configuration)
        let restored = settings.restoredAlerts()
        alertEngine = AlertEngine(restored: restored)
        savedAlertIDs = Set(restored.map(\.id))
        settings.$configuration.dropFirst().sink { [weak self] config in
            self?.reconfigure(config)
        }.store(in: &subscriptions)
        settings.$alerts.dropFirst().sink { [weak self] configuration in
            guard let self else { return }
            self.alertEngine.configure(configuration, monitored: self.settings.configuration.enabled)
            self.publishAlerts(sound: configuration.sound)
        }.store(in: &subscriptions)
        let center = NSWorkspace.shared.notificationCenter
        let leftSettings = center.publisher(for: NSWorkspace.didDeactivateApplicationNotification)
            .filter { notification in
                let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                return app?.bundleIdentifier == "com.apple.systempreferences"
            }
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .merge(with: leftSettings)
            .debounce(for: .milliseconds(150), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshPermissions() }
            .store(in: &subscriptions)
        center.publisher(for: NSWorkspace.willSleepNotification).sink { [weak self] _ in
            Task { @MainActor in self?.sleep() }
        }.store(in: &subscriptions)
        center.publisher(for: NSWorkspace.didWakeNotification).sink { [weak self] _ in
            Task { @MainActor in self?.wake() }
        }.store(in: &subscriptions)
        alertEngine.configure(settings.alerts, monitored: settings.configuration.enabled)
        publishAlerts()
        if settings.capabilities.supports(.cooling) { coolingControl.refresh() }
        restart()
    }
    private func reconfigure(_ config: MonitorConfiguration) {
        if !config.enabled.contains(.cooling) { coolingControl.stop() }
        else if !previousConfig.enabled.contains(.cooling) { coolingControl.prepareToResume() }
        processDetails.configure(config)
        let enabledChanged = config.enabled != previousConfig.enabled
        for metric in Metric.allCases where !config.enabled.contains(metric) {
            readings.removeValue(forKey: metric); histories.removeValue(forKey: metric)
        }
        if !config.enabled.contains(.cooling), settingsState.coolingCanControl {
            settingsState.coolingCanControl = false
        }
        if config.interface != previousConfig.interface {
            readings.removeValue(forKey: .network)
            histories.removeValue(forKey: .network)
        }
        for metric in [Metric.network, .disk] where config.rateBasis(for: metric) != previousConfig.rateBasis(for: metric) {
            readings.removeValue(forKey: metric); histories.removeValue(forKey: metric)
        }
        previousConfig = config
        alertEngine.configure(settings.alerts, monitored: config.enabled)
        publishAlerts()
        restart(configuration: config, reset: enabledChanged)
    }
    func setDetailPanelMetrics(_ metrics: [Metric]?, owner: UUID) {
        let hadPanels = !detailPanels.isEmpty
        let hadEnergy = needsEnergyDetails
        detailPanels[owner] = metrics
        if hadPanels && detailPanels.isEmpty { ProcessIconCache.shared.releaseImages() }
        guard hadEnergy != needsEnergyDetails else { return }

        energyEnrichTask?.cancel()
        energyEnrichTask = nil
        guard needsEnergyDetails, let reading = readings[.power],
              case .power(let power) = reading.value, power.detailsPending else { return }
        let token = generation
        energyEnrichTask = Task { [weak self, sampler] in
            let enriched = await sampler.enrichEnergyDetails(reading)
            guard !Task.isCancelled, let self, self.generation == token,
                  self.readings[.power]?.date == reading.date else { return }
            self.readings[.power] = enriched
        }
    }
    private func restart(configuration: MonitorConfiguration? = nil, reset: Bool = false) {
        task?.cancel(); energyEnrichTask?.cancel(); energyEnrichTask = nil; generation += 1
        let config = configuration ?? settings.configuration, token = generation
        guard !sleeping else { return }
        task = Task { [weak self, sampler] in
            if reset { await sampler.reset() }
            // collect with an empty configuration still resets disabled collectors without reading APIs.
            while !Task.isCancelled {
                var results = await sampler.collect(config, includeEnergyDetails: false)
                guard !Task.isCancelled, let self, self.generation == token else { return }
                // Demand can change while collect is suspended. Enrich this sample before publishing it.
                if self.needsEnergyDetails, let i = results.firstIndex(where: { $0.metric == .power }) {
                    results[i] = await sampler.enrichEnergyDetails(results[i])
                    guard !Task.isCancelled, self.generation == token else { return }
                }
                var nextReadings = self.readings
                var nextHistories = self.histories
                for reading in results {
                    nextReadings[reading.metric] = reading
                    if reading.metric != .ssd {
                        nextHistories[reading.metric, default: HistoryBuffer()].append(reading, interval: config.interval)
                    }
                }
                self.readings = nextReadings
                self.histories = nextHistories
                let cooling = results.first { $0.metric == .cooling }.flatMap { reading -> CoolingReading? in
                    if case .cooling(let value) = reading.value { return value }; return nil
                }
                let canControl = cooling?.canControl == true
                if self.settingsState.coolingCanControl != canControl {
                    self.settingsState.coolingCanControl = canControl
                }
                self.coolingControl.pulse(reading: cooling, enabled: config.enabled.contains(.cooling))
                self.alertEngine.evaluate(results, configuration: self.settings.alerts, monitored: config.enabled,
                                          uptime: ProcessInfo.processInfo.systemUptime, interval: config.interval)
                self.publishAlerts()
                self.lastUpdate = Date()
                if config.enabled.isEmpty { return }
                let interval = config.enabled == [.ssd] ? config.storageInterval : config.interval
                do { try await Task.sleep(for: .seconds(interval)) } catch { return }
            }
        }
    }
    private func sleep() {
        processDetails.suspend()
        coolingControl.stop()
        sleeping = true; task?.cancel(); energyEnrichTask?.cancel(); energyEnrichTask = nil; generation += 1
        alertEngine.breakContinuity()
        publishAlerts()
        var updated = histories
        for metric in updated.keys { updated[metric]?.breakContinuity() }
        histories = updated
    }
    private func refreshPermissions() {
        loginItem.refresh()
        if settings.capabilities.supports(.cooling) { coolingControl.refresh() }
        if windowLayout.enabled { windowLayout.refresh() }
        Task { await notifications.refreshAuthorization() }
    }
    private func wake() {
        coolingControl.prepareToResume()
        refreshPermissions()
        processDetails.resume()
        sleeping = false; readings.removeAll()
        if settingsState.coolingCanControl { settingsState.coolingCanControl = false }
        var updated = histories
        let now = Date()
        for metric in updated.keys { updated[metric]?.prune(at: now) }
        histories = updated
        restart(reset: true)
    }
    private func publishAlerts(sound: Bool? = nil) {
        let events = alertEngine.active
        if events != activeAlerts { activeAlerts = events }
        let ids = Set(events.map(\.id))
        if ids != savedAlertIDs { settings.saveActiveAlerts(events); savedAlertIDs = ids }
        notifications.synchronize(active: events, sound: sound ?? settings.alerts.sound, eligible: alertEngine.notificationEligibleIDs)
    }
    func refreshInterfaces() {
        Task {
            let names = await Task.detached(priority: .utility) { (try? SystemMetrics.interfaces().map(\.name)) ?? [] }.value
            interfaces = names
            if settingsState.interfaces != names { settingsState.interfaces = names }
        }
    }
    func stop() {
        windowLayout.stop()
        coolingControl.stop()
        processDetails.stop()
        task?.cancel(); energyEnrichTask?.cancel(); energyEnrichTask = nil; generation += 1
        notifications.synchronize(active: activeAlerts, sound: settings.alerts.sound, eligible: [])
    }
}
