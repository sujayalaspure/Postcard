import AppCore
import AppKit
import Quartz
import TLEModels

/// Lightweight `QLPreviewItem` backed by a local media URL from the SQLite grid.
final class QuickLookMediaItem: NSObject, QLPreviewItem {
    let mediaID: Int64
    let url: URL
    let title: String

    init(row: MediaGridRow) {
        self.mediaID = row.id
        self.url = URL(fileURLWithPath: row.path)
        self.title = (row.path as NSString).lastPathComponent
        super.init()
    }

    @objc var previewItemURL: URL? { url }
    @objc var previewItemTitle: String? { title }
}

/// Bridges AppKit's shared `QLPreviewPanel` to `PostcardCollectionView`, stepping only through
/// currently available online items and keeping grid selection synced as the user navigates.
@MainActor
final class QuickLookBridge: NSObject, @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
    private var items: [QuickLookMediaItem] = []
    private var indexByMediaID: [Int64: Int] = [:]
    private weak var collectionView: NSCollectionView?
    private var indexObservation: NSKeyValueObservation?
    private var lastSyncedMediaID: Int64?

    var onSelectionChanged: ((Int64) -> Void)?
    var onRequestMoreItems: ((Int) -> Void)?
    var sourceRectProvider: ((Int64) -> NSRect)?
    var transitionImageProvider: ((Int64) -> NSImage?)?

    var isPanelVisible: Bool {
        QLPreviewPanel.sharedPreviewPanelExists() && (QLPreviewPanel.shared()?.isVisible == true)
    }

    func updateItems(_ rows: [MediaGridRow], isOnline: (String) -> Bool) {
        let start = ContinuousClock.now
        var nextItems: [QuickLookMediaItem] = []
        nextItems.reserveCapacity(rows.count)
        var nextIndex: [Int64: Int] = [:]
        nextIndex.reserveCapacity(rows.count)

        for row in rows where isOnline(row.path) {
            nextIndex[row.id] = nextItems.count
            nextItems.append(QuickLookMediaItem(row: row))
        }

        let changed = nextItems.count != items.count
            || zip(nextItems, items).contains { $0.mediaID != $1.mediaID }
        guard changed else { return }

        items = nextItems
        indexByMediaID = nextIndex

        if isPanelVisible, let panel = QLPreviewPanel.shared() {
            let currentID = lastSyncedMediaID
            panel.reloadData()
            if let currentID, let idx = indexByMediaID[currentID], panel.currentPreviewItemIndex != idx {
                panel.currentPreviewItemIndex = idx
            }
        }

        PerfLog.recordIfSlow(
            "QuickLookBridge.updateItems",
            since: start,
            slowMs: 16,
            detail: "onlineItems=\(items.count)"
        )
    }

    func toggle(selectedMediaID: Int64?, on collectionView: NSCollectionView) {
        self.collectionView = collectionView
        guard let panel = QLPreviewPanel.shared() else { return }
        if isPanelVisible {
            panel.orderOut(nil)
            return
        }
        guard let selectedMediaID, indexByMediaID[selectedMediaID] != nil else { return }
        lastSyncedMediaID = selectedMediaID
        collectionView.window?.makeFirstResponder(collectionView)
        panel.updateController()
        panel.makeKeyAndOrderFront(nil)
    }

    func syncSelection(to mediaID: Int64?) {
        guard let mediaID else { return }
        lastSyncedMediaID = mediaID
        guard isPanelVisible,
              let panel = QLPreviewPanel.shared(),
              let idx = indexByMediaID[mediaID] else { return }
        if panel.currentPreviewItemIndex != idx {
            panel.currentPreviewItemIndex = idx
        }
    }

    func beginControl(panel: QLPreviewPanel, collectionView: NSCollectionView, selectedMediaID: Int64?) {
        self.collectionView = collectionView
        panel.dataSource = self
        panel.delegate = self
        panel.reloadData()

        if !items.isEmpty {
            let targetIndex = selectedMediaID.flatMap { indexByMediaID[$0] } ?? 0
            panel.currentPreviewItemIndex = targetIndex
            lastSyncedMediaID = items[targetIndex].mediaID
        }

        indexObservation?.invalidate()
        indexObservation = panel.observe(\.currentPreviewItemIndex, options: [.new]) { [weak self] panel, _ in
            Task { @MainActor [weak self] in
                self?.handlePanelIndexChange(panel.currentPreviewItemIndex)
            }
        }
    }

    func endControl(panel: QLPreviewPanel) {
        indexObservation?.invalidate()
        indexObservation = nil
        if panel.dataSource === self { panel.dataSource = nil }
        if panel.delegate === self { panel.delegate = nil }
    }

    private func handlePanelIndexChange(_ index: Int) {
        guard items.indices.contains(index) else { return }
        let mediaID = items[index].mediaID
        if lastSyncedMediaID != mediaID {
            lastSyncedMediaID = mediaID
            onSelectionChanged?(mediaID)
        }
        if index >= items.count - 8 {
            onRequestMoreItems?(index)
        }
    }

    // MARK: - QLPreviewPanelDataSource

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        items.count
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        guard items.indices.contains(index) else { return nil }
        return items[index]
    }

    // MARK: - QLPreviewPanelDelegate

    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard let event, event.type == .keyDown else { return false }
        let mods = event.modifierFlags.intersection([.command, .option, .control])
        if event.keyCode == 48 && mods.isEmpty { // Tab closes Quick Look
            panel.orderOut(nil)
            return true
        }
        if event.keyCode == 126 { // Up arrow steps backward
            let prev = panel.currentPreviewItemIndex - 1
            if prev >= 0 {
                panel.currentPreviewItemIndex = prev
                return true
            }
        }
        if event.keyCode == 125 { // Down arrow steps forward
            let next = panel.currentPreviewItemIndex + 1
            if next < items.count {
                panel.currentPreviewItemIndex = next
                return true
            }
        }
        return false
    }

    func previewPanel(_ panel: QLPreviewPanel!, sourceFrameOnScreenFor item: (any QLPreviewItem)!) -> NSRect {
        guard let qlItem = item as? QuickLookMediaItem else { return .zero }
        return sourceRectProvider?(qlItem.mediaID) ?? .zero
    }

    func previewPanel(
        _ panel: QLPreviewPanel!,
        transitionImageFor item: (any QLPreviewItem)!,
        contentRect: UnsafeMutablePointer<NSRect>!
    ) -> Any! {
        guard let qlItem = item as? QuickLookMediaItem else { return nil }
        return transitionImageProvider?(qlItem.mediaID)
    }
}
