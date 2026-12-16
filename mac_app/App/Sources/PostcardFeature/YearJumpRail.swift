import SwiftUI
import TLEModels

/// Right-edge vertical timeline rail powered by `store.yearOffsets(filter:sort:)`.
/// Clicking or dragging jumps `PostcardCollectionView` straight to `offset.firstIndex`.
public struct YearJumpRail: View {
    public let yearOffsets: [YearOffset]
    public let activeYear: Int?
    public let onJumpToOffset: (YearOffset) -> Void

    @State private var draggedOffset: YearOffset?
    @State private var dragPointY: CGFloat = 0
    @State private var isDragging = false

    public init(
        yearOffsets: [YearOffset],
        activeYear: Int?,
        onJumpToOffset: @escaping (YearOffset) -> Void
    ) {
        self.yearOffsets = yearOffsets
        self.activeYear = activeYear
        self.onJumpToOffset = onJumpToOffset
    }

    public var body: some View {
        GeometryReader { proxy in
            let height = max(proxy.size.height, 1)
            let displayed = visibleLabels(forHeight: height)

            ZStack(alignment: .trailing) {
                VStack(spacing: 0) {
                    ForEach(displayed, id: \.year) { offset in
                        let isHighlighted = (draggedOffset?.year ?? activeYear) == offset.year
                        Spacer(minLength: 0)
                        Text(String(offset.year))
                            .font(.caption2.monospacedDigit().weight(isHighlighted ? .bold : .medium))
                            .foregroundStyle(isHighlighted ? PostcardTheme.activePillInk : PostcardTheme.secondaryInk)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                isHighlighted ? PostcardTheme.activePillFill : Color.clear,
                                in: Capsule()
                            )
                        Spacer(minLength: 0)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .onChanged { value in
                            guard !yearOffsets.isEmpty else { return }
                            isDragging = true
                            dragPointY = min(max(value.location.y, 12), height - 12)
                            let target = offset(atY: value.location.y, height: height)
                            if draggedOffset?.year != target.year {
                                draggedOffset = target
                                onJumpToOffset(target)
                            }
                        }
                        .onEnded { _ in
                            isDragging = false
                            draggedOffset = nil
                        }
                )

                if isDragging, let draggedOffset {
                    HStack(spacing: 6) {
                        Text(String(draggedOffset.year))
                            .font(.headline.monospacedDigit().weight(.bold))
                            .foregroundStyle(PostcardTheme.activePillInk)
                        Text("\(draggedOffset.count.formatted())")
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(PostcardTheme.activePillInk.opacity(0.8))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(PostcardTheme.activePillFill, in: Capsule())
                    .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
                    .offset(x: -58, y: dragPointY - height / 2)
                    .allowsHitTesting(false)
                }
            }
        }
        .frame(width: 54)
        .background(PostcardTheme.topBarBackground.opacity(0.65))
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(PostcardTheme.hairlineBorder)
                .frame(width: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Year timeline rail")
    }

    private func offset(atY y: CGFloat, height: CGFloat) -> YearOffset {
        let padding: CGFloat = 8
        let usable = max(height - padding * 2, 1)
        let fraction = min(max((y - padding) / usable, 0), 0.9999)
        let idx = min(max(Int(fraction * CGFloat(yearOffsets.count)), 0), yearOffsets.count - 1)
        return yearOffsets[idx]
    }

    private func visibleLabels(forHeight height: CGFloat) -> [YearOffset] {
        guard !yearOffsets.isEmpty else { return [] }
        let maxLabels = max(2, Int((height - 16) / 22))
        if yearOffsets.count <= maxLabels {
            return yearOffsets
        }
        let step = max(2, Int(ceil(Double(yearOffsets.count) / Double(maxLabels))))
        var result: [YearOffset] = []
        for (i, item) in yearOffsets.enumerated() {
            if i == 0 || i == yearOffsets.count - 1 || i % step == 0 {
                result.append(item)
            }
        }
        return result
    }
}
