// Value types for Postcard V2 hybrid full-text + vector similarity search.

import Foundation

public enum HybridSearchMatchReason: String, Codable, Sendable, Hashable, CaseIterable {
    case text
    case visual
    case hybrid
}

public struct HybridSearchHit: Codable, Sendable, Hashable, Identifiable {
    public var mediaID: Int64
    public var score: Double
    public var matchedMoments: [Double]
    public var matchReason: HybridSearchMatchReason

    public var id: Int64 { mediaID }

    public init(
        mediaID: Int64,
        score: Double,
        matchedMoments: [Double] = [],
        matchReason: HybridSearchMatchReason
    ) {
        self.mediaID = mediaID
        self.score = score
        self.matchedMoments = matchedMoments
        self.matchReason = matchReason
    }
}
