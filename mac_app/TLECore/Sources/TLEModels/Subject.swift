// The user and the things they own, found in photos by comparing faces or object crops.

import Foundation

public enum SubjectKind: String, Sendable, Hashable {
    case me
    case thing

    public var regionKind: RegionKind { self == .me ? .face : .object }
}

/// What a scanned part of a photo is; the two kinds use different models, so they never mix.
public enum RegionKind: String, Sendable, Hashable {
    case face
    case object

    /// Similarity from which a region counts as the subject. Measured on real travel photos: at 0.4
    /// no two different people matched; bike photos scored above 0.65 and most others below.
    public var matchThreshold: Float { self == .face ? 0.4 : 0.65 }
}

public enum SubjectMediaState: String, Sendable, Hashable, CaseIterable {
    case example, match, confirmed, suggested, rejected

    /// States in which the subject is considered to be in the photo.
    public static let found: [SubjectMediaState] = [.example, .match, .confirmed]
    public static let foundSQL = found.map { "'\($0.rawValue)'" }.joined(separator: ",")
}

public struct Subject: Sendable, Hashable, Identifiable {
    public var id: Int64
    public var kind: SubjectKind
    public var name: String
    public var examples: [SubjectMedia]
    public var foundCount: Int
    public var suggestedCount: Int

    /// What filters and dialogs call it.
    public var displayName: String { kind == .me ? "Me" : name.isEmpty ? "Unnamed thing" : name }

    public init(id: Int64, kind: SubjectKind, name: String, examples: [SubjectMedia], foundCount: Int, suggestedCount: Int) {
        self.id = id; self.kind = kind; self.name = name; self.examples = examples
        self.foundCount = foundCount; self.suggestedCount = suggestedCount
    }
}

public struct SubjectMedia: Sendable, Hashable, Identifiable {
    public var mediaID: Int64
    public var path: String
    public var state: SubjectMediaState
    public var id: Int64 { mediaID }

    public init(mediaID: Int64, path: String, state: SubjectMediaState) {
        self.mediaID = mediaID; self.path = path; self.state = state
    }
}
