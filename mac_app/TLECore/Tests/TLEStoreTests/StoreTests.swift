import Foundation
import GRDB
import Testing
import TLEModels
@testable import TLEStore

// MARK: helpers

func tempDBURL() -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("tle-test-\(UUID().uuidString)", isDirectory: true)
        .appendingPathComponent("library.sqlite")
}

func rec(_ path: String, kind: MediaKind = .photo, size: Int64 = 100, mtime: Double = 1_700_000_000.5,
         lat: Double? = nil, lon: Double? = nil, gps: GPSSource? = .metadata,
         at: LocalDateTime? = nil, offset: Int? = nil, date: DateSource? = .exifOriginal) -> MediaRecord {
    MediaRecord(file: MediaFile(path: path, size: size, mtime: mtime, kind: kind),
                metadata: ExtractedMetadata(
                    coordinate: lat.flatMap { la in lon.map { Coordinate(latitude: la, longitude: $0) } },
                    gpsSource: lat == nil ? nil : gps, captured: at, utcOffsetMinutes: offset,
                    dateSource: at == nil ? nil : date))
}

func ldt(_ y: Int, _ mo: Int, _ d: Int, _ h: Int = 12, _ mi: Int = 0, _ s: Int = 0) -> LocalDateTime {
    LocalDateTime(year: y, month: mo, day: d, hour: h, minute: mi, second: s)
}

func place(_ id: String, _ month: String, _ lat: Double, _ lon: Double, _ paths: [String]) -> PlaceRecord {
    PlaceRecord(clusterID: id, month: month, center: Coordinate(latitude: lat, longitude: lon),
                mediaPaths: paths, firstCaptured: nil, lastCaptured: nil)
}

/// Store with a small library: Goa in May 2025 (2 places) and Mumbai in June 2025.
func seededStore() throws -> (LibraryStore, LibraryQueries, URL) {
    let url = tempDBURL()
    let store = try LibraryStore(url: url)
    try store.addFolder(path: "/lib/trip")
    let recs = [
        rec("/lib/trip/a.jpg", lat: 15.30, lon: 73.90, at: ldt(2025, 5, 3, 10), offset: 330),
        rec("/lib/trip/b.mp4", kind: .video, lat: 15.31, lon: 73.91, gps: .srt, at: ldt(2025, 5, 3, 11), offset: 330, date: .srt),
        rec("/lib/trip/c.jpg", lat: 15.60, lon: 73.75, at: ldt(2025, 5, 5, 9), offset: 330),
        rec("/lib/trip/d.jpg", lat: 19.07, lon: 72.87, at: ldt(2025, 6, 1, 8), offset: 330),
        rec("/lib/trip/e.jpg", at: ldt(2025, 6, 2, 8)),                    // no GPS
        rec("/lib/trip/f.jpg", lat: 19.08, lon: 72.88, at: nil),            // no date
    ]
    try store.upsertMedia(recs, folderPath: "/lib/trip")
    try store.replacePlaces([
        place("cluster_15.30_73.90", "2025-05", 15.305, 73.905, ["/lib/trip/a.jpg", "/lib/trip/b.mp4"]),
        place("cluster_15.60_73.75", "2025-05", 15.60, 73.75, ["/lib/trip/c.jpg"]),
        place("cluster_19.07_72.87", "2025-06", 19.07, 72.87, ["/lib/trip/d.jpg", "/lib/trip/f.jpg"]),
    ], inferred: ["/lib/trip/e.jpg": Coordinate(latitude: 19.0705, longitude: 72.8705)])
    return (store, try LibraryQueries(url: url), url)
}

// MARK: tests

@Suite struct MigrationTests {
    @Test func createsSchemaAndUserVersion() throws {
        let store = try LibraryStore(url: tempDBURL())
        #expect(try store.schemaVersion() == LibrarySchema.currentVersion)
        let tables = try store.pool.read {
            try String.fetchAll($0, sql: """
                SELECT name FROM sqlite_master
                WHERE type='table' AND name NOT LIKE 'sqlite_%' AND name NOT LIKE 'grdb_%' AND name NOT LIKE 'media_fts_%'
                """)
        }
        #expect(Set(tables) == [
            "folders", "places", "media", "settings", "visual_index", "media_frames", "frame_tags",
            "media_tags", "camera_offsets", "imported_routes", "media_fts",
            "subjects", "subject_media", "media_regions", "region_scans"
        ])
        let placeCols = try store.pool.read { try String.fetchAll($0, sql: "SELECT name FROM pragma_table_info('places')") }
        #expect(placeCols.contains("country"))
        let mediaCols = try store.pool.read { try Set(String.fetchAll($0, sql: "SELECT name FROM pragma_table_info('media')")) }
        for expected in [
            "camera_model", "duration_sec", "is_favorite", "is_hidden",
            "manual_lat", "manual_lon", "location_overridden",
            "inferred_anchor_id", "inferred_delta_sec",
            "story_text", "story_edited", "transcript_text", "ocr_text",
            "vlm_model", "audio_indexed_at"
        ] {
            #expect(mediaCols.contains(expected), "Missing column \(expected)")
        }
        let indexes = try store.pool.read { try Set(String.fetchAll($0, sql: "SELECT name FROM sqlite_master WHERE type='index'")) }
        #expect(indexes.contains("media_v2_timeline"))
        #expect(indexes.contains("media_v2_camera"))
        #expect(indexes.contains("media_v2_gps_filter"))
        let mode = try store.pool.read { try String.fetchOne($0, sql: "PRAGMA journal_mode") }
        #expect(mode == "wal")
        // reopening is idempotent
        let again = try LibraryStore(url: store.url)
        #expect(try again.schemaVersion() == LibrarySchema.currentVersion)
    }

    @Test func v3ToV4MigrationPreservesRowsAndV1Queries() throws {
        let url = tempDBURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)

        // Seed a genuine v3 database before opening with v4 LibraryStore.
        do {
            var config = Configuration()
            config.foreignKeysEnabled = true
            let pool = try DatabasePool(path: url.path, configuration: config)
            try LibrarySchema.makeMigrator().migrate(pool, upTo: "v3")
            let v3Version = try pool.read { try Int.fetchOne($0, sql: "PRAGMA user_version") }
            #expect(v3Version == 3)

            try pool.write { db in
                try db.execute(sql: """
                    INSERT INTO folders (id, path, volume_name, added_at)
                    VALUES (1, '/lib/goa', 'Travel SSD', '2025-05-03T10:00:00Z');

                    INSERT INTO places (id, cluster_id, month, lat, lon, name, country, name_is_manual, media_count, photo_count, video_count, first_captured, last_captured)
                    VALUES (10, 'cluster_15.30_73.90', '2025-05', 15.30, 73.90, 'Anjuna', 'India', 1, 2, 1, 1, '2025-05-03T10:00:00', '2025-05-03T11:00:00');

                    INSERT INTO media (id, folder_id, path, kind, size, mtime, lat, lon, captured_at, captured_local, utc_offset_min, date_source, gps_source, place_id, extractor_version)
                    VALUES
                      (101, 1, '/lib/goa/sunset.jpg', 'photo', 1200, 1700000000.0, 15.30, 73.90, '2025-05-03T10:00:00+05:30', '2025-05-03T10:00:00', 330, 'exifOriginal', 'metadata', 10, 1),
                      (102, 1, '/lib/goa/ride.mp4', 'video', 4500, 1700000100.0, 15.31, 73.91, '2025-05-03T11:00:00+05:30', '2025-05-03T11:00:00', 330, 'srt', 'srt', 10, 1),
                      (103, 1, '/lib/goa/inferred.jpg', 'photo', 800, 1700000200.0, 15.305, 73.905, '2025-05-03T11:05:00+05:30', '2025-05-03T11:05:00', 330, 'exifOriginal', 'inferred', NULL, 1);

                    INSERT INTO settings (key, value) VALUES ('radius', '10.5');

                    INSERT INTO visual_index (media_id, size, mtime, model, indexer_version, frame_count, indexed_at)
                    VALUES (101, 1200, 1700000000.0, 'mobileclip-s0', 1, 1, '2025-05-04T00:00:00Z');
                    INSERT INTO media_frames (id, media_id, time_sec, people, embedding)
                    VALUES (201, 101, NULL, 1, X'00000000');
                    INSERT INTO frame_tags (frame_id, label, confidence)
                    VALUES (201, 'beach', 0.88);
                    """)
            }
        }

        // Open with LibraryStore -> runs v4 migration.
        let store = try LibraryStore(url: url)
        #expect(try store.schemaVersion() == LibrarySchema.currentVersion)
        #expect(try store.setting("radius", as: Double.self) == 10.5)

        // Check V2 column defaults on migrated rows.
        try store.pool.read { db in
            let row = try #require(try Row.fetchOne(db, sql: "SELECT * FROM media WHERE id = 101"))
            #expect((row["is_favorite"] as Int64) == 0)
            #expect((row["is_hidden"] as Int64) == 0)
            #expect((row["location_overridden"] as Int64) == 0)
            #expect((row["story_edited"] as Int64) == 0)
            #expect(row["camera_model"] as String? == nil)
            #expect(row["duration_sec"] as Double? == nil)
        }

        // Check V1 queries still pass.
        let q = try store.makeQueries()
        let places = try q.listPlaces(year: 2025, month: 5, nameContains: "Anjuna")
        #expect(places.count == 1)
        #expect(places[0].mediaCount == 2 && places[0].photoCount == 1 && places[0].videoCount == 1)

        let searched = try q.searchMedia(MediaQuery())
        #expect(searched.map(\.path) == ["/lib/goa/sunset.jpg", "/lib/goa/ride.mp4", "/lib/goa/inferred.jpg"])
        #expect(try q.searchMedia(MediaQuery(gpsSource: .inferred)).map(\.path) == ["/lib/goa/inferred.jpg"])
        #expect(try q.timeline(from: ldt(2025, 5, 1), to: ldt(2025, 5, 31)).count == 1)
        #expect(try q.yearSummary(year: 2025).locatedMediaCount == 3)
        #expect(try q.mediaDetail(path: "/lib/goa/sunset.jpg")?.place?.name == "Anjuna")
        let status = try q.libraryStatus()
        #expect(status.schemaVersion == LibrarySchema.currentVersion && status.totalMedia == 3 && status.placeCount == 1)
        #expect(try store.visualIndexStatus(model: "mobileclip-s0").indexedMedia == 1)

        // Check FTS5 populated for migrated v3 rows (by place_name, folder_path, and frame_tags).
        #expect(try q.countMedia(filter: MediaGridFilter(query: "Anjuna")) == 2)
        #expect(try q.countMedia(filter: MediaGridFilter(query: "beach")) == 1)
        #expect(try q.countMedia(filter: MediaGridFilter(query: "goa")) == 3)
    }

    @Test func schemaDocumentIsBundled() throws {
        let store = try LibraryStore(url: tempDBURL())
        let q = try store.makeQueries()
        #expect(q.schemaDocument().contains("captured_local"))
        #expect(q.schemaDocument().contains("media_fts"))
    }
}

@Suite struct StoreTests {
    @Test func roundTripVariants() throws {
        let store = try LibraryStore(url: tempDBURL())
        let records = [
            rec("/lib/a.jpg", lat: 15.5, lon: 73.5, at: ldt(2025, 5, 3, 19, 23, 49), offset: 330),
            rec("/lib/b.jpg", lat: -33.9, lon: -70.1, at: ldt(2025, 1, 2, 3, 4, 5), offset: -480, date: .quicktimeCreation),
            rec("/lib/c.mp4", kind: .video, lat: 1, lon: 2, gps: .exiftool, at: ldt(2024, 12, 31, 23, 59, 59), offset: nil, date: .filename),
            rec("/lib/d.jpg"),   // nothing known
            MediaRecord(file: MediaFile(path: "/lib/e.jpg", size: 5, mtime: 12.125, kind: .photo),
                        metadata: ExtractedMetadata(utcOffsetMinutes: 60), extractorVersion: 7),
        ]
        try store.upsertMedia(records, folderPath: "/lib")
        let loaded = try store.records(paths: records.map(\.file.path))
        #expect(Set(loaded) == Set(records))
        let all = try store.allRecords(underFolders: ["/lib", "/lib/"])
        #expect(all.count == 5)
        let q = try store.makeQueries()
        let d = try q.mediaDetail(path: "/lib/a.jpg")
        #expect(d?.media.capturedAt == "2025-05-03T19:23:49+05:30")
        #expect(try q.mediaDetail(path: "/lib/b.jpg")?.media.capturedAt == "2025-01-02T03:04:05-08:00")
        #expect(try q.mediaDetail(path: "/lib/c.mp4")?.media.capturedAt == "2024-12-31T23:59:59")
        #expect(try q.mediaDetail(path: "/nope") == nil)
    }

    @Test func cacheKeysAndUpdate() throws {
        let store = try LibraryStore(url: tempDBURL())
        try store.upsertMedia([rec("/lib/a.jpg", size: 1, mtime: 2), rec("/lib/sub/b.jpg", size: 3, mtime: 4),
                               rec("/library2/c.jpg")], folderPath: "/lib")
        let keys = try store.cacheKeys(underFolder: "/lib")
        #expect(keys.count == 2)   // "/library2" is not under "/lib"
        #expect(keys["/lib/a.jpg"] == CacheKey(size: 1, mtime: 2, extractorVersion: currentExtractorVersion))
        try store.upsertMedia([rec("/lib/a.jpg", size: 9, mtime: 2)], folderPath: "/lib")
        #expect(try store.cacheKeys(underFolder: "/lib")["/lib/a.jpg"]?.size == 9)
        #expect(try store.cacheKeys(underFolder: "/lib").count == 2)
    }

    @Test func removeMissing() throws {
        let (store, q, _) = try seededStore()
        let removed = try store.removeMedia(missingFrom: ["/lib/trip/a.jpg", "/lib/trip/b.mp4", "/lib/trip/e.jpg"],
                                            underFolder: "/lib/trip")
        #expect(removed == 3)
        let places = try q.listPlaces(year: nil, month: nil, nameContains: nil)
        #expect(places.count == 1)           // only the place with a/b remains; c and d/f places gone
        #expect(places[0].mediaCount == 2)
    }

    @Test func foldersAndSettings() throws {
        let store = try LibraryStore(url: tempDBURL())
        let f = try store.addFolder(path: "/Volumes/SSD/trips/", bookmark: Data([1, 2]), volumeUUID: "U", volumeName: "SSD")
        #expect(f.path == "/Volumes/SSD/trips")
        try store.updateFolder(path: "/Volumes/SSD/trips", lastScanAt: Date(timeIntervalSince1970: 0))
        #expect(try store.folders().first?.lastScanAt == "1970-01-01T00:00:00Z")
        #expect(try store.folders().first?.bookmark == Data([1, 2]))
        #expect(throws: LibraryStoreError.self) { try store.updateFolder(path: "/nope") }
        try store.setSetting("radius", 10.5)
        try store.setSetting("years", [2024, 2025])
        #expect(try store.setting("radius", as: Double.self) == 10.5)
        #expect(try store.setting("years", as: [Int].self) == [2024, 2025])
        #expect(try store.setting("missing", as: Int.self) == nil)
        try store.upsertMedia([rec("/Volumes/SSD/trips/a.jpg", lat: 1, lon: 1, at: ldt(2025, 1, 1))], folderPath: "/Volumes/SSD/trips")
        try store.removeFolder(path: "/Volumes/SSD/trips")
        #expect(try store.cacheKeys(underFolder: "/Volumes/SSD/trips").isEmpty)
    }

    @Test(.timeLimit(.minutes(2))) func upsert15kTiming() throws {
        let store = try LibraryStore(url: tempDBURL())
        let records = (0..<15_000).map { i in
            rec("/lib/trip\(i % 50)/IMG_\(i).jpg", kind: i % 7 == 0 ? .video : .photo, size: Int64(i),
                lat: 10 + Double(i % 100) / 100, lon: 70 + Double(i % 300) / 100,
                at: ldt(2025, 1 + i % 12, 1 + i % 28, i % 24, i % 60, 0), offset: 330)
        }
        let start = Date()
        for s in stride(from: 0, to: records.count, by: 500) {
            try store.upsertMedia(Array(records[s..<min(s + 500, records.count)]), folderPath: "/lib")
        }
        let upsertTime = Date().timeIntervalSince(start)
        let t2 = Date()
        let keys = try store.cacheKeys(underFolder: "/lib")
        let keyTime = Date().timeIntervalSince(t2)
        print("TIMING upsert 15k records (30 batches of 500): \(String(format: "%.2f", upsertTime)) s; cacheKeys: \(String(format: "%.3f", keyTime)) s")
        #expect(keys.count == 15_000)
        #expect(upsertTime < 10)
        let t3 = Date()
        try store.upsertMedia(records, folderPath: "/lib")   // pure update path, single transaction
        print("TIMING re-upsert 15k in one transaction: \(String(format: "%.2f", Date().timeIntervalSince(t3))) s")
    }
}

@Suite struct PlaceTests {
    @Test func replacePlacesSetsPlaceIDAndInferred() throws {
        let (store, q, _) = try seededStore()
        let a = try #require(try q.mediaDetail(path: "/lib/trip/a.jpg"))
        #expect(a.media.placeID != nil)
        #expect(a.place?.mediaCount == 2)
        #expect(a.place?.firstCaptured == "2025-05-03T10:00:00")
        #expect(a.place?.lastCaptured == "2025-05-03T11:00:00")
        #expect(a.place?.photoCount == 1 && a.place?.videoCount == 1)
        let e = try #require(try q.mediaDetail(path: "/lib/trip/e.jpg"))
        #expect(e.media.gpsSource == .inferred)
        #expect(e.media.latitude == 19.0705)
        #expect(e.media.placeID == nil)
        let rec = try store.records(paths: ["/lib/trip/e.jpg"])[0]
        #expect(rec.metadata.gpsSource == .inferred)
        #expect(rec.metadata.captured == ldt(2025, 6, 2, 8))
    }

    @Test func nameCarryOver() throws {
        let (store, q, _) = try seededStore()
        let places = try q.listPlaces(year: nil, month: nil, nameContains: nil)
        let goa = try #require(places.first { $0.clusterID == "cluster_15.30_73.90" })
        let c = try #require(places.first { $0.clusterID == "cluster_15.60_73.75" })
        let mum = try #require(places.first { $0.clusterID == "cluster_19.07_72.87" })
        try store.setPlaceName(id: goa.id, name: "Panaji", country: "India")
        try store.renamePlace(id: c.id, name: "My Fort")
        try store.setPlaceName(id: mum.id, name: "Mumbai", country: "India")

        let all = ["/lib/trip/a.jpg", "/lib/trip/b.mp4", "/lib/trip/c.jpg", "/lib/trip/d.jpg", "/lib/trip/f.jpg"]
        let carried = try store.replacePlaces([
            // same cluster id and month: carried even though the centre moved
            place("cluster_15.30_73.90", "2025-05", 15.4, 73.9, [all[0], all[1]]),
            // new cluster id, 1 km from the manual "My Fort" place, same month: carried with manual flag
            place("cluster_15.61_73.75", "2025-05", 15.609, 73.75, [all[2]]),
            // same coordinates as Mumbai but a different month: must not carry
            place("cluster_19.07_72.87", "2025-07", 19.07, 72.87, [all[3]]),
            // far (>3 km) from any named place in the month
            place("cluster_19.30_72.87", "2025-06", 19.30, 72.87, [all[4]]),
        ])
        #expect(carried == 2)
        let after = try q.listPlaces(year: nil, month: nil, nameContains: nil)
        func p(_ id: String) -> PlaceSummary { after.first { $0.clusterID == id }! }
        #expect(p("cluster_15.30_73.90").name == "Panaji")
        #expect(p("cluster_15.30_73.90").country == "India")
        #expect(p("cluster_15.61_73.75").name == "My Fort")
        #expect(p("cluster_15.61_73.75").nameIsManual)
        #expect(p("cluster_19.07_72.87").name == nil)
        #expect(p("cluster_19.30_72.87").name == nil)
    }

    @Test func sameClusterOtherMonthNotCarriedButNearbyWithin3km() throws {
        let (store, q, _) = try seededStore()
        let mum = try #require(try q.listPlaces(year: 2025, month: 6, nameContains: nil).first)
        try store.setPlaceName(id: mum.id, name: "Mumbai", country: nil)
        // different cluster id, 2 km away, same month -> carried
        try store.replacePlaces([place("cluster_19.09_72.87", "2025-06", 19.088, 72.87, ["/lib/trip/d.jpg"])])
        #expect(try q.listPlaces(year: 2025, month: 6, nameContains: nil).first?.name == "Mumbai")
    }

    @Test func geocoderDoesNotOverwriteManual() throws {
        let (store, q, _) = try seededStore()
        let id = try #require(try q.listPlaces(year: nil, month: 5, nameContains: nil).first).id
        try store.renamePlace(id: id, name: "Home")
        let wrote = try store.setPlaceName(id: id, name: "Geocoded", country: "India")
        #expect(wrote == false)
        let p = try #require(try q.listPlaces(year: nil, month: 5, nameContains: "Home").first)
        #expect(p.name == "Home" && p.nameIsManual)
        #expect(p.country == "India")   // country filled in when missing
        #expect(try store.unnamedPlaces().count == 2)
    }

    @Test func setPlaceNameByClusterAndMonthSurvivesIDShift() throws {
        let (store, q, _) = try seededStore()
        let before = try q.listPlaces(year: 2025, month: 6, nameContains: nil)
        let mumbai = try #require(before.first)
        let oldID = mumbai.id

        // Insert an earlier place so replacePlaces shifts Mumbai to a new SQLite row id.
        try store.upsertMedia([rec("/lib/trip/early.jpg", lat: 28.61, lon: 77.21, at: ldt(2025, 4, 1, 9))], folderPath: "/lib/trip")
        try store.replacePlaces([
            place("cluster_28.61_77.21", "2025-04", 28.61, 77.21, ["/lib/trip/early.jpg"]),
            place("cluster_15.30_73.90", "2025-05", 15.305, 73.905, ["/lib/trip/a.jpg", "/lib/trip/b.mp4"]),
            place("cluster_15.60_73.75", "2025-05", 15.60, 73.75, ["/lib/trip/c.jpg"]),
            place("cluster_19.07_72.87", "2025-06", 19.07, 72.87, ["/lib/trip/d.jpg", "/lib/trip/f.jpg"]),
        ])

        let after = try q.listPlaces(year: nil, month: nil, nameContains: nil)
        let delhi = try #require(after.first { $0.clusterID == "cluster_28.61_77.21" })
        let movedMumbai = try #require(after.first { $0.clusterID == mumbai.clusterID && $0.month == mumbai.month })
        #expect(movedMumbai.id != oldID)

        // Far coordinate guard rejects mismatched coordinates even on matching cluster/month.
        let farRejected = try store.setPlaceName(
            clusterID: mumbai.clusterID, month: mumbai.month,
            near: Coordinate(latitude: 28.61, longitude: 77.21), maxShiftKm: 10,
            name: "Wrong", country: "India")
        #expect(farRejected == false)

        // Matching cluster/month + near coordinate updates the shifted row, leaving earlier rows untouched.
        let wrote = try store.setPlaceName(
            clusterID: mumbai.clusterID, month: mumbai.month,
            near: Coordinate(latitude: mumbai.latitude, longitude: mumbai.longitude),
            name: "Mumbai", country: "India")
        #expect(wrote == true)

        let updated = try q.listPlaces(year: nil, month: nil, nameContains: nil)
        #expect(updated.first { $0.id == delhi.id }?.name == nil)
        #expect(updated.first { $0.id == movedMumbai.id }?.name == "Mumbai")
    }

    @Test func clearAutomaticPlaceNamesPreservesManual() throws {
        let (store, q, _) = try seededStore()
        let places = try q.listPlaces(year: nil, month: nil, nameContains: nil)
        try store.setPlaceName(id: places[0].id, name: "Panaji", country: "India")
        try store.renamePlace(id: places[1].id, name: "My Secret Spot")
        try store.setPlaceName(id: places[1].id, name: "Ignored", country: "India")

        let cleared = try store.clearAutomaticPlaceNames()
        #expect(cleared == 1)
        let after = try q.listPlaces(year: nil, month: nil, nameContains: nil)
        #expect(after.first { $0.id == places[0].id }?.name == nil)
        #expect(after.first { $0.id == places[0].id }?.country == nil)
        #expect(after.first { $0.id == places[1].id }?.name == "My Secret Spot")
        #expect(after.first { $0.id == places[1].id }?.country == "India")
        #expect(after.first { $0.id == places[1].id }?.nameIsManual == true)
    }
}

@Suite struct QueryTests {
    @Test func listPlaces() throws {
        let (_, q, _) = try seededStore()
        #expect(try q.listPlaces(year: 2025, month: nil, nameContains: nil).count == 3)
        #expect(try q.listPlaces(year: 2025, month: 5, nameContains: nil).count == 2)
        #expect(try q.listPlaces(year: 2024, month: nil, nameContains: nil).isEmpty)
        #expect(try q.listPlaces(year: nil, month: 6, nameContains: nil).count == 1)
        #expect(throws: LibraryQueryError.self) { try q.listPlaces(year: nil, month: 13, nameContains: nil) }
    }

    @Test func searchMedia() throws {
        let (_, q, _) = try seededStore()
        #expect(try q.searchMedia(MediaQuery()).map(\.path).last == "/lib/trip/f.jpg")   // no date sorts last
        #expect(try q.searchMedia(MediaQuery(kind: .video)).map(\.path) == ["/lib/trip/b.mp4"])
        #expect(try q.searchMedia(MediaQuery(gpsSource: .inferred)).map(\.path) == ["/lib/trip/e.jpg"])
        #expect(try q.searchMedia(MediaQuery(gpsSource: .srt)).count == 1)
        // inclusive local date range
        let r = try q.searchMedia(MediaQuery(dateFrom: ldt(2025, 5, 3, 11), dateTo: ldt(2025, 5, 5, 9)))
        #expect(r.map(\.path) == ["/lib/trip/b.mp4", "/lib/trip/c.jpg"])
        // place filter
        let placeID = try #require(try q.mediaDetail(path: "/lib/trip/a.jpg")?.media.placeID)
        #expect(try q.searchMedia(MediaQuery(placeID: placeID)).count == 2)
        // near: 5 km around Goa a.jpg
        let near = try q.searchMedia(MediaQuery(near: Coordinate(latitude: 15.30, longitude: 73.90), radiusKm: 5))
        #expect(near.map(\.path) == ["/lib/trip/a.jpg", "/lib/trip/b.mp4"])
        let wide = try q.searchMedia(MediaQuery(near: Coordinate(latitude: 15.30, longitude: 73.90), radiusKm: 100))
        #expect(wide.count == 3)
        #expect(throws: LibraryQueryError.self) { try q.searchMedia(MediaQuery(near: Coordinate(latitude: 1, longitude: 1))) }
        // limit clamping
        #expect(try q.searchMedia(MediaQuery(limit: 0)).count == 1)
        #expect(try q.searchMedia(MediaQuery(limit: 99999)).count == 6)
    }

    @Test func searchNearAntimeridian() throws {
        let store = try LibraryStore(url: tempDBURL())
        try store.upsertMedia([rec("/x/a.jpg", lat: -17.0, lon: 179.95, at: ldt(2025, 1, 1)),
                               rec("/x/b.jpg", lat: -17.0, lon: -179.95, at: ldt(2025, 1, 2)),
                               rec("/x/c.jpg", lat: -17.0, lon: 170, at: ldt(2025, 1, 3))], folderPath: "/x")
        let q = try store.makeQueries()
        let r = try q.searchMedia(MediaQuery(near: Coordinate(latitude: -17, longitude: 180), radiusKm: 20))
        #expect(r.map(\.path) == ["/x/a.jpg", "/x/b.jpg"])
    }

    @Test func timeline() throws {
        let (_, q, _) = try seededStore()
        let t = try q.timeline(from: ldt(2025, 5, 1, 0), to: ldt(2025, 6, 30, 23))
        #expect(t.count == 3)
        #expect(t[0].distanceFromPreviousKm == nil)
        #expect(t.map(\.place.clusterID) == ["cluster_15.30_73.90", "cluster_15.60_73.75", "cluster_19.07_72.87"])
        let d = try #require(t[1].distanceFromPreviousKm)
        #expect(d > 30 && d < 45)
        #expect(try q.timeline(from: ldt(2025, 5, 4, 0), to: ldt(2025, 5, 31, 0)).count == 1)
        #expect(try q.timeline(from: ldt(2024, 1, 1), to: ldt(2024, 2, 1)).isEmpty)
    }

    @Test func yearSummaryAndStatus() throws {
        let (store, q, _) = try seededStore()
        let goa = try #require(try q.listPlaces(year: 2025, month: 5, nameContains: nil).first)
        try store.setPlaceName(id: goa.id, name: "Panaji", country: "India")
        let y = try q.yearSummary(year: 2025)
        #expect(y.placeCount == 3)
        #expect(y.countries == ["India"])
        #expect(y.photoCount == 4 && y.videoCount == 1)   // f.jpg has no date, excluded
        #expect(y.locatedMediaCount == 5)                // a b c d + inferred e
        #expect(y.busiestMonth == "2025-05")
        #expect(y.kmTravelled > 350 && y.kmTravelled < 450)
        #expect(try q.yearSummary(year: 1999).placeCount == 0)

        let s = try q.libraryStatus()
        #expect(s.schemaVersion == LibrarySchema.currentVersion)
        #expect(s.totalMedia == 6 && s.locatedMedia == 6 && s.placeCount == 3)
        #expect(s.folders.count == 1)
        #expect(s.folders[0].isOnline == false)           // /lib/trip does not exist
        #expect(s.folders[0].mediaCount == 6)
    }

    @Test func readOnlySQL() throws {
        let (_, q, _) = try seededStore()
        let r = try q.readOnlySQL("SELECT path, lat FROM media ORDER BY path;", limit: 3)
        #expect(r.columns == ["path", "lat"])
        #expect(r.rows.count == 3 && r.truncated)
        #expect(r.rows[0][0] == "/lib/trip/a.jpg")
        let c = try q.readOnlySQL("  with x as (select 1 as n) select n, NULL from x", limit: 10)
        #expect(c.rows == [["1", nil]] && !c.truncated)
        #expect(try q.readOnlySQL("SELECT ';' AS semi -- trailing; comment", limit: 5).rows == [[";"]])
        #expect(try q.readOnlySQL("SELECT 1 WHERE 0", limit: 5).rows.isEmpty)

        for bad in ["DELETE FROM media", "SELECT 1; DROP TABLE media", "PRAGMA user_version = 5",
                    "ATTACH DATABASE '/tmp/x.db' AS x", "", "  -- hi\nSELECT 1", "selectx 1",
                    "WITH x AS (SELECT 1) DELETE FROM media", "SELECT 1;;", "INSERT INTO settings VALUES ('a','b')",
                    "SELECT 1; SELECT 2"] {
            #expect(throws: LibraryQueryError.self, "should reject: \(bad)") { try q.readOnlySQL(bad, limit: 5) }
        }
        do { _ = try q.readOnlySQL("DELETE FROM media", limit: 5) } catch {
            #expect(error as? LibraryQueryError == .notReadOnly("only a single SELECT (or WITH ... SELECT) statement is allowed"))
        }
        #expect(throws: LibraryQueryError.self) { try q.readOnlySQL("SELECT * FROM nope", limit: 5) }
        #expect(try q.libraryStatus().totalMedia == 6)   // nothing was deleted
    }

    @Test func readerSeesWritesWhileStoreIsOpen() throws {
        let url = tempDBURL()
        let store = try LibraryStore(url: url)
        let q = try LibraryQueries(url: url)
        #expect(try q.libraryStatus().totalMedia == 0)
        for batch in 0..<5 {
            try store.upsertMedia((0..<100).map { rec("/lib/\(batch)_\($0).jpg", lat: 1, lon: 1, at: ldt(2025, 1, 1)) },
                                  folderPath: "/lib")
            #expect(try q.libraryStatus().totalMedia == (batch + 1) * 100)
        }
        // concurrent read while a long write transaction is in progress
        let group = DispatchGroup()
        nonisolated(unsafe) var readCounts: [Int] = []
        group.enter()
        DispatchQueue.global().async {
            for _ in 0..<20 { if let n = try? q.libraryStatus().totalMedia { readCounts.append(n) } }
            group.leave()
        }
        for batch in 5..<15 {
            try store.upsertMedia((0..<200).map { rec("/lib/\(batch)_\($0).jpg", lat: 1, lon: 1, at: ldt(2025, 1, 1)) },
                                  folderPath: "/lib")
        }
        group.wait()
        #expect(readCounts.count == 20)
        #expect(try q.libraryStatus().totalMedia == 2500)
    }
}

@Suite struct ReadOnlyOpenTests {
    /// The MCP server opens the library read-only; that must work even when the WAL side files
    /// are gone (database copied or restored while no other process had it open).
    @Test func opensWithoutWALSideFiles() throws {
        let url: URL = try {
            let store = try LibraryStore.temporary()   // closed when this closure returns
            _ = try store.schemaVersion()
            return store.url
        }()
        for suffix in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
        #expect(!FileManager.default.fileExists(atPath: url.path + "-shm"))
        let queries = try LibraryQueries(url: url)
        #expect(try queries.libraryStatus().totalMedia == 0)
    }
}

@Suite struct VisualIndexStoreTests {
    func frame(_ t: Double?, _ fill: UInt8, people: Int = 0, tags: [SceneTag] = []) -> IndexedFrame {
        IndexedFrame(timeSec: t, people: people, embedding: Data(repeating: fill, count: 8), tags: tags)
    }

    @Test func candidatesSaveLoadAndInvalidate() throws {
        let (store, _, _) = try seededStore()
        let model = "mobileclip-s0"
        var pending = try store.visualIndexCandidates(model: model)
        #expect(pending.count == 6)
        #expect(try store.visualIndexCandidates(model: model, underFolders: ["/lib/other"]).isEmpty)

        let video = pending.first { $0.file.path == "/lib/trip/b.mp4" }!
        try store.saveVisualIndex(video, model: model, frames: [
            frame(1, 1, people: 2, tags: [SceneTag(label: "road", confidence: 0.7), SceneTag(label: "sky", confidence: 0.4)]),
            frame(3, 2),
        ])
        let photo = pending.first { $0.file.path == "/lib/trip/a.jpg" }!
        try store.saveVisualIndex(photo, model: model, frames: [], error: "could not decode image")

        pending = try store.visualIndexCandidates(model: model)
        #expect(pending.count == 4)                                         // b indexed, a failed (not retried)
        #expect(try store.visualIndexCandidates(model: "mobileclip-s2").count == 6)   // other model
        #expect(try store.visualIndexCandidates(model: model, indexerVersion: currentVisualIndexerVersion + 1).count == 6)

        let e = try store.frameEmbeddings(model: model, dimension: 4)
        #expect(e.count == 2)
        #expect(e.times == [1, 3] && e.people == [2, 0])
        #expect(e.packed.count == 16)
        #expect(try store.frameTags(frameID: e.frameIDs[0]).map(\.label) == ["road", "sky"])
        #expect(try store.frameEmbeddings(model: model, dimension: 512).count == 0)   // wrong size skipped

        let counts = try store.visualIndexCounts(model: model)
        #expect(counts["/lib/trip"]?.total == 6 && counts["/lib/trip"]?.indexed == 2)
        let status = try store.visualIndexStatus(model: model)
        #expect(status.indexedMedia == 1 && status.failedMedia == 1 && status.frames == 2 && status.pendingMedia == 4)

        // Re-indexing replaces frames.
        try store.saveVisualIndex(video, model: model, frames: [frame(5, 3)])
        #expect(try store.frameEmbeddings(model: model, dimension: 4).times == [5])

        // A changed file becomes a candidate again.
        try store.upsertMedia([rec("/lib/trip/b.mp4", kind: .video, size: 999)], folderPath: "/lib/trip")
        #expect(try store.visualIndexCandidates(model: model).contains { $0.file.path == "/lib/trip/b.mp4" })

        // Deleting media cascades to frames and tags.
        try store.removeMedia(paths: ["/lib/trip/b.mp4"])
        #expect(try store.frameEmbeddings(model: model, dimension: 4).count == 0)
        let tagCount = try store.pool.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM frame_tags") }
        #expect(tagCount == 0)

        // Saving for a media row that no longer exists is a no-op.
        try store.saveVisualIndex(video, model: model, frames: [frame(1, 1)])
        #expect(try store.frameEmbeddings(model: model, dimension: 4).count == 0)
    }

    @Test func mediaInfoAndFilters() throws {
        let (store, _, _) = try seededStore()
        let all = try store.mediaIDs()
        #expect(all.count == 6)
        let info = try store.mediaInfo(ids: Array(all))
        let a = info.values.first { $0.path == "/lib/trip/a.jpg" }!
        #expect(a.kind == .photo && a.captured == ldt(2025, 5, 3, 10))
        #expect(try store.mediaIDs(kind: .video).count == 1)
        #expect(try store.mediaIDs(fromLocal: "2025-06-01").count == 2)                       // d, e
        #expect(try store.mediaIDs(fromLocal: "2025-05-03", toLocal: "2025-05-03").count == 2) // a, b (whole day)
        #expect(try store.mediaIDs(underFolders: ["/lib/none"]).isEmpty)
        let goa = try store.pool.read { try Int64.fetchOne($0, sql: "SELECT place_id FROM media WHERE path = '/lib/trip/a.jpg'") }!
        #expect(a.placeID == goa)
        #expect(try store.mediaIDs(inPlaces: [goa]).count == 2)                                // a, b
        #expect(try store.mediaIDs(inPlaces: []).isEmpty)
    }
}
