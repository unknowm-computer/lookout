import LookoutCore
import SwiftUI

/// Draw whole paths rather than a view/mark for every sample. No display-link or animation loop.
struct MetricChart: View {
    @Environment(\.activityRateBasis) private var rateBasis
    let metric: Metric
    let history: [HistoryPoint]
    let end: Date
    let color: Color
    private var upperBound: Double {
        if metric == .cooling { return 120 }
        if metric == .power { return ChartData.energyUpperBound(history: history) }
        guard (metric == .network || metric == .disk) else { return 100 }
        return ChartData.rateUpperBound(history: history, minimum: rateBasis == .data ? 1000 : 1)
    }
    var body: some View {
        let bound = upperBound
        HStack(spacing: 5) {
            Canvas { context, size in
                var grid = Path()
                for fraction in [0.0, 0.5, 1.0] {
                    let y = max(0.5, min(size.height - 0.5, size.height * fraction))
                    grid.move(to: CGPoint(x: 0, y: y)); grid.addLine(to: CGPoint(x: size.width, y: y))
                }
                context.stroke(grid, with: .color(.secondary.opacity(0.18)), style: StrokeStyle(lineWidth: 0.5, dash: [2, 3]))
                context.clip(to: Path(CGRect(origin: .zero, size: size)))
                if metric == .cpu {
                    drawSeries(context: &context, size: size, upper: bound, value: \.secondary, color: .blue, fill: true)
                    drawSeries(context: &context, size: size, upper: bound, value: \.primary, baseline: \.secondary, color: .orange, fill: true)
                } else {
                    drawSeries(context: &context, size: size, upper: bound, value: \.primary, color: color, fill: metric != .cooling)
                    if metric == .network || metric == .disk || metric == .cooling {
                        drawSeries(context: &context, size: size, upper: bound, value: \.secondary, color: .orange, fill: false)
                    }
                }
            }
            VStack(alignment: .trailing, spacing: 0) {
                Text(axisLabel(bound))
                Spacer(minLength: 0)
                Text(axisLabel(bound / 2))
                Spacer(minLength: 0)
                Text(axisLabel(0))
            }.font(.system(size: 8)).foregroundStyle(.secondary)
                .frame(width: (metric == .network || metric == .disk || metric == .power) ? 48 : metric == .cooling ? 34 : 22, alignment: .trailing)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.text("\(metric.title) 최근 5분 그래프"))
        .accessibilityValue(accessibilitySummary)
    }
    private var accessibilitySummary: String {
        if metric == .cooling {
            let cpu = history.last?.primary.map(ValueFormat.temperature) ?? L10n.text("측정값 없음")
            let gpu = history.last?.secondary.map(ValueFormat.temperature) ?? L10n.text("측정값 없음")
            return "\(L10n.text("CPU 최고")) \(cpu), \(L10n.text("GPU 최고")) \(gpu)"
        }
        return history.last?.primary.map {
            (metric == .network || metric == .disk) ? rateBasis.format($0, for: metric) : metric == .power ? ValueFormat.watts($0) : ValueFormat.percent($0)
        } ?? L10n.text("측정값 없음")
    }
    private func axisLabel(_ value: Double) -> String {
        (metric == .network || metric == .disk) ? rateBasis.format(value, for: metric) : metric == .power ? ValueFormat.watts(value) : metric == .cooling ? ValueFormat.temperature(value) : "\(Int(value))"
    }
    private func drawSeries(context: inout GraphicsContext, size: CGSize, upper: Double,
                            value: KeyPath<HistoryPoint, Double?>, baseline: KeyPath<HistoryPoint, Double?>? = nil,
                            color: Color, fill: Bool) {
        let start = end.addingTimeInterval(-300)
        var coordinates: [CGPoint] = []
        var lowerEdge: [CGPoint] = []
        func flush() {
            drawPath(context: &context, size: size, coordinates: coordinates, lowerEdge: lowerEdge, color: color, fill: fill)
            coordinates.removeAll(keepingCapacity: true)
            lowerEdge.removeAll(keepingCapacity: true)
        }
        func y(_ value: Double) -> CGFloat { size.height * (1 - min(upper, max(0, value)) / upper) }
        var activeSegment: Int?
        for point in history {
            guard point.date >= start && point.date <= end else { continue }
            if activeSegment != point.segment {
                flush()
                activeSegment = point.segment
            }
            guard let top = point[keyPath: value], top.isFinite else { flush(); continue }
            let x = point.date.timeIntervalSince(start) / 300 * size.width
            if let baseline {
                guard let bottom = point[keyPath: baseline], bottom.isFinite else { flush(); continue }
                lowerEdge.append(CGPoint(x: x, y: y(bottom)))
            }
            coordinates.append(CGPoint(x: x, y: y(top)))
        }
        flush()
    }
    private func drawPath(context: inout GraphicsContext, size: CGSize, coordinates: [CGPoint], lowerEdge: [CGPoint], color: Color, fill: Bool) {
        guard let first = coordinates.first, let last = coordinates.last else { return }
        var line = Path()
        line.move(to: first)
        for coordinate in coordinates.dropFirst() { line.addLine(to: coordinate) }
        if fill {
            var area = line
            if lowerEdge.isEmpty {
                area.addLine(to: CGPoint(x: last.x, y: size.height))
                area.addLine(to: CGPoint(x: first.x, y: size.height))
            } else {
                for coordinate in lowerEdge.reversed() { area.addLine(to: coordinate) }
            }
            area.closeSubpath()
            context.fill(area, with: .color(color.opacity(metric == .cpu ? 0.3 : 0.12)))
        }
        context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 1.2, lineJoin: .round))
        if coordinates.count == 1 {
            context.fill(Path(ellipseIn: CGRect(x: first.x - 1, y: first.y - 1, width: 2, height: 2)), with: .color(color))
        }
    }
}
