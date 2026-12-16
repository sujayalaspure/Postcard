import Foundation
import GRDB
import Testing
import TLEModels
@testable import TLEStore

@Suite struct GridQueryTests {
    private struct SeededGrid {
        var store: LibraryStore
        var queries: LibraryQueries
        var goaPlaceID: Int64
        var spitiPlaceID: Int64
        var idByPath: [String: Int64]
    }

    private func makeGridFixture() throws -> SeededGrid {
        let url = tempDBURL()
        let store = try LibraryStore(url: url)
        try store.addFolder(path: "/lib/trips")

        let recs = [
            // 2025
            rec("/lib/trips/2025_goa/a.jpg", kind: .photo, size: 100, mtime: 1000,
                lat: 15.30, lon: 73.90, gps: .metadata, at: ldt(2025, 5, 3, 18, 0)),
            rec("/lib/trips/2025_goa/b.mp4", kind: .video, size: 500, mtime: 1001,
                lat: 15.31, lon: 73.91, gps: .srt, at: ldt(2025, 5, 3, 19, 0)),
            rec("/lib/trips/2025_goa/c_inferred.jpg", kind: .photo, size: 200, mtime: 1002,
                at: ldt(2025, 6, 10, 9, 0)),
            // 2024
            rec("/lib/trips/2024_spiti/d.jpg", kind: .photo, size: 300, mtime: 1003,
                lat: 32.24, lon: 78.03, gps: .metadata, at: ldt(2024, 5, 12, 14, 0)),
            rec("/lib/trips/2024_spiti/e_hidden.mp4", kind: .video, size: 600, mtime: 1004,
                lat: 32.25, lon: 78.04, gps: .metadata, at: ldt(2024, 8, 20, 16, 0)),
            // 2023 (no GPS, then one moved manually, one cleared)
            rec("/lib/trips/2023_ladakh/f_nogps.jpg", kind: .photo, size: 150, mtime: 1005,
                at: ldt(2023, 7, 1, 10, 0)),
            rec("/lib/trips/2023_ladakh/g_moved.jpg", kind: .photo, size: 160, mtime: 1006,
                at: ldt(2023, 7, 2, 10, 0)),
            rec("/lib/trips/2023_ladakh/h_cleared.jpg", kind: .photo, size: 170, mtime: 1007,
                lat: 34.15, lon: 77.57, gps: .metadata, at: ldt(2023, 7, 3, 10, 0)),
            // Undated
            rec("/lib/trips/misc/z_undated.jpg", kind: .photo, size: 90, mtime: 1008,
                lat: 19.07, lon: 72.87, gps: .metadata, at: nil),
        ]
        try store.upsertMedia(recs, folderPath: "/lib/trips")
        try store.replacePlaces([
            place("cluster_15.30_73.90", "2025-05", 15.305, 73.905,
                  ["/lib/trips/2025_goa/a.jpg", "/lib/trips/2025_goa/b.mp4"]),
            place("cluster_32.24_78.03", "2024-05", 32.24, 78.03,
                  ["/lib/trips/2024_spiti/d.jpg"]),
        ], inferred: [
            "/lib/trips/2025_goa/c_inferred.jpg": Coordinate(latitude: 15.32, longitude: 73.92)
        ])

        let q = try store.makeQueries()
        let places = try q.listPlaces(year: nil, month: nil, nameContains: nil)
        let goaID = try #require(places.first { $0.clusterID == "cluster_15.30_73.90" }?.id)
        let spitiID = try #require(places.first { $0.clusterID == "cluster_32.24_78.03" }?.id)
        try store.renamePlace(id: goaID, name: "Gokarna")
        try store.renamePlace(id: spitiID, name: "Kaza")

        var idByPath: [String: Int64] = [:]
        try store.pool.write { db in
            let rows = try Row.fetchAll(db, sql: "SELECT id, path FROM media")
            for r in rows { idByPath[r["path"]] = r["id"] }

            // Set V2 fields: duration, favorite, hidden, manual move, cleared override, story/ocr/transcript
            try db.execute(sql: """
                UPDATE media SET duration_sec = 42.5, is_favorite = 1,
                    story_text = 'Motorbike riding along the cliff at sunset',
                    transcript_text = 'dekho samundar kitna neela hai'
                WHERE path = '/lib/trips/2025_goa/b.mp4'
                """)
            try db.execute(sql: """
                UPDATE media SET ocr_text = 'CAFE NAMASTE 2025'
                WHERE path = '/lib/trips/2025_goa/a.jpg'
                """)
            try db.execute(sql: """
                UPDATE media SET is_hidden = 1, duration_sec = 12.0
                WHERE path = '/lib/trips/2024_spiti/e_hidden.mp4'
                """)
            try db.execute(sql: """
                UPDATE media SET location_overridden = 1, manual_lat = 34.16, manual_lon = 77.58
                WHERE path = '/lib/trips/2023_ladakh/g_moved.jpg'
                """)
            try db.execute(sql: """
                UPDATE media SET location_overridden = 1, lat = NULL, lon = NULL, gps_source = NULL, manual_lat = NULL, manual_lon = NULL
                WHERE path = '/lib/trips/2023_ladakh/h_cleared.jpg'
                """)
        }

        for id in idByPath.values {
            try store.rebuildMediaFTS(mediaID: id)
        }

        return SeededGrid(store: store, queries: q, goaPlaceID: goaID, spitiPlaceID: spitiID, idByPath: idByPath)
    }

    @Test func paginationAndSortingWithUndatedLast() throws {
        let f = try makeGridFixture()

        // Default excludes hidden (e_hidden.mp4): 8 visible items.
        #expect(try f.queries.countMedia() == 8)
        #expect(try f.store.countMedia() == 8)

        let page1 = try f.queries.fetchMediaPage(sort: .newestFirst, limit: 3, offset: 0)
        let page2 = try f.queries.fetchMediaPage(sort: .newestFirst, limit: 3, offset: 3)
        let page3 = try f.queries.fetchMediaPage(sort: .newestFirst, limit: 3, offset: 6)

        let newestAll = (page1 + page2 + page3).map(\.path)
        #expect(newestAll == [
            "/lib/trips/2025_goa/c_inferred.jpg",
            "/lib/trips/2025_goa/b.mp4",
            "/lib/trips/2025_goa/a.jpg",
            "/lib/trips/2024_spiti/d.jpg",
            "/lib/trips/2023_ladakh/h_cleared.jpg",
            "/lib/trips/2023_ladakh/g_moved.jpg",
            "/lib/trips/2023_ladakh/f_nogps.jpg",
            "/lib/trips/misc/z_undated.jpg",
        ])

        // Verify V2 row fields decoded accurately.
        let b = try #require(page1.first { $0.path == "/lib/trips/2025_goa/b.mp4" })
        #expect(b.kind == .video)
        #expect(b.durationSec == 42.5)
        #expect(b.isFavorite == true)
        #expect(b.isHidden == false)
        #expect(b.gpsSource == .srt)
        #expect(b.placeID == f.goaPlaceID)
        #expect(b.placeName == "Gokarna")

        // Oldest first still keeps undated last.
        let oldestAll = try f.queries.fetchMediaPage(sort: .oldestFirst, limit: 20, offset: 0).map(\.path)
        #expect(oldestAll == [
            "/lib/trips/2023_ladakh/f_nogps.jpg",
            "/lib/trips/2023_ladakh/g_moved.jpg",
            "/lib/trips/2023_ladakh/h_cleared.jpg",
            "/lib/trips/2024_spiti/d.jpg",
            "/lib/trips/2025_goa/a.jpg",
            "/lib/trips/2025_goa/b.mp4",
            "/lib/trips/2025_goa/c_inferred.jpg",
            "/lib/trips/misc/z_undated.jpg",
        ])

        #expect(try f.queries.fetchMediaPage(limit: 0, offset: 0).isEmpty)
    }

    @Test func yearOffsetsMatchPageIndices() throws {
        let f = try makeGridFixture()

        let newestOffsets = try f.queries.yearOffsets(sort: .newestFirst)
        #expect(newestOffsets == [
            YearOffset(year: 2025, firstIndex: 0, count: 3),
            YearOffset(year: 2024, firstIndex: 3, count: 1),
            YearOffset(year: 2023, firstIndex: 4, count: 3),
        ])
        let newestRows = try f.queries.fetchMediaPage(sort: .newestFirst, limit: 20, offset: 0)
        for yo in newestOffsets {
            #expect(newestRows[yo.firstIndex].capturedLocal?.hasPrefix("\(yo.year)-") == true)
        }

        let oldestOffsets = try f.queries.yearOffsets(sort: .oldestFirst)
        #expect(oldestOffsets == [
            YearOffset(year: 2023, firstIndex: 0, count: 3),
            YearOffset(year: 2024, firstIndex: 3, count: 1),
            YearOffset(year: 2025, firstIndex: 4, count: 3),
        ])
        let oldestRows = try f.queries.fetchMediaPage(sort: .oldestFirst, limit: 20, offset: 0)
        for yo in oldestOffsets {
            #expect(oldestRows[yo.firstIndex].capturedLocal?.hasPrefix("\(yo.year)-") == true)
        }

        // Including hidden increases 2024 count from 1 to 2 and shifts 2023 index.
        let withHiddenOffsets = try f.queries.yearOffsets(filter: MediaGridFilter(includeHidden: true), sort: .newestFirst)
        #expect(withHiddenOffsets == [
            YearOffset(year: 2025, firstIndex: 0, count: 3),
            YearOffset(year: 2024, firstIndex: 3, count: 2),
            YearOffset(year: 2023, firstIndex: 5, count: 3),
        ])
    }

    @Test func yearMonthKindHiddenPlaceAndGPSFilters() throws {
        let f = try makeGridFixture()

        // Year + Month multi-select (May across 2024 and 2025).
        let mayFilter = MediaGridFilter(years: [2024, 2025], months: [5])
        #expect(try f.queries.countMedia(filter: mayFilter) == 3)
        #expect(try f.queries.fetchMediaPage(filter: mayFilter, sort: .oldestFirst).map(\.path) == [
            "/lib/trips/2024_spiti/d.jpg",
            "/lib/trips/2025_goa/a.jpg",
            "/lib/trips/2025_goa/b.mp4",
        ])

        // Month-only across all years (July -> 2023 items only).
        let julyFilter = MediaGridFilter(months: [7])
        #expect(try f.queries.countMedia(filter: julyFilter) == 3)
        #expect(try f.queries.yearOffsets(filter: julyFilter) == [YearOffset(year: 2023, firstIndex: 0, count: 3)])

        // Kind + includeHidden.
        #expect(try f.queries.countMedia(filter: MediaGridFilter(kind: .videos, includeHidden: false)) == 1)
        #expect(try f.queries.countMedia(filter: MediaGridFilter(kind: .videos, includeHidden: true)) == 2)
        #expect(try f.queries.countMedia(filter: MediaGridFilter(kind: .photos, includeHidden: true)) == 7)

        // Place filter.
        #expect(try f.queries.countMedia(filter: MediaGridFilter(placeID: f.goaPlaceID)) == 2)
        #expect(try f.queries.countMedia(filter: MediaGridFilter(placeID: f.spitiPlaceID)) == 1)

        // GPS filters:
        // .realOnly includes: a.jpg, b.mp4, d.jpg, g_moved.jpg (manual override), z_undated.jpg -> 5 (excludes c_inferred, f_nogps, h_cleared, e_hidden).
        let realPaths = try f.queries.fetchMediaPage(filter: MediaGridFilter(gpsFilter: .realOnly), sort: .oldestFirst).map(\.path)
        #expect(realPaths == [
            "/lib/trips/2023_ladakh/g_moved.jpg",
            "/lib/trips/2024_spiti/d.jpg",
            "/lib/trips/2025_goa/a.jpg",
            "/lib/trips/2025_goa/b.mp4",
            "/lib/trips/misc/z_undated.jpg",
        ])

        // .withInferred adds c_inferred.jpg -> 6.
        let withInferredPaths = try f.queries.fetchMediaPage(filter: MediaGridFilter(gpsFilter: .withInferred), sort: .oldestFirst).map(\.path)
        #expect(withInferredPaths == [
            "/lib/trips/2023_ladakh/g_moved.jpg",
            "/lib/trips/2024_spiti/d.jpg",
            "/lib/trips/2025_goa/a.jpg",
            "/lib/trips/2025_goa/b.mp4",
            "/lib/trips/2025_goa/c_inferred.jpg",
            "/lib/trips/misc/z_undated.jpg",
        ])
    }

    @Test func fts5SyncAndSearch() throws {
        let f = try makeGridFixture()
        let bID = try #require(f.idByPath["/lib/trips/2025_goa/b.mp4"])
        let aID = try #require(f.idByPath["/lib/trips/2025_goa/a.jpg"])

        // Search across story, transcript, OCR, place_name, and folder_path.
        #expect(try f.queries.fetchMediaPage(filter: MediaGridFilter(query: "motorbike cliff")).map(\.path) == ["/lib/trips/2025_goa/b.mp4"])
        #expect(try f.queries.fetchMediaPage(filter: MediaGridFilter(query: "samundar")).map(\.path) == ["/lib/trips/2025_goa/b.mp4"])
        #expect(try f.queries.fetchMediaPage(filter: MediaGridFilter(query: "NAMASTE")).map(\.path) == ["/lib/trips/2025_goa/a.jpg"])
        #expect(try f.queries.countMedia(filter: MediaGridFilter(query: "Gokarna")) == 2)
        #expect(try f.queries.countMedia(filter: MediaGridFilter(query: "2023_ladakh")) == 3)

        // Add media_tags and frame_tags, including a hidden tag overriding an auto tag.
        try f.store.pool.write { db in
            try db.execute(sql: """
                INSERT INTO media_tags (media_id, group_kind, label, is_manual, is_hidden)
                VALUES
                  (?, 'keyword', 'coastal_ride', 1, 0),
                  (?, 'action', 'hidden_tag', 0, 1);
                """, arguments: [bID, bID])

            // Also seed frame_tags on a.jpg where one label is hidden in media_tags.
            try db.execute(sql: """
                INSERT INTO visual_index (media_id, size, mtime, model, indexer_version, frame_count, indexed_at)
                VALUES (?, 100, 1000, 'mobileclip-s0', 1, 1, '2025-05-04T00:00:00Z');
                """, arguments: [aID])
            try db.execute(sql: "INSERT INTO media_frames (id, media_id, time_sec, people, embedding) VALUES (901, ?, NULL, 0, X'0000')", arguments: [aID])
            try db.execute(sql: """
                INSERT INTO frame_tags (frame_id, label, confidence) VALUES (901, 'beach_shack', 0.9), (901, 'blurry_auto', 0.5);
                INSERT INTO media_tags (media_id, group_kind, label, is_manual, is_hidden) VALUES (?, 'picture', 'blurry_auto', 0, 1);
                """, arguments: [aID])
        }

        try f.store.rebuildMediaFTS(mediaID: bID)
        try f.store.rebuildMediaFTS(mediaID: aID)

        #expect(try f.queries.fetchMediaPage(filter: MediaGridFilter(query: "coastal_ride")).map(\.path) == ["/lib/trips/2025_goa/b.mp4"])
        #expect(try f.queries.countMedia(filter: MediaGridFilter(query: "hidden_tag")) == 0)
        #expect(try f.queries.fetchMediaPage(filter: MediaGridFilter(query: "beach_shack")).map(\.path) == ["/lib/trips/2025_goa/a.jpg"])
        #expect(try f.queries.countMedia(filter: MediaGridFilter(query: "blurry_auto")) == 0)

        // Updating story_text and rebuilding FTS replaces old FTS tokens.
        try f.store.pool.write { db in
            try db.execute(sql: "UPDATE media SET story_text = 'Coastal drone shot over palms' WHERE id = ?", arguments: [bID])
        }
        try f.store.rebuildMediaFTS(mediaID: bID)
        #expect(try f.queries.countMedia(filter: MediaGridFilter(query: "motorbike")) == 0)
        #expect(try f.queries.fetchMediaPage(filter: MediaGridFilter(query: "palms")).map(\.path) == ["/lib/trips/2025_goa/b.mp4"])

        // Combine FTS query with year/kind filters + verify yearOffsets respects FTS query.
        #expect(try f.queries.yearOffsets(filter: MediaGridFilter(kind: .videos, query: "palms")) == [
            YearOffset(year: 2025, firstIndex: 0, count: 1)
        ])

        // Punctuation/FTS operator tokens do not throw syntax errors.
        #expect(try f.queries.countMedia(filter: MediaGridFilter(query: "AND OR NOT \"---\"")) == 0)
        #expect(try f.queries.countMedia(filter: MediaGridFilter(query: "???")) == 0)

        // Deleting media removes FTS row via trigger, and rebuildMediaFTS on missing ID is safe.
        try f.store.removeMedia(paths: ["/lib/trips/2025_goa/b.mp4"])
        #expect(try f.queries.countMedia(filter: MediaGridFilter(query: "palms")) == 0)
        try f.store.rebuildMediaFTS(mediaID: bID)
        #expect(try f.queries.countMedia(filter: MediaGridFilter(query: "palms")) == 0)
    }
}
