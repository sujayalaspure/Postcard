// Finds faces with Vision and turns each into an AuraFace embedding: two photos of the same
// person give similar vectors.

import CoreGraphics
import CoreML
import CryptoKit
import Foundation
import Vision

public struct DetectedFace: Sendable {
    /// Normalized to the image, origin top-left.
    public var box: CGRect
    public var embedding: [Float]
}

public final class FaceModel: @unchecked Sendable {
    // MLModel predictions are thread-safe; the class holds no other state.
    private let model: MLModel
    private static let side = 112
    /// Smaller faces have too few pixels to recognise.
    private static let minFacePixels: CGFloat = 40

    public init(package: URL = FaceModelFiles.package) throws {
        model = try MLModel(contentsOf: try ClipModel.compiled(package))
    }

    public func faces(in image: CGImage) throws -> [DetectedFace] {
        let request = VNDetectFaceLandmarksRequest()
        try VNImageRequestHandler(cgImage: image).perform([request])
        let size = CGSize(width: image.width, height: image.height)
        return try (request.results ?? []).compactMap { face in
            let b = face.boundingBox
            guard b.width * size.width >= Self.minFacePixels, let points = Self.keyPoints(face, imageSize: size) else { return nil }
            return DetectedFace(box: CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height),
                                embedding: try embed(image, points: points))
        }
    }

    /// Eyes, nose tip and mouth corners in pixels, origin top-left, ordered left to right as seen.
    private static func keyPoints(_ face: VNFaceObservation, imageSize: CGSize) -> [CGPoint]? {
        guard let marks = face.landmarks, let left = marks.leftEye, let right = marks.rightEye,
              let nose = marks.nose, let lips = marks.outerLips else { return nil }
        func points(_ r: VNFaceLandmarkRegion2D) -> [CGPoint] {
            r.pointsInImage(imageSize: imageSize).map { CGPoint(x: $0.x, y: imageSize.height - $0.y) }
        }
        func center(_ p: [CGPoint]) -> CGPoint {
            CGPoint(x: p.map(\.x).reduce(0, +) / CGFloat(p.count), y: p.map(\.y).reduce(0, +) / CGFloat(p.count))
        }
        let nosePoints = points(nose), lipPoints = points(lips)
        guard left.pointCount > 0, right.pointCount > 0,
              let noseTop = nosePoints.map(\.y).min(), let noseBottom = nosePoints.map(\.y).max(),
              let mouthLeft = lipPoints.min(by: { $0.x < $1.x }), let mouthRight = lipPoints.max(by: { $0.x < $1.x }) else { return nil }
        let eyes = [center(points(left)), center(points(right))].sorted { $0.x < $1.x }
        // The tip sits a little above the lowest nose point.
        let tip = CGPoint(x: center(nosePoints).x, y: noseBottom - (noseBottom - noseTop) * 0.15)
        return [eyes[0], eyes[1], tip, mouthLeft, mouthRight]
    }

    /// Where the model expects the five points in its 112×112 input (the standard ArcFace layout).
    static let template = [CGPoint(x: 38.2946, y: 51.6963), CGPoint(x: 73.5318, y: 51.5014), CGPoint(x: 56.0252, y: 71.7366),
                           CGPoint(x: 41.5493, y: 92.3655), CGPoint(x: 70.7299, y: 92.2041)]

    /// Least-squares rotation + uniform scale + shift taking `source` onto `target`.
    static func similarity(from source: [CGPoint], to target: [CGPoint]) -> CGAffineTransform? {
        let n = CGFloat(source.count)
        func mean(_ p: [CGPoint]) -> CGPoint { CGPoint(x: p.map(\.x).reduce(0, +) / n, y: p.map(\.y).reduce(0, +) / n) }
        let ms = mean(source), mt = mean(target)
        var a: CGFloat = 0, b: CGFloat = 0, spread: CGFloat = 0
        for (s, t) in zip(source, target) {
            let sx = s.x - ms.x, sy = s.y - ms.y, tx = t.x - mt.x, ty = t.y - mt.y
            a += sx * tx + sy * ty
            b += sx * ty - sy * tx
            spread += sx * sx + sy * sy
        }
        guard spread > 0 else { return nil }
        a /= spread; b /= spread
        return CGAffineTransform(a: a, b: b, c: -b, d: a, tx: mt.x - a * ms.x + b * ms.y, ty: mt.y - b * ms.x - a * ms.y)
    }

    private func embed(_ image: CGImage, points: [CGPoint]) throws -> [Float] {
        let side = Self.side
        guard let align = Self.similarity(from: points, to: Self.template),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw ClipModelError.badOutput("could not align face") }
        context.interpolationQuality = .high
        // CGContext's origin is bottom-left; flip both sides so `align` works in top-left pixels.
        context.translateBy(x: 0, y: CGFloat(side)); context.scaleBy(x: 1, y: -1)
        context.concatenate(align)
        context.translateBy(x: 0, y: CGFloat(image.height)); context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))

        let input = try MLMultiArray(shape: [1, 3, NSNumber(value: side), NSNumber(value: side)], dataType: .float32)
        let pixels = context.data!.assumingMemoryBound(to: UInt8.self)
        let values = input.dataPointer.assumingMemoryBound(to: Float.self)
        let count = side * side
        for i in 0..<count {
            for channel in 0..<3 { values[channel * count + i] = Float(pixels[i * 4 + channel]) / 127.5 - 1 }
        }
        let output = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["data": input]))
        return try ClipModel.vector(from: output)
    }
}

/// The AuraFace download: https://huggingface.co/TechnoThinker/visuals-models-open (Apache 2.0).
public enum FaceModelFiles {
    static let source = URL(string: "https://huggingface.co/TechnoThinker/visuals-models-open/resolve/088be66b0bd93bc60d3432bd3da1324d3ce89042/auraface_v1.mlpackage")!
    static let files: [(path: String, sha256: String)] = [
        ("Manifest.json", "0ccb49f4d04b75aee1d311ed381a70bcf6b42a66e38c0d82078f6384873d7827"),
        ("Data/com.apple.CoreML/model.mlmodel", "93d1732b646f0449aedd6bf59c46093720a2d44ae3fbe7dd9e4a3ab74c2931ad"),
        ("Data/com.apple.CoreML/weights/weight.bin", "f762c464d5a7de1b4245bf123e7607c831c10a89561b5ef926078fbe147b58de"),
    ]
    public static let downloadBytes: Int64 = 130_618_780

    public static var package: URL {
        PostcardModelManager.defaultAppSupportModelsRoot().appendingPathComponent("Face/auraface_v1.mlpackage", isDirectory: true)
    }

    public static var isInstalled: Bool { FileManager.default.fileExists(atPath: package.path) }

    /// Downloads the pinned model, checks every file, then moves it into place, so a half-finished
    /// or altered download is never used. `progress` is 0...1.
    public static func download(to package: URL = FaceModelFiles.package, progress: @escaping @Sendable (Double) -> Void) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: package.deletingLastPathComponent(), withIntermediateDirectories: true)
        let partial = package.appendingPathExtension("download")
        try? fm.removeItem(at: partial)
        defer { try? fm.removeItem(at: partial) }
        for file in files {
            let isWeights = file.path.hasSuffix(".bin")
            let (temp, response) = try await URLSession.shared.download(
                from: source.appendingPathComponent(file.path), delegate: isWeights ? DownloadProgress(progress) : nil)
            defer { try? fm.removeItem(at: temp) }
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            let digest = SHA256.hash(data: try Data(contentsOf: temp, options: .mappedIfSafe))
            guard digest.map({ String(format: "%02x", $0) }).joined() == file.sha256 else {
                throw LocalAIModelError.loadFailed("The downloaded face model did not match its checksum.")
            }
            let target = partial.appendingPathComponent(file.path)
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(at: temp, to: target)
        }
        try? fm.removeItem(at: package)
        try fm.moveItem(at: partial, to: package)
    }
}

private final class DownloadProgress: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let report: @Sendable (Double) -> Void
    private var observation: NSKeyValueObservation?
    init(_ report: @escaping @Sendable (Double) -> Void) { self.report = report }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        observation = task.progress.observe(\.fractionCompleted) { [report] progress, _ in report(progress.fractionCompleted) }
    }
}
