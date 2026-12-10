import AppKit
import LookoutCore
import SwiftUI

/// A single detached panel shares the existing sampler and releases view demand on close.
@MainActor final class DetailWindowController: NSObject, ObservableObject, NSWindowDelegate {
    @Published private(set) var presented = false
    @Published private(set) var columns = 1
    private let monitor: MonitoringCoordinator
    private let settings: SettingsStore
    private let openSettings: () -> Void
    private var window: NSWindow?
    private var selectedMetrics: [Metric]?
    private var presentationID = UUID()
    fileprivate private(set) var layoutGeneration = 0
    private var naturalContentHeight: CGFloat?

    init(monitor: MonitoringCoordinator, settings: SettingsStore, openSettings: @escaping () -> Void) {
        self.monitor = monitor; self.settings = settings; self.openSettings = openSettings
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(displayConfigurationChanged(_:)),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    func show(metrics: [Metric]?, screen: NSScreen?, near panelFrame: NSRect?) {
        if let window, selectedMetrics == metrics {
            window.deminiaturize(nil)
            fitOnCurrentScreen()
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let isNew = window == nil
        let window = window ?? NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable],
                                       backing: .buffered, defer: false)
        let previousFrame = window.frame
        self.window = window
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.title = L10n.text("Lookout 상세 정보")
        presentationID = UUID()
        naturalContentHeight = nil
        selectedMetrics = metrics
        let offersTwoColumns = settings.configuration.detailMetrics(selected: metrics).count > 1
        columns = offersTwoColumns ? settings.detailWindowColumns : 1
        configureColumnControl(in: window, visible: offersTwoColumns)
        presented = true
        let host = NSHostingController(rootView: DetachedPanelContent(owner: self, monitor: monitor,
            settings: settings, selectedMetrics: metrics, presentationID: presentationID))
        host.sizingOptions = []
        window.contentViewController = host
        let anchor = isNew ? panelFrame : previousFrame
        let targetScreen = isNew ? screen : window.screen
        let initialHeight = isNew ? panelFrame?.height ?? 480 : window.contentRect(forFrameRect: previousFrame).height
        fit(window, to: targetScreen ?? NSScreen.main, contentHeight: initialHeight,
            topLeft: anchor.map { NSPoint(x: $0.minX, y: $0.maxY) })
        window.deminiaturize(nil)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func configureColumnControl(in window: NSWindow, visible: Bool) {
        if !window.titlebarAccessoryViewControllers.isEmpty {
            window.removeTitlebarAccessoryViewController(at: 0)
        }
        guard visible else { return }
        let labels = [L10n.text("1열"), L10n.text("2열")]
        let images = labels.enumerated().map { index, label in
            Self.columnIcon(columns: index + 1, label: label)
        }
        let control = NSSegmentedControl(images: images, trackingMode: .selectOne,
                                         target: self, action: #selector(selectColumns(_:)))
        control.controlSize = .small
        for (index, label) in labels.enumerated() {
            control.setWidth(27, forSegment: index)
            control.setAlignment(.center, forSegment: index)
            control.setImageScaling(.scaleNone, forSegment: index)
            control.setToolTip(label, forSegment: index)
        }
        control.selectedSegment = columns - 1
        control.setAccessibilityLabel(L10n.text("열 수"))
        control.sizeToFit()
        let container = NSView(frame: NSRect(x: 0, y: 0, width: control.frame.width + 10, height: control.frame.height))
        container.addSubview(control)
        control.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            control.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            control.centerYAnchor.constraint(equalTo: container.centerYAnchor)
        ])
        let accessory = NSTitlebarAccessoryViewController()
        accessory.layoutAttribute = .right
        accessory.view = container
        window.addTitlebarAccessoryViewController(accessory)
    }

    private static func columnIcon(columns: Int, label: String) -> NSImage {
        // A square template keeps the outline centered independently of a symbol's text baseline.
        let image = NSImage(size: NSSize(width: 14, height: 14), flipped: false) { canvas in
            let outline = NSRect(x: canvas.midX - 5.5, y: canvas.midY - 4, width: 11, height: 8)
            let path = NSBezierPath(roundedRect: outline, xRadius: 1.5, yRadius: 1.5)
            if columns == 2 {
                path.move(to: NSPoint(x: outline.midX, y: outline.minY))
                path.line(to: NSPoint(x: outline.midX, y: outline.maxY))
            }
            path.lineWidth = 1
            NSColor.black.setStroke()
            path.stroke()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = label
        return image
    }

    @objc private func selectColumns(_ sender: NSSegmentedControl) {
        let selection = sender.selectedSegment + 1
        guard (1...2).contains(selection), selection != columns, window != nil else { return }
        settings.detailWindowColumns = selection
        layoutGeneration += 1
        columns = selection
        fitOnCurrentScreen()
    }

    fileprivate func measure(_ height: CGFloat, presentation: UUID, generation: Int) {
        guard height.isFinite, height > 0 else { return }
        // Geometry callbacks arrive during SwiftUI layout. Size the native window after layout completes.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.presented, self.presentationID == presentation,
                  self.layoutGeneration == generation else { return }
            self.naturalContentHeight = ceil(height)
            self.fitOnCurrentScreen()
        }
    }

    private func fitOnCurrentScreen() {
        guard presented, let window, !window.isMiniaturized else { return }
        let frame = window.frame
        fit(window, to: window.screen ?? NSScreen.main,
            contentHeight: naturalContentHeight ?? window.contentRect(forFrameRect: frame).height,
            topLeft: NSPoint(x: frame.minX, y: frame.maxY))
    }

    private func fit(_ window: NSWindow, to screen: NSScreen?, contentHeight: CGFloat, topLeft: NSPoint?) {
        let width = DetailMetricColumns.preferredWidth(for: columns)
        let content = NSRect(x: 0, y: 0, width: width, height: max(1, ceil(contentHeight)))
        // AppKit accounts for the actual title bar before clamping the complete window to the display.
        let frameSize = window.frameRect(forContentRect: content).size
        let frame = Self.fittedFrame(size: frameSize, topLeft: topLeft, visibleFrame: screen?.visibleFrame)
        if window.frame != frame { window.setFrame(frame, display: window.isVisible) }
    }

    func windowDidChangeScreen(_ notification: Notification) {
        guard (notification.object as? NSWindow) === window else { return }
        displayConfigurationChanged(notification)
    }

    @objc private func displayConfigurationChanged(_ notification: Notification) {
        // The system may still be moving the window between displays when it posts the notification.
        DispatchQueue.main.async { [weak self] in self?.fitOnCurrentScreen() }
    }

    static func fittedFrame(size: NSSize, topLeft: NSPoint?, visibleFrame: NSRect?) -> NSRect {
        guard let visibleFrame else {
            return NSRect(x: topLeft?.x ?? 0, y: (topLeft?.y ?? size.height) - size.height,
                          width: size.width, height: size.height)
        }
        let bounds = visibleFrame.insetBy(dx: 0, dy: visibleFrame.height * 0.1)
        let width = min(size.width, bounds.width), height = min(size.height, bounds.height)
        let x = topLeft?.x ?? bounds.midX - width / 2
        let y = topLeft.map { $0.y - height } ?? bounds.midY - height / 2
        return NSRect(x: min(max(x, bounds.minX), bounds.maxX - width),
                      y: min(max(y, bounds.minY), bounds.maxY - height), width: width, height: height)
    }

    func close() { window?.close() }
    func showSettings() {
        close()
        openSettings()
    }
    func windowWillClose(_ notification: Notification) {
        presented = false
        presentationID = UUID()
        naturalContentHeight = nil
        window?.contentViewController = nil
        window = nil
        selectedMetrics = nil
    }
    func windowDidMiniaturize(_ notification: Notification) {
        layoutGeneration += 1
        presented = false
    }
    func windowDidDeminiaturize(_ notification: Notification) {
        layoutGeneration += 1
        presented = true
        fitOnCurrentScreen()
    }
}

private struct DetachedPanelContent: View {
    @ObservedObject var owner: DetailWindowController
    @ObservedObject var monitor: MonitoringCoordinator
    @ObservedObject var settings: SettingsStore
    let selectedMetrics: [Metric]?
    let presentationID: UUID
    var body: some View {
        let generation = owner.layoutGeneration
        let columns = owner.columns
        return MonitorPanel(monitor: monitor, settings: settings, notifications: monitor.notifications,
                     onOpenSettings: { owner.showSettings() }, onClose: { owner.close() },
                     onContentHeightChange: { height in
                         owner.measure(height, presentation: presentationID, generation: generation)
                     }, presented: owner.presented, selectedMetrics: selectedMetrics, detachedColumns: columns)
    }
}
