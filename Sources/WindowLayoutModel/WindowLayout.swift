import Foundation

public struct LayoutRect: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }
    public var isValid: Bool {
        [x, y, width, height].allSatisfy { $0.isFinite && abs($0) < 100_000 }
            && width > 0 && height > 0
    }
    public func intersectionArea(with other: Self) -> Double {
        max(0, min(x + width, other.x + other.width) - max(x, other.x))
            * max(0, min(y + height, other.y + other.height) - max(y, other.y))
    }
    public func fitted(to visible: Self) -> Self {
        let w = min(width, visible.width), h = min(height, visible.height)
        return Self(x: min(max(x, visible.x), visible.x + visible.width - w),
                    y: min(max(y, visible.y), visible.y + visible.height - h), width: w, height: h)
    }
}

public struct LayoutDisplay: Codable, Equatable, Sendable {
    public var id: String
    public var frame: LayoutRect
    public var visibleFrame: LayoutRect
    /// Vendor, model and serial together. Older snapshots and some displays lack this identifier.
    public var hardwareDigest: Data?
    public init(id: String, frame: LayoutRect, visibleFrame: LayoutRect, hardwareDigest: Data? = nil) {
        self.id = id; self.frame = frame; self.visibleFrame = visibleFrame
        self.hardwareDigest = hardwareDigest
    }
}

public struct LayoutWindow: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var bundleID: String
    public var pid: Int32
    public var launchDate: Date
    public var identifier: String
    public var title: String
    /// Digest of the document URL supplied by Accessibility, when available.
    public var documentDigest: Data?
    public var displayID: String
    /// Position relative to the saved display, in Accessibility's top-left coordinates.
    public var frame: LayoutRect
    public init(id: UUID = UUID(), bundleID: String, pid: Int32, launchDate: Date,
                identifier: String, title: String, displayID: String, frame: LayoutRect, documentDigest: Data? = nil) {
        self.id = id; self.bundleID = bundleID; self.pid = pid; self.launchDate = launchDate
        self.identifier = identifier; self.title = title; self.displayID = displayID; self.frame = frame
        self.documentDigest = documentDigest
    }
    public func target(on displays: [LayoutDisplay]) -> LayoutRect? {
        guard let display = displays.first(where: { $0.id == displayID }) else { return nil }
        return LayoutRect(x: display.frame.x + frame.x, y: display.frame.y + frame.y,
                          width: frame.width, height: frame.height).fitted(to: display.visibleFrame)
    }
}

public struct WindowLayoutSnapshot: Codable, Equatable, Sendable {
    public var date: Date
    public var displays: [LayoutDisplay]
    public var windows: [LayoutWindow]
    public var manuallySaved: Bool?
    public var savedWithOmissions: Bool?
    public var savedDuringPendingRestore: Bool?
    public init(date: Date = Date(), displays: [LayoutDisplay], windows: [LayoutWindow], savedWithOmissions: Bool? = nil) {
        self.date = date; self.displays = displays; self.windows = windows
        self.savedWithOmissions = savedWithOmissions
    }
    public var isValid: Bool {
        !displays.isEmpty && displays.count <= 16 && !windows.isEmpty && windows.count <= 200
            && date.timeIntervalSince1970.isFinite
            && Set(displays.map(\.id)).count == displays.count
            && displays.allSatisfy {
                !$0.id.isEmpty && $0.id.count <= 256 && $0.frame.isValid && $0.visibleFrame.isValid
                    && ($0.hardwareDigest.map { $0.count == 32 } ?? true)
            }
            && Set(windows.map(\.id)).count == windows.count
            && windows.allSatisfy { window in
                window.pid > 0 && !window.bundleID.isEmpty && window.bundleID.count <= 512
                    && window.launchDate.timeIntervalSince1970.isFinite
                    && window.identifier.count <= 4096 && window.title.count <= 4096
                    && (window.documentDigest.map { $0.count == 32 } ?? true)
                    && window.frame.isValid && displays.contains { $0.id == window.displayID }
            }
    }
    public static func decode(_ data: Data?) -> Self? {
        guard let data, data.count <= 1_048_576,
              let value = try? JSONDecoder().decode(Self.self, from: data), value.isValid else { return nil }
        return value
    }
}
