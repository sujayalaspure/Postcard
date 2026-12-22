import AppKit

/// Justified rows: every row has the same height and fills the full width, each item's width
/// following its aspect ratio. Frames are computed once per (width, row height, data) and cached;
/// the data comes from closures so unloaded pages still lay out from the aspect array.
final class PostcardJustifiedLayout: NSCollectionViewLayout {
    var rowHeight: CGFloat = 140
    var spacing: CGFloat = 8
    var insets = NSEdgeInsets(top: 12, left: 14, bottom: 14, right: 14)
    var headerHeight: CGFloat = 0

    var sectionCount: () -> Int = { 0 }
    var itemCount: (Int) -> Int = { _ in 0 }
    /// width / height, <= 0 when unknown.
    var aspect: (Int, Int) -> CGFloat = { _, _ in 0 }

    private struct Row { var minY: CGFloat; var maxY: CGFloat; var section: Int; var start: Int; var end: Int }

    private var dirty = true
    private var cachedWidth: CGFloat = -1
    private var frames: [[CGRect]] = []
    private var rowOf: [[Int32]] = []
    private var rows: [Row] = []
    private var sectionSpans: [(top: CGFloat, bottom: CGFloat)] = []
    private var contentHeight: CGFloat = 0

    /// Call before reloading data or after changing the closures' answers.
    func markDirty() { dirty = true }

    override var collectionViewContentSize: NSSize {
        NSSize(width: collectionView?.bounds.width ?? 0, height: contentHeight)
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool {
        newBounds.width != cachedWidth || headerHeight > 0 // headers pin to the visible top
    }

    override func prepare() {
        super.prepare()
        let width = collectionView?.bounds.width ?? 0
        guard dirty || width != cachedWidth else { return }
        dirty = false
        cachedWidth = width
        frames = []; rowOf = []; rows = []; sectionSpans = []; contentHeight = 0
        let avail = width - insets.left - insets.right
        guard avail > 0 else { return }

        func clamp(_ a: CGFloat) -> CGFloat { a > 0 ? min(max(a, 0.5), 3) : 4.0 / 3.0 }

        var rowAspects: [CGFloat] = []
        rowAspects.reserveCapacity(64)
        var y: CGFloat = 0
        for s in 0..<sectionCount() {
            let n = itemCount(s)
            let top = y
            y += headerHeight + insets.top
            var sectionFrames = [CGRect](repeating: .zero, count: n)
            var sectionRowOf = [Int32](repeating: 0, count: n)
            var i = 0
            while i < n {
                var sum: CGFloat = 0
                var j = i
                rowAspects.removeAll(keepingCapacity: true)
                while j < n {
                    let a = clamp(aspect(s, j))
                    let gaps = spacing * CGFloat(j - i)
                    if (sum + a) * rowHeight + gaps > avail, j > i {
                        // Take the item only if that leaves the row closer to the target height.
                        let hWith = (avail - gaps) / (sum + a)
                        let hWithout = (avail - spacing * CGFloat(j - i - 1)) / sum
                        if abs(hWith - rowHeight) < abs(hWithout - rowHeight) {
                            sum += a
                            rowAspects.append(a)
                            j += 1
                        }
                        break
                    }
                    sum += a
                    rowAspects.append(a)
                    j += 1
                }
                let count = j - i
                let gaps = spacing * CGFloat(count - 1)
                let natural = sum * rowHeight + gaps
                let isShortLastRow = j >= n && natural < avail
                let h = isShortLastRow ? rowHeight : (avail - gaps) / sum
                var x = insets.left
                for k in 0..<count {
                    let w = (isShortLastRow || k < count - 1)
                        ? (rowAspects[k] * h).rounded(.down)
                        : max(0, width - insets.right - x)
                    sectionFrames[i + k] = CGRect(x: x, y: y, width: w, height: h)
                    sectionRowOf[i + k] = Int32(rows.count)
                    x += w + spacing
                }
                rows.append(Row(minY: y, maxY: y + h, section: s, start: i, end: j))
                y += h + spacing
                i = j
            }
            if n > 0 { y -= spacing }
            y += insets.bottom
            frames.append(sectionFrames)
            rowOf.append(sectionRowOf)
            sectionSpans.append((top, y))
        }
        contentHeight = y
    }

    private func itemAttributes(_ s: Int, _ i: Int) -> NSCollectionViewLayoutAttributes {
        let a = NSCollectionViewLayoutAttributes(forItemWith: IndexPath(item: i, section: s))
        a.frame = frames[s][i]
        return a
    }

    private func headerAttributes(_ s: Int, visibleMinY: CGFloat) -> NSCollectionViewLayoutAttributes {
        let a = NSCollectionViewLayoutAttributes(
            forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader,
            with: IndexPath(item: 0, section: s))
        let span = sectionSpans[s]
        let y = min(max(visibleMinY, span.top), span.bottom - headerHeight)
        a.frame = CGRect(x: 0, y: y, width: cachedWidth, height: headerHeight)
        a.zIndex = 100
        return a
    }

    override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
        var out: [NSCollectionViewLayoutAttributes] = []
        // First row whose bottom is at or below the rect's top.
        var lo = 0, hi = rows.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if rows[mid].maxY < rect.minY { lo = mid + 1 } else { hi = mid }
        }
        var r = lo
        while r < rows.count, rows[r].minY <= rect.maxY {
            let row = rows[r]
            for i in row.start..<row.end { out.append(itemAttributes(row.section, i)) }
            r += 1
        }
        if headerHeight > 0 {
            var slo = 0, shi = sectionSpans.count
            while slo < shi {
                let mid = (slo + shi) / 2
                if sectionSpans[mid].bottom < rect.minY { slo = mid + 1 } else { shi = mid }
            }
            var s = slo
            while s < sectionSpans.count, sectionSpans[s].top <= rect.maxY {
                out.append(headerAttributes(s, visibleMinY: rect.minY))
                s += 1
            }
        }
        return out
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? {
        guard frames.indices.contains(indexPath.section), frames[indexPath.section].indices.contains(indexPath.item)
        else { return nil }
        return itemAttributes(indexPath.section, indexPath.item)
    }

    override func layoutAttributesForSupplementaryView(
        ofKind elementKind: NSCollectionView.SupplementaryElementKind, at indexPath: IndexPath
    ) -> NSCollectionViewLayoutAttributes? {
        guard elementKind == NSCollectionView.elementKindSectionHeader, headerHeight > 0,
              sectionSpans.indices.contains(indexPath.section) else { return nil }
        return headerAttributes(indexPath.section, visibleMinY: collectionView?.visibleRect.minY ?? 0)
    }

    /// The item in the row above/below `ip` whose centre is closest horizontally (keyboard ↑ ↓).
    func neighbor(of ip: IndexPath, up: Bool) -> IndexPath? {
        guard rowOf.indices.contains(ip.section), rowOf[ip.section].indices.contains(ip.item) else { return nil }
        let next = Int(rowOf[ip.section][ip.item]) + (up ? -1 : 1)
        guard rows.indices.contains(next) else { return nil }
        let midX = frames[ip.section][ip.item].midX
        let row = rows[next]
        let best = (row.start..<row.end).min {
            abs(frames[row.section][$0].midX - midX) < abs(frames[row.section][$1].midX - midX)
        }
        return best.map { IndexPath(item: $0, section: row.section) }
    }
}
