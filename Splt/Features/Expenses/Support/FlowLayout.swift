import SwiftUI

/// Lays views out in rows, wrapping to a new row when one is full. Used for people chips and the
/// options under the split. `alignment` places each row, so a centered block stays centered when it wraps.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    var alignment: HorizontalAlignment = .leading

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        return CGSize(width: rows.width, height: rows.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = arrange(width: bounds.width, subviews: subviews)
        // how far each row moves in: nothing for leading, half its spare room for center, all of it for trailing
        var rowEnds: [CGFloat: CGFloat] = [:]
        for frame in rows.frames { rowEnds[frame.minY] = max(rowEnds[frame.minY] ?? 0, frame.maxX) }
        let share: CGFloat = alignment == .center ? 0.5 : alignment == .trailing ? 1 : 0
        for (index, frame) in rows.frames.enumerated() {
            let inset = max(bounds.width - (rowEnds[frame.minY] ?? frame.maxX), 0) * share
            subviews[index].place(
                at: CGPoint(x: bounds.minX + inset + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> (frames: [CGRect], width: CGFloat, height: CGFloat) {
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0
        for subview in subviews {
            // each view at its natural width, so one with a flexible part (an underline) doesn't claim a whole row;
            // only a view wider than the row is offered the row's width, to wrap its text
            var size = subview.sizeThatFits(.unspecified)
            if width.isFinite, size.width > width {
                size = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
            }
            // placing happens in the width this reported, so a rounding difference must not push the last view down a row
            if x > 0, x + size.width > width + 0.5 {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            usedWidth = max(usedWidth, x - spacing)
        }
        return (frames, usedWidth, y + rowHeight)
    }
}
