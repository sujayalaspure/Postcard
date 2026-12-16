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
        try await analyseDetailed(file).frames
    }

    public func analyseDetailed(_ file: MediaFile) async throws -> (frames: [IndexedFrame], ocrText: String?) {
        var lastEmbedding: [Float]?
        var out: [IndexedFrame] = []
        var ocrLines: [String] = []
        try await sampler.streamFrames(for: file) { frame in
            try Task.checkCancellation()
            let v = try model.embed(image: frame.image)
            if let last = lastEmbedding, EmbeddingCodec.dot(last, v) >= duplicateThreshold { return }
            lastEmbedding = v
            let scene = try tagger.analyseWithOCR(frame.image)
            if let ocr = scene.ocrText {
                ocrLines.append(contentsOf: ocr.components(separatedBy: .newlines))
            }
            out.append(IndexedFrame(timeSec: frame.timeSec, people: scene.people,
                                    embedding: EmbeddingCodec.encode(v), tags: scene.tags))
        }
        return (out, SceneTagger.compactOCRLines(ocrLines, maxLines: tagger.maxOCRLines))
    }
}
