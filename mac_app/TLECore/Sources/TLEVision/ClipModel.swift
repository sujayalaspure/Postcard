// MobileCLIP image + text encoders (Core ML), running on the Neural Engine where possible.
//
// The models put images and text into the same 512-dimensional space: a photo of a road and the
// text "standing on a road" end up close together, so search is a dot product.

import CoreGraphics
import CoreML
import Foundation
import Vision

public enum ClipModelError: Error, Sendable, CustomStringConvertible {
    case modelsNotFound([String])
    case badOutput(String)

    public var description: String {
        switch self {
        case .modelsNotFound(let tried):
            "MobileCLIP models not found. Looked in:\n  " + tried.joined(separator: "\n  ")
                + "\nDownload them into mac_app/Models (see mac_app/Models/README.md) or pass --models."
        case .badOutput(let what): "Unexpected model output: \(what)"
        }
    }
}

/// Where the model files live and which variant to use.
public struct ClipModelFiles: Sendable, Hashable {
    public static let defaultVariant = "s0"
    public static let v2Variant = "mobileclip2-s2"
    public static let preferredVariants = [v2Variant, defaultVariant]
    public var directory: URL
    public var variant: String

    public init(directory: URL, variant: String = ClipModelFiles.defaultVariant) {
        self.directory = directory; self.variant = variant
    }

    private var isV2S2: Bool {
        variant == Self.v2Variant || variant == "mobileclip2_s2"
    }

    /// Stored with every index row, so switching variants re-indexes instead of mixing spaces.
    public var modelID: String {
        isV2S2 ? Self.v2Variant : "mobileclip-\(variant)"
    }

    public var imageModel: URL {
        let filename = isV2S2 ? "mobileclip2_s2_image.mlpackage" : "mobileclip_\(variant)_image.mlpackage"
        return directory.appendingPathComponent(filename)
    }

    public var textModel: URL {
        let filename = isV2S2 ? "mobileclip2_s2_text.mlpackage" : "mobileclip_\(variant)_text.mlpackage"
        return directory.appendingPathComponent(filename)
    }

    public var vocab: URL { directory.appendingPathComponent("vocab.json") }
    public var merges: URL { directory.appendingPathComponent("merges.txt") }

    var isComplete: Bool {
        [imageModel, textModel, vocab, merges].allSatisfy { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Finds the model directory: an explicit path, `$TLE_MODELS_DIR`, the app bundle's
    /// `Resources/Models`, then a `Models` folder in the current directory or any parent
    /// (so `tle` works from anywhere inside the repo).
    /// When `variant` is nil, automatically prefers `mobileclip2-s2` if present, otherwise `s0`.
    public static func locate(explicit: String? = nil, variant: String? = nil) throws -> ClipModelFiles {
        var candidates: [URL] = []
        if let explicit { candidates.append(URL(fileURLWithPath: (explicit as NSString).expandingTildeInPath)) }
        if let env = ProcessInfo.processInfo.environment["TLE_MODELS_DIR"] { candidates.append(URL(fileURLWithPath: env)) }
        if let res = Bundle.main.resourceURL { candidates.append(res.appendingPathComponent("Models")) }
        var dir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        for _ in 0..<6 {
            candidates.append(dir.appendingPathComponent("Models"))
            candidates.append(dir.appendingPathComponent("mac_app/Models"))
            dir.deleteLastPathComponent()
        }
        let variantsToTry = variant.map { [$0] } ?? preferredVariants
        for v in variantsToTry {
            for c in candidates {
                let files = ClipModelFiles(directory: c, variant: v)
                if files.isComplete { return files }
            }
        }
        throw ClipModelError.modelsNotFound(candidates.map(\.path))
    }
}

public final class ClipModel: @unchecked Sendable {
    // MLModel predictions are thread-safe; the class holds no other mutable state.
    public let files: ClipModelFiles
    public let dimension = 512
    private let image: MLModel
    private let text: MLModel
    private let tokenizer: CLIPTokenizer
    private let imageInputName: String
    private let imageConstraint: MLImageConstraint
    private let textInputName: String

    public init(files: ClipModelFiles, computeUnits: MLComputeUnits = .all) throws {
        self.files = files
        let config = MLModelConfiguration()
        config.computeUnits = computeUnits
        image = try MLModel(contentsOf: try Self.compiled(files.imageModel), configuration: config)
        text = try MLModel(contentsOf: try Self.compiled(files.textModel), configuration: config)
        tokenizer = try CLIPTokenizer(vocabURL: files.vocab, mergesURL: files.merges)
        guard let (name, desc) = image.modelDescription.inputDescriptionsByName.first,
              let constraint = desc.imageConstraint else {
            throw ClipModelError.badOutput("image model has no image input")
        }
        imageInputName = name
        imageConstraint = constraint
        if text.modelDescription.inputDescriptionsByName["text"] != nil {
            textInputName = "text"
        } else if let firstTextInput = text.modelDescription.inputDescriptionsByName.keys.first {
            textInputName = firstTextInput
        } else {
            throw ClipModelError.badOutput("text model has no input")
        }
    }

    /// Unit-length embedding of an image (center-cropped to the model's 256×256 input).
    /// `wholeImage` squeezes it in instead, for crops whose edges matter.
    public func embed(image cgImage: CGImage, wholeImage: Bool = false) throws -> [Float] {
        let fit: VNImageCropAndScaleOption = wholeImage ? .scaleFill : .centerCrop
        let value = try MLFeatureValue(cgImage: cgImage, constraint: imageConstraint, options: [
            .cropAndScale: fit.rawValue,
        ])
        let input = try MLDictionaryFeatureProvider(dictionary: [imageInputName: value])
        return try Self.vector(from: try image.prediction(from: input))
    }

    /// Unit-length embedding of a text query.
    public func embed(text query: String) throws -> [Float] {
        let ids = tokenizer.tokenize(query)
        let array = try MLMultiArray(shape: [1, NSNumber(value: CLIPTokenizer.contextLength)], dataType: .int32)
        let ptr = array.dataPointer.assumingMemoryBound(to: Int32.self)
        for (i, id) in ids.enumerated() { ptr[i] = id }
        let input = try MLDictionaryFeatureProvider(dictionary: [textInputName: array])
        return try Self.vector(from: try text.prediction(from: input))
    }

    /// Search query embedding: the query and "a photo of <query>" averaged, which is the usual
    /// CLIP prompt trick and makes short queries ("road", "sunset") noticeably more reliable.
    public func embed(query: String) throws -> [Float] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let plain = try embed(text: q)
        let prompted = try embed(text: "a photo of \(q)")
        return EmbeddingCodec.normalized(zip(plain, prompted).map { $0 + $1 })
    }

    static func vector(from output: MLFeatureProvider) throws -> [Float] {
        guard let name = output.featureNames.first, let array = output.featureValue(for: name)?.multiArrayValue else {
            throw ClipModelError.badOutput("no multi-array output")
        }
        var v = [Float](repeating: 0, count: array.count)
        switch array.dataType {
        case .float32:
            let p = array.dataPointer.assumingMemoryBound(to: Float.self)
            for i in 0..<array.count { v[i] = p[i] }
        case .float16:
            let p = array.dataPointer.assumingMemoryBound(to: Float16.self)
            for i in 0..<array.count { v[i] = Float(p[i]) }
        default:
            for i in 0..<array.count { v[i] = array[i].floatValue }
        }
        return EmbeddingCodec.normalized(v)
    }

    // MARK: - Compiled model cache

    /// Compiling an .mlpackage takes seconds, so the compiled .mlmodelc is cached in
    /// ~/Library/Caches and reused until the package changes.
    static func compiled(_ package: URL) throws -> URL {
        let fm = FileManager.default
        let caches = try fm.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("Postcard/Models", isDirectory: true)
        try fm.createDirectory(at: caches, withIntermediateDirectories: true)
        let weights = package.appendingPathComponent("Data/com.apple.CoreML/weights/weight.bin")
        let attrs = try? fm.attributesOfItem(atPath: weights.path)
        let stamp = [(attrs?[.size] as? Int).map(String.init) ?? "0",
                     ((attrs?[.modificationDate] as? Date)?.timeIntervalSince1970).map { String(Int($0)) } ?? "0"]
            .joined(separator: "-")
        let target = caches.appendingPathComponent("\(package.deletingPathExtension().lastPathComponent)-\(stamp).mlmodelc")
        if fm.fileExists(atPath: target.path) { return target }
        let tmp = try MLModel.compileModel(at: package)
        try? fm.removeItem(at: target)
        try fm.moveItem(at: tmp, to: target)
        return target
    }
}
