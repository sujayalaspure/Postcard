// Paged SQLite grid helpers for Postcard V2's virtualized library and search views.

import Foundation
import TLEModels
import TLEStore

public struct PostcardGridMetadata: Sendable, Hashable {
    public let totalCount: Int
    public let yearOffsets: [YearOffset]

    public init(totalCount: Int, yearOffsets: [YearOffset]) {
        self.totalCount = totalCount
        self.yearOffsets = yearOffsets
    }

    public static let empty = PostcardGridMetadata(totalCount: 0, yearOffsets: [])
}

extension AppModel {
    /// Builds a `MediaGridFilter` inheriting the active Year / Month selection from `model.filter`.
    public func makeMediaGridFilter(
        kind: MediaKindFilter = .all,
        includeHidden: Bool = false,
        gpsFilter: GPSLocationFilter = .all,
        placeID: Int64? = nil,
        query: String? = nil
    ) -> MediaGridFilter {
        MediaGridFilter(
            years: filter.years,
            months: filter.months,
            kind: kind,
            includeHidden: includeHidden,
            gpsFilter: gpsFilter,
            placeID: placeID,
            query: query
        )
    }

    /// Fetches one page of grid rows from SQLite off the main actor.
    public func loadMediaPage(
        filter: MediaGridFilter,
        sort: MediaGridSort = .newestFirst,
        limit: Int = 200,
        offset: Int = 0
    ) async -> [MediaGridRow] {
        guard let store else { return [] }
        let start = ContinuousClock.now
        let rows = await Task.detached(priority: .userInitiated) {
            (try? store.fetchMediaPage(filter: filter, sort: sort, limit: limit, offset: offset)) ?? []
        }.value
        PerfLog.recordIfSlow(
            "AppModel.loadMediaPage",
            since: start,
            slowMs: 16,
            detail: "offset=\(offset) limit=\(limit) rows=\(rows.count)"
        )
        return rows
    }

    /// Counts matching media rows in SQLite off the main actor.
    public func countMedia(filter: MediaGridFilter) async -> Int {
        guard let store else { return 0 }
        let start = ContinuousClock.now
        let count = await Task.detached(priority: .userInitiated) {
            (try? store.countMedia(filter: filter)) ?? 0
        }.value
        PerfLog.recordIfSlow(
            "AppModel.countMedia",
            since: start,
            slowMs: 16,
            detail: "count=\(count)"
        )
        return count
    }

    /// Queries per-year item offsets (`year`, `firstIndex`, `count`) once per filter/sort change.
    public func loadYearOffsets(
        filter: MediaGridFilter,
        sort: MediaGridSort = .newestFirst
    ) async -> [YearOffset] {
        guard let store else { return [] }
        let start = ContinuousClock.now
        let offsets = await Task.detached(priority: .userInitiated) {
            (try? store.yearOffsets(filter: filter, sort: sort)) ?? []
        }.value
        PerfLog.recordIfSlow(
            "AppModel.loadYearOffsets",
            since: start,
            slowMs: 16,
            detail: "years=\(offsets.count)"
        )
        return offsets
    }

    /// Loads total match count and year jump offsets together in a single background read.
    public func loadGridMetadata(
        filter: MediaGridFilter,
        sort: MediaGridSort = .newestFirst
    ) async -> PostcardGridMetadata {
        guard let store else { return .empty }
        let start = ContinuousClock.now
        let metadata = await Task.detached(priority: .userInitiated) {
            let total = (try? store.countMedia(filter: filter)) ?? 0
            let offsets = total > 0 ? ((try? store.yearOffsets(filter: filter, sort: sort)) ?? []) : []
            return PostcardGridMetadata(totalCount: total, yearOffsets: offsets)
        }.value
        PerfLog.recordIfSlow(
            "AppModel.loadGridMetadata",
            since: start,
            slowMs: 16,
            detail: "total=\(metadata.totalCount) years=\(metadata.yearOffsets.count)"
        )
        return metadata
    }
}
