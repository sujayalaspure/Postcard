// One file in, indexed frames out: sample → embed → drop near-duplicates → tag.

import Foundation
import TLEModels

public struct MediaAnalyzer: Sendable {
    public let model: ClipModel
    public var sampler: FrameSampler
    public var tagger: SceneTagger
    /// A video frame is kept only if its similarity to the last kept frame is below this
    /// (static shots collapse to a frame or two).
    public var duplicateThreshold: Float = 0.94

    public init(model: ClipModel, sampler: FrameSampler = FrameSampler(), tagger: SceneTagger = SceneTagger()) {
        self.model = model; self.sampler = sampler; self.tagger = tagger
    }

    public func analyse(_ file: MediaFile) async throws -> [IndexedFrame] {
        let sampled = try await sampler.frames(for: file)
        var kept: [(SampledFrame, [Float])] = []
        for frame in sampled {
            try Task.checkCancellation()
            let v = try model.embed(image: frame.image)
            if let last = kept.last?.1, EmbeddingCodec.dot(last, v) >= duplicateThreshold { continue }
            kept.append((frame, v))
        }
        return try kept.map { frame, v in
            let scene = try tagger.analyse(frame.image)
            return IndexedFrame(timeSec: frame.timeSec, people: scene.people,
                                embedding: EmbeddingCodec.encode(v), tags: scene.tags)
        }
    }
}
