import Foundation
import MCP
import Testing
import TLEModels
@testable import TLEMCP

// MARK: - Fake

final class FakeLibrary: LibraryQuerying, @unchecked Sendable {
    let places = [
        PlaceSummary(id: 1, clusterID: "a", month: "2025-05", latitude: 35.68, longitude: 139.69, name: "Tokyo",
                     country: "Japan", nameIsManual: false, mediaCount: 3, photoCount: 2, videoCount: 1,
                     firstCaptured: "2025-05-03T09:00:00", lastCaptured: "2025-05-04T18:00:00"),
        PlaceSummary(id: 2, clusterID: "b", month: "2024-08", latitude: 48.85, longitude: 2.35, name: "Paris",
                     country: "France", nameIsManual: true, mediaCount: 1, photoCount: 1, videoCount: 0,
                     firstCaptured: "2024-08-01T10:00:00", lastCaptured: "2024-08-01T10:00:00"),
    ]
    let media = MediaSummary(path: "/photos/a.jpg", kind: .photo, capturedAt: "2025-05-03T09:00:00+09:00",
                             latitude: 35.68, longitude: 139.69, dateSource: .exifOriginal, gpsSource: .metadata,
                             placeID: 1, size: 1234)
    nonisolated(unsafe) var lastQuery: MediaQuery?
    nonisolated(unsafe) var lastSQLLimit: Int?
    nonisolated(unsafe) var lastTimeline: (LocalDateTime, LocalDateTime)?

    func listPlaces(year: Int?, month: Int?, nameContains: String?) throws -> [PlaceSummary] {
        places.filter { p in
            (year.map { p.month.hasPrefix(String($0)) } ?? true)
                && (month.map { p.month.hasSuffix(String(format: "-%02d", $0)) } ?? true)
                && (nameContains.map { p.name?.localizedCaseInsensitiveContains($0) ?? false } ?? true)
        }
    }
    func searchMedia(_ query: MediaQuery) throws -> [MediaSummary] { lastQuery = query; return [media] }
    func timeline(from: LocalDateTime, to: LocalDateTime) throws -> [TimelineStop] {
        lastTimeline = (from, to)
        return [TimelineStop(place: places[0], distanceFromPreviousKm: nil)]
    }
    func yearSummary(year: Int) throws -> YearSummary {
        YearSummary(year: year, placeCount: 1, countries: ["Japan"], kmTravelled: 0, busiestMonth: "2025-05",
                    photoCount: 2, videoCount: 1, locatedMediaCount: 3)
    }
    func mediaDetail(path: String) throws -> MediaDetail? {
        path == media.path ? MediaDetail(media: media, place: places[0]) : nil
    }
    func libraryStatus() throws -> LibraryStatus {
        LibraryStatus(schemaVersion: 1, folders: [FolderStatus(path: "/photos", volumeName: nil, isOnline: true,
                      lastScanAt: nil, mediaCount: 4)], totalMedia: 4, locatedMedia: 3, placeCount: 2, lastScanAt: nil)
    }
    func readOnlySQL(_ sql: String, limit: Int) throws -> SQLResult {
        lastSQLLimit = limit
        if !sql.lowercased().hasPrefix("select") { throw LibraryQueryError.notReadOnly("only SELECT allowed") }
        return SQLResult(columns: ["n"], rows: [["1"], [nil]], truncated: false)
    }
    func schemaDocument() -> String { "# Schema\n\nTable `media`." }
}

// MARK: - Helpers

func text(_ r: CallTool.Result) -> String {
    r.content.compactMap { if case .text(let t, _, _) = $0 { return t } else { return nil } }.joined(separator: "\n")
}
func firstText(_ r: CallTool.Result) -> String {
    for c in r.content { if case .text(let t, _, _) = c { return t } }
    return ""
}
func json(_ r: CallTool.Result) throws -> Any {
    try JSONSerialization.jsonObject(with: Data(firstText(r).utf8))
}
func make() -> (TravelMCPServer, FakeLibrary) {
    let lib = FakeLibrary()
    return (TravelMCPServer(queries: lib), lib)
}

// MARK: - Tests

@Suite struct ToolListTests {
    @Test func listsAllSevenReadOnlyTools() {
        let (s, _) = make()
        let names = s.toolDefinitions.map(\.tool.name)
        #expect(names == ["list_places", "search_media", "trip_timeline", "year_summary", "get_media", "library_status", "query_sql"])
        for d in s.toolDefinitions {
            #expect(d.tool.annotations.readOnlyHint == true)
            #expect(d.tool.description?.isEmpty == false)
            #expect(d.tool.inputSchema.objectValue?["type"] == "object")
        }
    }

    @Test func requiredArgumentsDeclared() {
        let (s, _) = make()
        let sql = s.toolDefinitions.first { $0.tool.name == "query_sql" }!.tool
        #expect(sql.inputSchema.objectValue?["required"] == .array(["sql"]))
    }

    @Test func additionalToolsExtensionPoint() async {
        let extra = MCPToolDefinition(tool: Tool(name: "rename_place", description: "x", inputSchema: Schema.object([:])),
                                      handler: { _ in .init(content: [.text(text: "ok", annotations: nil, _meta: nil)]) })
        let s = TravelMCPServer(queries: FakeLibrary(), additionalTools: [extra])
        #expect(s.toolDefinitions.count == 8)
        #expect(text(await s.callTool(name: "rename_place", arguments: [:])) == "ok")
    }
}

@Suite struct ToolHappyPathTests {
    @Test func listPlacesFiltersAndSortsKeys() async throws {
        let (s, _) = make()
        let r = await s.callTool(name: "list_places", arguments: ["year": 2025])
        #expect(r.isError == false)
        let arr = try #require(try json(r) as? [[String: Any]])
        #expect(arr.count == 1)
        #expect(arr[0]["name"] as? String == "Tokyo")
        let t = firstText(r)
        #expect(t.contains("\n"))  // pretty printed
        #expect(t.range(of: "\"clusterID\"")!.lowerBound < t.range(of: "\"country\"")!.lowerBound)  // sorted keys
        let byName = await s.callTool(name: "list_places", arguments: ["name_contains": "par"])
        #expect((try json(byName) as? [Any])?.count == 1)
    }

    @Test func searchMediaBuildsQuery() async throws {
        let (s, lib) = make()
        let r = await s.callTool(name: "search_media", arguments: [
            "place_id": 1, "date_from": "2025-05-03", "date_to": "2025-05-04", "near_lat": 35.0, "near_lon": 139,
            "radius_km": 5, "kind": "photo", "gps_source": "metadata", "limit": 10,
        ])
        #expect(r.isError == false)
        let q = try #require(lib.lastQuery)
        #expect(q.placeID == 1)
        #expect(q.dateFrom?.isoString == "2025-05-03T00:00:00")
        #expect(q.dateTo?.isoString == "2025-05-04T23:59:59")
        #expect(q.near == Coordinate(latitude: 35, longitude: 139))
        #expect(q.radiusKm == 5)
        #expect(q.kind == .photo)
        #expect(q.gpsSource == .metadata)
        #expect(q.limit == 10)
        let arr = try #require(try json(r) as? [[String: Any]])
        #expect(arr[0]["path"] as? String == "/photos/a.jpg")
        #expect(firstText(r).contains("/photos/a.jpg"))  // slashes not escaped
    }

    @Test func searchMediaDefaultLimitAndDatetime() async throws {
        let (s, lib) = make()
        _ = await s.callTool(name: "search_media", arguments: ["date_from": "2025-05-03T10:30:00"])
        #expect(lib.lastQuery?.limit == 100)
        #expect(lib.lastQuery?.dateFrom?.isoString == "2025-05-03T10:30:00")
    }

    @Test func tripTimeline() async throws {
        let (s, lib) = make()
        let r = await s.callTool(name: "trip_timeline", arguments: ["date_from": "2025-05-01", "date_to": "2025-05-14"])
        #expect(r.isError == false)
        #expect(lib.lastTimeline?.1.isoString == "2025-05-14T23:59:59")
        #expect((try json(r) as? [[String: Any]])?.count == 1)
    }

    @Test func yearSummary() async throws {
        let (s, _) = make()
        let r = await s.callTool(name: "year_summary", arguments: ["year": 2025])
        let o = try #require(try json(r) as? [String: Any])
        #expect(o["year"] as? Int == 2025)
        #expect(o["busiestMonth"] as? String == "2025-05")
    }

    @Test func getMedia() async throws {
        let (s, _) = make()
        let r = await s.callTool(name: "get_media", arguments: ["path": "/photos/a.jpg"])
        let o = try #require(try json(r) as? [String: Any])
        #expect((o["place"] as? [String: Any])?["name"] as? String == "Tokyo")
        let missing = await s.callTool(name: "get_media", arguments: ["path": "/nope"])
        #expect(missing.isError == true)
        #expect(text(missing).contains("No media found"))
    }

    @Test func libraryStatus() async throws {
        let (s, _) = make()
        let r = await s.callTool(name: "library_status", arguments: [:])
        #expect((try json(r) as? [String: Any])?["totalMedia"] as? Int == 4)
    }

    @Test func querySQL() async throws {
        let (s, lib) = make()
        let r = await s.callTool(name: "query_sql", arguments: ["sql": "select 1"])
        #expect(r.isError == false)
        #expect(lib.lastSQLLimit == 100)
        let o = try #require(try json(r) as? [String: Any])
        #expect(o["columns"] as? [String] == ["n"])
    }
}

@Suite struct ValidationTests {
    func expectError(_ s: TravelMCPServer, _ tool: String, _ args: [String: Value], contains needle: String,
                     sourceLocation: SourceLocation = #_sourceLocation) async {
        let r = await s.callTool(name: tool, arguments: args)
        #expect(r.isError == true, sourceLocation: sourceLocation)
        #expect(text(r).localizedCaseInsensitiveContains(needle), "got: \(text(r))", sourceLocation: sourceLocation)
    }

    @Test func nearNeedsAllThree() async {
        let (s, lib) = make()
        await expectError(s, "search_media", ["near_lat": 1.0, "near_lon": 2.0], contains: "radius_km")
        await expectError(s, "search_media", ["radius_km": 2.0], contains: "near_lat")
        #expect(lib.lastQuery == nil)
    }

    @Test func badDates() async {
        let (s, _) = make()
        await expectError(s, "search_media", ["date_from": "yesterday"], contains: "not a valid local date")
        await expectError(s, "search_media", ["date_from": "2025-02-30"], contains: "date_from")
        await expectError(s, "search_media", ["date_to": "2025-05-03T25:00:00"], contains: "date_to")
        await expectError(s, "search_media", ["date_from": "2025-06-01", "date_to": "2025-05-01"], contains: "after")
        await expectError(s, "trip_timeline", ["date_from": "2025-05-01"], contains: "date_to")
        await expectError(s, "trip_timeline", [:], contains: "date_from")
    }

    @Test func badTypesAndRanges() async {
        let (s, _) = make()
        await expectError(s, "search_media", ["kind": "gif"], contains: "photo, video")
        await expectError(s, "search_media", ["gps_source": "magic"], contains: "gps_source")
        await expectError(s, "search_media", ["near_lat": 95.0, "near_lon": 0.0, "radius_km": 1.0], contains: "near_lat")
        await expectError(s, "search_media", ["near_lat": 1.0, "near_lon": 0.0, "radius_km": -1.0], contains: "radius_km")
        await expectError(s, "search_media", ["limit": "lots"], contains: "limit")
        await expectError(s, "list_places", ["month": 13], contains: "month")
        await expectError(s, "list_places", ["year": 2025.5], contains: "integer")
        await expectError(s, "list_places", ["name_contains": 5], contains: "string")
        await expectError(s, "year_summary", [:], contains: "year")
        await expectError(s, "get_media", [:], contains: "path")
        await expectError(s, "query_sql", ["sql": "  "], contains: "sql")
    }

    @Test func nonSelectSQLReportedAsToolError() async {
        let (s, _) = make()
        await expectError(s, "query_sql", ["sql": "DELETE FROM media"], contains: "read-only")
    }

    @Test func unknownTool() async {
        let (s, _) = make()
        await expectError(s, "drop_table", [:], contains: "Unknown tool")
    }

    @Test func limitClampedWithNote() async {
        let (s, lib) = make()
        let r = await s.callTool(name: "search_media", arguments: ["limit": 9999])
        #expect(r.isError == false)
        #expect(lib.lastQuery?.limit == 500)
        #expect(text(r).contains("clamped to 500"))
        let r2 = await s.callTool(name: "query_sql", arguments: ["sql": "select 1", "limit": 501])
        #expect(lib.lastSQLLimit == 500)
        #expect(text(r2).contains("clamped to 500"))
        _ = await s.callTool(name: "search_media", arguments: ["limit": 0])
        #expect(lib.lastQuery?.limit == 1)
    }

    @Test func dateParsing() {
        #expect(ToolArguments.parseLocal("2025-05-03 10:15", endOfDay: false)?.isoString == "2025-05-03T10:15:00")
        #expect(ToolArguments.parseLocal("2025-5-3", endOfDay: false) == nil)
        #expect(ToolArguments.parseLocal("", endOfDay: false) == nil)
        #expect(ToolArguments.parseLocal("2025-05-03T", endOfDay: false) == nil)
    }
}

@Suite struct ResourceTests {
    @Test func schemaResource() throws {
        let (s, _) = make()
        let r = try s.readResource(uri: "travel://schema")
        #expect(r.contents.first?.mimeType == "text/markdown")
        #expect(r.contents.first?.text?.contains("# Schema") == true)
    }

    @Test func placesResource() throws {
        let (s, _) = make()
        let r = try s.readResource(uri: "travel://places/2024")
        let arr = try #require(try JSONSerialization.jsonObject(with: Data(r.contents[0].text!.utf8)) as? [[String: Any]])
        #expect(arr.map { $0["name"] as? String } == ["Paris"])
    }

    @Test func badResourceURIs() {
        let (s, _) = make()
        #expect(throws: MCPError.self) { try s.readResource(uri: "travel://places/abc") }
        #expect(throws: MCPError.self) { try s.readResource(uri: "travel://nothing") }
    }

    @Test func listingAndInstructions() {
        let (s, _) = make()
        #expect(s.resources.map(\.uri) == ["travel://schema"])
        #expect(s.resourceTemplates.map(\.uriTemplate) == ["travel://places/{year}"])
        #expect(TravelMCPServer.instructions.contains("travel://schema"))
        #expect(TravelMCPServer.instructions.contains("WGS84"))
    }
}

@Suite struct EndToEndTests {
    @Test func initializeListCallReadOverInMemoryTransport() async throws {
        let (s, _) = make()
        let (clientT, serverT) = await InMemoryTransport.createConnectedPair()
        let server = await s.makeServer()
        try await server.start(transport: serverT)
        let client = Client(name: "test", version: "0")
        let initResult = try await client.connect(transport: clientT)
        #expect(initResult.serverInfo.name == "travel-locations")
        #expect(initResult.instructions?.contains("travel://schema") == true)

        let (tools, _) = try await client.listTools()
        #expect(tools.count == 7)

        let (content, isError) = try await client.callTool(name: "year_summary", arguments: ["year": 2025])
        #expect(isError != true)
        if case .text(let t, _, _) = content[0] { #expect(t.contains("\"placeCount\" : 1")) } else { Issue.record("no text") }

        let (_, badErr) = try await client.callTool(name: "search_media", arguments: ["near_lat": 1.0])
        #expect(badErr == true)

        let res = try await client.readResource(uri: "travel://schema")
        #expect(res.first?.text?.contains("# Schema") == true)
        let (templates, _) = try await client.listResourceTemplates()
        #expect(templates.count == 1)

        await client.disconnect()
        await server.stop()
    }
}

// MARK: - Write tools

final class WriteSwitch: @unchecked Sendable {
    nonisolated(unsafe) var enabled = false
    nonisolated(unsafe) var renamed: [(Int64, String)] = []
}

func makeWritable() -> (TravelMCPServer, WriteSwitch) {
    let sw = WriteSwitch()
    let tools = TravelMCPWriteTools.tools(
        writesEnabled: { sw.enabled },
        renamePlace: { id, name in
            guard id == 1 || id == 2 else { return false }
            sw.renamed.append((id, name)); return true
        })
    return (TravelMCPServer(queries: FakeLibrary(), additionalTools: tools), sw)
}

@Suite struct WriteToolTests {
    @Test func notOfferedByDefault() {
        let (s, _) = make()
        #expect(!s.toolDefinitions.map(\.tool.name).contains("rename_place"))
        #expect(!s.instructionsText.contains("rename_place sets"))
    }

    @Test func offeredWhenPassedIn() {
        let (s, _) = makeWritable()
        let def = s.toolDefinitions.first { $0.tool.name == "rename_place" }
        #expect(def != nil)
        #expect(def?.tool.annotations.readOnlyHint == false)
        #expect(s.instructionsText.contains("rename_place sets"))
    }

    @Test func refusesWhileSwitchIsOff() async {
        let (s, sw) = makeWritable()
        let r = await s.callTool(name: "rename_place", arguments: ["place_id": 1, "name": "Home"])
        #expect(r.isError == true)
        #expect(text(r).contains("Settings"))
        #expect(sw.renamed.isEmpty)
    }

    @Test func renamesWhenEnabled() async throws {
        let (s, sw) = makeWritable()
        sw.enabled = true
        let r = await s.callTool(name: "rename_place", arguments: ["place_id": 2, "name": "  Paris trip  "])
        #expect(r.isError == false)
        #expect(sw.renamed.count == 1)
        #expect(sw.renamed.first?.0 == 2)
        #expect(sw.renamed.first?.1 == "Paris trip")
        let obj = try json(r) as? [String: Any]
        #expect(obj?["name"] as? String == "Paris trip")
    }

    @Test func validatesArguments() async {
        let (s, sw) = makeWritable()
        sw.enabled = true
        for args: [String: Value] in [["name": "x"], ["place_id": 1], ["place_id": 1, "name": "   "],
                                      ["place_id": 1, "name": .string(String(repeating: "a", count: 201))]] {
            let r = await s.callTool(name: "rename_place", arguments: args)
            #expect(r.isError == true)
        }
        let missing = await s.callTool(name: "rename_place", arguments: ["place_id": 99, "name": "x"])
        #expect(missing.isError == true)
        #expect(text(missing).contains("list_places"))
        #expect(sw.renamed.isEmpty)
    }
}

@Suite struct VisualToolTests {
    final class Box: @unchecked Sendable { var request: TravelMCPVisualTools.Request? }

    @Test func findMomentsPassesArgumentsAndReturnsHits() async {
        let seen = Box()
        let tools = TravelMCPVisualTools.tools { request in
            seen.request = request
            return [TravelMCPVisualTools.Hit(path: "/v/a.mov", kind: "video", score: 0.3, timeSec: 5, moments: [5, 7],
                                             captured: "2025-05-03T10:00:00", placeId: 1, placeName: "Hampi", people: 1, tags: ["road"])]
        }
        let s = TravelMCPServer(queries: FakeLibrary(), additionalTools: tools)
        let r = await s.callTool(name: "find_moments", arguments: [
            "query": "person on a road", "limit": 5, "kind": "video", "from": "2025-05-01", "person": true,
        ])
        #expect(r.isError != true)
        #expect(text(r).contains("\"timeSec\" : 5"))
        #expect(seen.request?.query == "person on a road" && seen.request?.limit == 5 && seen.request?.kind == .video)
        #expect(seen.request?.from == "2025-05-01" && seen.request?.personOnly == true)

        let missing = await s.callTool(name: "find_moments", arguments: [:])
        #expect(missing.isError == true)
    }
}
