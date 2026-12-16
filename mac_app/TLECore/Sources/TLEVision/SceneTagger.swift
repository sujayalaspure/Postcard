// Vision framework extras per frame: scene labels ("road", "beach"), people count, and OCR text.
// All are built into macOS, run on-device and need no model files.

import CoreGraphics
import Foundation
import TLEModels
import Vision

public struct SceneTagger: Sendable {
    /// Labels below this confidence are dropped.
    public var minConfidence: Float = 0.25
    public var maxTags = 10
    /// OCR text candidates below this confidence are dropped.
    public var ocrMinConfidence: Float = 0.4
    public var maxOCRLines = 20

    public init() {}

    public func analyse(_ image: CGImage) throws -> (people: Int, tags: [SceneTag]) {
        let classify = VNClassifyImageRequest()
        let humans = VNDetectHumanRectanglesRequest()
        humans.upperBodyOnly = false
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([classify, humans])
        return Self.extractScene(classify: classify, humans: humans,
                                 minConfidence: minConfidence, maxTags: maxTags)
    }

    public func recognizeText(_ image: CGImage) throws -> String? {
        let text = Self.makeTextRequest()
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([text])
        return Self.extractOCRText(from: text, minConfidence: ocrMinConfidence, maxLines: maxOCRLines)
    }

    public func analyseWithOCR(_ image: CGImage) throws -> (people: Int, tags: [SceneTag], ocrText: String?) {
        let classify = VNClassifyImageRequest()
        let humans = VNDetectHumanRectanglesRequest()
        humans.upperBodyOnly = false
        let text = Self.makeTextRequest()
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([classify, humans, text])
        let scene = Self.extractScene(classify: classify, humans: humans,
                                      minConfidence: minConfidence, maxTags: maxTags)
        let ocr = Self.extractOCRText(from: text, minConfidence: ocrMinConfidence, maxLines: maxOCRLines)
        return (scene.people, scene.tags, ocr)
    }

    /// Normalizes, deduplicates (case-insensitively), and joins OCR lines into compact text.
    public static func compactOCRLines(_ rawLines: [String], maxLines: Int = 20) -> String? {
        guard maxLines > 0 else { return nil }
        var seen = Set<String>()
        var kept: [String] = []
        kept.reserveCapacity(min(rawLines.count, maxLines))
        for raw in rawLines {
            let collapsed = raw
                .components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            guard !collapsed.isEmpty else { continue }
            // Drop isolated 1-character punctuation/noise artifacts.
            let hasAlnum = collapsed.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) }
            guard hasAlnum, collapsed.count >= 2 else { continue }
            if seen.insert(collapsed.lowercased()).inserted {
                kept.append(collapsed)
                if kept.count >= maxLines { break }
            }
        }
        return kept.isEmpty ? nil : kept.joined(separator: "\n")
    }

    private static func makeTextRequest() -> VNRecognizeTextRequest {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        return request
    }

    private static func extractScene(
        classify: VNClassifyImageRequest,
        humans: VNDetectHumanRectanglesRequest,
        minConfidence: Float,
        maxTags: Int
    ) -> (people: Int, tags: [SceneTag]) {
        let tags = (classify.results ?? [])
            .filter { $0.confidence >= minConfidence }
            .sorted { $0.confidence > $1.confidence }
            .prefix(maxTags)
            .map { SceneTag(label: $0.identifier, confidence: $0.confidence) }
        let people = (humans.results ?? []).filter { $0.confidence >= 0.5 }.count
        return (people, Array(tags))
    }

    private static func extractOCRText(
        from request: VNRecognizeTextRequest,
        minConfidence: Float,
        maxLines: Int
    ) -> String? {
        let rawLines: [String] = (request.results ?? []).compactMap { obs in
            guard let top = obs.topCandidates(1).first, top.confidence >= minConfidence else { return nil }
            return top.string
        }
        return compactOCRLines(rawLines, maxLines: maxLines)
    }
}
