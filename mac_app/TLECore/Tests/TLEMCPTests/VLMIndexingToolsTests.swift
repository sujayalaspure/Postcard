import Foundation
import MCP
import Testing
import TLEModels
import TLEStore
@testable import TLEMCP

private func makeVLMTestServer() throws -> (TravelMCPServer, URL, Int64, Int64, Int64) {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("tle-mcp-vlm-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let dbURL = dir.appendingPathComponent("library.sqlite")
    let store = try LibraryStore(url: dbURL)

    let folder = "/trips/ladakh"
    try store.addFolder(path: folder)
    try store.upsertMedia([
        MediaRecord(
            file: MediaFile(path: "\(folder)/pass.jpg", size: 1000, mtime: 10, kind: .photo),
            metadata: ExtractedMetadata(
                coordinate: Coordinate(latitude: 34.28, longitude: 77.60),
                gpsSource: .metadata,
                captured: LocalDateTime(year: 2025, month: 7, day: 10, hour: 11, minute: 30)
            )
        ),
        MediaRecord(
            file: MediaFile(path: "\(folder)/ride.mp4", size: 5000, mtime: 20, kind: .video),
            metadata: ExtractedMetadata(
                coordinate: Coordinate(latitude: 34.15, longitude: 77.58),
                gpsSource: .metadata,
                captured: LocalDateTime(year: 2025, month: 7, day: 11, hour: 16, minute: 0),
                durationSec: 42.5
            )
        ),
        MediaRecord(
            file: MediaFile(path: "\(folder)/broken.jpg", size: 200, mtime: 30, kind: .photo),
            metadata: ExtractedMetadata(
                captured: LocalDateTime(year: 2025, month: 7, day: 12, hour: 9, minute: 0)
            )
        ),
    ], folderPath: folder)

    let rows = try store.fetchMediaPage(filter: MediaGridFilter(includeHidden: true), sort: .oldestFirst, limit: 10, offset: 0)
    let byPath = Dictionary(uniqueKeysWithValues: rows.map { ($0.path, $0.id) })
    let passID = try #require(byPath["\(folder)/pass.jpg"])
    let rideID = try #require(byPath["\(folder)/ride.mp4"])
    let brokenID = try #require(byPath["\(folder)/broken.jpg"])

    // Visual index + frames + frame_tags
    try store.saveVisualIndex(
        VisualIndexCandidate(mediaID: passID, file: MediaFile(path: "\(folder)/pass.jpg", size: 1000, mtime: 10, kind: .photo)),
        model: "mobileclip2-s2",
        frames: [
            IndexedFrame(
                timeSec: nil,
                people: 1,
                embedding: Data(repeating: 0, count: 16),
                tags: [SceneTag(label: "mountain", confidence: 0.92), SceneTag(label: "prayer_flags", confidence: 0.78)]
            )
        ]
    )
    try store.saveVisualIndex(
        VisualIndexCandidate(mediaID: rideID, file: MediaFile(path: "\(folder)/ride.mp4", size: 5000, mtime: 20, kind: .video)),
        model: "mobileclip2-s2",
        frames: [
            IndexedFrame(
                timeSec: 5.0,
                people: 1,
                embedding: Data(repeating: 0, count: 16),
                tags: [SceneTag(label: "motorcycle", confidence: 0.88), SceneTag(label: "mountain", confidence: 0.65)]
            )
        ]
    )
    try store.saveVisualIndex(
        VisualIndexCandidate(mediaID: brokenID, file: MediaFile(path: "\(folder)/broken.jpg", size: 200, mtime: 30, kind: .photo)),
        model: "mobileclip2-s2",
        frames: [],
        error: "corrupt jpeg header"
    )

    // VLM story, OCR, actions, objects
    try store.saveVLMStory(
        mediaID: passID,
        vlmModel: "Qwen3-VL-4B",
        story: "Rider standing beside colorful prayer flags at Khardung La.",
        actions: ["standing", "smiling"],
        objects: ["motorcycle", "prayer flags"]
    )
    try store.setOCRText(mediaID: passID, text: "KHARDUNG LA 17982 FT")

    // Audio transcript + sound tags
    try store.saveAudioAnalysis(
        mediaID: rideID,
        soundTags: ["motorcycle_engine", "wind_noise"],
        transcript: "Entering Leh valley right now."
    )

    // Manual tag and hidden tag
    try store.addKeyword(mediaID: passID, label: "ladakh_solo")
    try store.removeOrHideTag(mediaID: passID, groupKind: .action, label: "smiling")

    let queries = try store.makeQueries()
    let server = TravelMCPServer(queries: queries, additionalTools: TravelMCPVLMTools.tools(queries: queries))
    return (server, dir, passID, rideID, brokenID)
}

@Suite struct VLMIndexingToolsTests {
    @Test func listsAllFourVLMTools() throws {
        let (server, dir, _, _, _) = try makeVLMTestServer()
        defer { try? FileManager.default.removeItem(at: dir) }

        let names = server.toolDefinitions.map(\.tool.name)
        #expect(names.contains("indexing_status"))
        #expect(names.contains("list_tags"))
        #expect(names.contains("get_media_vlm"))
        #expect(names.contains("search_vlm"))
    }

    @Test func indexingStatusReportsCountsActivityAndErrors() async throws {
        let (server, dir, _, _, _) = try makeVLMTestServer()
        defer { try? FileManager.default.removeItem(at: dir) }

        let res = await server.callTool(name: "indexing_status", arguments: [:])
        #expect(res.isError == false)
        let obj = try #require(try json(res) as? [String: Any])
        let totals = try #require(obj["totals"] as? [String: Any])
        #expect(totals["totalMedia"] as? Int == 3)
        #expect(totals["totalVideos"] as? Int == 1)

        let vis = try #require(obj["visualIndex"] as? [String: Any])
        #expect(vis["succeededMedia"] as? Int == 2)
        #expect(vis["failedMedia"] as? Int == 1)
        #expect(vis["pendingMedia"] as? Int == 0)

        let vlm = try #require(obj["vlm"] as? [String: Any])
        #expect(vlm["indexedMedia"] as? Int == 1)
        #expect(vlm["withStory"] as? Int == 1)
        #expect(vlm["withOCR"] as? Int == 1)

        let audio = try #require(obj["audio"] as? [String: Any])
        #expect(audio["indexedVideos"] as? Int == 1)
        #expect(audio["pendingVideos"] as? Int == 0)
        #expect(audio["withTranscript"] as? Int == 1)

        let errors = try #require(obj["recentErrors"] as? [[String: Any]])
        #expect(errors.count == 1)
        #expect(errors.first?["error"] as? String == "corrupt jpeg header")
    }

    @Test func listTagsFiltersMediaAndFrameTags() async throws {
        let (server, dir, _, _, _) = try makeVLMTestServer()
        defer { try? FileManager.default.removeItem(at: dir) }

        let allRes = await server.callTool(name: "list_tags", arguments: [:])
        #expect(allRes.isError == false)
        let allObj = try #require(try json(allRes) as? [String: Any])
        let mediaTags = try #require(allObj["mediaTags"] as? [[String: Any]])
        let frameTags = try #require(allObj["frameTags"] as? [[String: Any]])
        #expect(mediaTags.contains { ($0["label"] as? String) == "ladakh_solo" })
        #expect(!mediaTags.contains { ($0["label"] as? String) == "smiling" }) // hidden by default
        #expect(frameTags.contains { ($0["label"] as? String) == "mountain" && ($0["mediaCount"] as? Int) == 2 })

        let hiddenRes = await server.callTool(name: "list_tags", arguments: ["source": "media", "include_hidden": true])
        let hiddenObj = try #require(try json(hiddenRes) as? [String: Any])
        let hiddenMediaTags = try #require(hiddenObj["mediaTags"] as? [[String: Any]])
        #expect(hiddenMediaTags.contains { ($0["label"] as? String) == "smiling" })
    }

    @Test func getMediaVLMReturnsStoryOCRTranscriptAndAllTags() async throws {
        let (server, dir, passID, rideID, _) = try makeVLMTestServer()
        defer { try? FileManager.default.removeItem(at: dir) }

        let passRes = await server.callTool(name: "get_media_vlm", arguments: ["media_id": .int(Int(passID))])
        #expect(passRes.isError == false)
        let passObj = try #require(try json(passRes) as? [String: Any])
        #expect(passObj["vlmModel"] as? String == "Qwen3-VL-4B")
        #expect(passObj["ocrText"] as? String == "KHARDUNG LA 17982 FT")
        let vis = try #require(passObj["visualIndex"] as? [String: Any])
        #expect(vis["model"] as? String == "mobileclip2-s2")
        let frameTags = try #require(passObj["frameTags"] as? [[String: Any]])
        #expect(frameTags.contains { ($0["label"] as? String) == "prayer_flags" })

        let rideRes = await server.callTool(name: "get_media_vlm", arguments: ["path": "/trips/ladakh/ride.mp4"])
        #expect(rideRes.isError == false)
        let rideObj = try #require(try json(rideRes) as? [String: Any])
        #expect(rideObj["id"] as? Int == Int(rideID))
        #expect(rideObj["transcriptText"] as? String == "Entering Leh valley right now.")
    }

    @Test func searchVLMMatchesFTSAndTags() async throws {
        let (server, dir, passID, rideID, _) = try makeVLMTestServer()
        defer { try? FileManager.default.removeItem(at: dir) }

        let ftsRes = await server.callTool(name: "search_vlm", arguments: ["query": "khardung"])
        #expect(ftsRes.isError == false)
        let ftsItems = try #require(try json(ftsRes) as? [[String: Any]])
        #expect(ftsItems.map { $0["id"] as? Int } == [Int(passID)])

        let soundRes = await server.callTool(name: "search_vlm", arguments: ["tag": "motorcycle_engine", "group": "sound"])
        #expect(soundRes.isError == false)
        let soundItems = try #require(try json(soundRes) as? [[String: Any]])
        #expect(soundItems.map { $0["id"] as? Int } == [Int(rideID)])

        let storyRes = await server.callTool(name: "search_vlm", arguments: ["has_story": true])
        #expect(storyRes.isError == false)
        let storyItems = try #require(try json(storyRes) as? [[String: Any]])
        #expect(storyItems.map { $0["id"] as? Int } == [Int(passID)])
    }
}
