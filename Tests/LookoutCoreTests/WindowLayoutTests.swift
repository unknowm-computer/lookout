import Foundation
@testable import LookoutCore
import Testing

private func display(_ id: String = "external", x: Double = -1920, y: Double = -1080) -> LayoutDisplay {
    LayoutDisplay(id: id, frame: LayoutRect(x: x, y: y, width: 1920, height: 1080),
                  visibleFrame: LayoutRect(x: x, y: y + 25, width: 1920, height: 1000))
}
private func window(_ id: String = "external") -> LayoutWindow {
    LayoutWindow(bundleID: "app.fixture", pid: 123, launchDate: Date(), identifier: "window", title: "Fixture",
                 displayID: id, frame: LayoutRect(x: 100, y: 50, width: 800, height: 600))
}
@Test func layoutRequiresCompleteDisplayIdentityAndResolutionButAllowsNewOrigins() {
    let saved = [display(), display("internal", x: 0, y: 0)]
    #expect(LayoutDisplay.matches(saved, [display("internal", x: 1920, y: 400), display(x: 0, y: 0)]))
    #expect(!LayoutDisplay.matches(saved, [saved[0]]))
    #expect(!LayoutDisplay.matches(saved, [saved[0], saved[0]]))
    var changed = saved; changed[0].frame.width = 1600
    #expect(!LayoutDisplay.matches(saved, changed))
    #expect(!LayoutDisplay.matches([], []))
}

@Test func hardwareMatchRemapsChangedOrExchangedUUIDsWithoutChangingTheSnapshot() throws {
    var a = display("A"), b = display("B", x: 0, y: 0)
    a.hardwareDigest = Data(repeating: 1, count: 32)
    b.hardwareDigest = Data(repeating: 2, count: 32)
    let original = WindowLayoutSnapshot(displays: [a, b], windows: [window("A"), window("B")])
    let saved = try #require(WindowLayoutSnapshot.decode(JSONEncoder().encode(original)))
    #expect(saved == original)
    a.id = "B"; b.id = "A"
    a.frame.x -= 50; a.visibleFrame.x -= 50
    let live = [b, a]
    #expect(!LayoutDisplay.sameTopology(saved.displays, live))
    let windows = try #require(saved.windowsForRestore(on: live))
    #expect(windows.map(\.displayID) == ["B", "A"])
    #expect(windows.map(\.id) == saved.windows.map(\.id))
    #expect(windows[0].target(on: live)?.x == a.frame.x + 100)
    #expect(saved == original)
}

@Test func displayMatchingRejectsMismatchedMissingOrAmbiguousHardware() {
    var external = display(), other = display("other", x: 0, y: 0)
    external.hardwareDigest = Data(repeating: 1, count: 32)
    let saved = [external, other]
    var changed = external
    changed.hardwareDigest = Data(repeating: 2, count: 32)
    #expect(!LayoutDisplay.matches(saved, [changed, other]))
    changed.id = "reconnected"
    #expect(!LayoutDisplay.matches(saved, [changed, other]))
    changed.hardwareDigest = nil
    #expect(!LayoutDisplay.matches(saved, [changed, other]))
    changed.hardwareDigest = external.hardwareDigest
    #expect(LayoutDisplay.matches(saved, [changed, other]))
    #expect(!LayoutDisplay.sameTopology(saved, [changed, other]))
    changed.frame.width -= 10
    #expect(!LayoutDisplay.matches(saved, [changed, other]))
    changed.frame = external.frame
    other.hardwareDigest = external.hardwareDigest
    #expect(!LayoutDisplay.matches([external, other], [changed, other]))
    #expect(!LayoutDisplay.matches(saved, [changed, other]))
}

@Test func legacyLayoutRequiresOneUnambiguousScreenWithMatchingSizeAndRelativePosition() throws {
    func screen(_ id: String, _ x: Double, _ y: Double, _ w: Double, _ h: Double) -> LayoutDisplay {
        let frame = LayoutRect(x: x, y: y, width: w, height: h)
        return LayoutDisplay(id: id, frame: frame, visibleFrame: frame)
    }
    let laptop = screen("laptop", 0, 0, 2056, 1329)
    let saved = WindowLayoutSnapshot(displays: [laptop, screen("left", -518, -1692, 3008, 1692),
        screen("old", 2490, -1692, 2560, 1440)], windows: [window("old")])
    let legacy = try #require(WindowLayoutSnapshot.decode(JSONEncoder().encode(saved)))
    var left = screen("left", -572, -1692, 3008, 1692)
    var right = screen("new", 2436, -1692, 2560, 1440)
    right.hardwareDigest = Data(repeating: 3, count: 32)
    let live = [right, laptop, left]
    let targets = try #require(legacy.windowsForRestore(on: live))
    #expect(targets[0].displayID == "new")
    #expect(targets[0].target(on: live)?.x == 2536)
    #expect(!LayoutDisplay.matches([saved.displays[2]], [right]))
    left.id = "alsoNew"
    #expect(legacy.windowsForRestore(on: [laptop, left, right]) == nil)
    left.id = "left"; right.frame.x = -3200
    #expect(legacy.windowsForRestore(on: [laptop, left, right]) == nil)
    right.frame.x = 2436; right.frame.width = 1920
    #expect(legacy.windowsForRestore(on: [laptop, left, right]) == nil)
}

@Test func topologyIgnoresDockAndMenuBarChangesButDetectsDisconnectionAndRearrangement() {
    let saved = [display(), display("internal", x: 0, y: 0)]
    var workArea = saved
    workArea[0].visibleFrame.height -= 60
    workArea[1].visibleFrame.y += 10
    #expect(LayoutDisplay.sameTopology(saved, workArea.reversed()))
    var moved = saved; moved[0].frame.x += 10
    #expect(!LayoutDisplay.sameTopology(saved, moved))
    #expect(!LayoutDisplay.sameTopology(saved, [saved[0]]))
}
@Test func layoutUsesDisplayRelativeCoordinatesIncludingDisplaysAboveAndLeft() {
    let saved = window()
    #expect(saved.target(on: [display()]) == LayoutRect(x: -1820, y: -1030, width: 800, height: 600))
    #expect(saved.target(on: [display(x: 1920, y: 0)]) == LayoutRect(x: 2020, y: 50, width: 800, height: 600))
    #expect(saved.target(on: [display("other")]) == nil)
}
@Test func layoutClampsOversizedAndOffscreenWindowsToVisibleArea() {
    let visible = display(x: 0, y: 0).visibleFrame
    let oversized = LayoutRect(x: -500, y: -500, width: 3000, height: 2000).fitted(to: visible)
    #expect(oversized == visible)
    #expect(LayoutRect(x: 1900, y: 1000, width: 800, height: 600).fitted(to: visible)
        == LayoutRect(x: 1120, y: 425, width: 800, height: 600))
}
@Test func layoutRejectsCorruptEmptyDuplicateAndNonfiniteSnapshots() throws {
    var saved = WindowLayoutSnapshot(displays: [display()], windows: [window()])
    #expect(saved.isValid)
    #expect(WindowLayoutSnapshot.decode(try JSONEncoder().encode(saved)) == saved)
    #expect(WindowLayoutSnapshot.decode(Data("invalid".utf8)) == nil)
    #expect(WindowLayoutSnapshot.decode(Data(repeating: 0, count: 1_048_577)) == nil)
    saved.windows.append(saved.windows[0]); #expect(!saved.isValid)
    saved.windows.removeLast(); saved.windows[0].frame.x = .infinity; #expect(!saved.isValid)
    saved.windows = []; #expect(!saved.isValid)
    saved.windows = [window("missing")]; #expect(!saved.isValid)
}
