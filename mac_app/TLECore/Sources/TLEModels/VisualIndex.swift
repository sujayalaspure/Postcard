// Value types shared by the visual index (TLEVision computes them, TLEStore persists them).

import Foundation

/// Bump when the frame sampling, tagging or embedding pipeline changes in a way that makes old
/// index rows worth recomputing. Rows with an older version are re-indexed on the next run.
public let currentVisualIndexerVersion = 1

/// One scene label from Vision's image classifier, e.g. `road` at 0.62.
public struct SceneTag: Codable, Sendable, Hashable {
    public var label: String
    public var confidence: Float

    public init(label: String, confidence: Float) {
        self.label = label; self.confidence = confidence
    }
}

/// One analysed frame of a photo (a single frame, `timeSec == nil`) or a video.
public struct IndexedFrame: Sendable, Hashable {
    /// Seconds from the start of the video; nil for photos.
    public var timeSec: Double?
    /// Number of people Vision detected in the frame.
    public var people: Int
    /// L2-normalised image embedding, packed as little-endian float16 (see `EmbeddingCodec`).
    public var embedding: Data
    public var tags: [SceneTag]

    public init(timeSec: Double?, people: Int, embedding: Data, tags: [SceneTag]) {
        self.timeSec = timeSec; self.people = people; self.embedding = embedding; self.tags = tags
    }
}

/// A media row that needs (re-)indexing.
public struct VisualIndexCandidate: Sendable, Hashable {
    public var mediaID: Int64
    public var file: MediaFile

    public init(mediaID: Int64, file: MediaFile) {
        self.mediaID = mediaID; self.file = file
    }
}

/// All stored frame embeddings of one model, in one contiguous buffer, for brute-force search.
public struct FrameEmbeddings: Sendable {
    public var dimension: Int
    public var frameIDs: [Int64]
    public var mediaIDs: [Int64]
    public var times: [Double?]
    public var people: [Int]
    /// `frameIDs.count × dimension` float16 values, row-major.
    public var packed: Data

    public var count: Int { frameIDs.count }

    public init(dimension: Int, frameIDs: [Int64], mediaIDs: [Int64], times: [Double?], people: [Int], packed: Data) {
        self.dimension = dimension; self.frameIDs = frameIDs; self.mediaIDs = mediaIDs
        self.times = times; self.people = people; self.packed = packed
    }
}

/// What a search result needs to show about a media file.
public struct MediaInfo: Sendable, Hashable {
    public var id: Int64
    public var path: String
    public var kind: MediaKind
    public var captured: LocalDateTime?
    public var placeID: Int64?
    public var placeName: String?

    public init(id: Int64, path: String, kind: MediaKind, captured: LocalDateTime?, placeID: Int64? = nil, placeName: String?) {
        self.id = id; self.path = path; self.kind = kind; self.captured = captured
        self.placeID = placeID; self.placeName = placeName
    }
}

/// Counts for the whole visual index.
public struct VisualIndexStatus: Sendable, Hashable {
    public var indexedMedia: Int
    public var failedMedia: Int
    public var frames: Int
    public var pendingMedia: Int

    public init(indexedMedia: Int, failedMedia: Int, frames: Int, pendingMedia: Int) {
        self.indexedMedia = indexedMedia; self.failedMedia = failedMedia; self.frames = frames
        self.pendingMedia = pendingMedia
    }
}
