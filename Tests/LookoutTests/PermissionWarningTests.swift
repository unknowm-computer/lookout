import Foundation
import LookoutCore
import ServiceManagement
import Testing
import UserNotifications
import WindowHelperProtocol
import WindowLayoutModel
@testable import Lookout

private func helperReport(_ query: WindowAccessReport.Query, preview: Bool = true) -> WindowHelperState {
    var report = WindowHelperState(enabled: true, busy: false, phase: .ready,
        permission: WindowAccessReport(trustedAPI: true, query: query),
        savedAt: nil, backupAt: nil, pending: false, processID: 1)
    report.previewEnabled = preview
    report.screenRecordingAllowed = false
    return report
}

@Test func permissionWarningsOnlyIncludeBlockedActiveFeatures() {
    var state = PermissionWarningState()
    state.update(login: .notRegistered, windowEnabled: false, windowRegistration: .requiresApproval,
                 window: helperReport(.denied), fanControl: false, fanRegistration: .requiresApproval,
                 alerts: false, authorization: .denied, bannersEnabled: false)
    #expect(state.visible.isEmpty)

    state.update(login: .requiresApproval, windowEnabled: true, windowRegistration: .enabled,
                 window: helperReport(.denied), fanControl: true, fanRegistration: .requiresApproval,
                 alerts: true, authorization: .authorized, bannersEnabled: false)
    #expect(state.visible == [.login, .accessibility, .screenRecording, .fanBackground, .banners])

    state.update(login: .enabled, windowEnabled: true, windowRegistration: .requiresApproval,
                 window: helperReport(.denied), fanControl: true, fanRegistration: .notRegistered,
                 alerts: true, authorization: .denied, bannersEnabled: false)
    #expect(state.visible == [.windowBackground, .notifications])
}

@Test func dismissedWarningsRequireConfirmedRecoveryOrFeatureDeactivationToReappear() {
    var state = PermissionWarningState()
    func check(_ report: WindowHelperState?, enabled: Bool = true) {
        state.update(login: .enabled, windowEnabled: enabled, windowRegistration: .enabled, window: report,
                     fanControl: false, fanRegistration: .enabled,
                     alerts: true, authorization: .notDetermined, bannersEnabled: false)
    }
    check(helperReport(.denied))
    #expect(state.visible == [.accessibility, .screenRecording])
    state.dismiss()
    check(nil)
    check(helperReport(.unavailable))
    check(helperReport(.denied))
    #expect(state.visible.isEmpty)
    check(helperReport(.allowed))
    check(helperReport(.denied))
    #expect(state.visible == [.accessibility])
    check(helperReport(.allowed, preview: false))
    #expect(state.visible.isEmpty)
    check(helperReport(.allowed))
    #expect(state.visible == [.screenRecording])
    state.dismiss()
    check(nil, enabled: false)
    check(helperReport(.denied))
    #expect(state.visible == [.accessibility, .screenRecording])
}

@Test @MainActor func temperatureMonitoringAloneDoesNotRequireFanApproval() throws {
    let name = "LookoutTests.permissionWarnings.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let registration = FakeFanHelperRegistration(status: .requiresApproval)
    let control = CoolingControlService(defaults: defaults, helperRevision: "fixture", registrationService: registration)
    control.refresh()
    #expect(!control.requiresFanControl)
    control.install()
    #expect(control.requiresFanControl)
    registration.status = .enabled
    control.refresh()
    #expect(!control.requiresFanControl)
    defaults.set(CoolingMode.comfortable.rawValue, forKey: "coolingMode.v1")
    #expect(control.requiresFanControl)
    #expect(registration.registrations == 0)
}
