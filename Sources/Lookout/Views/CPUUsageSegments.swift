import LookoutCore
import SwiftUI

func cpuUsageSegments(total: Double?, user: Double?) -> [UsageBarSegment] {
    guard let total, let user, (0...100).contains(total), (0...total).contains(user) else { return [] }

    func segment(_ id: String, _ title: String, _ percent: Double, _ color: Color) -> UsageBarSegment {
        UsageBarSegment(id: id, title: title, fraction: percent / 100, color: color,
                        summary: "\(title) \(ValueFormat.percent(percent))")
    }
    return [
        segment("user", L10n.text("사용자"), user, .blue),
        segment("system", L10n.text("시스템"), total - user, .orange),
        segment("idle", L10n.text("유휴"), 100 - total, .secondary.opacity(0.28))
    ]
}
