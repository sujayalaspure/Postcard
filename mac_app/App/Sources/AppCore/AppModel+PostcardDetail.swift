// Postcard V2 detail queries, visual-similarity neighbors, and non-destructive SQLite edits.

import Foundation
import TLEModels
import TLEStore
import TLEVision

public extension Notification.Name {
    static let postcardLibraryDidMutate = Notification.Name("PostcardLibraryDidMutate")
}

/// A visually similar item returned for the detail screen's `Visually similar` strip.
public struct VisuallySimilarItem: Identifiable, Sendable, Hashable {
    public var id: Int64 { row.id }
    public let row: MediaGridRow
    public let score: Float
    public let isSameDay: Bool

    public init(row: MediaGridRow, score: Float, isSameDay: Bool) {
        self.row = row
        self.score = score
        self.isSameDay = isSameDay
    }
}

extension AppModel {
    // MARK: - Queries

    /// Fetches full `PostcardMediaDetail` for one item off the main actor.
    public func loadMediaDetail(mediaID: Int64) async -> PostcardMediaDetail? {
        guard let store else { return nil }
        let start = ContinuousClock.now
        let detail = await Task.detached(priority: .userInitiated) {
            try? store.fetchMediaDetail(mediaID: mediaID)
        }.value
        PerfLog.recordIfSlow(
            "AppModel.loadMediaDetail",
            since: start,
            slowMs: 16,
            detail: "id=\(mediaID)"
        )
        return detail
    }

    /// Fetches neighboring items in the same folder ordered by capture time.
    public func loadFolderNeighbors(mediaID: Int64, limit: Int = 50) async -> [MediaGridRow] {
        guard let store else { return [] }
        let start = ContinuousClock.now
        let rows = await Task.detached(priority: .userInitiated) {
            (try? store.fetchFolderNeighbors(mediaID: mediaID, limit: limit)) ?? []
        }.value
        PerfLog.recordIfSlow(
            "AppModel.loadFolderNeighbors",
            since: start,
            slowMs: 16,
            detail: "id=\(mediaID) rows=\(rows.count)"
        )
        return rows
    }

    /// Fetches `MediaGridRow` payloads for an ordered list of media IDs (e.g., `From this list`).
    public func loadMediaRows(ids: [Int64]) async -> [MediaGridRow] {
        guard !ids.isEmpty else { return [] }
        let start = ContinuousClock.now
        let queries = self.queries
        let store = self.store
        let rows = await Task.detached(priority: .userInitiated) { () -> [MediaGridRow] in
            if let queries {
                let byID = Self.fetchMediaGridRows(queries: queries, ids: ids)
                return ids.compactMap { byID[$0] }
            }
            if let store, let info = try? store.mediaInfo(ids: ids) {
                return ids.compactMap { id in
                    guard let m = info[id] else { return nil }
                    return MediaGridRow(
                        id: m.id,
                        path: m.path,
                        kind: m.kind,
                        size: 0,
                        mtime: 0,
                        capturedLocal: m.captured?.isoString,
                        durationSec: nil,
                        gpsSource: nil,
                        locationOverridden: false,
                        isFavorite: false,
                        isHidden: false,
                        placeID: m.placeID,
                        placeName: m.placeName
                    )
                }
            }
            return []
        }.value
        PerfLog.recordIfSlow(
            "AppModel.loadMediaRows",
            since: start,
            slowMs: 16,
            detail: "requested=\(ids.count) returned=\(rows.count)"
        )
        return rows
    }

    /// Finds visually similar items using the loaded `VisualSearch` / `FrameSearch` index,
    /// comparing `capturedLocal` (`YYYY-MM-DD`) to mark `Same day` matches.
    public func loadVisuallySimilar(
        mediaID: Int64,
        capturedLocal: String?,
        limit: Int = 20,
        minScore: Float = 0.15,
        frameSearchOverride: FrameSearch? = nil
    ) async -> [VisuallySimilarItem] {
        guard limit > 0, let frameSearch = frameSearchOverride ?? visualSearch?.index else {
            return []
        }
        let start = ContinuousClock.now
        let queries = self.queries
        let store = self.store
        let anchorDay = Self.dayPrefix(capturedLocal)

        let results = await Task.detached(priority: .userInitiated) { () -> [VisuallySimilarItem] in
            guard let queryVector = Self.representativeEmbedding(for: mediaID, in: frameSearch.embeddings) else {
                return []
            }
            let hits = frameSearch.search(
                queryVector,
                limit: limit + 16,
                minScore: minScore,
                filter: FrameSearchFilter()
            )
            let candidateHits = hits.filter { $0.mediaID != mediaID }
            guard !candidateHits.isEmpty else { return [] }

            let candidateIDs = candidateHits.map(\.mediaID)
            var rowsByID: [Int64: MediaGridRow] = [:]
            if let queries {
                rowsByID = Self.fetchMediaGridRows(queries: queries, ids: candidateIDs)
            } else if let store, let info = try? store.mediaInfo(ids: candidateIDs) {
                for (id, m) in info {
                    rowsByID[id] = MediaGridRow(
                        id: m.id,
                        path: m.path,
                        kind: m.kind,
                        size: 0,
                        mtime: 0,
                        capturedLocal: m.captured?.isoString,
                        placeID: m.placeID,
                        placeName: m.placeName
                    )
                }
            }

            var output: [VisuallySimilarItem] = []
            output.reserveCapacity(min(limit, candidateHits.count))
            for hit in candidateHits {
                guard let row = rowsByID[hit.mediaID], !row.isHidden else { continue }
                let sameDay = anchorDay != nil && Self.dayPrefix(row.capturedLocal) == anchorDay
                output.append(VisuallySimilarItem(row: row, score: hit.score, isSameDay: sameDay))
                if output.count == limit { break }
            }
            return output
        }.value

        PerfLog.recordIfSlow(
            "AppModel.loadVisuallySimilar",
            since: start,
            slowMs: 25,
            detail: "id=\(mediaID) hits=\(results.count)"
        )
        return results
    }

    // MARK: - SQLite-Only Mutations

    @discardableResult
    public func setMediaFavorite(mediaID: Int64, isFavorite: Bool) async -> PostcardMediaDetail? {
        await performDetailMutation("setMediaFavorite", mediaID: mediaID) { store in
            try store.setFavorite(mediaID: mediaID, isFavorite: isFavorite)
        }
    }

    @discardableResult
    public func setMediaHidden(mediaID: Int64, isHidden: Bool) async -> PostcardMediaDetail? {
        await performDetailMutation("setMediaHidden", mediaID: mediaID) { store in
            try store.setHidden(mediaID: mediaID, isHidden: isHidden)
        }
    }

    @discardableResult
    public func setMediaManualLocation(mediaID: Int64, lat: Double, lon: Double) async -> PostcardMediaDetail? {
        await performDetailMutation("setMediaManualLocation", mediaID: mediaID) { store in
            try store.setManualLocation(mediaID: mediaID, lat: lat, lon: lon)
        }
    }

    @discardableResult
    public func clearMediaLocation(mediaID: Int64) async -> PostcardMediaDetail? {
        await performDetailMutation("clearMediaLocation", mediaID: mediaID) { store in
            try store.clearLocation(mediaID: mediaID)
        }
    }

    @discardableResult
    public func setMediaStoryText(mediaID: Int64, text: String?) async -> PostcardMediaDetail? {
        await performDetailMutation("setMediaStoryText", mediaID: mediaID) { store in
            try store.setStoryText(mediaID: mediaID, text: text)
        }
    }

    @discardableResult
    public func addMediaKeyword(mediaID: Int64, label: String) async -> PostcardMediaDetail? {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return await loadMediaDetail(mediaID: mediaID) }
        return await performDetailMutation("addMediaKeyword", mediaID: mediaID) { store in
            try store.addKeyword(mediaID: mediaID, label: trimmed)
        }
    }

    @discardableResult
    public func removeOrHideMediaTag(
        mediaID: Int64,
        groupKind: MediaTagGroup,
        label: String
    ) async -> PostcardMediaDetail? {
        guard !label.isEmpty else { return await loadMediaDetail(mediaID: mediaID) }
        return await performDetailMutation("removeOrHideMediaTag", mediaID: mediaID) { store in
            try store.removeOrHideTag(mediaID: mediaID, groupKind: groupKind, label: label)
        }
    }

    /// Routes to Map mode centered on this item or its place, without focusing the trip it belongs to.
    @discardableResult
    public func showOnMap(detail: PostcardMediaDetail) -> Bool {
        if let coord = detail.effectiveCoordinate {
            if let id = detail.placeID, let place = places.first(where: { $0.id == id }) {
                if !filter.matches(month: place.month) { filter = PlaceFilter() }
                selectedPlaceID = id
            } else {
                selectedPlaceID = nil
            }
            selectedTripID = nil
            showTripsPanel = false
            mapFocusMediaID = detail.id
            mapZoomRequest = [coord]
            return true
        }
        if let id = detail.placeID, let place = places.first(where: { $0.id == id }) {
            if !filter.matches(month: place.month) { filter = PlaceFilter() }
            showTripsPanel = false
            selectedPlaceID = id
            selectedTripID = nil
            mapFocusMediaID = detail.id
            mapZoomRequest = [Coordinate(latitude: place.latitude, longitude: place.longitude)]
            return true
        }
        alertMessage = "This file has no location, so it isn't on the map."
        return false
    }

    // MARK: - Helpers

    private func performDetailMutation(
        _ name: String,
        mediaID: Int64,
        _ work: @escaping @Sendable (LibraryStore) throws -> Void
    ) async -> PostcardMediaDetail? {
        guard let store else { return nil }
        let start = ContinuousClock.now
        let result = await Task.detached(priority: .userInitiated) { () -> Result<PostcardMediaDetail?, Error> in
            Result {
                try work(store)
                return try store.fetchMediaDetail(mediaID: mediaID)
            }
        }.value
        PerfLog.recordIfSlow("AppModel.\(name)", since: start, slowMs: 16, detail: "id=\(mediaID)")

        switch result {
        case .success(let updated):
            NotificationCenter.default.post(name: .postcardLibraryDidMutate, object: nil)
            return updated
        case .failure(let error):
            alertMessage = "Could not update item: \(error.localizedDescription)"
            return await loadMediaDetail(mediaID: mediaID)
        }
    }

    private nonisolated static func dayPrefix(_ capturedLocal: String?) -> String? {
        guard let capturedLocal, capturedLocal.count >= 10 else { return nil }
        return String(capturedLocal.prefix(10))
    }

    private nonisolated static func representativeEmbedding(
        for mediaID: Int64,
        in embeddings: FrameEmbeddings
    ) -> [Float]? {
        let dim = embeddings.dimension
        guard dim > 0 else { return nil }
        let rowBytes = dim * 2
        var sum = [Float](repeating: 0, count: dim)
        var frameCount = 0

        for idx in 0..<embeddings.count where embeddings.mediaIDs[idx] == mediaID {
            let startByte = idx * rowBytes
            let endByte = startByte + rowBytes
            guard endByte <= embeddings.packed.count else { continue }
            let slice = embeddings.packed.subdata(in: startByte..<endByte)
            let vec = EmbeddingCodec.decode(slice)
            guard vec.count == dim else { continue }
            for j in 0..<dim {
                sum[j] += vec[j]
            }
            frameCount += 1
        }

        guard frameCount > 0 else { return nil }
        return EmbeddingCodec.normalized(sum)
    }

    private nonisolated static func fetchMediaGridRows(
        queries: LibraryQueries,
        ids: [Int64]
    ) -> [Int64: MediaGridRow] {
        var result: [Int64: MediaGridRow] = [:]
        result.reserveCapacity(ids.count)
        let uniqueIDs = Array(Set(ids))
        for start in stride(from: 0, to: uniqueIDs.count, by: 500) {
            let slice = Array(uniqueIDs[start..<min(start + 500, uniqueIDs.count)])
            let idList = slice.map(String.init).joined(separator: ",")
            let sql = """
                SELECT m.id, m.path, m.kind, m.size, m.mtime, m.captured_local, m.duration_sec,
                       m.gps_source, m.location_overridden, m.is_favorite, m.is_hidden,
                       m.place_id, p.name AS place_name, m.aspect
                FROM media m
                LEFT JOIN places p ON p.id = m.place_id
                WHERE m.id IN (\(idList))
                """
            guard let sqlResult = try? queries.readOnlySQL(sql, limit: slice.count) else { continue }
            for row in sqlResult.rows where row.count >= 14 {
                guard let idStr = row[0], let id = Int64(idStr),
                      let path = row[1],
                      let kindStr = row[2] else { continue }
                let size = row[3].flatMap(Int64.init) ?? 0
                let mtime = row[4].flatMap(Double.init) ?? 0
                let capturedLocal = row[5]
                let durationSec = row[6].flatMap(Double.init)
                let gpsSource = row[7].flatMap(GPSSource.init(rawValue:))
                let locationOverridden = (row[8].flatMap(Int64.init) ?? 0) != 0
                let isFavorite = (row[9].flatMap(Int64.init) ?? 0) != 0
                let isHidden = (row[10].flatMap(Int64.init) ?? 0) != 0
                let placeID = row[11].flatMap(Int64.init)
                let placeName = row[12]
                let aspect = row[13].flatMap(Double.init)

                result[id] = MediaGridRow(
                    id: id,
                    path: path,
                    kind: MediaKind(rawValue: kindStr) ?? .photo,
                    size: size,
                    mtime: mtime,
                    capturedLocal: capturedLocal,
                    durationSec: durationSec,
                    gpsSource: gpsSource,
                    locationOverridden: locationOverridden,
                    isFavorite: isFavorite,
                    isHidden: isHidden,
                    placeID: placeID,
                    placeName: placeName,
                    aspect: aspect
                )
            }
        }
        return result
    }
}
