import Foundation
import GRDB
import Testing
import TLEModels
@testable import TLEStore

@Suite struct PostcardDetailTests {
    private struct Fixture {
        var store: LibraryStore
        var queries: LibraryQueries
        var placeID: Int64
        var anchorID: Int64
        var inferredID: Int64
        var videoID: Int64
        var hiddenNeighborID: Int64
        var undatedNeighborID: Int64
        var nestedID: Int64
        var siblingDirID: Int64
    }

    private func makeFixture() throws -> Fixture {
        let url = tempDBURL()
        let store = try LibraryStore(url: url)
        try store.addFolder(path: "/lib/trips")

        let recs = [
            rec("/lib/trips/goa/01_anchor.jpg", kind: .photo, size: 111, mtime: 2001,
                lat: 15.30, lon: 73.90, gps: .metadata, at: ldt(2025, 5, 3, 10, 0), offset: 330),
            rec("/lib/trips/goa/02_inferred.jpg", kind: .photo, size: 222, mtime: 2002,
                at: ldt(2025, 5, 3, 10, 15), offset: 330),
            rec("/lib/trips/goa/03_clip.mp4", kind: .video, size: 333, mtime: 2003,
                lat: 15.31, lon: 73.91, gps: .srt, at: ldt(2025, 5, 3, 11, 0), offset: 330, date: .srt),
            rec("/lib/trips/goa/04_hidden.jpg", kind: .photo, size: 444, mtime: 2004,
                lat: 15.32, lon: 73.92, gps: .metadata, at: ldt(2025, 5, 3, 12, 0), offset: 330),
            rec("/lib/trips/goa/00_undated.jpg", kind: .photo, size: 555, mtime: 2005,
                lat: 15.33, lon: 73.93, gps: .metadata, at: nil),
            // Nested subdirectory and sibling prefix directory (must NOT appear in /lib/trips/goa neighbors).
            rec("/lib/trips/goa/sub/nested.jpg", kind: .photo, size: 666, mtime: 2006,
                lat: 15.34, lon: 73.94, gps: .metadata, at: ldt(2025, 5, 3, 9, 0)),
            rec("/lib/trips/goa_2/other.jpg", kind: .photo, size: 777, mtime: 2007,
                lat: 15.35, lon: 73.95, gps: .metadata, at: ldt(2025, 5, 3, 9, 30)),
        ]
        try store.upsertMedia(recs, folderPath: "/lib/trips")
        try store.replacePlaces([
            place("cluster_15.30_73.90", "2025-05", 15.305, 73.905,
                  ["/lib/trips/goa/01_anchor.jpg", "/lib/trips/goa/03_clip.mp4"]),
        ], inferred: [
            "/lib/trips/goa/02_inferred.jpg": Coordinate(latitude: 15.302, longitude: 73.902),
        ])

        let queries = try store.makeQueries()
        let placeID = try #require(try queries.listPlaces(year: nil, month: nil, nameContains: nil).first?.id)
        try store.renamePlace(id: placeID, name: "Palolem Beach")

        var ids: [String: Int64] = [:]
        try store.pool.write { db in
            for row in try Row.fetchAll(db, sql: "SELECT id, path FROM media") {
                ids[row["path"]] = row["id"]
            }

            let anchorID = ids["/lib/trips/goa/01_anchor.jpg"]!
            let inferredID = ids["/lib/trips/goa/02_inferred.jpg"]!
            let videoID = ids["/lib/trips/goa/03_clip.mp4"]!
            let hiddenID = ids["/lib/trips/goa/04_hidden.jpg"]!

            try db.execute(sql: """
                UPDATE media
                SET camera_model = 'iPhone 15 Pro',
                    inferred_anchor_id = ?,
                    inferred_delta_sec = 900,
                    story_text = 'Walking down to the cove',
                    transcript_text = 'let us walk down',
                    ocr_text = 'PALOLEM SURF'
                WHERE id = ?
                """, arguments: [anchorID, inferredID])

            try db.execute(sql: """
                UPDATE media
                SET camera_model = 'DJI Osmo Action 4',
                    duration_sec = 27.5
                WHERE id = ?
                """, arguments: [videoID])

            try db.execute(sql: "UPDATE media SET is_hidden = 1 WHERE id = ?", arguments: [hiddenID])

            try db.execute(sql: """
                INSERT INTO media_tags (media_id, group_kind, label, is_manual, is_hidden)
                VALUES
                  (?, 'keyword', 'golden_hour', 1, 0),
                  (?, 'action', 'walking', 0, 0),
                  (?, 'sound', 'ocean_waves', 0, 0),
                  (?, 'picture', 'palm_tree', 0, 0),
                  (?, 'picture', 'discarded_auto', 0, 1);
                """, arguments: [inferredID, inferredID, inferredID, inferredID, inferredID])

            try db.execute(sql: """
                INSERT INTO visual_index (media_id, size, mtime, model, indexer_version, frame_count, indexed_at)
                VALUES (?, 222, 2002, 'mobileclip2-s2', 1, 1, '2025-05-03T12:00:00Z');
                """, arguments: [inferredID])
            try db.execute(sql: """
                INSERT INTO media_frames (id, media_id, time_sec, people, embedding)
                VALUES (501, ?, NULL, 1, X'0000');
                """, arguments: [inferredID])
            try db.execute(sql: """
                INSERT INTO frame_tags (frame_id, label, confidence)
                VALUES
                  (501, 'palm_tree', 0.92),
                  (501, 'sandy_shore', 0.87),
                  (501, 'discarded_auto', 0.45);
                """)
        }

        for id in ids.values {
            try store.rebuildMediaFTS(mediaID: id)
        }

        return Fixture(
            store: store,
            queries: queries,
            placeID: placeID,
            anchorID: ids["/lib/trips/goa/01_anchor.jpg"]!,
            inferredID: ids["/lib/trips/goa/02_inferred.jpg"]!,
            videoID: ids["/lib/trips/goa/03_clip.mp4"]!,
            hiddenNeighborID: ids["/lib/trips/goa/04_hidden.jpg"]!,
            undatedNeighborID: ids["/lib/trips/goa/00_undated.jpg"]!,
            nestedID: ids["/lib/trips/goa/sub/nested.jpg"]!,
            siblingDirID: ids["/lib/trips/goa_2/other.jpg"]!
        )
    }

    @Test func fetchMediaDetailReturnsAllFieldsAndMergedTags() throws {
        let f = try makeFixture()

        #expect(try f.store.fetchMediaDetail(mediaID: 999_999) == nil)
        #expect(try f.queries.fetchMediaDetail(mediaID: 999_999) == nil)

        let detail = try #require(try f.queries.fetchMediaDetail(mediaID: f.inferredID))
        #expect(detail == (try f.store.fetchMediaDetail(mediaID: f.inferredID)))

        #expect(detail.id == f.inferredID)
        #expect(detail.folderID != nil)
        #expect(detail.path == "/lib/trips/goa/02_inferred.jpg")
        #expect(detail.kind == .photo)
        #expect(detail.size == 222)
        #expect(detail.mtime == 2002)
        #expect(detail.cameraModel == "iPhone 15 Pro")
        #expect(detail.capturedAt == "2025-05-03T10:15:00+05:30")
        #expect(detail.capturedLocal == "2025-05-03T10:15:00")
        #expect(detail.lat == 15.302)
        #expect(detail.lon == 73.902)
        #expect(detail.manualLat == nil)
        #expect(detail.manualLon == nil)
        #expect(detail.locationOverridden == false)
        #expect(detail.gpsSource == .inferred)
        #expect(detail.inferredAnchorID == f.anchorID)
        #expect(detail.inferredAnchorPath == "/lib/trips/goa/01_anchor.jpg")
        #expect(detail.inferredAnchorCapturedLocal == "2025-05-03T10:00:00")
        #expect(detail.inferredDeltaSec == 900)
        #expect(detail.isFavorite == false)
        #expect(detail.isHidden == false)
        #expect(detail.storyText == "Walking down to the cove")
        #expect(detail.storyEdited == false)
        #expect(detail.transcriptText == "let us walk down")
        #expect(detail.ocrText == "PALOLEM SURF")
        #expect(detail.effectiveCoordinate == Coordinate(latitude: 15.302, longitude: 73.902))

        // Visible media_tags + non-hidden frame_tags merged once without duplicates.
        let expectedTags: Set<MediaTag> = [
            MediaTag(mediaID: f.inferredID, groupKind: .keyword, label: "golden_hour", isManual: true, isHidden: false),
            MediaTag(mediaID: f.inferredID, groupKind: .action, label: "walking", isManual: false, isHidden: false),
            MediaTag(mediaID: f.inferredID, groupKind: .sound, label: "ocean_waves", isManual: false, isHidden: false),
            MediaTag(mediaID: f.inferredID, groupKind: .picture, label: "palm_tree", isManual: false, isHidden: false),
            MediaTag(mediaID: f.inferredID, groupKind: .picture, label: "sandy_shore", isManual: false, isHidden: false),
        ]
        #expect(Set(detail.tags) == expectedTags)
        #expect(detail.tags.count == expectedTags.count)

        let videoDetail = try #require(try f.store.fetchMediaDetail(mediaID: f.videoID))
        #expect(videoDetail.kind == .video)
        #expect(videoDetail.cameraModel == "DJI Osmo Action 4")
        #expect(videoDetail.durationSec == 27.5)
        #expect(videoDetail.placeID == f.placeID)
        #expect(videoDetail.placeName == "Palolem Beach")
    }

    @Test func fetchFolderNeighborsMatchesExactDirectoryAndOrder() throws {
        let f = try makeFixture()

        let neighbors = try f.queries.fetchFolderNeighbors(mediaID: f.inferredID, limit: 20)
        #expect(neighbors == (try f.store.fetchFolderNeighbors(mediaID: f.inferredID, limit: 20)))

        // Excludes self (02_inferred), hidden (04_hidden), subdirectory (sub/nested), and sibling (goa_2/other).
        // Undated (00_undated) sorts last.
        #expect(neighbors.map(\.path) == [
            "/lib/trips/goa/01_anchor.jpg",
            "/lib/trips/goa/03_clip.mp4",
            "/lib/trips/goa/00_undated.jpg",
        ])

        // Limit & edge cases.
        #expect(try f.store.fetchFolderNeighbors(mediaID: f.inferredID, limit: 2).map(\.path) == [
            "/lib/trips/goa/01_anchor.jpg",
            "/lib/trips/goa/03_clip.mp4",
        ])
        #expect(try f.store.fetchFolderNeighbors(mediaID: f.inferredID, limit: 0).isEmpty)
        #expect(try f.store.fetchFolderNeighbors(mediaID: 999_999, limit: 10).isEmpty)

        // Single-file directory has no neighbors.
        #expect(try f.store.fetchFolderNeighbors(mediaID: f.nestedID, limit: 10).isEmpty)
    }

    @Test func favoriteAndHiddenMutationsPersistWithoutTouchingOtherFields() throws {
        let f = try makeFixture()

        try f.store.setFavorite(mediaID: f.anchorID, isFavorite: true)
        #expect(try f.queries.fetchMediaDetail(mediaID: f.anchorID)?.isFavorite == true)
        let page = try f.queries.fetchMediaPage(filter: MediaGridFilter())
        #expect(page.first { $0.id == f.anchorID }?.isFavorite == true)

        try f.store.setFavorite(mediaID: f.anchorID, isFavorite: false)
        #expect(try f.queries.fetchMediaDetail(mediaID: f.anchorID)?.isFavorite == false)

        // Hide and unhide anchor.
        let baseVisibleCount = try f.queries.countMedia()
        try f.store.setHidden(mediaID: f.anchorID, isHidden: true)
        #expect(try f.queries.fetchMediaDetail(mediaID: f.anchorID)?.isHidden == true)
        #expect(try f.queries.countMedia() == baseVisibleCount - 1)
        #expect(try f.queries.countMedia(filter: MediaGridFilter(includeHidden: true)) == baseVisibleCount + 1)

        try f.store.setHidden(mediaID: f.anchorID, isHidden: false)
        #expect(try f.queries.fetchMediaDetail(mediaID: f.anchorID)?.isHidden == false)
        #expect(try f.queries.countMedia() == baseVisibleCount)
    }

    @Test func manualAndClearedLocationInteractCorrectlyWithGPSFilters() throws {
        let f = try makeFixture()

        // Initially: anchor (real), clip (real), undated (real), nested (real), sibling (real) -> 5 realOnly;
        // + inferred -> 6 withInferred.
        #expect(try f.queries.countMedia(filter: MediaGridFilter(gpsFilter: .realOnly)) == 5)
        #expect(try f.queries.countMedia(filter: MediaGridFilter(gpsFilter: .withInferred)) == 6)

        // Move inferred item manually: becomes realOnly while keeping original lat/lon intact.
        try f.store.setManualLocation(mediaID: f.inferredID, lat: 15.40, lon: 73.80)
        let moved = try #require(try f.queries.fetchMediaDetail(mediaID: f.inferredID))
        #expect(moved.locationOverridden == true)
        #expect(moved.manualLat == 15.40)
        #expect(moved.manualLon == 73.80)
        #expect(moved.lat == 15.302)
        #expect(moved.lon == 73.902)
        #expect(moved.effectiveCoordinate == Coordinate(latitude: 15.40, longitude: 73.80))
        #expect(try f.queries.countMedia(filter: MediaGridFilter(gpsFilter: .realOnly)) == 6)
        #expect(try f.queries.countMedia(filter: MediaGridFilter(gpsFilter: .withInferred)) == 6)

        // Invalid coordinates throw without mutating.
        #expect(throws: LibraryStoreError.self) {
            try f.store.setManualLocation(mediaID: f.inferredID, lat: 95.0, lon: 73.80)
        }

        // Clear location on anchor (which STILL has non-null EXIF lat/lon in SQLite):
        // location_overridden = 1, manual_lat = NULL, manual_lon = NULL -> must NOT match realOnly OR withInferred!
        try f.store.clearLocation(mediaID: f.anchorID)
        let cleared = try #require(try f.queries.fetchMediaDetail(mediaID: f.anchorID))
        #expect(cleared.locationOverridden == true)
        #expect(cleared.manualLat == nil)
        #expect(cleared.manualLon == nil)
        #expect(cleared.lat == 15.30)
        #expect(cleared.lon == 73.90)
        #expect(cleared.effectiveCoordinate == nil)

        let realPaths = Set(try f.queries.fetchMediaPage(filter: MediaGridFilter(gpsFilter: .realOnly)).map(\.path))
        #expect(!realPaths.contains("/lib/trips/goa/01_anchor.jpg"))
        #expect(realPaths.contains("/lib/trips/goa/02_inferred.jpg"))

        let withInferredPaths = Set(try f.queries.fetchMediaPage(filter: MediaGridFilter(gpsFilter: .withInferred)).map(\.path))
        #expect(!withInferredPaths.contains("/lib/trips/goa/01_anchor.jpg"))

        // Still returned under .all.
        let allPaths = Set(try f.queries.fetchMediaPage(filter: MediaGridFilter(gpsFilter: .all)).map(\.path))
        #expect(allPaths.contains("/lib/trips/goa/01_anchor.jpg"))
    }

    @Test func storyAndTagMutationsUpdateDetailAndFTS5() throws {
        let f = try makeFixture()

        // 1. Update story text -> marks story_edited = true and updates media_fts.
        #expect(try f.queries.countMedia(filter: MediaGridFilter(query: "cove")) == 1)
        try f.store.setStoryText(mediaID: f.inferredID, text: "Kayaking past rocky cliffs")
        let afterStory = try #require(try f.queries.fetchMediaDetail(mediaID: f.inferredID))
        #expect(afterStory.storyText == "Kayaking past rocky cliffs")
        #expect(afterStory.storyEdited == true)
        #expect(try f.queries.countMedia(filter: MediaGridFilter(query: "cove")) == 0)
        #expect(try f.queries.fetchMediaPage(filter: MediaGridFilter(query: "Kayaking")).map(\.id) == [f.inferredID])

        // Clearing story text removes tokens while preserving story_edited = true.
        try f.store.setStoryText(mediaID: f.inferredID, text: nil)
        let clearedStory = try #require(try f.queries.fetchMediaDetail(mediaID: f.inferredID))
        #expect(clearedStory.storyText == nil)
        #expect(clearedStory.storyEdited == true)
        #expect(try f.queries.countMedia(filter: MediaGridFilter(query: "Kayaking")) == 0)

        // 2. Add manual keyword (trims, ignores empty, indexes into FTS5).
        try f.store.addKeyword(mediaID: f.inferredID, label: "   ")
        try f.store.addKeyword(mediaID: f.inferredID, label: "  monsoon_ride  ")
        let afterKeyword = try #require(try f.queries.fetchMediaDetail(mediaID: f.inferredID))
        #expect(afterKeyword.tags.contains(MediaTag(
            mediaID: f.inferredID, groupKind: .keyword, label: "monsoon_ride", isManual: true, isHidden: false
        )))
        #expect(try f.queries.fetchMediaPage(filter: MediaGridFilter(query: "monsoon_ride")).map(\.id) == [f.inferredID])

        // 3. Remove manual keyword -> deleted from media_tags and removed from FTS5.
        try f.store.removeOrHideTag(mediaID: f.inferredID, groupKind: .keyword, label: "monsoon_ride")
        #expect(try f.queries.countMedia(filter: MediaGridFilter(query: "monsoon_ride")) == 0)
        let manualKeywordCount = try f.store.pool.read { db in
            try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM media_tags WHERE media_id = ? AND group_kind = 'keyword' AND label = 'monsoon_ride'
                """, arguments: [f.inferredID]) ?? -1
        }
        #expect(manualKeywordCount == 0)

        // 4. Hide auto-tag present in media_tags ('walking') -> sets is_hidden = 1 and removes from FTS5.
        #expect(try f.queries.countMedia(filter: MediaGridFilter(query: "walking")) == 1)
        try f.store.removeOrHideTag(mediaID: f.inferredID, groupKind: .action, label: "walking")
        #expect(try f.queries.countMedia(filter: MediaGridFilter(query: "walking")) == 0)
        let actionHiddenFlag = try f.store.pool.read { db in
            try Int.fetchOne(db, sql: """
                SELECT is_hidden FROM media_tags WHERE media_id = ? AND group_kind = 'action' AND label = 'walking'
                """, arguments: [f.inferredID])
        }
        #expect(actionHiddenFlag == 1)

        // 5. Hide auto-tag surfaced only from frame_tags ('sandy_shore') -> hides from detail and FTS5.
        #expect(try f.queries.countMedia(filter: MediaGridFilter(query: "sandy_shore")) == 1)
        try f.store.removeOrHideTag(mediaID: f.inferredID, groupKind: .picture, label: "sandy_shore")
        #expect(try f.queries.countMedia(filter: MediaGridFilter(query: "sandy_shore")) == 0)
        let afterHideFrameTag = try #require(try f.queries.fetchMediaDetail(mediaID: f.inferredID))
        #expect(!afterHideFrameTag.tags.contains { $0.label == "sandy_shore" })

        // 6. Hiding an action tag with the same label as a frame_tag does NOT hide the picture frame_tag.
        try f.store.pool.write { db in
            try db.execute(sql: """
                INSERT INTO media_tags (media_id, group_kind, label, is_manual, is_hidden)
                VALUES (?, 'action', 'palm_tree', 0, 0)
                """, arguments: [f.inferredID])
        }
        try f.store.removeOrHideTag(mediaID: f.inferredID, groupKind: .action, label: "palm_tree")
        let afterActionSameLabel = try #require(try f.queries.fetchMediaDetail(mediaID: f.inferredID))
        #expect(afterActionSameLabel.tags.contains(MediaTag(
            mediaID: f.inferredID, groupKind: .picture, label: "palm_tree", isManual: false, isHidden: false
        )))
        #expect(try f.queries.countMedia(filter: MediaGridFilter(query: "palm_tree")) == 1)

        // 7. Re-adding a previously hidden keyword unhides it and marks it manual.
        try f.store.pool.write { db in
            try db.execute(sql: """
                INSERT INTO media_tags (media_id, group_kind, label, is_manual, is_hidden)
                VALUES (?, 'keyword', 'surf_spot', 0, 1)
                """, arguments: [f.inferredID])
        }
        try f.store.addKeyword(mediaID: f.inferredID, label: "surf_spot")
        let unhidden = try #require(try f.queries.fetchMediaDetail(mediaID: f.inferredID))
        #expect(unhidden.tags.contains(MediaTag(
            mediaID: f.inferredID, groupKind: .keyword, label: "surf_spot", isManual: true, isHidden: false
        )))
        #expect(try f.queries.countMedia(filter: MediaGridFilter(query: "surf_spot")) == 1)
    }
}
