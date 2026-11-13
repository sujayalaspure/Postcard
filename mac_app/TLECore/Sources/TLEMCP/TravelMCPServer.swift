// Stdio MCP server exposing the read-only travel library query API to AI agents.
// Depends only on `LibraryQuerying` (TLEModels), never on a concrete store.

import Foundation
import MCP
import TLEModels

/// A tool the server can list and call. Built-in tools and future write tools (phase 4)
/// are both expressed this way.
public struct MCPToolDefinition: Sendable {
    public let tool: Tool
    public let handler: @Sendable ([String: Value]) async throws -> CallTool.Result

    public init(tool: Tool, handler: @escaping @Sendable ([String: Value]) async throws -> CallTool.Result) {
        self.tool = tool
        self.handler = handler
    }
}

public struct TravelMCPServer: Sendable {
    public static let defaultName = "travel-locations"
    public static let schemaURI = "travel://schema"
    public static let placesTemplate = "travel://places/{year}"
    public static let maxLimit = 500
    public static let defaultLimit = 100

    public static let instructions = """
    This server gives read-only access to the user's personal travel library: photos and videos \
    found in their folders, grouped into "places" (one place = a cluster of located media within \
    one calendar month).

    Data conventions:
    - Capture times are LOCAL wall-clock time where the media was shot, written \
    "YYYY-MM-DDTHH:MM:SS" (media rows may carry a UTC offset suffix when known). Tool date \
    arguments use the same local time; "YYYY-MM-DD" is also accepted.
    - Months are "YYYY-MM" strings.
    - Coordinates are WGS84 decimal degrees (latitude, longitude). Distances are kilometres.
    - gps_source tells where coordinates came from: metadata (EXIF/QuickTime), srt (DJI sidecar), \
    exiftool, or inferred (borrowed from the nearest-in-time geotagged file, so less certain).
    - Everything is read-only unless the server lists write tools (rename_place). No tool ever \
    changes the photo or video files themselves.

    Start with library_status to see what is indexed, then list_places / year_summary. Use \
    search_media for individual files and trip_timeline for ordered itineraries. Results are \
    capped at 500 rows per call. For questions the tools cannot answer, read the resource \
    travel://schema FIRST, then use query_sql with a single SELECT.
    """

    private let queries: any LibraryQuerying
    private let name: String
    private let version: String
    private let extraTools: [MCPToolDefinition]

    /// - Parameter additionalTools: extension point for tools registered by the host, e.g. the
    ///   opt-in write tools of phase 4 (`rename_place`, ...). Built-in tools are read-only.
    public init(queries: any LibraryQuerying,
                name: String = TravelMCPServer.defaultName,
                version: String = "1.0.0",
                additionalTools: [MCPToolDefinition] = []) {
        self.queries = queries
        self.name = name
        self.version = version
        self.extraTools = additionalTools
    }

    // MARK: Running

    /// Runs until the transport closes. Defaults to stdio (stdout carries protocol messages only).
    public func run(transport: any Transport = StdioTransport()) async throws {
        let server = await makeServer()
        try await server.start(transport: transport)
        await server.waitUntilCompleted()
    }

    /// Builds an MCP `Server` with all handlers registered (not yet started). Useful for tests
    /// that start it on an in-memory transport.
    public func makeServer() async -> Server {
        let server = Server(
            name: name, version: version, title: "Travel Location Extractor",
            instructions: instructionsText,
            capabilities: .init(resources: .init(subscribe: false, listChanged: false),
                                tools: .init(listChanged: false)))
        let this = self
        await server.withMethodHandler(ListTools.self) { _ in
            .init(tools: this.toolDefinitions.map(\.tool))
        }
        await server.withMethodHandler(CallTool.self) { params in
            await this.callTool(name: params.name, arguments: params.arguments ?? [:])
        }
        await server.withMethodHandler(ListResources.self) { _ in
            .init(resources: this.resources)
        }
        await server.withMethodHandler(ListResourceTemplates.self) { _ in
            .init(templates: this.resourceTemplates)
        }
        await server.withMethodHandler(ReadResource.self) { params in
            try this.readResource(uri: params.uri)
        }
        return server
    }

    var instructionsText: String {
        guard toolDefinitions.contains(where: { $0.tool.annotations.readOnlyHint == false }) else { return Self.instructions }
        return Self.instructions + "\n\nWrite tools are available: rename_place sets a manual place name in the library. "
            + "Only rename when the user asks you to."
    }

    // MARK: Tools

    public var toolDefinitions: [MCPToolDefinition] { builtInTools + extraTools }

    /// Dispatches a tool call. Never throws: failures become `isError` results.
    public func callTool(name: String, arguments: [String: Value]) async -> CallTool.Result {
        guard let def = toolDefinitions.first(where: { $0.tool.name == name }) else {
            let names = toolDefinitions.map(\.tool.name).joined(separator: ", ")
            return Self.errorResult("Unknown tool '\(name)'. Available tools: \(names).")
        }
        do {
            return try await def.handler(arguments)
        } catch let error as ToolArgumentError {
            return Self.errorResult(error.message)
        } catch let error as LibraryQueryError {
            switch error {
            case .notReadOnly(let m): return Self.errorResult("SQL rejected (read-only server, single SELECT only): \(m)")
            case .invalidArgument(let m): return Self.errorResult("Invalid argument: \(m)")
            }
        } catch {
            return Self.errorResult("\(name) failed: \(error.localizedDescription)")
        }
    }

    static func errorResult(_ message: String) -> CallTool.Result {
        .init(content: [.text(text: message, annotations: nil, _meta: nil)], isError: true)
    }

    static func jsonResult<T: Encodable>(_ value: T, notes: [String] = []) throws -> CallTool.Result {
        var content: [Tool.Content] = [.text(text: try encodeJSON(value), annotations: nil, _meta: nil)]
        for n in notes { content.append(.text(text: "Note: \(n)", annotations: nil, _meta: nil)) }
        return .init(content: content, isError: false)
    }

    static func encodeJSON<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private var builtInTools: [MCPToolDefinition] {
        let q = queries
        let ro = Tool.Annotations(readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false)

        func def(_ name: String, _ title: String, _ description: String, _ schema: Value,
                 _ handler: @escaping @Sendable (ToolArguments) async throws -> CallTool.Result) -> MCPToolDefinition {
            MCPToolDefinition(
                tool: Tool(name: name, title: title, description: description, inputSchema: schema, annotations: ro),
                handler: { raw in try await handler(ToolArguments(raw)) })
        }

        return [
            def("list_places", "List places",
                "List travel places: clusters of located photos/videos within one calendar month, with name, "
                + "country, centre coordinates (WGS84), month (YYYY-MM), photo/video counts and first/last local "
                + "capture time. Filter by year, month (1-12) and/or a case-insensitive name substring. "
                + "Returns a JSON array of places; use a place's `id` as place_id in search_media.",
                Schema.object([
                    "year": Schema.integer("Four-digit year, e.g. 2025."),
                    "month": Schema.integer("Month number 1-12 (combine with year for a specific month)."),
                    "name_contains": Schema.string("Case-insensitive substring of the place name, e.g. 'tokyo'."),
                ])) { a in
                let year = try a.int("year", range: 1900...2200)
                let month = try a.int("month", range: 1...12)
                let name = try a.string("name_contains")
                return try Self.jsonResult(try q.listPlaces(year: year, month: month, nameContains: name))
            },

            def("search_media", "Search media",
                "Search individual photos and videos. All filters are optional and combined with AND. "
                + "Dates are local capture times, 'YYYY-MM-DD' (whole day) or 'YYYY-MM-DDTHH:MM:SS', inclusive. "
                + "To search near a point provide near_lat, near_lon AND radius_km together. "
                + "Returns a JSON array of media rows (path, kind, capturedAt, latitude, longitude, dateSource, "
                + "gpsSource, placeID, size in bytes). Default limit 100, maximum 500.",
                Schema.object([
                    "place_id": Schema.integer("Place id from list_places."),
                    "date_from": Schema.string("Earliest local capture time, 'YYYY-MM-DD' or 'YYYY-MM-DDTHH:MM:SS'."),
                    "date_to": Schema.string("Latest local capture time (a bare date includes the whole day)."),
                    "near_lat": Schema.number("Latitude in degrees (-90..90). Requires near_lon and radius_km."),
                    "near_lon": Schema.number("Longitude in degrees (-180..180). Requires near_lat and radius_km."),
                    "radius_km": Schema.number("Search radius in kilometres (> 0). Requires near_lat and near_lon."),
                    "kind": Schema.enumString("Media type.", MediaKind.allCases.map(\.rawValue)),
                    "gps_source": Schema.enumString("Where the coordinates came from.", GPSSource.allCases.map(\.rawValue)),
                    "limit": Schema.integer("Max rows, default 100, maximum 500 (larger values are clamped)."),
                ])) { a in
                var notes: [String] = []
                let limit = try a.limit(default: Self.defaultLimit, notes: &notes)
                let lat = try a.double("near_lat", range: -90...90)
                let lon = try a.double("near_lon", range: -180...180)
                let radius = try a.double("radius_km")
                let anyNear = lat != nil || lon != nil || radius != nil
                if anyNear && (lat == nil || lon == nil || radius == nil) {
                    throw ToolArgumentError("near_lat, near_lon and radius_km must be given together (missing: "
                        + [lat == nil ? "near_lat" : nil, lon == nil ? "near_lon" : nil, radius == nil ? "radius_km" : nil]
                            .compactMap { $0 }.joined(separator: ", ") + ").")
                }
                if let radius, radius <= 0 { throw ToolArgumentError("radius_km must be greater than 0.") }
                let from = try a.localDate("date_from", endOfDay: false)
                let to = try a.localDate("date_to", endOfDay: true)
                if let from, let to, from > to {
                    throw ToolArgumentError("date_from (\(from)) is after date_to (\(to)).")
                }
                let kind: MediaKind? = try a.enumValue("kind")
                let gps: GPSSource? = try a.enumValue("gps_source")
                let placeID = try a.int("place_id").map(Int64.init)
                let query = MediaQuery(
                    placeID: placeID, dateFrom: from, dateTo: to,
                    near: anyNear ? Coordinate(latitude: lat!, longitude: lon!) : nil,
                    radiusKm: radius, kind: kind, gpsSource: gps, limit: limit)
                let rows = try q.searchMedia(query)
                if rows.count >= limit { notes.append("Result reached the limit of \(limit); more rows may exist. Narrow the filters or raise limit (max \(Self.maxLimit)).") }
                return try Self.jsonResult(rows, notes: notes)
            },

            def("trip_timeline", "Trip timeline",
                "Ordered itinerary between two local dates: the places visited in capture order, each with the "
                + "distance in km from the previous stop (null for the first). Dates are 'YYYY-MM-DD' (whole days, "
                + "inclusive) or 'YYYY-MM-DDTHH:MM:SS'.",
                Schema.object([
                    "date_from": Schema.string("Start, e.g. '2025-05-01'."),
                    "date_to": Schema.string("End (inclusive), e.g. '2025-05-14'."),
                ], required: ["date_from", "date_to"])) { a in
                guard let from = try a.localDate("date_from", endOfDay: false) else { throw ToolArgumentError.missing("date_from") }
                guard let to = try a.localDate("date_to", endOfDay: true) else { throw ToolArgumentError.missing("date_to") }
                if from > to { throw ToolArgumentError("date_from (\(from)) is after date_to (\(to)).") }
                return try Self.jsonResult(try q.timeline(from: from, to: to))
            },

            def("year_summary", "Year summary",
                "Summary of one year of travel: number of places, countries (when named), total km travelled "
                + "between places in time order, busiest month (YYYY-MM), photo/video counts and number of "
                + "located media.",
                Schema.object(["year": Schema.integer("Four-digit year, e.g. 2025.")], required: ["year"])) { a in
                guard let year = try a.int("year", range: 1900...2200) else { throw ToolArgumentError.missing("year") }
                return try Self.jsonResult(try q.yearSummary(year: year))
            },

            def("get_media", "Get one media item",
                "Look up a single photo/video by its exact absolute file path (as returned by search_media) and "
                + "return its metadata together with the place it belongs to (or place: null).",
                Schema.object(["path": Schema.string("Absolute file path exactly as stored in the library.")],
                              required: ["path"])) { a in
                guard let path = try a.string("path"), !path.isEmpty else { throw ToolArgumentError.missing("path") }
                guard let detail = try q.mediaDetail(path: path) else {
                    return Self.errorResult("No media found with path '\(path)'. Use search_media to find exact paths.")
                }
                return try Self.jsonResult(detail)
            },

            def("library_status", "Library status",
                "Describe what is indexed: schema version, scanned folders (online/offline, last scan, media "
                + "counts), total media, located media, place count and last scan time. Call this first.",
                Schema.object([:])) { _ in
                try Self.jsonResult(try q.libraryStatus())
            },

            def("query_sql", "Run read-only SQL",
                "Escape hatch: run ONE read-only SELECT (or WITH ... SELECT) against the SQLite library on a "
                + "read-only connection. Read the resource travel://schema first for table and column names. "
                + "Returns {columns, rows, truncated}; values are text, NULL is null. Default limit 100, max 500.",
                Schema.object([
                    "sql": Schema.string("A single SELECT statement."),
                    "limit": Schema.integer("Max rows, default 100, maximum 500 (larger values are clamped)."),
                ], required: ["sql"])) { a in
                guard let sql = try a.string("sql"), !sql.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                else { throw ToolArgumentError.missing("sql") }
                var notes: [String] = []
                let limit = try a.limit(default: Self.defaultLimit, notes: &notes)
                let result = try q.readOnlySQL(sql, limit: limit)
                if result.truncated { notes.append("More rows exist than the limit of \(limit); add WHERE/LIMIT or raise limit (max \(Self.maxLimit)).") }
                return try Self.jsonResult(result, notes: notes)
            },
        ]
    }

    // MARK: Resources

    var resources: [Resource] {
        [Resource(name: "schema", uri: Self.schemaURI, title: "Library database schema",
                  description: "Markdown description of the SQLite schema. Read before using query_sql.",
                  mimeType: "text/markdown")]
    }

    var resourceTemplates: [Resource.Template] {
        [Resource.Template(uriTemplate: Self.placesTemplate, name: "places-by-year", title: "Places in a year",
                           description: "JSON list of places for the given year (same as list_places with year).",
                           mimeType: "application/json")]
    }

    public func readResource(uri: String) throws -> ReadResource.Result {
        if uri == Self.schemaURI {
            return .init(contents: [.text(queries.schemaDocument(), uri: uri, mimeType: "text/markdown")])
        }
        let prefix = "travel://places/"
        if uri.hasPrefix(prefix) {
            guard let year = Int(uri.dropFirst(prefix.count)), (1900...2200).contains(year) else {
                throw MCPError.invalidParams("Invalid year in '\(uri)'. Expected travel://places/{year}, e.g. travel://places/2025.")
            }
            do {
                let json = try Self.encodeJSON(try queries.listPlaces(year: year, month: nil, nameContains: nil))
                return .init(contents: [.text(json, uri: uri, mimeType: "application/json")])
            } catch {
                throw MCPError.internalError("Could not read places: \(error.localizedDescription)")
            }
        }
        throw MCPError.invalidParams("Unknown resource '\(uri)'. Available: \(Self.schemaURI), \(Self.placesTemplate).")
    }
}

// MARK: - Schema helpers

enum Schema {
    static func object(_ properties: [String: Value], required: [String] = []) -> Value {
        var o: [String: Value] = ["type": "object", "properties": .object(properties), "additionalProperties": false]
        if !required.isEmpty { o["required"] = .array(required.map { .string($0) }) }
        return .object(o)
    }
    static func integer(_ d: String) -> Value { .object(["type": "integer", "description": .string(d)]) }
    static func number(_ d: String) -> Value { .object(["type": "number", "description": .string(d)]) }
    static func string(_ d: String) -> Value { .object(["type": "string", "description": .string(d)]) }
    static func enumString(_ d: String, _ values: [String]) -> Value {
        .object(["type": "string", "description": .string(d), "enum": .array(values.map { .string($0) })])
    }
}

// MARK: - Argument parsing

struct ToolArgumentError: Error {
    let message: String
    init(_ message: String) { self.message = message }
    static func missing(_ name: String) -> ToolArgumentError { .init("Missing required argument '\(name)'.") }
}

struct ToolArguments {
    let raw: [String: Value]
    init(_ raw: [String: Value]) { self.raw = raw }

    private func value(_ key: String) -> Value? {
        guard let v = raw[key], !v.isNull else { return nil }
        return v
    }

    func string(_ key: String) throws -> String? {
        guard let v = value(key) else { return nil }
        guard let s = v.stringValue else { throw ToolArgumentError("'\(key)' must be a string.") }
        return s
    }

    func double(_ key: String, range: ClosedRange<Double>? = nil) throws -> Double? {
        guard let v = value(key) else { return nil }
        let d: Double
        switch v {
        case .int(let i): d = Double(i)
        case .double(let x): d = x
        case .string(let s): guard let x = Double(s) else { fallthrough }; d = x
        default: throw ToolArgumentError("'\(key)' must be a number.")
        }
        guard d.isFinite else { throw ToolArgumentError("'\(key)' must be a finite number.") }
        if let range, !range.contains(d) {
            throw ToolArgumentError("'\(key)' must be between \(range.lowerBound) and \(range.upperBound) (got \(d)).")
        }
        return d
    }

    func int(_ key: String, range: ClosedRange<Int>? = nil) throws -> Int? {
        guard let v = value(key) else { return nil }
        let i: Int
        switch v {
        case .int(let x): i = x
        case .double(let x) where x == x.rounded() && abs(x) < 1e15: i = Int(x)
        case .string(let s): guard let x = Int(s) else { fallthrough }; i = x
        default: throw ToolArgumentError("'\(key)' must be an integer.")
        }
        if let range, !range.contains(i) {
            throw ToolArgumentError("'\(key)' must be between \(range.lowerBound) and \(range.upperBound) (got \(i)).")
        }
        return i
    }

    /// limit with default and clamping to 1...500; clamping is reported through `notes`.
    func limit(default def: Int, notes: inout [String]) throws -> Int {
        guard let l = try int("limit") else { return def }
        if l > TravelMCPServer.maxLimit {
            notes.append("limit \(l) exceeds the maximum of \(TravelMCPServer.maxLimit); clamped to \(TravelMCPServer.maxLimit).")
            return TravelMCPServer.maxLimit
        }
        if l < 1 {
            notes.append("limit \(l) is below 1; clamped to 1.")
            return 1
        }
        return l
    }

    func enumValue<E: RawRepresentable & CaseIterable>(_ key: String) throws -> E? where E.RawValue == String {
        guard let s = try string(key) else { return nil }
        guard let e = E(rawValue: s.lowercased()) else {
            let allowed = E.allCases.map(\.rawValue).joined(separator: ", ")
            throw ToolArgumentError("'\(key)' must be one of: \(allowed) (got '\(s)').")
        }
        return e
    }

    /// Parses "YYYY-MM-DD" (start or end of that day) or "YYYY-MM-DDTHH:MM:SS" (also "HH:MM").
    func localDate(_ key: String, endOfDay: Bool) throws -> LocalDateTime? {
        guard let s = try string(key) else { return nil }
        guard let d = Self.parseLocal(s, endOfDay: endOfDay) else {
            throw ToolArgumentError("'\(key)' = '\(s)' is not a valid local date. Use 'YYYY-MM-DD' or 'YYYY-MM-DDTHH:MM:SS' (no timezone), e.g. '2025-05-03' or '2025-05-03T19:23:49'.")
        }
        return d
    }

    static func parseLocal(_ input: String, endOfDay: Bool) -> LocalDateTime? {
        let s = input.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: " ", with: "T")
        let halves = s.split(separator: "T", maxSplits: 1, omittingEmptySubsequences: false)
        let dateParts = halves[0].split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
        guard dateParts.count == 3, halves[0].count == 10, let y = dateParts[0], let m = dateParts[1], let d = dateParts[2]
        else { return nil }
        if halves.count == 1 {
            return endOfDay ? LocalDateTime(validating: y, m, d, 23, 59, 59) : LocalDateTime(validating: y, m, d, 0, 0, 0)
        }
        let t = halves[1].split(separator: ":", omittingEmptySubsequences: false).map { Int($0) }
        guard t.count == 2 || t.count == 3, !t.contains(where: { $0 == nil }) else { return nil }
        return LocalDateTime(validating: y, m, d, t[0]!, t[1]!, t.count == 3 ? t[2]! : 0)
    }
}
