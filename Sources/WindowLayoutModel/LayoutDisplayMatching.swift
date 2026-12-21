extension LayoutDisplay {
    public static func matches(_ saved: [Self], _ current: [Self]) -> Bool {
        idMapping(from: saved, to: current) != nil
    }

    /// Resolve the entire set before moving a window. Never assign a live screen twice.
    static func idMapping(from saved: [Self], to current: [Self]) -> [String: String]? {
        guard !saved.isEmpty, saved.count == current.count,
              Set(saved.map(\.id)).count == saved.count,
              Set(current.map(\.id)).count == current.count else { return nil }
        var resolved: [String: Self] = [:]
        for old in saved {
            if let live = current.first(where: { $0.id == old.id && !$0.conflicts(with: old) }) {
                resolved[old.id] = live
            } else if let digest = old.hardwareDigest {
                // Some monitors report the same factory serial. Never break ties by enumeration order.
                let candidates = current.filter { $0.hardwareDigest == digest }
                guard candidates.count == 1, saved.filter({ $0.hardwareDigest == digest }).count == 1 else { return nil }
                resolved[old.id] = candidates[0]
            }
        }
        let used = Set(resolved.values.map(\.id))
        guard used.count == resolved.count else { return nil }

        // With no serial history, require one unmatched pair and a consistent position
        // relative to every known screen. A single screen has no independent anchor.
        if resolved.count != saved.count {
            guard !resolved.isEmpty, resolved.count == saved.count - 1,
                  let old = saved.first(where: { resolved[$0.id] == nil }),
                  let live = current.first(where: { !used.contains($0.id) }) else { return nil }
            for anchor in saved where anchor.id != old.id {
                let position = old.position(relativeTo: anchor)
                guard let other = resolved[anchor.id], position != (0, 0),
                      position == live.position(relativeTo: other) else { return nil }
            }
            resolved[old.id] = live
        }
        for old in saved {
            guard let live = resolved[old.id], abs(old.frame.width - live.frame.width) < 1,
                  abs(old.frame.height - live.frame.height) < 1 else { return nil }
        }
        return resolved.mapValues(\.id)
    }

    private func conflicts(with other: Self) -> Bool {
        guard let hardwareDigest, let second = other.hardwareDigest else { return false }
        return hardwareDigest != second
    }

    private func position(relativeTo anchor: Self) -> (Int, Int) {
        func direction(_ start: Double, _ length: Double, _ other: Double, _ otherLength: Double) -> Int {
            if start + length <= other { return -1 }
            if start >= other + otherLength { return 1 }
            return 0
        }
        return (direction(frame.x, frame.width, anchor.frame.x, anchor.frame.width),
                direction(frame.y, frame.height, anchor.frame.y, anchor.frame.height))
    }

    /// Within a single capture, even a resolvable UUID change invalidates the sample.
    /// Dock and menu bar work-area changes are harmless.
    public static func sameTopology(_ lhs: [Self], _ rhs: [Self]) -> Bool {
        !lhs.isEmpty && lhs.count == rhs.count && Set(lhs.map(\.id)).count == lhs.count
            && lhs.allSatisfy { display in
                rhs.contains { $0.id == display.id && $0.frame == display.frame && !$0.conflicts(with: display) }
            }
    }
}

extension WindowLayoutSnapshot {
    /// Keep saved IDs intact for the on-disk backup and preview ordering.
    public func windowsForRestore(on current: [LayoutDisplay]) -> [LayoutWindow]? {
        guard let ids = LayoutDisplay.idMapping(from: displays, to: current) else { return nil }
        var targets = windows
        for index in targets.indices {
            guard let id = ids[targets[index].displayID] else { return nil }
            targets[index].displayID = id
        }
        return targets
    }
}
