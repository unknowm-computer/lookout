import SwiftUI

/// Keeping the same subviews in one layout preserves disclosures when switching columns.
struct DetailMetricColumns: Layout {
    let columns: Int
    static let preferredColumnWidth: CGFloat = 340
    private static let dividerWidth: CGFloat = 1

    static func preferredWidth(for columns: Int) -> CGFloat {
        preferredColumnWidth * CGFloat(columns) + dividerWidth * CGFloat(columns - 1)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? Self.preferredWidth(for: columns)
        return CGSize(width: width, height: arrange(width: width, subviews: subviews))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        arrange(width: bounds.width, subviews: subviews) { subview, offset, size in
            subview.place(at: CGPoint(x: bounds.minX + offset.x, y: bounds.minY + offset.y),
                          anchor: .topLeading, proposal: size)
        }
    }

    @discardableResult
    private func arrange(width: CGFloat, subviews: Subviews,
                         place: ((LayoutSubview, CGPoint, ProposedViewSize) -> Void)? = nil) -> CGFloat {
        let spacing = Self.dividerWidth
        let columnWidth = max(0, width - CGFloat(columns - 1) * spacing) / CGFloat(columns)
        let proposal = ProposedViewSize(width: columnWidth, height: nil)
        var heights = Array(repeating: CGFloat.zero, count: columns)
        for (index, subview) in subviews.enumerated() {
            let column = index % columns
            let height = subview.sizeThatFits(proposal).height
            place?(subview, CGPoint(x: CGFloat(column) * (columnWidth + spacing), y: heights[column]), proposal)
            heights[column] += height
        }
        return heights.max() ?? 0
    }
}
