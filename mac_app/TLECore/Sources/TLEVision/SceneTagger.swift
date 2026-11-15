// Vision framework extras per frame: scene labels ("road", "beach") and a people count.
// Both are built into macOS, run on-device and need no model files.

import CoreGraphics
import Foundation
import TLEModels
import Vision

public struct SceneTagger: Sendable {
    /// Labels below this confidence are dropped.
    public var minConfidence: Float = 0.25
    public var maxTags = 10

    public init() {}

    public func analyse(_ image: CGImage) throws -> (people: Int, tags: [SceneTag]) {
        let classify = VNClassifyImageRequest()
        let humans = VNDetectHumanRectanglesRequest()
        humans.upperBodyOnly = false
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([classify, humans])

        let tags = (classify.results ?? [])
            .filter { $0.confidence >= minConfidence }
            .sorted { $0.confidence > $1.confidence }
            .prefix(maxTags)
            .map { SceneTag(label: $0.identifier, confidence: $0.confidence) }
        let people = (humans.results ?? []).filter { $0.confidence >= 0.5 }.count
        return (people, Array(tags))
    }
}
