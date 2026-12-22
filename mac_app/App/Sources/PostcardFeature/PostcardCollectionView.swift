import AppCore
import AppKit
import GalleryFeature
import Quartz
import SwiftUI
import TLEModels

public struct PostcardYearJumpRequest: Equatable, Sendable {
    public let id: UUID
    public let targetIndex: Int

    public init(id: UUID = UUID(), targetIndex: Int) {
        self.id = id
        self.targetIndex = targetIndex
    }
}

/// Virtualized AppKit `NSCollectionView` grid for Postcard V2 supporting:
/// - O(1) sparse SQLite paging (never loading full library into memory)
/// - Bucketed `ThumbnailLoader` requests (`128, 192, 256, 384, 512`) with cancellation on reuse
/// - Prefetching ahead/behind visible items
/// - Optional `Group by day` section headers
/// - Offline drive detection via `NSWorkspace` mount/unmount notifications
/// - Keyboard navigation (`←/→/↑/↓`, `Tab` Quick Look, `Return`/`Enter` detail open)
public struct PostcardCollectionView: NSViewRepresentable {
    public let model: AppModel
    public let filter: MediaGridFilter
    public let sort: MediaGridSort
    public let groupByDay: Bool
    public let thumbnailSide: CGFloat
    public let totalCount: Int
    public let yearOffsets: [YearOffset]
    public let reloadToken: Int
    public let jumpRequest: PostcardYearJumpRequest?
    public let preloadedRows: [MediaGridRow]?
    public let matchedMomentsByID: [Int64: [Double]]
    public let scrollToSelection: Bool
    @Binding public var selectedMediaID: Int64?
    @Binding public var activeYear: Int?
    public let onOpenDetail: (_ mediaID: Int64, _ contextIDs: [Int64]) -> Void
    public let onOpenDetailWithMoments: ((_ mediaID: Int64, _ contextIDs: [Int64], _ matchedMoments: [Double]) -> Void)?
    public let onSetCover: ((MediaGridRow) -> Void)?

    public init(
        model: AppModel,
        filter: MediaGridFilter,
        sort: MediaGridSort,
        groupByDay: Bool,
        thumbnailSide: CGFloat,
        totalCount: Int,
        yearOffsets: [YearOffset],
        reloadToken: Int,
        jumpRequest: PostcardYearJumpRequest?,
        preloadedRows: [MediaGridRow]? = nil,
        matchedMomentsByID: [Int64: [Double]] = [:],
        scrollToSelection: Bool = false,
        selectedMediaID: Binding<Int64?>,
        activeYear: Binding<Int?>,
        onOpenDetail: @escaping (_ mediaID: Int64, _ contextIDs: [Int64]) -> Void,
        onOpenDetailWithMoments: ((_ mediaID: Int64, _ contextIDs: [Int64], _ matchedMoments: [Double]) -> Void)? = nil,
        onSetCover: ((MediaGridRow) -> Void)? = nil
    ) {
        self.model = model
        self.filter = filter
        self.sort = sort
        self.groupByDay = groupByDay
        self.thumbnailSide = thumbnailSide
        self.totalCount = totalCount
        self.yearOffsets = yearOffsets
        self.reloadToken = reloadToken
        self.jumpRequest = jumpRequest
        self.preloadedRows = preloadedRows
        self.matchedMomentsByID = matchedMomentsByID
        self.scrollToSelection = scrollToSelection
        self._selectedMediaID = selectedMediaID
        self._activeYear = activeYear
        self.onOpenDetail = onOpenDetail
        self.onOpenDetailWithMoments = onOpenDetailWithMoments
        self.onSetCover = onSetCover
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    public func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.automaticallyAdjustsContentInsets = false

        let layout = PostcardJustifiedLayout()
        layout.rowHeight = thumbnailSide
        layout.headerHeight = groupByDay ? 32 : 0

        let collectionView = PostcardNSCollectionView()
        collectionView.collectionViewLayout = layout
        collectionView.isSelectable = true
        collectionView.allowsMultipleSelection = false
        collectionView.allowsEmptySelection = true
        collectionView.backgroundColors = [.clear]
        collectionView.register(
            PostcardGridCell.self,
            forItemWithIdentifier: PostcardGridCell.reuseIdentifier
        )
        collectionView.register(
            PostcardDayHeaderView.self,
            forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader,
            withIdentifier: PostcardDayHeaderView.reuseIdentifier
        )

        let coordinator = context.coordinator
        collectionView.dataSource = coordinator
        collectionView.delegate = coordinator
        collectionView.prefetchDataSource = coordinator
        coordinator.attach(collectionView: collectionView, scrollView: scrollView, layout: layout)

        scrollView.documentView = collectionView
        return scrollView
    }

    public func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.update(from: self)
    }
}

// MARK: - Day Sections

private struct PostcardDaySection {
    let dayKey: String
    let title: String
    let startGlobalIndex: Int
    var rows: [MediaGridRow]
}

private enum PostcardDayFormatter {
    private static let gmtCalendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .gmt
        return c
    }()

    static func dayKey(from capturedLocal: String?) -> String? {
        guard let capturedLocal, capturedLocal.count >= 10 else { return nil }
        return String(capturedLocal.prefix(10))
    }

    static func dayTitle(for dayKey: String?) -> String {
        guard let dayKey else { return "Unknown date" }
        let parts = dayKey.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3,
              let date = gmtCalendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else {
            return dayKey
        }
        return date.formatted(Date.FormatStyle(timeZone: .gmt).weekday(.abbreviated).month(.abbreviated).day().year())
    }

    static func durationString(_ seconds: Double?) -> String? {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return nil }
        let total = Int(seconds.rounded())
        if total >= 3600 {
            return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
        }
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    static func year(from capturedLocal: String?) -> Int? {
        guard let capturedLocal, capturedLocal.count >= 4 else { return nil }
        return Int(capturedLocal.prefix(4))
    }
}

// MARK: - Coordinator

extension PostcardCollectionView {
    @MainActor
    public final class Coordinator: NSObject,
        NSCollectionViewDataSource,
        NSCollectionViewDelegate,
        NSCollectionViewDelegateFlowLayout,
        NSCollectionViewPrefetching
    {
        private var parent: PostcardCollectionView
        private weak var collectionView: PostcardNSCollectionView?
        private weak var scrollView: NSScrollView?
        private weak var flowLayout: PostcardJustifiedLayout?
        private let quickLookBridge = QuickLookBridge()

        private let pageSize = 200
        private let maxCachedPages = 24
        private static let maxAvailabilityCacheEntries = 4_096
        private static let ioQueue = DispatchQueue(label: "com.sujayalaspure.postcard.io", qos: .utility)

        private var generation = 0
        private var lastAppliedQueryKey: QueryKey?
        private var lastAppliedReloadToken = -1
        private var lastHandledJumpID: UUID?
        private var lastScrolledMediaID: Int64?
        private var lastSide: CGFloat = 0

        // Flat sparse paging state
        private var flatTotalCount = 0
        private var pages: [Int: [MediaGridRow]] = [:]
        private var pageAccessOrder: [Int] = []
        private var inFlightPages: Set<Int> = []
        private var mediaIDToIndexPath: [Int64: IndexPath] = [:]
        private nonisolated(unsafe) var pageTasks: [Int: Task<Void, Never>] = [:]

        // Grouped-by-day state (loaded incrementally from offset 0)
        private var groupedRows: [MediaGridRow] = []
        private var daySections: [PostcardDaySection] = []
        private var isLoadingGroupedTail = false
        private nonisolated(unsafe) var groupedTailTask: Task<Void, Never>?

        // Offline availability cache & observers
        private var availabilityCache: [String: Bool] = [:]
        private var checkingAvailabilityPaths: Set<String> = []
        private nonisolated(unsafe) var mountObservers: [NSObjectProtocol] = []
        private nonisolated(unsafe) var boundsObserver: NSObjectProtocol?
        private nonisolated(unsafe) var aspectObserver: NSObjectProtocol?
        /// width / height of every item in grid order (0 = unknown); drives the justified rows.
        private var globalAspects: [Float] = []
        private nonisolated(unsafe) var aspectsTask: Task<Void, Never>?
        private nonisolated(unsafe) var prefetchTasks: [Int64: Task<Void, Never>] = [:]
        private nonisolated(unsafe) var jumpTask: Task<Void, Never>?

        private struct QueryKey: Equatable {
            let filter: MediaGridFilter
            let sort: MediaGridSort
            let groupByDay: Bool
            let preloadedRows: [MediaGridRow]?
            let matchedMomentsByID: [Int64: [Double]]
        }

        init(parent: PostcardCollectionView) {
            self.parent = parent
            self.lastSide = parent.thumbnailSide
            super.init()

            quickLookBridge.onSelectionChanged = { [weak self] mediaID in
                self?.selectMediaFromQuickLook(mediaID)
            }
            quickLookBridge.onRequestMoreItems = { [weak self] _ in
                self?.prefetchAfterQuickLookEdge()
            }
            quickLookBridge.sourceRectProvider = { [weak self] mediaID in
                self?.screenRect(forMediaID: mediaID) ?? .zero
            }
            quickLookBridge.transitionImageProvider = { [weak self] mediaID in
                self?.transitionImage(forMediaID: mediaID)
            }
        }

        deinit {
            for task in pageTasks.values { task.cancel() }
            groupedTailTask?.cancel()
            aspectsTask?.cancel()
            for task in prefetchTasks.values { task.cancel() }
            jumpTask?.cancel()
            for observer in mountObservers {
                NSWorkspace.shared.notificationCenter.removeObserver(observer)
                NotificationCenter.default.removeObserver(observer)
            }
            if let boundsObserver {
                NotificationCenter.default.removeObserver(boundsObserver)
            }
            if let aspectObserver {
                NotificationCenter.default.removeObserver(aspectObserver)
            }
        }

        func attach(
            collectionView: PostcardNSCollectionView,
            scrollView: NSScrollView,
            layout: PostcardJustifiedLayout
        ) {
            self.collectionView = collectionView
            self.scrollView = scrollView
            self.flowLayout = layout
            layout.sectionCount = { [weak self] in
                guard let self, let cv = self.collectionView else { return 0 }
                return self.numberOfSections(in: cv)
            }
            layout.itemCount = { [weak self] section in
                guard let self, let cv = self.collectionView else { return 0 }
                return self.collectionView(cv, numberOfItemsInSection: section)
            }
            layout.aspect = { [weak self] section, item in
                self?.aspect(section: section, item: item) ?? 0
            }
            aspectObserver = NotificationCenter.default.addObserver(
                forName: .postcardAspectsDidUpdate, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.reloadAspects(relayout: true) }
            }

            collectionView.onDoubleClickItem = { [weak self] indexPath in
                self?.openItem(at: indexPath)
            }
            collectionView.onOpenSelected = { [weak self] in
                self?.openSelectedItem()
            }
            collectionView.onToggleQuickLook = { [weak self] in
                self?.toggleQuickLook()
            }
            collectionView.onMoveSelection = { [weak self] direction in
                self?.moveSelection(direction: direction)
            }
            collectionView.onBuildContextMenu = { [weak self] indexPath in
                self?.buildContextMenu(for: indexPath)
            }
            collectionView.onBeginPreviewControl = { [weak self] panel in
                guard let self, let cv = self.collectionView else { return }
                self.refreshQuickLookItems()
                self.quickLookBridge.beginControl(
                    panel: panel,
                    collectionView: cv,
                    selectedMediaID: self.parent.selectedMediaID
                )
            }
            collectionView.onEndPreviewControl = { [weak self] panel in
                self?.quickLookBridge.endControl(panel: panel)
            }

            scrollView.contentView.postsBoundsChangedNotifications = true
            boundsObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: scrollView.contentView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleScrollBoundsChanged()
                }
            }

            let wsCenter = NSWorkspace.shared.notificationCenter
            let mountObs = wsCenter.addObserver(
                forName: NSWorkspace.didMountNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.handleVolumeChange() }
            }
            let unmountObs = wsCenter.addObserver(
                forName: NSWorkspace.didUnmountNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.handleVolumeChange() }
            }
            let activeObs = NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.handleVolumeChange() }
            }
            mountObservers = [mountObs, unmountObs, activeObs]
        }

        func update(from newParent: PostcardCollectionView) {
            let previousParent = self.parent
            self.parent = newParent

            guard let collectionView, let flowLayout else { return }

            // 1. Update thumbnail geometry smoothly without resetting data.
            if abs(newParent.thumbnailSide - lastSide) >= 0.5 {
                let topBeforeResize = topVisibleIndexPath()
                let oldBucket = PostcardGridCell.bucketedPixels(
                    forSide: lastSide,
                    backingScale: collectionView.window?.backingScaleFactor ?? 2
                )
                let newBucket = PostcardGridCell.bucketedPixels(
                    forSide: newParent.thumbnailSide,
                    backingScale: collectionView.window?.backingScaleFactor ?? 2
                )
                lastSide = newParent.thumbnailSide
                flowLayout.rowHeight = newParent.thumbnailSide
                flowLayout.markDirty()
                flowLayout.invalidateLayout()
                if oldBucket != newBucket {
                    reconfigureVisibleCells()
                }
                if let topBeforeResize {
                    collectionView.scrollToItems(at: [topBeforeResize], scrollPosition: [.top, .leadingEdge])
                }
            }

            // 2. Reload grid if query, sort, grouping, totalCount, or explicit reloadToken changed.
            let nextKey = QueryKey(
                filter: newParent.filter,
                sort: newParent.sort,
                groupByDay: newParent.groupByDay,
                preloadedRows: newParent.preloadedRows,
                matchedMomentsByID: newParent.matchedMomentsByID
            )
            let dataNeedsReset = nextKey != lastAppliedQueryKey
                || newParent.reloadToken != lastAppliedReloadToken
                || (!newParent.groupByDay && flatTotalCount != newParent.totalCount)
                || (newParent.groupByDay && previousParent.totalCount != newParent.totalCount)

            if dataNeedsReset {
                let queryChanged = lastAppliedQueryKey != nil && nextKey != lastAppliedQueryKey
                lastAppliedQueryKey = nextKey
                lastAppliedReloadToken = newParent.reloadToken
                resetAndReloadGrid(fade: queryChanged)
            } else if newParent.selectedMediaID != previousParent.selectedMediaID {
                syncCollectionViewSelectionToParent()
                quickLookBridge.syncSelection(to: newParent.selectedMediaID)
                if newParent.scrollToSelection, let mediaID = newParent.selectedMediaID {
                    DispatchQueue.main.async { [weak self] in
                        self?.scrollToMediaIDIfLoaded(mediaID)
                    }
                }
            }

            // 3. Handle YearJumpRail click / drag requests.
            if let jump = newParent.jumpRequest, jump.id != lastHandledJumpID {
                lastHandledJumpID = jump.id
                // Run after this SwiftUI update: writing the activeYear binding during it is dropped.
                DispatchQueue.main.async { [weak self] in
                    self?.jumpToGlobalIndex(jump.targetIndex)
                }
            }
        }

        // MARK: - Justified layout data

        private func reloadGrid() {
            flowLayout?.markDirty()
            collectionView?.reloadData()
        }

        private func aspect(section: Int, item: Int) -> CGFloat {
            if parent.groupByDay {
                guard daySections.indices.contains(section), daySections[section].rows.indices.contains(item) else { return 0 }
                let global = daySections[section].startGlobalIndex + item
                if globalAspects.indices.contains(global), globalAspects[global] > 0 { return CGFloat(globalAspects[global]) }
                return CGFloat(daySections[section].rows[item].aspect ?? 0)
            } else {
                if globalAspects.indices.contains(item), globalAspects[item] > 0 { return CGFloat(globalAspects[item]) }
                let pageIdx = item / pageSize
                let rowIdx = item % pageSize
                if let page = pages[pageIdx], page.indices.contains(rowIdx) {
                    return CGFloat(page[rowIdx].aspect ?? 0)
                }
                return 0
            }
        }

        /// Refetches every aspect ratio in grid order (one light query), then re-lays out in place.
        private func reloadAspects(relayout: Bool) {
            guard parent.preloadedRows == nil else { return }
            aspectsTask?.cancel()
            let expectedGen = generation
            let filter = parent.filter, sort = parent.sort, model = parent.model
            aspectsTask = Task { [weak self] in
                let values = await model.loadAspects(filter: filter, sort: sort)
                guard let self, !Task.isCancelled, self.generation == expectedGen,
                      let cv = self.collectionView, let layout = self.flowLayout else { return }
                self.globalAspects = values
                // reloadData (not just invalidateLayout) so no visible cell keeps a stale frame.
                let top = self.topVisibleIndexPath()
                self.reloadGrid()
                if let top {
                    cv.layoutSubtreeIfNeeded()
                    cv.scrollToItems(at: [top], scrollPosition: [.top, .leadingEdge])
                }
                self.syncCollectionViewSelectionToParent()
                if !relayout { self.completeReveal() }
            }
        }

        // MARK: - Reset & Reload

        /// Cross-fades filter/sort switches while immediately resetting and starting the new load
        /// (no dead 100ms stall before hitting SQLite).
        private func resetAndReloadGrid(fade: Bool = false) {
            guard fade, let scrollView, scrollView.alphaValue > 0 || revealWaiting > 0 else {
                performReset()
                return
            }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.08
                scrollView.animator().alphaValue = 0.2
            }
            performReset()
        }

        private var revealWaiting = 0
        private var revealTask: Task<Void, Never>?

        private func beginReveal(waiting: Int) {
            revealWaiting = waiting
            revealTask?.cancel()
            if waiting == 0 { fadeIn(); return }
            revealTask = Task { [weak self] in   // safety net if a load never reports back
                try? await Task.sleep(for: .milliseconds(600))
                guard !Task.isCancelled else { return }
                self?.revealWaiting = 0
                self?.fadeIn()
            }
        }

        private func completeReveal() {
            guard revealWaiting > 0 else { return }
            revealWaiting -= 1
            if revealWaiting == 0 { fadeIn() }
        }

        private func fadeIn() {
            revealTask?.cancel()
            guard let scrollView, scrollView.alphaValue < 1 else { return }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                scrollView.animator().alphaValue = 1
            }
        }

        private func performReset() {
            let start = ContinuousClock.now
            generation += 1
            for (_, task) in pageTasks { task.cancel() }
            pageTasks.removeAll()
            inFlightPages.removeAll()
            pages.removeAll(keepingCapacity: true)
            pageAccessOrder.removeAll(keepingCapacity: true)
            mediaIDToIndexPath.removeAll(keepingCapacity: true)
            groupedTailTask?.cancel()
            groupedTailTask = nil
            isLoadingGroupedTail = false
            groupedRows.removeAll(keepingCapacity: true)
            daySections.removeAll(keepingCapacity: true)
            jumpTask?.cancel()
            jumpTask = nil
            for (_, task) in prefetchTasks { task.cancel() }
            prefetchTasks.removeAll(keepingCapacity: true)

            flatTotalCount = parent.totalCount
            beginReveal(waiting: parent.preloadedRows == nil && parent.totalCount > 0 ? 2 : 0)

            flowLayout?.headerHeight = parent.groupByDay ? 32 : 0
            globalAspects = parent.preloadedRows?.map { Float($0.aspect ?? 0) } ?? []
            scrollView?.contentView.scroll(to: .zero)

            if let preloaded = parent.preloadedRows {
                flatTotalCount = preloaded.count
                if parent.groupByDay {
                    groupedRows = preloaded
                    appendRowsToDaySections(preloaded, startingAtGlobalIndex: 0)
                } else {
                    for start in stride(from: 0, to: preloaded.count, by: pageSize) {
                        let pageIdx = start / pageSize
                        let slice = Array(preloaded[start..<min(start + pageSize, preloaded.count)])
                        pages[pageIdx] = slice
                        for (localIdx, r) in slice.enumerated() {
                            mediaIDToIndexPath[r.id] = IndexPath(item: start + localIdx, section: 0)
                        }
                        touchPageAccess(pageIdx)
                    }
                }
                reloadGrid()
                if !preloaded.isEmpty {
                    checkAvailability(for: preloaded)
                    if quickLookBridge.isPanelVisible { refreshQuickLookItems() }
                    syncCollectionViewSelectionToParent()
                    updateActiveYear(forGlobalIndex: 0)
                } else {
                    if quickLookBridge.isPanelVisible {
                        quickLookBridge.updateItems([], isOnline: { _ in false })
                    }
                    updateActiveYear(forGlobalIndex: nil)
                }
            } else if parent.totalCount > 0 {
                reloadGrid()
                if parent.preloadedRows == nil { reloadAspects(relayout: false) }
                if parent.groupByDay {
                    loadNextGroupedPage()
                } else {
                    ensurePageLoaded(0)
                    if parent.totalCount > pageSize {
                        ensurePageLoaded(1)
                    }
                }
            } else {
                reloadGrid()
                if quickLookBridge.isPanelVisible {
                    quickLookBridge.updateItems([], isOnline: { _ in false })
                }
                updateActiveYear(forGlobalIndex: nil)
            }

            PerfLog.recordIfSlow(
                "PostcardCollectionView.applyReload",
                since: start,
                slowMs: 16,
                detail: "total=\(parent.totalCount) grouped=\(parent.groupByDay)"
            )
        }

        // MARK: - Flat Sparse Paging

        private func row(at indexPath: IndexPath) -> MediaGridRow? {
            if parent.groupByDay {
                guard daySections.indices.contains(indexPath.section),
                      daySections[indexPath.section].rows.indices.contains(indexPath.item) else {
                    return nil
                }
                return daySections[indexPath.section].rows[indexPath.item]
            } else {
                let globalIndex = indexPath.item
                guard globalIndex >= 0 && globalIndex < flatTotalCount else { return nil }
                let pageIdx = globalIndex / pageSize
                let rowIdx = globalIndex % pageSize
                guard let page = pages[pageIdx], page.indices.contains(rowIdx) else {
                    return nil
                }
                touchPageAccess(pageIdx)
                return page[rowIdx]
            }
        }

        private func globalIndex(for indexPath: IndexPath) -> Int {
            if parent.groupByDay {
                guard daySections.indices.contains(indexPath.section) else { return 0 }
                return daySections[indexPath.section].startGlobalIndex + indexPath.item
            }
            return indexPath.item
        }

        private func touchPageAccess(_ pageIndex: Int) {
            if let existing = pageAccessOrder.firstIndex(of: pageIndex) {
                pageAccessOrder.remove(at: existing)
            }
            pageAccessOrder.append(pageIndex)
        }

        private func evictDistantPagesIfNeeded() {
            guard parent.preloadedRows == nil, pages.count > maxCachedPages else { return }
            let visiblePages: Set<Int>
            if let collectionView {
                visiblePages = Set(collectionView.indexPathsForVisibleItems().map { $0.item / pageSize })
            } else {
                visiblePages = []
            }
            while pages.count > maxCachedPages, let oldest = pageAccessOrder.first {
                pageAccessOrder.removeFirst()
                if visiblePages.contains(oldest) {
                    pageAccessOrder.append(oldest)
                    if pageAccessOrder.allSatisfy({ visiblePages.contains($0) }) { break }
                    continue
                }
                if let evicted = pages.removeValue(forKey: oldest) {
                    for r in evicted {
                        mediaIDToIndexPath.removeValue(forKey: r.id)
                    }
                }
            }
        }

        private func ensurePageLoaded(_ pageIndex: Int) {
            guard parent.preloadedRows == nil,
                  !parent.groupByDay,
                  pageIndex >= 0,
                  pageIndex * pageSize < flatTotalCount,
                  pages[pageIndex] == nil,
                  !inFlightPages.contains(pageIndex) else {
                return
            }

            inFlightPages.insert(pageIndex)
            let expectedGen = generation
            let filter = parent.filter
            let sort = parent.sort
            let offset = pageIndex * pageSize
            let limit = pageSize
            let model = parent.model

            pageTasks[pageIndex] = Task { [weak self] in
                let rows = await model.loadMediaPage(filter: filter, sort: sort, limit: limit, offset: offset)
                guard let self, !Task.isCancelled, self.generation == expectedGen else { return }
                self.inFlightPages.remove(pageIndex)
                self.pageTasks.removeValue(forKey: pageIndex)
                self.pages[pageIndex] = rows
                let baseIdx = pageIndex * self.pageSize
                for (localIdx, r) in rows.enumerated() {
                    self.mediaIDToIndexPath[r.id] = IndexPath(item: baseIdx + localIdx, section: 0)
                }
                self.touchPageAccess(pageIndex)
                self.evictDistantPagesIfNeeded()
                self.checkAvailability(for: rows)
                self.applyLoadedPageToVisibleCells(pageIndex: pageIndex)
                if self.quickLookBridge.isPanelVisible { self.refreshQuickLookItems() }
                if pageIndex == 0 { self.completeReveal() }
            }
        }

        private func applyLoadedPageToVisibleCells(pageIndex: Int) {
            guard let collectionView else { return }
            let startIdx = pageIndex * pageSize
            let endIdx = startIdx + pageSize
            let backingScale = collectionView.window?.backingScaleFactor ?? 2

            for indexPath in collectionView.indexPathsForVisibleItems() {
                guard indexPath.item >= startIdx && indexPath.item < endIdx,
                      let cell = collectionView.item(at: indexPath) as? PostcardGridCell else {
                    continue
                }
                let itemRow = row(at: indexPath)
                let offline = itemRow.map { isOffline(path: $0.path) } ?? false
                let momentSec = itemRow.flatMap { parent.matchedMomentsByID[$0.id]?.first }
                cell.configure(
                    row: itemRow,
                    side: parent.thumbnailSide,
                    backingScale: backingScale,
                    isOffline: offline,
                    matchedMomentSec: momentSec
                )
                if let itemRow, itemRow.id == parent.selectedMediaID {
                    collectionView.selectItems(at: [indexPath], scrollPosition: [])
                }
            }
        }

        // MARK: - Grouped-by-day Paging

        private func loadNextGroupedPage(upToGlobalIndex targetIndex: Int? = nil) {
            guard parent.preloadedRows == nil,
                  parent.groupByDay,
                  !isLoadingGroupedTail,
                  groupedRows.count < parent.totalCount else {
                return
            }

            isLoadingGroupedTail = true
            let expectedGen = generation
            let filter = parent.filter
            let sort = parent.sort
            let model = parent.model
            let currentOffset = groupedRows.count
            let needed = targetIndex.map { max(pageSize, $0 - currentOffset + pageSize) } ?? pageSize
            let limit = min(max(pageSize, needed), max(0, parent.totalCount - currentOffset))

            groupedTailTask = Task { [weak self] in
                let rows = await model.loadMediaPage(filter: filter, sort: sort, limit: limit, offset: currentOffset)
                guard let self, !Task.isCancelled, self.generation == expectedGen else { return }
                self.isLoadingGroupedTail = false
                self.groupedTailTask = nil
                if currentOffset == 0 { self.completeReveal() }
                guard !rows.isEmpty else { return }

                let buildStart = ContinuousClock.now
                self.groupedRows.append(contentsOf: rows)
                self.appendRowsToDaySections(rows, startingAtGlobalIndex: currentOffset)
                PerfLog.recordIfSlow(
                    "PostcardCollectionView.buildDaySections",
                    since: buildStart,
                    slowMs: 16,
                    detail: "appended=\(rows.count) totalGrouped=\(self.groupedRows.count)"
                )

                self.reloadGrid()
                self.syncCollectionViewSelectionToParent()
                if self.parent.scrollToSelection,
                   let targetID = self.parent.selectedMediaID,
                   self.lastScrolledMediaID != targetID,
                   self.indexPath(forMediaID: targetID) != nil {
                    self.scrollToMediaIDIfLoaded(targetID)
                }
                self.checkAvailability(for: rows)
                if self.quickLookBridge.isPanelVisible { self.refreshQuickLookItems() }
            }
        }

        private func appendRowsToDaySections(_ rows: [MediaGridRow], startingAtGlobalIndex startGlobal: Int) {
            var globalIdx = startGlobal
            for row in rows {
                let dayKey = PostcardDayFormatter.dayKey(from: row.capturedLocal) ?? "unknown"
                if let lastIdx = daySections.indices.last, daySections[lastIdx].dayKey == dayKey {
                    let itemIdx = daySections[lastIdx].rows.count
                    daySections[lastIdx].rows.append(row)
                    mediaIDToIndexPath[row.id] = IndexPath(item: itemIdx, section: lastIdx)
                } else {
                    let title = PostcardDayFormatter.dayTitle(for: dayKey == "unknown" ? nil : dayKey)
                    let sectionIdx = daySections.count
                    daySections.append(
                        PostcardDaySection(
                            dayKey: dayKey,
                            title: title,
                            startGlobalIndex: globalIdx,
                            rows: [row]
                        )
                    )
                    mediaIDToIndexPath[row.id] = IndexPath(item: 0, section: sectionIdx)
                }
                globalIdx += 1
            }
        }

        private func indexPath(forGroupedGlobalIndex target: Int) -> IndexPath? {
            for (sectionIdx, section) in daySections.enumerated() {
                let end = section.startGlobalIndex + section.rows.count
                if target >= section.startGlobalIndex && target < end {
                    return IndexPath(item: target - section.startGlobalIndex, section: sectionIdx)
                }
            }
            return nil
        }

        // MARK: - Year Jump

        private func jumpToGlobalIndex(_ targetIndex: Int) {
            let start = ContinuousClock.now
            guard let collectionView, parent.totalCount > 0 else { return }
            let clamped = min(max(0, targetIndex), parent.totalCount - 1)

            if !parent.groupByDay {
                let targetIP = IndexPath(item: clamped, section: 0)
                let targetPage = clamped / pageSize
                ensurePageLoaded(targetPage)
                if (targetPage + 1) * pageSize < flatTotalCount {
                    ensurePageLoaded(targetPage + 1)
                }
                collectionView.scrollToItems(at: [targetIP], scrollPosition: [.top, .leadingEdge])
                updateActiveYear(forGlobalIndex: clamped)
                PerfLog.recordIfSlow(
                    "PostcardCollectionView.jumpToIndex",
                    since: start,
                    slowMs: 16,
                    detail: "index=\(clamped)"
                )
                return
            }

            // Grouped mode: scroll directly if loaded, else load pages up to target first.
            if let ip = indexPath(forGroupedGlobalIndex: clamped) {
                collectionView.scrollToItems(at: [ip], scrollPosition: [.top, .leadingEdge])
                updateActiveYear(forGlobalIndex: clamped)
                PerfLog.recordIfSlow(
                    "PostcardCollectionView.jumpToIndex",
                    since: start,
                    slowMs: 16,
                    detail: "groupedIndex=\(clamped)"
                )
                return
            }

            jumpTask?.cancel()
            let expectedGen = generation
            let filter = parent.filter
            let sort = parent.sort
            let model = parent.model

            jumpTask = Task { [weak self] in
                guard let self else { return }
                while self.groupedRows.count <= clamped && self.groupedRows.count < self.parent.totalCount {
                    if Task.isCancelled || self.generation != expectedGen { return }
                    let offset = self.groupedRows.count
                    let remaining = clamped + self.pageSize - offset
                    let chunk = min(max(self.pageSize, remaining), 1000)
                    let rows = await model.loadMediaPage(filter: filter, sort: sort, limit: chunk, offset: offset)
                    if Task.isCancelled || self.generation != expectedGen || rows.isEmpty { break }
                    self.groupedRows.append(contentsOf: rows)
                    self.appendRowsToDaySections(rows, startingAtGlobalIndex: offset)
                    self.checkAvailability(for: rows)
                }
                guard !Task.isCancelled, self.generation == expectedGen else { return }
                self.reloadGrid()
                self.refreshQuickLookItems()
                if let ip = self.indexPath(forGroupedGlobalIndex: clamped) {
                    self.collectionView?.scrollToItems(at: [ip], scrollPosition: [.top, .leadingEdge])
                    self.updateActiveYear(forGlobalIndex: clamped)
                }
            }
        }

        // MARK: - Availability / Offline Tracking

        private func isOffline(path: String) -> Bool {
            if let online = availabilityCache[path] {
                return !online
            }
            return false
        }

        private func isOnline(path: String) -> Bool {
            availabilityCache[path] ?? true
        }

        private func checkAvailability(for rows: [MediaGridRow]) {
            let pending = rows.map(\.path).filter {
                availabilityCache[$0] == nil && !checkingAvailabilityPaths.contains($0)
            }
            guard !pending.isEmpty else { return }
            for path in pending { checkingAvailabilityPaths.insert(path) }
            let expectedGen = generation

            Self.ioQueue.async { [weak self] in
                var results: [(String, Bool)] = []
                results.reserveCapacity(pending.count)
                for path in pending {
                    results.append((path, FileManager.default.fileExists(atPath: path)))
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    if self.availabilityCache.count + results.count > Self.maxAvailabilityCacheEntries {
                        self.availabilityCache.removeAll(keepingCapacity: true)
                    }
                    var changed = false
                    for (path, online) in results {
                        self.checkingAvailabilityPaths.remove(path)
                        if self.availabilityCache[path] != online {
                            changed = true
                        }
                        self.availabilityCache[path] = online
                    }
                    guard self.generation == expectedGen else { return }
                    if changed {
                        self.reconfigureVisibleCells()
                        if self.quickLookBridge.isPanelVisible { self.refreshQuickLookItems() }
                    }
                }
            }
        }

        private func handleVolumeChange() {
            availabilityCache.removeAll()
            checkingAvailabilityPaths.removeAll()

            guard let collectionView else { return }
            var pathsToCheck: [String] = []
            for ip in collectionView.indexPathsForVisibleItems() {
                if let r = row(at: ip) {
                    pathsToCheck.append(r.path)
                }
            }
            for r in loadedRowsSnapshot() {
                pathsToCheck.append(r.path)
            }
            let uniquePaths = Array(Set(pathsToCheck))
            guard !uniquePaths.isEmpty else { return }
            let expectedGen = generation

            Self.ioQueue.async { [weak self] in
                var results: [(String, Bool)] = []
                results.reserveCapacity(uniquePaths.count)
                for path in uniquePaths {
                    results.append((path, FileManager.default.fileExists(atPath: path)))
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.generation == expectedGen else { return }
                    if self.availabilityCache.count + results.count > Self.maxAvailabilityCacheEntries {
                        self.availabilityCache.removeAll(keepingCapacity: true)
                    }
                    for (path, online) in results {
                        self.availabilityCache[path] = online
                    }
                    self.reconfigureVisibleCells()
                    self.refreshQuickLookItems()
                }
            }
        }

        private func reconfigureVisibleCells() {
            guard let collectionView else { return }
            let backingScale = collectionView.window?.backingScaleFactor ?? 2
            for indexPath in collectionView.indexPathsForVisibleItems() {
                guard let cell = collectionView.item(at: indexPath) as? PostcardGridCell else { continue }
                let r = row(at: indexPath)
                let offline = r.map { isOffline(path: $0.path) } ?? false
                let momentSec = r.flatMap { parent.matchedMomentsByID[$0.id]?.first }
                cell.configure(
                    row: r,
                    side: parent.thumbnailSide,
                    backingScale: backingScale,
                    isOffline: offline,
                    matchedMomentSec: momentSec
                )
            }
        }

        // MARK: - Scroll & Active Year Sync

        private func handleScrollBoundsChanged() {
            if let topIP = topVisibleIndexPath() {
                let gIdx = globalIndex(for: topIP)
                updateActiveYear(forGlobalIndex: gIdx)
                if !parent.groupByDay {
                    let page = gIdx / pageSize
                    ensurePageLoaded(page)
                    ensurePageLoaded(page + 1)
                }
            }
            if parent.groupByDay,
               let maxVisible = collectionView?.indexPathsForVisibleItems().map({ globalIndex(for: $0) }).max(),
               maxVisible >= groupedRows.count - 80 {
                loadNextGroupedPage()
            }
        }

        private func topVisibleIndexPath() -> IndexPath? {
            guard let collectionView else { return nil }
            // Use layout geometry: indexPathsForVisibleItems() lags behind a programmatic scroll.
            let rect = collectionView.visibleRect
            let fromLayout = collectionView.collectionViewLayout?
                .layoutAttributesForElements(in: rect)
                .filter { $0.representedElementCategory == .item && $0.frame.maxY > rect.minY + 1 }
                .compactMap(\.indexPath) ?? []
            let visible = fromLayout.isEmpty ? Array(collectionView.indexPathsForVisibleItems()) : fromLayout
            return visible.min { lhs, rhs in
                if lhs.section != rhs.section { return lhs.section < rhs.section }
                return lhs.item < rhs.item
            }
        }

        private func updateActiveYear(forGlobalIndex globalIndex: Int?) {
            guard let globalIndex, !parent.yearOffsets.isEmpty else {
                if parent.activeYear != nil { parent.activeYear = nil }
                return
            }
            // yearOffsets are ordered by `firstIndex` ascending in both sort orders.
            var low = 0
            var high = parent.yearOffsets.count - 1
            var matched: Int? = parent.yearOffsets.first?.year
            while low <= high {
                let mid = (low + high) / 2
                let offset = parent.yearOffsets[mid]
                if offset.firstIndex <= globalIndex {
                    matched = offset.year
                    low = mid + 1
                } else {
                    high = mid - 1
                }
            }
            if parent.activeYear != matched {
                parent.activeYear = matched
            }
        }

        // MARK: - Selection, Detail, & Quick Look

        private func loadedRowsSnapshot() -> [MediaGridRow] {
            if parent.groupByDay {
                return groupedRows
            }
            let sortedPages = pages.keys.sorted()
            var result: [MediaGridRow] = []
            for key in sortedPages {
                if let pageRows = pages[key] {
                    result.append(contentsOf: pageRows)
                }
            }
            return result
        }

        private func refreshQuickLookItems() {
            let rows = loadedRowsSnapshot()
            quickLookBridge.updateItems(rows) { [weak self] path in
                self?.isOnline(path: path) ?? true
            }
        }

        private func selectMediaFromQuickLook(_ mediaID: Int64) {
            if parent.selectedMediaID != mediaID {
                parent.selectedMediaID = mediaID
            }
            guard let collectionView, let ip = indexPath(forMediaID: mediaID) else { return }
            collectionView.selectionIndexPaths = [ip]
            collectionView.scrollToItems(at: [ip], scrollPosition: [.nearestHorizontalEdge, .centeredVertically])
        }

        private func prefetchAfterQuickLookEdge() {
            if parent.groupByDay {
                loadNextGroupedPage()
            } else if let maxPage = pages.keys.max() {
                ensurePageLoaded(maxPage + 1)
            }
        }

        private func indexPath(forMediaID mediaID: Int64) -> IndexPath? {
            if let cached = mediaIDToIndexPath[mediaID] {
                return cached
            }
            if parent.groupByDay {
                for (sectionIdx, section) in daySections.enumerated() {
                    if let itemIdx = section.rows.firstIndex(where: { $0.id == mediaID }) {
                        let ip = IndexPath(item: itemIdx, section: sectionIdx)
                        mediaIDToIndexPath[mediaID] = ip
                        return ip
                    }
                }
                return nil
            }
            for (pageIdx, pageRows) in pages {
                if let localIdx = pageRows.firstIndex(where: { $0.id == mediaID }) {
                    let ip = IndexPath(item: pageIdx * pageSize + localIdx, section: 0)
                    mediaIDToIndexPath[mediaID] = ip
                    return ip
                }
            }
            return nil
        }

        private func syncCollectionViewSelectionToParent() {
            guard let collectionView else { return }
            guard let mediaID = parent.selectedMediaID,
                  let ip = indexPath(forMediaID: mediaID) else {
                if parent.selectedMediaID == nil && !collectionView.selectionIndexPaths.isEmpty {
                    collectionView.selectionIndexPaths = []
                }
                return
            }
            if collectionView.selectionIndexPaths != [ip] {
                collectionView.selectionIndexPaths = [ip]
            }
        }

        private func toggleQuickLook() {
            guard let collectionView else { return }
            if quickLookBridge.isPanelVisible {
                quickLookBridge.toggle(selectedMediaID: parent.selectedMediaID, on: collectionView)
                return
            }
            guard let mediaID = parent.selectedMediaID,
                  let ip = indexPath(forMediaID: mediaID),
                  let selectedRow = row(at: ip),
                  !isOffline(path: selectedRow.path) else {
                return
            }
            refreshQuickLookItems()
            quickLookBridge.toggle(selectedMediaID: mediaID, on: collectionView)
        }

        private func openSelectedItem() {
            guard let collectionView else { return }
            if let selectedIP = collectionView.selectionIndexPaths.first {
                openItem(at: selectedIP)
            } else if let mediaID = parent.selectedMediaID, let ip = indexPath(forMediaID: mediaID) {
                openItem(at: ip)
            }
        }

        private func openItem(at indexPath: IndexPath) {
            guard let itemRow = row(at: indexPath) else { return }
            let contextIDs = contextIDs(around: indexPath, targetID: itemRow.id)
            parent.selectedMediaID = itemRow.id
            let moments = parent.matchedMomentsByID[itemRow.id] ?? []
            if let onOpenDetailWithMoments = parent.onOpenDetailWithMoments {
                onOpenDetailWithMoments(itemRow.id, contextIDs, moments)
            } else {
                parent.onOpenDetail(itemRow.id, contextIDs)
            }
        }

        private func contextIDs(around indexPath: IndexPath, targetID: Int64) -> [Int64] {
            if let preloaded = parent.preloadedRows {
                let ids = preloaded.map(\.id)
                return ids.contains(targetID) ? ids : [targetID]
            }
            if parent.groupByDay {
                let ids = groupedRows.map(\.id)
                return ids.contains(targetID) ? ids : [targetID]
            }
            let centerPage = indexPath.item / pageSize
            var ids: [Int64] = []
            for p in max(0, centerPage - 1)...(centerPage + 1) {
                if let pageRows = pages[p] {
                    ids.append(contentsOf: pageRows.map(\.id))
                }
            }
            if !ids.contains(targetID) { ids.append(targetID) }
            return ids
        }

        private func screenRect(forMediaID mediaID: Int64) -> NSRect {
            guard let collectionView,
                  let window = collectionView.window,
                  let ip = indexPath(forMediaID: mediaID),
                  let item = collectionView.item(at: ip) else {
                return .zero
            }
            let rectInWindow = item.view.convert(item.view.bounds, to: nil)
            return window.convertToScreen(rectInWindow)
        }

        private func transitionImage(forMediaID mediaID: Int64) -> NSImage? {
            guard let collectionView,
                  let ip = indexPath(forMediaID: mediaID),
                  let cell = collectionView.item(at: ip) as? PostcardGridCell else {
                return nil
            }
            return cell.currentImage
        }

        // MARK: - Keyboard Arrow Navigation

        enum MoveDirection {
            case left, right, up, down
        }

        private func moveSelection(direction: MoveDirection) {
            guard let collectionView else { return }
            let sectionCount = numberOfSections(in: collectionView)
            guard sectionCount > 0 else { return }

            guard let current = collectionView.selectionIndexPaths.first else {
                // Select first item if nothing is selected yet.
                if let first = firstValidIndexPath() {
                    applyKeyboardSelection(first, in: collectionView)
                }
                return
            }

            let target: IndexPath?
            switch direction {
            case .left:
                target = previousIndexPath(before: current, in: collectionView)
            case .right:
                target = nextIndexPath(after: current, in: collectionView)
            case .up:
                target = verticalNeighbor(from: current, up: true, in: collectionView)
            case .down:
                target = verticalNeighbor(from: current, up: false, in: collectionView)
            }

            if let target {
                applyKeyboardSelection(target, in: collectionView)
            }
        }

        private func firstValidIndexPath() -> IndexPath? {
            guard let collectionView else { return nil }
            let sections = numberOfSections(in: collectionView)
            for s in 0..<sections {
                if self.collectionView(collectionView, numberOfItemsInSection: s) > 0 {
                    return IndexPath(item: 0, section: s)
                }
            }
            return nil
        }

        private func previousIndexPath(before ip: IndexPath, in collectionView: NSCollectionView) -> IndexPath? {
            if ip.item > 0 {
                return IndexPath(item: ip.item - 1, section: ip.section)
            }
            var s = ip.section - 1
            while s >= 0 {
                let count = self.collectionView(collectionView, numberOfItemsInSection: s)
                if count > 0 {
                    return IndexPath(item: count - 1, section: s)
                }
                s -= 1
            }
            return nil
        }

        private func nextIndexPath(after ip: IndexPath, in collectionView: NSCollectionView) -> IndexPath? {
            let currentCount = self.collectionView(collectionView, numberOfItemsInSection: ip.section)
            if ip.item + 1 < currentCount {
                return IndexPath(item: ip.item + 1, section: ip.section)
            }
            let sections = numberOfSections(in: collectionView)
            var s = ip.section + 1
            while s < sections {
                let count = self.collectionView(collectionView, numberOfItemsInSection: s)
                if count > 0 {
                    return IndexPath(item: 0, section: s)
                }
                s += 1
            }
            return nil
        }

        private func verticalNeighbor(from ip: IndexPath, up: Bool, in collectionView: NSCollectionView) -> IndexPath? {
            flowLayout?.neighbor(of: ip, up: up)
        }

        private func applyKeyboardSelection(_ indexPath: IndexPath, in collectionView: NSCollectionView) {
            collectionView.selectionIndexPaths = [indexPath]
            collectionView.scrollToItems(at: [indexPath], scrollPosition: [.nearestHorizontalEdge, .centeredVertically])

            if !parent.groupByDay {
                ensurePageLoaded(indexPath.item / pageSize)
            }
            if let r = row(at: indexPath) {
                parent.selectedMediaID = r.id
                quickLookBridge.syncSelection(to: r.id)
            } else {
                parent.selectedMediaID = nil
            }
        }

        // MARK: - Context Menu

        private func buildContextMenu(for indexPath: IndexPath) -> NSMenu? {
            guard let itemRow = row(at: indexPath) else { return nil }
            let offline = isOffline(path: itemRow.path)
            let menu = NSMenu()

            let openItem = NSMenuItem(title: "Open Detail", action: #selector(contextOpenDetail(_:)), keyEquivalent: "")
            openItem.target = self
            openItem.representedObject = indexPath
            menu.addItem(openItem)

            let qlItem = NSMenuItem(title: "Quick Look", action: #selector(contextQuickLook(_:)), keyEquivalent: "")
            qlItem.target = self
            qlItem.representedObject = indexPath
            qlItem.isEnabled = !offline
            menu.addItem(qlItem)

            menu.addItem(.separator())

            let revealItem = NSMenuItem(title: "Reveal in Finder", action: #selector(contextRevealInFinder(_:)), keyEquivalent: "")
            revealItem.target = self
            revealItem.representedObject = itemRow.path
            revealItem.isEnabled = !offline
            menu.addItem(revealItem)

            let copyItem = NSMenuItem(title: "Copy Path", action: #selector(contextCopyPath(_:)), keyEquivalent: "")
            copyItem.target = self
            copyItem.representedObject = itemRow.path
            menu.addItem(copyItem)

            if parent.onSetCover != nil, itemRow.kind == .photo {
                menu.addItem(.separator())
                let coverItem = NSMenuItem(title: "Set as Cover Photo", action: #selector(contextSetCover(_:)), keyEquivalent: "")
                coverItem.target = self
                coverItem.representedObject = indexPath
                coverItem.isEnabled = !offline
                menu.addItem(coverItem)
            }

            return menu
        }

        private func scrollToMediaIDIfLoaded(_ mediaID: Int64) {
            guard let collectionView, let ip = indexPath(forMediaID: mediaID) else { return }
            lastScrolledMediaID = mediaID
            collectionView.selectionIndexPaths = [ip]
            collectionView.scrollToItems(at: [ip], scrollPosition: [.nearestHorizontalEdge, .centeredVertically])
        }

        @objc private func contextSetCover(_ sender: NSMenuItem) {
            guard let ip = sender.representedObject as? IndexPath,
                  let r = row(at: ip) else { return }
            parent.onSetCover?(r)
        }

        @objc private func contextOpenDetail(_ sender: NSMenuItem) {
            guard let ip = sender.representedObject as? IndexPath else { return }
            openItem(at: ip)
        }

        @objc private func contextQuickLook(_ sender: NSMenuItem) {
            guard let ip = sender.representedObject as? IndexPath,
                  let r = row(at: ip) else { return }
            parent.selectedMediaID = r.id
            collectionView?.selectionIndexPaths = [ip]
            toggleQuickLook()
        }

        @objc private func contextRevealInFinder(_ sender: NSMenuItem) {
            guard let path = sender.representedObject as? String else { return }
            parent.model.revealInFinder(paths: [path])
        }

        @objc private func contextCopyPath(_ sender: NSMenuItem) {
            guard let path = sender.representedObject as? String else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(path, forType: .string)
        }

        // MARK: - NSCollectionViewDataSource

        public func numberOfSections(in collectionView: NSCollectionView) -> Int {
            parent.groupByDay ? daySections.count : (flatTotalCount > 0 ? 1 : 0)
        }

        public func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
            if parent.groupByDay {
                return daySections.indices.contains(section) ? daySections[section].rows.count : 0
            }
            return flatTotalCount
        }

        public func collectionView(
            _ collectionView: NSCollectionView,
            itemForRepresentedObjectAt indexPath: IndexPath
        ) -> NSCollectionViewItem {
            let start = ContinuousClock.now
            let item = collectionView.makeItem(
                withIdentifier: PostcardGridCell.reuseIdentifier,
                for: indexPath
            )
            guard let cell = item as? PostcardGridCell else { return item }

            if !parent.groupByDay {
                let pageIdx = indexPath.item / pageSize
                if pages[pageIdx] == nil {
                    ensurePageLoaded(pageIdx)
                }
                if (pageIdx + 1) * pageSize < flatTotalCount, pages[pageIdx + 1] == nil {
                    ensurePageLoaded(pageIdx + 1)
                }
            } else if indexPath.section >= max(0, daySections.count - 2) {
                loadNextGroupedPage()
            }

            let itemRow = row(at: indexPath)
            let offline = itemRow.map { isOffline(path: $0.path) } ?? false
            let backingScale = collectionView.window?.backingScaleFactor ?? 2
            let momentSec = itemRow.flatMap { parent.matchedMomentsByID[$0.id]?.first }
            cell.configure(
                row: itemRow,
                side: parent.thumbnailSide,
                backingScale: backingScale,
                isOffline: offline,
                matchedMomentSec: momentSec
            )

            PerfLog.recordIfSlow(
                "PostcardCollectionView.cellForItem",
                since: start,
                slowMs: 16,
                detail: "item=\(indexPath.item)"
            )
            return cell
        }

        public func collectionView(
            _ collectionView: NSCollectionView,
            viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind,
            at indexPath: IndexPath
        ) -> NSView {
            guard kind == NSCollectionView.elementKindSectionHeader,
                  let header = collectionView.makeSupplementaryView(
                    ofKind: kind,
                    withIdentifier: PostcardDayHeaderView.reuseIdentifier,
                    for: indexPath
                  ) as? PostcardDayHeaderView else {
                return NSView()
            }
            if daySections.indices.contains(indexPath.section) {
                let section = daySections[indexPath.section]
                header.configure(title: section.title, count: section.rows.count)
            }
            return header
        }

        // MARK: - NSCollectionViewDelegate

        public func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
            guard let first = indexPaths.first, let itemRow = row(at: first) else {
                parent.selectedMediaID = nil
                return
            }
            parent.selectedMediaID = itemRow.id
            quickLookBridge.syncSelection(to: itemRow.id)
        }

        public func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
            if collectionView.selectionIndexPaths.isEmpty {
                parent.selectedMediaID = nil
            }
        }

        // MARK: - NSCollectionViewDelegateFlowLayout

        public func collectionView(
            _ collectionView: NSCollectionView,
            layout collectionViewLayout: NSCollectionViewLayout,
            referenceSizeForHeaderInSection section: Int
        ) -> NSSize {
            parent.groupByDay ? NSSize(width: collectionView.bounds.width, height: 32) : .zero
        }

        // MARK: - NSCollectionViewPrefetching

        public func collectionView(_ collectionView: NSCollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
            guard !indexPaths.isEmpty else { return }
            if !parent.groupByDay {
                let neededPages = Set(indexPaths.map { $0.item / pageSize })
                for p in neededPages {
                    ensurePageLoaded(p)
                    ensurePageLoaded(p + 1)
                }
            } else if let maxSection = indexPaths.map(\.section).max(), maxSection >= max(0, daySections.count - 2) {
                loadNextGroupedPage()
            }

            let backingScale = collectionView.window?.backingScaleFactor ?? 2
            let pixels = PostcardGridCell.bucketedPixels(forSide: parent.thumbnailSide, backingScale: backingScale)

            for ip in indexPaths.prefix(24) {
                guard let itemRow = row(at: ip),
                      !isOffline(path: itemRow.path),
                      prefetchTasks[itemRow.id] == nil,
                      ThumbnailLoader.shared.cachedImage(path: itemRow.path, size: itemRow.size, pixels: pixels) == nil else {
                    continue
                }
                let path = itemRow.path
                let size = itemRow.size
                let mediaID = itemRow.id
                prefetchTasks[mediaID] = Task.detached(priority: .utility) { [weak self] in
                    _ = await ThumbnailLoader.shared.thumbnail(path: path, size: size, pixels: pixels)
                    _ = await MainActor.run { [weak self] in
                        self?.prefetchTasks.removeValue(forKey: mediaID)
                    }
                }
            }
        }

        public func collectionView(_ collectionView: NSCollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
            for ip in indexPaths {
                guard let itemRow = row(at: ip) else { continue }
                prefetchTasks[itemRow.id]?.cancel()
                prefetchTasks.removeValue(forKey: itemRow.id)
            }
        }
    }
}

// MARK: - Custom NSCollectionView

final class PostcardNSCollectionView: NSCollectionView {
    var onDoubleClickItem: ((IndexPath) -> Void)?
    var onOpenSelected: (() -> Void)?
    var onToggleQuickLook: (() -> Void)?
    var onMoveSelection: ((PostcardCollectionView.Coordinator.MoveDirection) -> Void)?
    var onBuildContextMenu: ((IndexPath) -> NSMenu?)?
    var onBeginPreviewControl: ((QLPreviewPanel) -> Void)?

    /// Drops index paths the data no longer has. AppKit throws NSInternalInconsistencyException for
    /// them, and an Objective-C exception escaping a Swift task corrupts the concurrency runtime
    /// (the app later crashed in SwiftUI hit-testing after the grid's data shrank under a scroll).
    override func scrollToItems(at indexPaths: Set<IndexPath>, scrollPosition: NSCollectionView.ScrollPosition) {
        let valid = inBounds(indexPaths)
        guard !valid.isEmpty else { return }
        super.scrollToItems(at: valid, scrollPosition: scrollPosition)
    }

    override func selectItems(at indexPaths: Set<IndexPath>, scrollPosition: NSCollectionView.ScrollPosition) {
        let valid = inBounds(indexPaths)
        guard !valid.isEmpty else { return }
        super.selectItems(at: valid, scrollPosition: scrollPosition)
    }

    private func inBounds(_ indexPaths: Set<IndexPath>) -> Set<IndexPath> {
        let sections = numberOfSections
        return indexPaths.filter { ip in
            ip.section >= 0 && ip.section < sections && ip.item >= 0 && ip.item < numberOfItems(inSection: ip.section)
        }
    }
    var onEndPreviewControl: ((QLPreviewPanel) -> Void)?

    private nonisolated(unsafe) var tabMonitor: Any?

    override var acceptsFirstResponder: Bool { true }

    deinit {
        if let tabMonitor {
            NSEvent.removeMonitor(tabMonitor)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, tabMonitor == nil {
            tabMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self,
                      let window = self.window,
                      event.window === window,
                      event.keyCode == 48,
                      event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
                      let firstResponder = window.firstResponder,
                      !(firstResponder is NSText),
                      firstResponder === self || (firstResponder as? NSView)?.isDescendant(of: self) == true else {
                    return event
                }
                self.onToggleQuickLook?()
                return nil
            }
        } else if window == nil, let tabMonitor {
            NSEvent.removeMonitor(tabMonitor)
            self.tabMonitor = nil
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        super.mouseDown(with: event)
        if event.clickCount == 2 {
            let point = convert(event.locationInWindow, from: nil)
            if let ip = indexPathForItem(at: point) {
                onDoubleClickItem?(ip)
            }
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        guard let ip = indexPathForItem(at: point) else { return nil }
        window?.makeFirstResponder(self)
        if !selectionIndexPaths.contains(ip) {
            selectionIndexPaths = [ip]
            delegate?.collectionView?(self, didSelectItemsAt: [ip])
        }
        return onBuildContextMenu?(ip)
    }

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .option, .control])
        if mods.isEmpty {
            switch event.keyCode {
            case 48, 49: // Tab / Space
                onToggleQuickLook?()
                return
            case 36, 76: // Return / Enter
                onOpenSelected?()
                return
            case 123:
                onMoveSelection?(.left)
                return
            case 124:
                onMoveSelection?(.right)
                return
            case 125:
                onMoveSelection?(.down)
                return
            case 126:
                onMoveSelection?(.up)
                return
            default:
                break
            }
        }
        super.keyDown(with: event)
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        true
    }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        guard let panel else { return }
        MainActor.assumeIsolated {
            onBeginPreviewControl?(panel)
        }
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        guard let panel else { return }
        MainActor.assumeIsolated {
            onEndPreviewControl?(panel)
        }
    }
}

// MARK: - Cell View

private final class PostcardGridCellRootView: NSView {
    var onAppearanceChanged: (() -> Void)?

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChanged?()
    }
}

final class PostcardGridCell: NSCollectionViewItem {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("PostcardGridCell")
    static let pixelBuckets = [128, 192, 256, 384, 512]

    static func bucketedPixels(forSide side: CGFloat, backingScale: CGFloat) -> Int {
        let target = Int((side * 1.3 * max(backingScale, 1)).rounded(.up))
        return pixelBuckets.first { $0 >= target } ?? 512
    }

    private let imageLayer = CALayer()
    private let durationBadge = NSView()
    private let durationLabel = NSTextField(labelWithString: "")
    private let momentBadge = NSView()
    private let momentLabel = NSTextField(labelWithString: "")
    private let inferredBadge = NSView()
    private let favoriteBadge = NSView()
    private let hiddenBadge = NSView()
    private let offlineContainer = NSStackView()
    private let offlineIcon = NSImageView()
    private let offlineLabel = NSTextField(labelWithString: "Offline")

    private var representedMediaID: Int64?
    private var currentPixels = 0
    private var currentIsOffline = false
    private var currentMomentSec: Double?
    private var currentIsFavorite = false
    private var currentIsHidden = false
    private var currentIsInferred = false
    private var loadTask: Task<Void, Never>?
    private(set) var currentImage: NSImage?

    private static let byteFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f
    }()

    override var isSelected: Bool {
        didSet { updateBorderAppearance() }
    }

    override func loadView() {
        let root = PostcardGridCellRootView(frame: NSRect(x: 0, y: 0, width: 120, height: 120))
        root.wantsLayer = true
        root.layer?.cornerRadius = 0
        root.layer?.masksToBounds = true
        root.onAppearanceChanged = { [weak self] in
            self?.updateBorderAppearance()
        }
        self.view = root

        imageLayer.contentsGravity = .resizeAspectFill
        imageLayer.masksToBounds = true
        root.layer?.addSublayer(imageLayer)

        setupOfflineOverlay(in: root)
        setupDurationBadge(in: root)
        setupMomentBadge(in: root)
        setupInferredBadge(in: root)
        setupFavoriteBadge(in: root)
        setupHiddenBadge(in: root)
        updateBorderAppearance()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.frame = view.bounds
        CATransaction.commit()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        loadTask?.cancel()
        loadTask = nil
        representedMediaID = nil
        currentPixels = 0
        currentIsOffline = false
        currentMomentSec = nil
        currentIsFavorite = false
        currentIsHidden = false
        currentIsInferred = false
        currentImage = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.contents = nil
        CATransaction.commit()
        durationBadge.isHidden = true
        momentBadge.isHidden = true
        inferredBadge.isHidden = true
        favoriteBadge.isHidden = true
        hiddenBadge.isHidden = true
        offlineContainer.isHidden = true
        view.alphaValue = 1.0
        view.toolTip = nil
    }

    func configure(
        row: MediaGridRow?,
        side: CGFloat,
        backingScale: CGFloat,
        isOffline: Bool,
        matchedMomentSec: Double? = nil
    ) {
        guard let row else {
            loadTask?.cancel()
            loadTask = nil
            representedMediaID = nil
            currentPixels = 0
            currentIsOffline = false
            currentMomentSec = nil
            currentImage = nil
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            imageLayer.contents = nil
            CATransaction.commit()
            durationBadge.isHidden = true
            momentBadge.isHidden = true
            inferredBadge.isHidden = true
            favoriteBadge.isHidden = true
            hiddenBadge.isHidden = true
            offlineContainer.isHidden = true
            view.alphaValue = 1.0
            view.toolTip = nil
            return
        }

        let pixels = Self.bucketedPixels(forSide: side, backingScale: backingScale)
        let showInferred = row.gpsSource == .inferred && !row.locationOverridden
        // Fast path: skip cancelling tasks, rebuilding tooltips, and touching layers if already displaying this exact state.
        if representedMediaID == row.id
            && currentPixels == pixels
            && currentIsOffline == isOffline
            && currentMomentSec == matchedMomentSec
            && currentIsFavorite == row.isFavorite
            && currentIsHidden == row.isHidden
            && currentIsInferred == showInferred
            && (isOffline || currentImage != nil || loadTask != nil) {
            return
        }

        loadTask?.cancel()
        loadTask = nil

        representedMediaID = row.id
        currentPixels = pixels
        currentIsOffline = isOffline
        currentMomentSec = matchedMomentSec
        currentIsFavorite = row.isFavorite
        currentIsHidden = row.isHidden
        currentIsInferred = showInferred
        view.alphaValue = isOffline ? 0.85 : 1.0
        view.toolTip = tooltipText(for: row, isOffline: isOffline, matchedMomentSec: matchedMomentSec)

        inferredBadge.isHidden = !showInferred
        favoriteBadge.isHidden = !row.isFavorite
        hiddenBadge.isHidden = !row.isHidden

        if row.kind == .video && !isOffline {
            durationLabel.stringValue = PostcardDayFormatter.durationString(row.durationSec) ?? "Video"
            durationBadge.isHidden = false
            if let momentSec = matchedMomentSec,
               let momentText = PostcardDayFormatter.durationString(momentSec) {
                momentLabel.stringValue = momentText
                momentBadge.isHidden = false
            } else {
                momentBadge.isHidden = true
            }
        } else {
            durationBadge.isHidden = true
            momentBadge.isHidden = true
        }

        if isOffline {
            currentImage = nil
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            imageLayer.contents = nil
            CATransaction.commit()
            offlineIcon.image = NSImage(
                systemSymbolName: row.kind == .video ? "film" : "photo",
                accessibilityDescription: "Offline"
            )
            offlineContainer.isHidden = false
            return
        }

        offlineContainer.isHidden = true

        if let cached = ThumbnailLoader.shared.cachedImage(path: row.path, size: row.size, pixels: pixels) {
            currentImage = cached
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            imageLayer.contents = cached
            CATransaction.commit()
            return
        }

        currentImage = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.contents = nil
        CATransaction.commit()

        let targetID = row.id
        let path = row.path
        let fileSize = row.size
        loadTask = Task { [weak self] in
            let loaded = await ThumbnailLoader.shared.thumbnail(path: path, size: fileSize, pixels: pixels)
            guard !Task.isCancelled,
                  let self,
                  self.representedMediaID == targetID,
                  self.currentPixels == pixels else {
                return
            }
            if let image = loaded?.image {
                self.currentImage = image
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.imageLayer.contents = image
                CATransaction.commit()
            }
        }
    }

    private func updateBorderAppearance() {
        guard let layer = view.layer else { return }
        layer.backgroundColor = PostcardTheme.nsSecondarySurface.cgColor
        if isSelected {
            layer.borderColor = PostcardTheme.nsAccent.cgColor
            layer.borderWidth = 2.5
        } else {
            layer.borderColor = PostcardTheme.nsHairlineBorder.cgColor
            layer.borderWidth = 1.0
        }
    }

    private func tooltipText(for row: MediaGridRow, isOffline: Bool, matchedMomentSec: Double?) -> String {
        var lines = [(row.path as NSString).lastPathComponent]
        if let captured = row.capturedLocal {
            lines.append("Captured \(captured.prefix(19).replacingOccurrences(of: "T", with: " "))")
        }
        if let place = row.placeName, !place.isEmpty {
            lines.append(place)
        }
        if row.gpsSource == .inferred && !row.locationOverridden {
            lines.append("Location inferred from nearby photos")
        }
        if let matchedMomentSec, let momentText = PostcardDayFormatter.durationString(matchedMomentSec) {
            lines.append("Matched moment at \(momentText)")
        }
        lines.append(Self.byteFormatter.string(fromByteCount: row.size))
        if isOffline {
            lines.append("Offline: drive not connected")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Subview Setup

    private func setupOfflineOverlay(in root: NSView) {
        offlineIcon.contentTintColor = PostcardTheme.nsSecondaryInk
        offlineIcon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 20, weight: .regular)

        offlineLabel.font = NSFont.systemFont(ofSize: 10, weight: .semibold)
        offlineLabel.textColor = PostcardTheme.nsPrimaryInk
        offlineLabel.alignment = .center
        offlineLabel.wantsLayer = true
        offlineLabel.layer?.backgroundColor = PostcardTheme.nsMutedPillFill.cgColor
        offlineLabel.layer?.cornerRadius = 8

        offlineContainer.orientation = .vertical
        offlineContainer.alignment = .centerX
        offlineContainer.spacing = 4
        offlineContainer.translatesAutoresizingMaskIntoConstraints = false
        offlineContainer.addArrangedSubview(offlineIcon)
        offlineContainer.addArrangedSubview(offlineLabel)
        offlineContainer.isHidden = true

        root.addSubview(offlineContainer)
        NSLayoutConstraint.activate([
            offlineContainer.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            offlineContainer.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            offlineLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 48),
        ])
    }

    private func setupDurationBadge(in root: NSView) {
        durationBadge.wantsLayer = true
        durationBadge.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.68).cgColor
        durationBadge.layer?.cornerRadius = 9
        durationBadge.translatesAutoresizingMaskIntoConstraints = false
        durationBadge.isHidden = true

        let playIcon = NSImageView(
            image: NSImage(systemSymbolName: "play.fill", accessibilityDescription: "Video") ?? NSImage()
        )
        playIcon.contentTintColor = .white
        playIcon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 8, weight: .bold)
        playIcon.translatesAutoresizingMaskIntoConstraints = false

        durationLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        durationLabel.textColor = .white
        durationLabel.translatesAutoresizingMaskIntoConstraints = false

        durationBadge.addSubview(playIcon)
        durationBadge.addSubview(durationLabel)
        root.addSubview(durationBadge)

        NSLayoutConstraint.activate([
            durationBadge.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 6),
            durationBadge.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -6),
            durationBadge.heightAnchor.constraint(equalToConstant: 18),

            playIcon.leadingAnchor.constraint(equalTo: durationBadge.leadingAnchor, constant: 6),
            playIcon.centerYAnchor.constraint(equalTo: durationBadge.centerYAnchor),

            durationLabel.leadingAnchor.constraint(equalTo: playIcon.trailingAnchor, constant: 3),
            durationLabel.trailingAnchor.constraint(equalTo: durationBadge.trailingAnchor, constant: -6),
            durationLabel.centerYAnchor.constraint(equalTo: durationBadge.centerYAnchor),
        ])
    }

    private func setupMomentBadge(in root: NSView) {
        momentBadge.wantsLayer = true
        momentBadge.layer?.backgroundColor = PostcardPalette.nsSunsetOrange.withAlphaComponent(0.95).cgColor
        momentBadge.layer?.cornerRadius = 9
        momentBadge.layer?.borderColor = PostcardPalette.nsNight.withAlphaComponent(0.25).cgColor
        momentBadge.layer?.borderWidth = 0.75
        momentBadge.translatesAutoresizingMaskIntoConstraints = false
        momentBadge.isHidden = true

        let momentIcon = NSImageView(
            image: NSImage(systemSymbolName: "clock.fill", accessibilityDescription: "Matched moment") ?? NSImage()
        )
        momentIcon.contentTintColor = PostcardPalette.nsNight
        momentIcon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 8, weight: .bold)
        momentIcon.translatesAutoresizingMaskIntoConstraints = false

        momentLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .bold)
        momentLabel.textColor = PostcardPalette.nsNight
        momentLabel.translatesAutoresizingMaskIntoConstraints = false

        momentBadge.addSubview(momentIcon)
        momentBadge.addSubview(momentLabel)
        root.addSubview(momentBadge)

        NSLayoutConstraint.activate([
            momentBadge.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 6),
            momentBadge.bottomAnchor.constraint(equalTo: durationBadge.topAnchor, constant: -4),
            momentBadge.heightAnchor.constraint(equalToConstant: 18),

            momentIcon.leadingAnchor.constraint(equalTo: momentBadge.leadingAnchor, constant: 6),
            momentIcon.centerYAnchor.constraint(equalTo: momentBadge.centerYAnchor),

            momentLabel.leadingAnchor.constraint(equalTo: momentIcon.trailingAnchor, constant: 3),
            momentLabel.trailingAnchor.constraint(equalTo: momentBadge.trailingAnchor, constant: -6),
            momentLabel.centerYAnchor.constraint(equalTo: momentBadge.centerYAnchor),
        ])
    }

    private func setupInferredBadge(in root: NSView) {
        inferredBadge.wantsLayer = true
        inferredBadge.layer?.backgroundColor = PostcardPalette.nsSunsetOrange.cgColor
        inferredBadge.layer?.cornerRadius = 10
        inferredBadge.layer?.borderColor = PostcardPalette.nsNight.withAlphaComponent(0.25).cgColor
        inferredBadge.layer?.borderWidth = 0.75
        inferredBadge.translatesAutoresizingMaskIntoConstraints = false
        inferredBadge.isHidden = true

        let mark = NSTextField(labelWithString: "?")
        mark.font = NSFont.systemFont(ofSize: 11, weight: .heavy)
        mark.textColor = PostcardPalette.nsNight
        mark.alignment = .center
        mark.translatesAutoresizingMaskIntoConstraints = false

        inferredBadge.addSubview(mark)
        root.addSubview(inferredBadge)

        NSLayoutConstraint.activate([
            inferredBadge.topAnchor.constraint(equalTo: root.topAnchor, constant: 6),
            inferredBadge.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -6),
            inferredBadge.widthAnchor.constraint(equalToConstant: 20),
            inferredBadge.heightAnchor.constraint(equalToConstant: 20),

            mark.centerXAnchor.constraint(equalTo: inferredBadge.centerXAnchor),
            mark.centerYAnchor.constraint(equalTo: inferredBadge.centerYAnchor),
        ])
    }

    private func setupFavoriteBadge(in root: NSView) {
        favoriteBadge.wantsLayer = true
        favoriteBadge.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        favoriteBadge.layer?.cornerRadius = 10
        favoriteBadge.translatesAutoresizingMaskIntoConstraints = false
        favoriteBadge.isHidden = true

        let heart = NSImageView(
            image: NSImage(systemSymbolName: "heart.fill", accessibilityDescription: "Favourite") ?? NSImage()
        )
        heart.contentTintColor = PostcardPalette.nsRose
        heart.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 10, weight: .bold)
        heart.translatesAutoresizingMaskIntoConstraints = false

        favoriteBadge.addSubview(heart)
        root.addSubview(favoriteBadge)

        NSLayoutConstraint.activate([
            favoriteBadge.topAnchor.constraint(equalTo: root.topAnchor, constant: 6),
            favoriteBadge.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 6),
            favoriteBadge.widthAnchor.constraint(equalToConstant: 20),
            favoriteBadge.heightAnchor.constraint(equalToConstant: 20),

            heart.centerXAnchor.constraint(equalTo: favoriteBadge.centerXAnchor),
            heart.centerYAnchor.constraint(equalTo: favoriteBadge.centerYAnchor),
        ])
    }

    private func setupHiddenBadge(in root: NSView) {
        hiddenBadge.wantsLayer = true
        hiddenBadge.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.6).cgColor
        hiddenBadge.layer?.cornerRadius = 9
        hiddenBadge.translatesAutoresizingMaskIntoConstraints = false
        hiddenBadge.isHidden = true

        let eye = NSImageView(
            image: NSImage(systemSymbolName: "eye.slash.fill", accessibilityDescription: "Hidden") ?? NSImage()
        )
        eye.contentTintColor = .white
        eye.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
        eye.translatesAutoresizingMaskIntoConstraints = false

        hiddenBadge.addSubview(eye)
        root.addSubview(hiddenBadge)

        NSLayoutConstraint.activate([
            hiddenBadge.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -6),
            hiddenBadge.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -6),
            hiddenBadge.widthAnchor.constraint(equalToConstant: 20),
            hiddenBadge.heightAnchor.constraint(equalToConstant: 18),

            eye.centerXAnchor.constraint(equalTo: hiddenBadge.centerXAnchor),
            eye.centerYAnchor.constraint(equalTo: hiddenBadge.centerYAnchor),
        ])
    }
}

// MARK: - Day Section Header View

final class PostcardDayHeaderView: NSView, NSCollectionViewElement {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("PostcardDayHeaderView")

    private let titleLabel = NSTextField(labelWithString: "")
    private let countLabel = NSTextField(labelWithString: "")
    private let hairline = NSView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        titleLabel.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        titleLabel.textColor = PostcardTheme.nsPrimaryInk
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        countLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        countLabel.textColor = PostcardTheme.nsSecondaryInk
        countLabel.translatesAutoresizingMaskIntoConstraints = false

        hairline.wantsLayer = true
        hairline.translatesAutoresizingMaskIntoConstraints = false

        addSubview(titleLabel)
        addSubview(countLabel)
        addSubview(hairline)

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            countLabel.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 8),
            countLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            hairline.leadingAnchor.constraint(equalTo: leadingAnchor),
            hairline.trailingAnchor.constraint(equalTo: trailingAnchor),
            hairline.bottomAnchor.constraint(equalTo: bottomAnchor),
            hairline.heightAnchor.constraint(equalToConstant: 1),
        ])
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        layer?.backgroundColor = PostcardTheme.nsTopBarBackground.withAlphaComponent(0.95).cgColor
        hairline.layer?.backgroundColor = PostcardTheme.nsHairlineBorder.cgColor
    }

    func configure(title: String, count: Int) {
        titleLabel.stringValue = title
        countLabel.stringValue = count.formatted()
    }
}
