// find_moments: natural-language search inside photos and videos, for agents.
//
// Registered by the host (`tle mcp`) when the MobileCLIP model files are available. The search
// itself is injected, so this target doesn't depend on Core ML / TLEVision.

import Foundation
import MCP
import TLEModels

public enum TravelMCPVisualTools {
    public struct Request: Sendable {
        public var query: String
        public var limit: Int
        public var kind: MediaKind?
        public var from: String?
        public var to: String?
        public var personOnly: Bool
    }

    public struct Hit: Encodable, Sendable {
        public var path: String
        public var kind: String
        public var score: Float
        /// Best-matching second of a video (null for photos).
        public var timeSec: Double?
        public var moments: [Double]
        public var captured: String?
        public var placeId: Int64?
        public var placeName: String?
        public var people: Int
        public var tags: [String]

        public init(path: String, kind: String, score: Float, timeSec: Double?, moments: [Double], captured: String?,
                    placeId: Int64?, placeName: String?, people: Int, tags: [String]) {
            self.path = path; self.kind = kind; self.score = score; self.timeSec = timeSec; self.moments = moments
            self.captured = captured; self.placeId = placeId; self.placeName = placeName; self.people = people; self.tags = tags
        }
    }

    public static func tools(search: @escaping @Sendable (Request) async throws -> [Hit]) -> [MCPToolDefinition] {
        let tool = Tool(
            name: "find_moments", title: "Find photos and video moments by what's in them",
            description: "Natural-language search over the CONTENT of photos and video frames (on-device MobileCLIP "
                + "embeddings), e.g. 'person standing on a road', 'sunset over the sea', 'temple ruins', 'cow at night'. "
                + "Returns files ranked by similarity (score ~0.2-0.35 is a good match, below ~0.16 is noise), with the "
                + "best-matching second for videos. Describe the scene in plain English; put dates and places in the "
                + "filters, not the query. Queries that mention a person only match frames where someone was detected. "
                + "Only media already indexed by the app (or `tle index`) are searched.",
            inputSchema: Schema.object([
                "query": Schema.string("What should be visible, e.g. 'me standing on a road'."),
                "limit": Schema.integer("Max results (default 20, max 100)."),
                "kind": Schema.enumString("Only photos or only videos.", MediaKind.allCases.map(\.rawValue)),
                "from": Schema.string("Captured on or after (local date, YYYY-MM-DD)."),
                "to": Schema.string("Captured on or before (local date, YYYY-MM-DD)."),
                "person": .object(["type": "boolean", "description": "Only frames with a detected person."]),
            ], required: ["query"]),
            annotations: Tool.Annotations(readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false))

        return [MCPToolDefinition(tool: tool) { raw in
            let a = ToolArguments(raw)
            guard let query = try a.string("query")?.trimmingCharacters(in: .whitespacesAndNewlines), !query.isEmpty else {
                throw ToolArgumentError.missing("query")
            }
            let limit = try a.int("limit", range: 1...100) ?? 20
            let kind: MediaKind? = try a.enumValue("kind")
            let person: Bool = if case .bool(let b)? = raw["person"] { b } else { false }
            let hits = try await search(Request(query: query, limit: limit, kind: kind, from: try a.string("from"),
                                                to: try a.string("to"), personOnly: person))
            var notes: [String] = []
            if hits.isEmpty { notes.append("No matches. The visual index may not cover these files yet (the app indexes after each scan).") }
            return try TravelMCPServer.jsonResult(hits, notes: notes)
        }]
    }
}
