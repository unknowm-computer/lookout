import AppKit
import Combine
import LookoutCore
import ServiceManagement
import SwiftUI
import UserNotifications
import WindowHelperProtocol

enum PermissionIssue: CaseIterable {
    case login, windowBackground, accessibility, screenRecording, fanBackground, notifications, banners
}

struct PermissionWarningState {
    private var dismissed = Set<PermissionIssue>()
    private(set) var visible = Set<PermissionIssue>()

    mutating func update(login: SMAppService.Status,
                         windowEnabled: Bool, windowRegistration: SMAppService.Status, window: WindowHelperState?,
                         fanControl: Bool, fanRegistration: SMAppService.Status,
                         alerts: Bool, authorization: UNAuthorizationStatus, bannersEnabled: Bool) {
        visible.removeAll()
        check(.login, blocked: login == .requiresApproval)
        check(.fanBackground, blocked: fanControl && fanRegistration == .requiresApproval)
        check(.notifications, blocked: alerts && authorization == .denied)
        let authorized = authorization == .authorized || authorization == .provisional
        check(.banners, blocked: alerts && authorized && !bannersEnabled)
        check(.windowBackground, blocked: windowEnabled && windowRegistration == .requiresApproval)
        guard windowEnabled else {
            dismissed.subtract([.accessibility, .screenRecording])
            return
        }
        // A missing helper reply or an unresponsive app cannot confirm that access was restored.
        guard windowRegistration == .enabled, let window, window.enabled else { return }
        switch window.permission.query {
        case .allowed: check(.accessibility, blocked: false)
        case .denied: check(.accessibility, blocked: true)
        case .unavailable, .notChecked: break
        }
        if window.previewEnabled == false {
            dismissed.remove(.screenRecording)
        } else if window.previewEnabled == true, let allowed = window.screenRecordingAllowed {
            check(.screenRecording, blocked: !allowed)
        }
    }

    private mutating func check(_ issue: PermissionIssue, blocked: Bool) {
        if !blocked { dismissed.remove(issue) }
        else if !dismissed.contains(issue) { visible.insert(issue) }
    }

    mutating func dismiss() {
        dismissed.formUnion(visible)
        visible.removeAll()
    }
}

/// Observe the existing permission checks. No polling or system consent requests on launch.
@MainActor final class PermissionWarningController: NSObject, NSWindowDelegate {
    private let monitor: MonitoringCoordinator
    private var state = PermissionWarningState()
    private var window: NSWindow?
    private var subscription: AnyCancellable?

    init(monitor: MonitoringCoordinator) {
        self.monitor = monitor
        super.init()
        subscription = Publishers.MergeMany([
            monitor.loginItem.objectWillChange, monitor.notifications.objectWillChange,
            monitor.windowLayout.objectWillChange, monitor.coolingControl.objectWillChange,
            monitor.settings.objectWillChange
        ])
        .prepend(())
        .debounce(for: .milliseconds(400), scheduler: DispatchQueue.main)
        .sink { [weak self] in self?.evaluate() }
    }

    private func evaluate() {
        let layout = monitor.windowLayout
        let cooling = monitor.coolingControl
        let notifications = monitor.notifications
        let enabled = monitor.settings.configuration.enabled
        let previous = state.visible
        state.update(
            login: monitor.loginItem.status,
            windowEnabled: layout.enabled, windowRegistration: layout.registration, window: layout.state,
            fanControl: enabled.contains(.cooling) && cooling.requiresFanControl, fanRegistration: cooling.registration,
            alerts: monitor.settings.alerts.hasEnabledRules(monitored: enabled),
            authorization: notifications.authorization, bannersEnabled: notifications.bannersEnabled)
        guard !state.visible.isEmpty else {
            window?.close()
            return
        }
        guard state.visible != previous || window == nil else { return }
        // Let the user finish the system permission flow before bringing Lookout forward.
        if window == nil && NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.systempreferences" {
            return
        }
        let content = PermissionWarningView(issues: PermissionIssue.allCases.filter(state.visible.contains),
            openSettings: { [weak self] issue in self?.openSettings(for: issue) },
            dismiss: { [weak self] in self?.window?.close() })
        let host = NSHostingController(rootView: content)
        let isNew = window == nil
        let panel = window ?? NSWindow(contentRect: .zero, styleMask: [.titled, .closable],
                                       backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.title = "Lookout"
        panel.delegate = self
        panel.contentViewController = host
        panel.setContentSize(host.view.fittingSize)
        if isNew {
            window = panel
            panel.center()
            panel.makeKeyAndOrderFront(nil)
            NSApp.activate()
        }
    }

    func windowWillClose(_ notification: Notification) {
        state.dismiss()
        window = nil
    }

    private func openSettings(for issue: PermissionIssue) {
        let pane: String
        switch issue {
        case .login, .windowBackground, .fanBackground:
            SMAppService.openSystemSettingsLoginItems()
            return
        case .accessibility:
            pane = "com.apple.preference.security?Privacy_Accessibility"
        case .screenRecording:
            monitor.windowLayout.requestPreviewPermission()
            return
        case .notifications, .banners:
            pane = "com.apple.Notifications-Settings.extension"
        }
        if let url = URL(string: "x-apple.systempreferences:\(pane)") { NSWorkspace.shared.open(url) }
    }
}
