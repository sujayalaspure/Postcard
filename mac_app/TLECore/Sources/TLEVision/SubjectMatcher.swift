// Object crops for "your things", and the yes/no comparison shared by faces and things.

import CoreGraphics
import Foundation
import TLEModels
import Vision

public enum SubjectMatcher {
    /// Longest side photos are decoded at: enough for small faces, cheap to hold.
    public static let imagePixels = 1600

    /// Decodes a photo the way scans and tagging see it.
    public static func loadPhoto(_ file: MediaFile) async throws -> CGImage {
        var options = FrameSamplerOptions()
        options.maxPixelSize = imagePixels
        guard let frame = try await FrameSampler(options: options).frames(for: file).first else { throw FrameSamplerError.unreadableImage }
        return frame.image
    }

    /// Embeddings of the parts of a photo that could hold a thing: all of it, what stands out,
    /// and a 3×3 grid of overlapping tiles for small ones.
    public static func objectEmbeddings(in image: CGImage, model: ClipModel) throws -> [[Float]] {
        let request = VNGenerateObjectnessBasedSaliencyImageRequest()
        try VNImageRequestHandler(cgImage: image).perform([request])
        var boxes = [CGRect(x: 0, y: 0, width: 1, height: 1)]
        for object in request.results?.first?.salientObjects ?? [] {
            let b = object.boundingBox
            if b.width > 0.05 && b.height > 0.05 { boxes.append(CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height)) }
        }
        for x in [0, 0.325, 0.65] {
            for y in [0, 0.325, 0.65] { boxes.append(CGRect(x: x, y: y, width: 0.35, height: 0.35)) }
        }
        return try boxes.compactMap { try objectEmbedding(in: image, box: $0, model: model) }
    }

    /// `box` is normalized, origin top-left. Nil when it covers no pixels.
    public static func objectEmbedding(in image: CGImage, box: CGRect, model: ClipModel) throws -> [Float]? {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        guard let crop = image.cropping(to: CGRect(x: box.minX * w, y: box.minY * h, width: box.width * w, height: box.height * h)) else { return nil }
        return try model.embed(image: crop, wholeImage: true)
    }

    /// Similarity to the closest "yes" embedding, or nil when it is too low or a "no" is closer.
    public static func score(_ region: [Float], yes: [[Float]], no: [[Float]], threshold: Float) -> Float? {
        func closest(_ list: [[Float]]) -> Float { list.map { EmbeddingCodec.dot(region, $0) }.max() ?? -1 }
        let s = closest(yes)
        return s >= threshold && s > closest(no) ? s : nil
    }
}
