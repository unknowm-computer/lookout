import AppKit
@testable import Lookout
import Testing

@Test @MainActor func detailColumnsPersistIndependentlyOfMonitoringSettings() throws {
    let suite = "LookoutTests.detailColumns.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = SettingsStore(defaults: defaults)
    #expect(store.detailWindowColumns == 1)
    store.detailWindowColumns = 2
    #expect(SettingsStore(defaults: defaults).detailWindowColumns == 2)
    #expect(defaults.data(forKey: SettingsStore.key) == nil)
    store.detailWindowColumns = 1
    #expect(SettingsStore(defaults: defaults).detailWindowColumns == 1)
}

@Test @MainActor func detachedDetailWidthFitsTargetDisplayAndPreservesTopEdge() {
    let display = NSRect(x: -960, y: 100, width: 960, height: 600)
    let topLeft = NSPoint(x: -340, y: 620)
    let widened = DetailWindowController.fittedFrame(size: NSSize(width: 681, height: 400),
                                                     topLeft: topLeft, visibleFrame: display)
    #expect(widened == NSRect(x: -681, y: 220, width: 681, height: 400))

    let narrow = NSRect(x: 0, y: 0, width: 600, height: 500)
    let fitted = DetailWindowController.fittedFrame(size: NSSize(width: 681, height: 560),
                                                   topLeft: nil, visibleFrame: narrow)
    #expect(fitted == NSRect(x: 0, y: 50, width: 600, height: 400))
}

@Test @MainActor func detachedDetailHeightFollowsContentAndUsesTheCurrentDisplaysVisibleHeight() {
    let origin = NSPoint(x: 40, y: 650)
    let smallDisplay = NSRect(x: 0, y: 20, width: 1000, height: 700)
    let largeDisplay = NSRect(x: 1000, y: 20, width: 1400, height: 1400)
    let style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable]
    let short = NSWindow.frameRect(forContentRect: NSRect(x: 0, y: 0, width: 340, height: 200),
                                   styleMask: style).size
    let tall = NSWindow.frameRect(forContentRect: NSRect(x: 0, y: 0, width: 340, height: 960),
                                  styleMask: style).size
    let fittedShort = DetailWindowController.fittedFrame(size: short, topLeft: origin, visibleFrame: smallDisplay)
    #expect(fittedShort.height == short.height && fittedShort.maxY == origin.y)
    let capped = DetailWindowController.fittedFrame(size: tall, topLeft: origin, visibleFrame: smallDisplay)
    #expect(capped.height == 560)
    #expect(capped.minY == smallDisplay.minY + 70 && capped.maxY == smallDisplay.maxY - 70)
    let restored = DetailWindowController.fittedFrame(size: tall, topLeft: nil, visibleFrame: largeDisplay)
    #expect(restored.height == tall.height && largeDisplay.contains(restored))
}
