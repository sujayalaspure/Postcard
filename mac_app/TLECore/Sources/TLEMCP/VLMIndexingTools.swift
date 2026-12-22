// Read-only MCP tools exposing Postcard V2 indexing status, recent pipeline activity,
// VLM story/OCR/transcript details, and all media/frame tags via `LibraryQuerying`.

import Foundation
import MCP
import TLEModels

public enum TravelMCPVLMTools {
    public static func tools(queries: any LibraryQuerying) -> [MCPToolDefinition] {
        let ro = Tool.Annotations(
            readOnlyHint: true,
            destructiveHint: false,
            idempotentHint: true,
            openWorldHint: false
        )

        func def(
            _ name: String,
            _ title: String,
            _ description: String,
            _ schema: Value,
            _ handler: @escaping @Sendable (ToolArguments) async throws -> CallTool.Result
        ) -> MCPToolDefinition {
            MCPToolDefinition(
                tool: Tool(name: name, title: title, description: description, inputSchema: schema, annotations: ro),
                handler: { raw in try await handler(ToolArguments(raw)) }
            )
        }

        return [
            def(
                "indexing_status",
                "Indexing & VLM pipeline status",
                "Complete snapshot of V2 indexing progress and what is happening: total media counts, "
                    + "visual (MobileCLIP) index counts/models/frames/errors, VLM (Qwen3-VL) story and OCR progress "
                    + "by model, audio (WhisperKit) video transcription progress, tag counts by group, FTS5 row count, "
                    + "per-folder breakdown, recent indexed items, recent errors, and persisted app indexing settings.",
                Schema.object([
                    "recent_limit": Schema.integer("Max items in recentActivity and recentErrors (default 10, max 50)."),
                ])
            ) { a in
                let recentLimit = try a.int("recent_limit", range: 1...50) ?? 10
                let status = try buildIndexingStatus(queries: queries, recentLimit: recentLimit)
                return try TravelMCPServer.jsonResult(status)
            },

            def(
                "list_tags",
                "List all tags",
                "List all tags in the library across both V2 `media_tags` (groups: keyword, action, picture, sound) "
                    + "and Vision/MobileCLIP `frame_tags`, with counts. Supports filtering by source, group, substring, "
                    + "and whether hidden media tags are included.",
                Schema.object([
                    "source": Schema.enumString("Which tag tables to return (default: all).", ["all", "media", "frame"]),
                    "group": Schema.enumString("Filter media_tags by group_kind.", MediaTagGroup.allCases.map(\.rawValue)),
                    "search": Schema.string("Case-insensitive substring filter on tag label."),
                    "include_hidden": .object(["type": "boolean", "description": "Include hidden media_tags (default false)."]),
                    "limit": Schema.integer("Max tags per source (default 100, max 500)."),
                ])
            ) { a in
                var notes: [String] = []
                let limit = try a.limit(default: 100, notes: &notes)
                let source = (try a.string("source"))?.lowercased() ?? "all"
                guard ["all", "media", "frame"].contains(source) else {
                    throw ToolArgumentError("'source' must be one of: all, media, frame (got '\(source)').")
                }
                let group: MediaTagGroup? = try a.enumValue("group")
                let search = try a.string("search")?.trimmingCharacters(in: .whitespacesAndNewlines)
                let includeHidden = boolArg(a.raw, "include_hidden") ?? false
                let result = try buildTagList(
                    queries: queries,
                    source: source,
                    group: group,
                    search: (search?.isEmpty == false) ? search : nil,
                    includeHidden: includeHidden,
                    limit: limit
                )
                if result.truncated {
                    notes.append("Results reached limit \(limit); narrow with 'search' or 'group', or raise 'limit' (max 500).")
                }
                return try TravelMCPServer.jsonResult(result, notes: notes)
            },

            def(
                "get_media_vlm",
                "Get VLM details and tags for one item",
                "Return full V2 VLM, OCR, audio transcript, visual index metadata, all media_tags, "
                    + "aggregated frame_tags, and per-frame breakdown for a single photo or video. "
                    + "Pass either 'path' (exact path) or 'media_id'.",
                Schema.object([
                    "path": Schema.string("Exact absolute file path as stored in the library."),
                    "media_id": Schema.integer("Numeric media.id from search_media/search_vlm."),
                ])
            ) { a in
                let path = try a.string("path")?.trimmingCharacters(in: .whitespacesAndNewlines)
                let mediaID = try a.int("media_id").map(Int64.init)
                guard (path?.isEmpty == false) || mediaID != nil else {
                    throw ToolArgumentError("Provide either 'path' or 'media_id'.")
                }
                guard let detail = try buildMediaVLMDetail(queries: queries, path: path, mediaID: mediaID) else {
                    let target = mediaID.map { "media_id=\($0)" } ?? "path='\(path ?? "")'"
                    return TravelMCPServer.errorResult("No media found with \(target).")
                }
                return try TravelMCPServer.jsonResult(detail)
            },

            def(
                "search_vlm",
                "Search VLM stories, OCR, transcripts, and tags",
                "Search media using V2 full-text index (`media_fts` across story_text, transcript_text, ocr_text, "
                    + "tags_text, place_name, folder_path) and/or exact tag label, tag group, kind, or story presence. "
                    + "Returns matching items with their VLM story, transcript, OCR text, tags, and indexing timestamps.",
                Schema.object([
                    "query": Schema.string("Text query searched against media_fts (all words matched)."),
                    "tag": Schema.string("Exact tag label to match in media_tags or frame_tags."),
                    "group": Schema.enumString("Filter exact 'tag' (or items having tags) to a media_tags group_kind.",
                                               MediaTagGroup.allCases.map(\.rawValue)),
                    "kind": Schema.enumString("Filter by media kind.", MediaKind.allCases.map(\.rawValue)),
                    "has_story": .object(["type": "boolean", "description": "If true, only items with non-empty story_text; if false, only items without."]),
                    "include_hidden": .object(["type": "boolean", "description": "Include hidden media items (default false)."]),
                    "limit": Schema.integer("Max results (default 50, max 500)."),
                ])
            ) { a in
                var notes: [String] = []
                let limit = try a.limit(default: 50, notes: &notes)
                let query = try a.string("query")?.trimmingCharacters(in: .whitespacesAndNewlines)
                let tag = try a.string("tag")?.trimmingCharacters(in: .whitespacesAndNewlines)
                let group: MediaTagGroup? = try a.enumValue("group")
                let kind: MediaKind? = try a.enumValue("kind")
                let hasStory = boolArg(a.raw, "has_story")
                let includeHidden = boolArg(a.raw, "include_hidden") ?? false
                let items = try buildVLMSearch(
                    queries: queries,
                    query: (query?.isEmpty == false) ? query : nil,
                    tag: (tag?.isEmpty == false) ? tag : nil,
                    group: group,
                    kind: kind,
                    hasStory: hasStory,
                    includeHidden: includeHidden,
                    limit: limit
                )
                if items.count >= limit {
                    notes.append("Result reached limit \(limit); narrow filters or raise 'limit' (max 500).")
                }
                return try TravelMCPServer.jsonResult(items, notes: notes)
            },
        ]
    }

    // MARK: - DTOs

    public struct IndexingStatus: Encodable, Sendable {
        public var schemaVersion: Int
        public var totals: MediaTotals
        public var visualIndex: VisualIndexStatus
        public var vlm: VLMStatus
        public var audio: AudioStatus
        public var tags: TagTotals
        public var ftsRows: Int
        public var byFolder: [FolderIndexingRow]
        public var recentActivity: RecentActivity
        public var recentErrors: [VisualIndexErrorRow]
        public var appSettings: [String: String]?
    }

    public struct MediaTotals: Encodable, Sendable {
        public var totalMedia: Int
        public var totalPhotos: Int
        public var totalVideos: Int
        public var locatedMedia: Int
        public var withAspectRatio: Int
        public var favorites: Int
        public var hidden: Int
    }

    public struct ModelVisualStats: Encodable, Sendable {
        public var model: String
        public var succeeded: Int
        public var failed: Int
        public var frames: Int
    }

    public struct VisualIndexStatus: Encodable, Sendable {
        public var indexedMedia: Int
        public var succeededMedia: Int
        public var failedMedia: Int
        public var pendingMedia: Int
        public var totalFrames: Int
        public var totalFrameTags: Int
        public var latestIndexedAt: String?
        public var oldestIndexedAt: String?
        public var byModel: [ModelVisualStats]
    }

    public struct ModelCount: Encodable, Sendable {
        public var model: String
        public var count: Int
    }

    public struct VLMStatus: Encodable, Sendable {
        public var indexedMedia: Int
        public var pendingMedia: Int
        public var withStory: Int
        public var storyEditedByUser: Int
        public var withOCR: Int
        public var byModel: [ModelCount]
    }

    public struct AudioStatus: Encodable, Sendable {
        public var totalVideos: Int
        public var indexedVideos: Int
        public var pendingVideos: Int
        public var withTranscript: Int
        public var latestIndexedAt: String?
        public var oldestIndexedAt: String?
    }

    public struct TagGroupStats: Encodable, Sendable {
        public var group: String
        public var tagAssignments: Int
        public var distinctLabels: Int
        public var manualCount: Int
        public var hiddenCount: Int
    }

    public struct TagTotals: Encodable, Sendable {
        public var totalMediaTags: Int
        public var manualMediaTags: Int
        public var hiddenMediaTags: Int
        public var byGroup: [TagGroupStats]
        public var totalFrameTags: Int
        public var distinctFrameTagLabels: Int
    }

    public struct FolderIndexingRow: Encodable, Sendable {
        public var path: String
        public var volumeName: String?
        public var lastScanAt: String?
        public var totalMedia: Int
        public var videos: Int
        public var visualIndexed: Int
        public var visualFailed: Int
        public var vlmIndexed: Int
        public var audioIndexed: Int
        public var withStory: Int
        public var withTags: Int
    }

    public struct RecentVisualItem: Encodable, Sendable {
        public var mediaID: Int64
        public var path: String
        public var kind: String
        public var model: String
        public var frameCount: Int
        public var error: String?
        public var indexedAt: String
    }

    public struct RecentAudioItem: Encodable, Sendable {
        public var mediaID: Int64
        public var path: String
        public var durationSec: Double?
        public var hasTranscript: Bool
        public var audioIndexedAt: String
    }

    public struct RecentActivity: Encodable, Sendable {
        public var visual: [RecentVisualItem]
        public var audio: [RecentAudioItem]
    }

    public struct VisualIndexErrorRow: Encodable, Sendable {
        public var mediaID: Int64
        public var path: String
        public var model: String
        public var error: String
        public var indexedAt: String
    }

    public struct MediaTagSummary: Encodable, Sendable {
        public var group: String
        public var label: String
        public var mediaCount: Int
        public var manualCount: Int
        public var hiddenCount: Int
    }

    public struct FrameTagSummary: Encodable, Sendable {
        public var label: String
        public var frameCount: Int
        public var mediaCount: Int
        public var avgConfidence: Double
        public var maxConfidence: Double
    }

    public struct TagListResult: Encodable, Sendable {
        public var mediaTags: [MediaTagSummary]
        public var frameTags: [FrameTagSummary]
        public var truncated: Bool
    }

    public struct FrameTagDetail: Encodable, Sendable {
        public var label: String
        public var confidence: Double
    }

    public struct FrameDetail: Encodable, Sendable {
        public var frameID: Int64
        public var timeSec: Double?
        public var people: Int
        public var tags: [FrameTagDetail]
    }

    public struct AggregatedFrameTag: Encodable, Sendable {
        public var label: String
        public var frameCount: Int
        public var maxConfidence: Double
        public var sampleTimesSec: [Double]
    }

    public struct MediaTagItem: Encodable, Sendable {
        public var group: String
        public var label: String
        public var isManual: Bool
        public var isHidden: Bool
    }

    public struct MediaVisualIndexInfo: Encodable, Sendable {
        public var model: String
        public var indexerVersion: Int
        public var frameCount: Int
        public var error: String?
        public var indexedAt: String
    }

    public struct MediaVLMDetail: Encodable, Sendable {
        public var id: Int64
        public var path: String
        public var kind: String
        public var capturedLocal: String?
        public var durationSec: Double?
        public var cameraModel: String?
        public var placeID: Int64?
        public var placeName: String?
        public var gpsSource: String?
        public var isFavorite: Bool
        public var isHidden: Bool
        public var aspect: Double?
        public var vlmModel: String?
        public var storyText: String?
        public var storyEdited: Bool
        public var ocrText: String?
        public var transcriptText: String?
        public var audioIndexedAt: String?
        public var visualIndex: MediaVisualIndexInfo?
        public var mediaTags: [MediaTagItem]
        public var tagsByGroup: [String: [String]]
        public var frameTags: [AggregatedFrameTag]
        public var frames: [FrameDetail]
    }

    public struct VLMSearchItem: Encodable, Sendable {
        public var id: Int64
        public var path: String
        public var kind: String
        public var capturedLocal: String?
        public var placeName: String?
        public var vlmModel: String?
        public var storyText: String?
        public var storyEdited: Bool
        public var ocrText: String?
        public var transcriptText: String?
        public var tags: [String: [String]]
        public var visualIndexedAt: String?
        public var audioIndexedAt: String?
    }

    // MARK: - Queries

    private static func sqlInt(_ s: String?) -> Int { s.flatMap(Int.init) ?? 0 }
    private static func sqlInt64(_ s: String?) -> Int64 { s.flatMap(Int64.init) ?? 0 }
    private static func sqlDouble(_ s: String?) -> Double? { s.flatMap(Double.init) }
    private static func sqlBool(_ s: String?) -> Bool { sqlInt(s) != 0 }
    private static func sqlEscape(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "''") + "'"
    }

    private static func boolArg(_ raw: [String: Value], _ key: String) -> Bool? {
        guard let v = raw[key], !v.isNull else { return nil }
        if case .bool(let b) = v { return b }
        return nil
    }

    private static func ftsMatchExpression(for query: String) -> String? {
        let tokens = query
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return nil }
        return tokens.map { "\"\($0)\"*" }.joined(separator: " AND ")
    }

    public static func buildIndexingStatus(queries: any LibraryQuerying, recentLimit: Int) throws -> IndexingStatus {
        let libStatus = try queries.libraryStatus()

        let totalsRes = try queries.readOnlySQL("""
            SELECT
              COUNT(*),
              COALESCE(SUM(CASE WHEN kind = 'photo' THEN 1 ELSE 0 END), 0),
              COALESCE(SUM(CASE WHEN kind = 'video' THEN 1 ELSE 0 END), 0),
              COALESCE(SUM(CASE WHEN lat IS NOT NULL AND lon IS NOT NULL THEN 1 ELSE 0 END), 0),
              COALESCE(SUM(CASE WHEN aspect IS NOT NULL AND aspect > 0 THEN 1 ELSE 0 END), 0),
              COALESCE(SUM(CASE WHEN is_favorite = 1 THEN 1 ELSE 0 END), 0),
              COALESCE(SUM(CASE WHEN is_hidden = 1 THEN 1 ELSE 0 END), 0),
              COALESCE(SUM(CASE WHEN vlm_model IS NOT NULL OR story_edited = 1 THEN 1 ELSE 0 END), 0),
              COALESCE(SUM(CASE WHEN story_text IS NOT NULL AND TRIM(story_text) != '' THEN 1 ELSE 0 END), 0),
              COALESCE(SUM(CASE WHEN story_edited = 1 THEN 1 ELSE 0 END), 0),
              COALESCE(SUM(CASE WHEN ocr_text IS NOT NULL AND TRIM(ocr_text) != '' THEN 1 ELSE 0 END), 0),
              COALESCE(SUM(CASE WHEN kind = 'video' AND audio_indexed_at IS NOT NULL THEN 1 ELSE 0 END), 0),
              COALESCE(SUM(CASE WHEN transcript_text IS NOT NULL AND TRIM(transcript_text) != '' THEN 1 ELSE 0 END), 0),
              MAX(audio_indexed_at),
              MIN(audio_indexed_at)
            FROM media
            """, limit: 1)
        let tr = totalsRes.rows.first ?? []
        let totalMedia = tr.count > 0 ? sqlInt(tr[0]) : 0
        let totalPhotos = tr.count > 1 ? sqlInt(tr[1]) : 0
        let totalVideos = tr.count > 2 ? sqlInt(tr[2]) : 0
        let locatedMedia = tr.count > 3 ? sqlInt(tr[3]) : 0
        let withAspect = tr.count > 4 ? sqlInt(tr[4]) : 0
        let favorites = tr.count > 5 ? sqlInt(tr[5]) : 0
        let hidden = tr.count > 6 ? sqlInt(tr[6]) : 0
        let vlmIndexed = tr.count > 7 ? sqlInt(tr[7]) : 0
        let withStory = tr.count > 8 ? sqlInt(tr[8]) : 0
        let storyEdited = tr.count > 9 ? sqlInt(tr[9]) : 0
        let withOCR = tr.count > 10 ? sqlInt(tr[10]) : 0
        let audioIndexed = tr.count > 11 ? sqlInt(tr[11]) : 0
        let withTranscript = tr.count > 12 ? sqlInt(tr[12]) : 0
        let audioLatest = tr.count > 13 ? tr[13] : nil
        let audioOldest = tr.count > 14 ? tr[14] : nil

        let visRes = try queries.readOnlySQL("""
            SELECT
              COUNT(*),
              COALESCE(SUM(CASE WHEN error IS NULL THEN 1 ELSE 0 END), 0),
              COALESCE(SUM(CASE WHEN error IS NOT NULL THEN 1 ELSE 0 END), 0),
              COALESCE(SUM(frame_count), 0),
              MAX(indexed_at),
              MIN(indexed_at)
            FROM visual_index
            """, limit: 1)
        let vr = visRes.rows.first ?? []
        let visIndexed = vr.count > 0 ? sqlInt(vr[0]) : 0
        let visSucceeded = vr.count > 1 ? sqlInt(vr[1]) : 0
        let visFailed = vr.count > 2 ? sqlInt(vr[2]) : 0
        let totalFrames = vr.count > 3 ? sqlInt(vr[3]) : 0
        let visLatest = vr.count > 4 ? vr[4] : nil
        let visOldest = vr.count > 5 ? vr[5] : nil

        let visByModelRes = try queries.readOnlySQL("""
            SELECT
              model,
              COALESCE(SUM(CASE WHEN error IS NULL THEN 1 ELSE 0 END), 0),
              COALESCE(SUM(CASE WHEN error IS NOT NULL THEN 1 ELSE 0 END), 0),
              COALESCE(SUM(frame_count), 0)
            FROM visual_index
            GROUP BY model
            ORDER BY COUNT(*) DESC
            """, limit: 50)
        let visByModel = visByModelRes.rows.compactMap { row -> ModelVisualStats? in
            guard row.count >= 4, let model = row[0] else { return nil }
            return ModelVisualStats(model: model, succeeded: sqlInt(row[1]), failed: sqlInt(row[2]), frames: sqlInt(row[3]))
        }

        let vlmByModelRes = try queries.readOnlySQL("""
            SELECT COALESCE(vlm_model, '(manual story edit)') AS m, COUNT(*)
            FROM media
            WHERE vlm_model IS NOT NULL OR story_edited = 1
            GROUP BY m
            ORDER BY COUNT(*) DESC
            """, limit: 50)
        let vlmByModel = vlmByModelRes.rows.compactMap { row -> ModelCount? in
            guard row.count >= 2, let m = row[0] else { return nil }
            return ModelCount(model: m, count: sqlInt(row[1]))
        }

        let frameTagTotalsRes = try queries.readOnlySQL("""
            SELECT COUNT(*), COUNT(DISTINCT label) FROM frame_tags
            """, limit: 1)
        let ft = frameTagTotalsRes.rows.first ?? []
        let totalFrameTags = ft.count > 0 ? sqlInt(ft[0]) : 0
        let distinctFrameLabels = ft.count > 1 ? sqlInt(ft[1]) : 0

        let mediaTagTotalsRes = try queries.readOnlySQL("""
            SELECT
              COUNT(*),
              COALESCE(SUM(CASE WHEN is_manual = 1 THEN 1 ELSE 0 END), 0),
              COALESCE(SUM(CASE WHEN is_hidden = 1 THEN 1 ELSE 0 END), 0)
            FROM media_tags
            """, limit: 1)
        let mt = mediaTagTotalsRes.rows.first ?? []
        let totalMediaTags = mt.count > 0 ? sqlInt(mt[0]) : 0
        let manualMediaTags = mt.count > 1 ? sqlInt(mt[1]) : 0
        let hiddenMediaTags = mt.count > 2 ? sqlInt(mt[2]) : 0

        let groupStatsRes = try queries.readOnlySQL("""
            SELECT
              group_kind,
              COUNT(*),
              COUNT(DISTINCT label),
              COALESCE(SUM(CASE WHEN is_manual = 1 THEN 1 ELSE 0 END), 0),
              COALESCE(SUM(CASE WHEN is_hidden = 1 THEN 1 ELSE 0 END), 0)
            FROM media_tags
            GROUP BY group_kind
            ORDER BY COUNT(*) DESC
            """, limit: 20)
        let byGroup = groupStatsRes.rows.compactMap { row -> TagGroupStats? in
            guard row.count >= 5, let g = row[0] else { return nil }
            return TagGroupStats(
                group: g,
                tagAssignments: sqlInt(row[1]),
                distinctLabels: sqlInt(row[2]),
                manualCount: sqlInt(row[3]),
                hiddenCount: sqlInt(row[4])
            )
        }

        let ftsRows = (try? queries.readOnlySQL("SELECT COUNT(*) FROM media_fts", limit: 1))
            .flatMap { $0.rows.first?.first ?? nil }
            .flatMap(Int.init) ?? 0

        let folderRes = try queries.readOnlySQL("""
            SELECT
              f.path,
              f.volume_name,
              f.last_scan_at,
              COUNT(m.id),
              COALESCE(SUM(CASE WHEN m.kind = 'video' THEN 1 ELSE 0 END), 0),
              COALESCE(SUM(CASE WHEN v.media_id IS NOT NULL AND v.error IS NULL THEN 1 ELSE 0 END), 0),
              COALESCE(SUM(CASE WHEN v.error IS NOT NULL THEN 1 ELSE 0 END), 0),
              COALESCE(SUM(CASE WHEN m.vlm_model IS NOT NULL OR m.story_edited = 1 THEN 1 ELSE 0 END), 0),
              COALESCE(SUM(CASE WHEN m.kind = 'video' AND m.audio_indexed_at IS NOT NULL THEN 1 ELSE 0 END), 0),
              COALESCE(SUM(CASE WHEN m.story_text IS NOT NULL AND TRIM(m.story_text) != '' THEN 1 ELSE 0 END), 0),
              COALESCE(SUM(CASE WHEN EXISTS (SELECT 1 FROM media_tags t WHERE t.media_id = m.id AND t.is_hidden = 0) THEN 1 ELSE 0 END), 0)
            FROM folders f
            LEFT JOIN media m ON m.folder_id = f.id
            LEFT JOIN visual_index v ON v.media_id = m.id
            GROUP BY f.id
            ORDER BY f.path
            """, limit: 200)
        let byFolder = folderRes.rows.compactMap { row -> FolderIndexingRow? in
            guard row.count >= 11, let path = row[0] else { return nil }
            return FolderIndexingRow(
                path: path,
                volumeName: row[1],
                lastScanAt: row[2],
                totalMedia: sqlInt(row[3]),
                videos: sqlInt(row[4]),
                visualIndexed: sqlInt(row[5]),
                visualFailed: sqlInt(row[6]),
                vlmIndexed: sqlInt(row[7]),
                audioIndexed: sqlInt(row[8]),
                withStory: sqlInt(row[9]),
                withTags: sqlInt(row[10])
            )
        }

        let recentVisRes = try queries.readOnlySQL("""
            SELECT v.media_id, m.path, m.kind, v.model, v.frame_count, v.error, v.indexed_at
            FROM visual_index v
            JOIN media m ON m.id = v.media_id
            ORDER BY v.indexed_at DESC
            LIMIT \(recentLimit)
            """, limit: recentLimit)
        let recentVis = recentVisRes.rows.compactMap { row -> RecentVisualItem? in
            guard row.count >= 7, let path = row[1], let kind = row[2], let model = row[3], let indexedAt = row[6] else { return nil }
            return RecentVisualItem(
                mediaID: sqlInt64(row[0]),
                path: path,
                kind: kind,
                model: model,
                frameCount: sqlInt(row[4]),
                error: row[5],
                indexedAt: indexedAt
            )
        }

        let recentAudRes = try queries.readOnlySQL("""
            SELECT id, path, duration_sec,
                   CASE WHEN transcript_text IS NOT NULL AND TRIM(transcript_text) != '' THEN 1 ELSE 0 END,
                   audio_indexed_at
            FROM media
            WHERE audio_indexed_at IS NOT NULL
            ORDER BY audio_indexed_at DESC
            LIMIT \(recentLimit)
            """, limit: recentLimit)
        let recentAud = recentAudRes.rows.compactMap { row -> RecentAudioItem? in
            guard row.count >= 5, let path = row[1], let indexedAt = row[4] else { return nil }
            return RecentAudioItem(
                mediaID: sqlInt64(row[0]),
                path: path,
                durationSec: sqlDouble(row[2]),
                hasTranscript: sqlBool(row[3]),
                audioIndexedAt: indexedAt
            )
        }

        let errRes = try queries.readOnlySQL("""
            SELECT v.media_id, m.path, v.model, v.error, v.indexed_at
            FROM visual_index v
            JOIN media m ON m.id = v.media_id
            WHERE v.error IS NOT NULL
            ORDER BY v.indexed_at DESC
            LIMIT \(recentLimit)
            """, limit: recentLimit)
        let errors = errRes.rows.compactMap { row -> VisualIndexErrorRow? in
            guard row.count >= 5, let path = row[1], let model = row[2], let error = row[3], let indexedAt = row[4] else { return nil }
            return VisualIndexErrorRow(
                mediaID: sqlInt64(row[0]),
                path: path,
                model: model,
                error: error,
                indexedAt: indexedAt
            )
        }

        var settingsDict: [String: String]? = nil
        if let settingsRes = try? queries.readOnlySQL(
            "SELECT key, value FROM settings WHERE key IN ('app_settings', 'scan_settings', 'mcp_allow_writes')",
            limit: 10
        ), !settingsRes.rows.isEmpty {
            var d: [String: String] = [:]
            for row in settingsRes.rows where row.count >= 2 {
                if let k = row[0], let v = row[1] { d[k] = v }
            }
            if !d.isEmpty { settingsDict = d }
        }

        return IndexingStatus(
            schemaVersion: libStatus.schemaVersion,
            totals: MediaTotals(
                totalMedia: totalMedia,
                totalPhotos: totalPhotos,
                totalVideos: totalVideos,
                locatedMedia: locatedMedia,
                withAspectRatio: withAspect,
                favorites: favorites,
                hidden: hidden
            ),
            visualIndex: VisualIndexStatus(
                indexedMedia: visIndexed,
                succeededMedia: visSucceeded,
                failedMedia: visFailed,
                pendingMedia: max(0, totalMedia - visIndexed),
                totalFrames: totalFrames,
                totalFrameTags: totalFrameTags,
                latestIndexedAt: visLatest,
                oldestIndexedAt: visOldest,
                byModel: visByModel
            ),
            vlm: VLMStatus(
                indexedMedia: vlmIndexed,
                pendingMedia: max(0, totalMedia - vlmIndexed),
                withStory: withStory,
                storyEditedByUser: storyEdited,
                withOCR: withOCR,
                byModel: vlmByModel
            ),
            audio: AudioStatus(
                totalVideos: totalVideos,
                indexedVideos: audioIndexed,
                pendingVideos: max(0, totalVideos - audioIndexed),
                withTranscript: withTranscript,
                latestIndexedAt: audioLatest,
                oldestIndexedAt: audioOldest
            ),
            tags: TagTotals(
                totalMediaTags: totalMediaTags,
                manualMediaTags: manualMediaTags,
                hiddenMediaTags: hiddenMediaTags,
                byGroup: byGroup,
                totalFrameTags: totalFrameTags,
                distinctFrameTagLabels: distinctFrameLabels
            ),
            ftsRows: ftsRows,
            byFolder: byFolder,
            recentActivity: RecentActivity(visual: recentVis, audio: recentAud),
            recentErrors: errors,
            appSettings: settingsDict
        )
    }

    public static func buildTagList(
        queries: any LibraryQuerying,
        source: String,
        group: MediaTagGroup?,
        search: String?,
        includeHidden: Bool,
        limit: Int
    ) throws -> TagListResult {
        var mediaTags: [MediaTagSummary] = []
        var frameTags: [FrameTagSummary] = []
        var truncated = false

        if source == "all" || source == "media" {
            var clauses: [String] = []
            if !includeHidden { clauses.append("is_hidden = 0") }
            if let group { clauses.append("group_kind = \(sqlEscape(group.rawValue))") }
            if let search {
                let pattern = "%" + search.lowercased().replacingOccurrences(of: "'", with: "''") + "%"
                clauses.append("LOWER(label) LIKE '\(pattern)'")
            }
            let whereSQL = clauses.isEmpty ? "" : " WHERE " + clauses.joined(separator: " AND ")
            let res = try queries.readOnlySQL("""
                SELECT
                  group_kind,
                  label,
                  COUNT(DISTINCT media_id),
                  COALESCE(SUM(CASE WHEN is_manual = 1 THEN 1 ELSE 0 END), 0),
                  COALESCE(SUM(CASE WHEN is_hidden = 1 THEN 1 ELSE 0 END), 0)
                FROM media_tags\(whereSQL)
                GROUP BY group_kind, label
                ORDER BY COUNT(DISTINCT media_id) DESC, label ASC
                LIMIT \(limit)
                """, limit: limit)
            mediaTags = res.rows.compactMap { row -> MediaTagSummary? in
                guard row.count >= 5, let g = row[0], let label = row[1] else { return nil }
                return MediaTagSummary(
                    group: g,
                    label: label,
                    mediaCount: sqlInt(row[2]),
                    manualCount: sqlInt(row[3]),
                    hiddenCount: sqlInt(row[4])
                )
            }
            if res.truncated || mediaTags.count >= limit { truncated = true }
        }

        if (source == "all" || source == "frame") && group == nil {
            var clauses: [String] = []
            if let search {
                let pattern = "%" + search.lowercased().replacingOccurrences(of: "'", with: "''") + "%"
                clauses.append("LOWER(ft.label) LIKE '\(pattern)'")
            }
            let whereSQL = clauses.isEmpty ? "" : " WHERE " + clauses.joined(separator: " AND ")
            let res = try queries.readOnlySQL("""
                SELECT
                  ft.label,
                  COUNT(*),
                  COUNT(DISTINCT f.media_id),
                  AVG(ft.confidence),
                  MAX(ft.confidence)
                FROM frame_tags ft
                JOIN media_frames f ON f.id = ft.frame_id\(whereSQL)
                GROUP BY ft.label
                ORDER BY COUNT(DISTINCT f.media_id) DESC, ft.label ASC
                LIMIT \(limit)
                """, limit: limit)
            frameTags = res.rows.compactMap { row -> FrameTagSummary? in
                guard row.count >= 5, let label = row[0] else { return nil }
                return FrameTagSummary(
                    label: label,
                    frameCount: sqlInt(row[1]),
                    mediaCount: sqlInt(row[2]),
                    avgConfidence: sqlDouble(row[3]) ?? 0,
                    maxConfidence: sqlDouble(row[4]) ?? 0
                )
            }
            if res.truncated || frameTags.count >= limit { truncated = true }
        }

        return TagListResult(mediaTags: mediaTags, frameTags: frameTags, truncated: truncated)
    }

    public static func buildMediaVLMDetail(
        queries: any LibraryQuerying,
        path: String?,
        mediaID: Int64?
    ) throws -> MediaVLMDetail? {
        let whereSQL: String
        if let mediaID {
            whereSQL = "m.id = \(mediaID)"
        } else if let path {
            whereSQL = "m.path = \(sqlEscape(path))"
        } else {
            return nil
        }

        let res = try queries.readOnlySQL("""
            SELECT
              m.id, m.path, m.kind, m.captured_local, m.duration_sec, m.camera_model,
              m.place_id, p.name, m.gps_source, m.is_favorite, m.is_hidden, m.aspect,
              m.vlm_model, m.story_text, m.story_edited, m.ocr_text, m.transcript_text, m.audio_indexed_at,
              v.model, v.indexer_version, v.frame_count, v.error, v.indexed_at
            FROM media m
            LEFT JOIN places p ON p.id = m.place_id
            LEFT JOIN visual_index v ON v.media_id = m.id
            WHERE \(whereSQL)
            LIMIT 1
            """, limit: 1)
        guard let row = res.rows.first, row.count >= 23, let idStr = row[0], let id = Int64(idStr),
              let itemPath = row[1], let kind = row[2] else {
            return nil
        }

        let visInfo: MediaVisualIndexInfo?
        if let vModel = row[18], let vIndexedAt = row[22] {
            visInfo = MediaVisualIndexInfo(
                model: vModel,
                indexerVersion: sqlInt(row[19]),
                frameCount: sqlInt(row[20]),
                error: row[21],
                indexedAt: vIndexedAt
            )
        } else {
            visInfo = nil
        }

        let tagsRes = try queries.readOnlySQL("""
            SELECT group_kind, label, is_manual, is_hidden
            FROM media_tags
            WHERE media_id = \(id)
            ORDER BY group_kind, label
            """, limit: 500)
        var mediaTags: [MediaTagItem] = []
        var tagsByGroup: [String: [String]] = [:]
        for tr in tagsRes.rows where tr.count >= 4 {
            guard let g = tr[0], let label = tr[1] else { continue }
            let isManual = sqlBool(tr[2])
            let isHidden = sqlBool(tr[3])
            mediaTags.append(MediaTagItem(group: g, label: label, isManual: isManual, isHidden: isHidden))
            if !isHidden {
                tagsByGroup[g, default: []].append(label)
            }
        }

        let framesRes = try queries.readOnlySQL("""
            SELECT id, time_sec, people
            FROM media_frames
            WHERE media_id = \(id)
            ORDER BY COALESCE(time_sec, 0), id
            LIMIT 50
            """, limit: 50)
        var frameMeta: [(id: Int64, timeSec: Double?, people: Int)] = []
        for fr in framesRes.rows where fr.count >= 3 {
            frameMeta.append((id: sqlInt64(fr[0]), timeSec: sqlDouble(fr[1]), people: sqlInt(fr[2])))
        }

        var tagsByFrameID: [Int64: [FrameTagDetail]] = [:]
        var agg: [String: (count: Int, maxConf: Double, times: [Double])] = [:]
        if !frameMeta.isEmpty {
            let fids = frameMeta.map { String($0.id) }.joined(separator: ",")
            let ftRes = try queries.readOnlySQL("""
                SELECT ft.frame_id, ft.label, ft.confidence, f.time_sec
                FROM frame_tags ft
                JOIN media_frames f ON f.id = ft.frame_id
                WHERE ft.frame_id IN (\(fids))
                ORDER BY ft.confidence DESC, ft.label ASC
                """, limit: 500)
            for ftr in ftRes.rows where ftr.count >= 4 {
                guard let label = ftr[1] else { continue }
                let fid = sqlInt64(ftr[0])
                let conf = sqlDouble(ftr[2]) ?? 0
                let timeSec = sqlDouble(ftr[3])
                tagsByFrameID[fid, default: []].append(FrameTagDetail(label: label, confidence: conf))
                var entry = agg[label] ?? (0, 0, [])
                entry.count += 1
                entry.maxConf = max(entry.maxConf, conf)
                if let t = timeSec, entry.times.count < 5 { entry.times.append(t) }
                agg[label] = entry
            }
        }

        let frameTags = agg.map { label, v in
            AggregatedFrameTag(label: label, frameCount: v.count, maxConfidence: v.maxConf, sampleTimesSec: v.times)
        }.sorted {
            if $0.maxConfidence != $1.maxConfidence { return $0.maxConfidence > $1.maxConfidence }
            return $0.label < $1.label
        }

        let frames = frameMeta.map { fm in
            FrameDetail(frameID: fm.id, timeSec: fm.timeSec, people: fm.people, tags: tagsByFrameID[fm.id] ?? [])
        }

        return MediaVLMDetail(
            id: id,
            path: itemPath,
            kind: kind,
            capturedLocal: row[3],
            durationSec: sqlDouble(row[4]),
            cameraModel: row[5],
            placeID: row[6].flatMap(Int64.init),
            placeName: row[7],
            gpsSource: row[8],
            isFavorite: sqlBool(row[9]),
            isHidden: sqlBool(row[10]),
            aspect: sqlDouble(row[11]),
            vlmModel: row[12],
            storyText: row[13],
            storyEdited: sqlBool(row[14]),
            ocrText: row[15],
            transcriptText: row[16],
            audioIndexedAt: row[17],
            visualIndex: visInfo,
            mediaTags: mediaTags,
            tagsByGroup: tagsByGroup,
            frameTags: frameTags,
            frames: frames
        )
    }

    public static func buildVLMSearch(
        queries: any LibraryQuerying,
        query: String?,
        tag: String?,
        group: MediaTagGroup?,
        kind: MediaKind?,
        hasStory: Bool?,
        includeHidden: Bool,
        limit: Int
    ) throws -> [VLMSearchItem] {
        var joins: [String] = ["LEFT JOIN places p ON p.id = m.place_id", "LEFT JOIN visual_index v ON v.media_id = m.id"]
        var clauses: [String] = []
        var orderSQL = "COALESCE(m.captured_local, '') DESC, m.id DESC"

        if let query, let matchExpr = ftsMatchExpression(for: query) {
            joins.append("JOIN media_fts fts ON fts.rowid = m.id")
            clauses.append("media_fts MATCH \(sqlEscape(matchExpr))")
            orderSQL = "bm25(media_fts), COALESCE(m.captured_local, '') DESC"
        }
        if !includeHidden {
            clauses.append("m.is_hidden = 0")
        }
        if let kind {
            clauses.append("m.kind = \(sqlEscape(kind.rawValue))")
        }
        if let hasStory {
            clauses.append(hasStory
                ? "(m.story_text IS NOT NULL AND TRIM(m.story_text) != '')"
                : "(m.story_text IS NULL OR TRIM(m.story_text) = '')")
        }
        if let tag {
            let escapedTag = sqlEscape(tag)
            if let group {
                clauses.append("""
                    EXISTS (SELECT 1 FROM media_tags t
                            WHERE t.media_id = m.id AND t.is_hidden = 0
                              AND t.group_kind = \(sqlEscape(group.rawValue))
                              AND LOWER(t.label) = LOWER(\(escapedTag)))
                    """)
            } else {
                clauses.append("""
                    (EXISTS (SELECT 1 FROM media_tags t
                             WHERE t.media_id = m.id AND t.is_hidden = 0 AND LOWER(t.label) = LOWER(\(escapedTag)))
                     OR EXISTS (SELECT 1 FROM media_frames mf JOIN frame_tags ft ON ft.frame_id = mf.id
                                WHERE mf.media_id = m.id AND LOWER(ft.label) = LOWER(\(escapedTag))))
                    """)
            }
        } else if let group {
            clauses.append("""
                EXISTS (SELECT 1 FROM media_tags t
                        WHERE t.media_id = m.id AND t.is_hidden = 0 AND t.group_kind = \(sqlEscape(group.rawValue)))
                """)
        }

        let whereSQL = clauses.isEmpty ? "" : " WHERE " + clauses.joined(separator: " AND ")
        let res = try queries.readOnlySQL("""
            SELECT
              m.id, m.path, m.kind, m.captured_local, p.name,
              m.vlm_model, m.story_text, m.story_edited, m.ocr_text, m.transcript_text,
              v.indexed_at, m.audio_indexed_at
            FROM media m
            \(joins.joined(separator: "\n"))
            \(whereSQL)
            ORDER BY \(orderSQL)
            LIMIT \(limit)
            """, limit: limit)

        var items: [VLMSearchItem] = []
        var ids: [Int64] = []
        items.reserveCapacity(res.rows.count)
        ids.reserveCapacity(res.rows.count)

        for row in res.rows where row.count >= 12 {
            guard let idStr = row[0], let id = Int64(idStr), let path = row[1], let kindStr = row[2] else { continue }
            ids.append(id)
            items.append(VLMSearchItem(
                id: id,
                path: path,
                kind: kindStr,
                capturedLocal: row[3],
                placeName: row[4],
                vlmModel: row[5],
                storyText: row[6],
                storyEdited: sqlBool(row[7]),
                ocrText: row[8],
                transcriptText: row[9],
                tags: [:],
                visualIndexedAt: row[10],
                audioIndexedAt: row[11]
            ))
        }

        if !ids.isEmpty {
            var map: [Int64: [String: [String]]] = [:]
            for start in stride(from: 0, to: ids.count, by: 25) {
                let slice = ids[start..<min(start + 25, ids.count)]
                let idList = slice.map(String.init).joined(separator: ",")
                if let tagRes = try? queries.readOnlySQL("""
                    SELECT media_id, group_kind, label
                    FROM media_tags
                    WHERE media_id IN (\(idList)) AND is_hidden = 0
                    ORDER BY group_kind, label
                    """, limit: 1000) {
                    for tr in tagRes.rows where tr.count >= 3 {
                        guard let mid = tr[0].flatMap(Int64.init), let g = tr[1], let l = tr[2] else { continue }
                        map[mid, default: [:]][g, default: []].append(l)
                    }
                }
            }
            for idx in items.indices {
                items[idx].tags = map[items[idx].id] ?? [:]
            }
        }

        return items
    }
}
