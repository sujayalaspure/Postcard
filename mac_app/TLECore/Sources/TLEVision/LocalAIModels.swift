// Local AI model protocols, asset footprint/status management, and conditional
// MLXVLM / WhisperKit adapters for Postcard V2.

import CoreGraphics
import Foundation
import TLEModels

public struct VLMStoryResult: Codable, Sendable, Hashable {
    public var story: String
    public var actions: [String]
    public var objects: [String]

    public init(story: String, actions: [String] = [], objects: [String] = []) {
        self.story = story
        self.actions = actions
        self.objects = objects
    }

    /// Parses structured JSON (optionally fenced in ```json ... ```) or falls back to plain text.
    public static func parse(jsonOrText raw: String) -> VLMStoryResult {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("```") {
            let lines = trimmed.components(separatedBy: .newlines)
            if lines.count >= 2 {
                let inner = lines.dropFirst().drop(while: { _ in false })
                let cleaned = inner.last?.trimmingCharacters(in: .whitespaces) == "```"
                    ? Array(inner.dropLast())
                    : Array(inner)
                trimmed = cleaned.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        if let start = trimmed.firstIndex(of: "{"),
           let end = trimmed.lastIndex(of: "}"),
           start <= end {
            let jsonSlice = String(trimmed[start...end])
            if let data = jsonSlice.data(using: .utf8),
               let decoded = try? JSONDecoder().decode(VLMStoryResult.self, from: data) {
                return VLMStoryResult(
                    story: decoded.story.trimmingCharacters(in: .whitespacesAndNewlines),
                    actions: Self.cleanTags(decoded.actions),
                    objects: Self.cleanTags(decoded.objects)
                )
            }
        }
        return VLMStoryResult(story: trimmed, actions: [], objects: [])
    }

    private static func cleanTags(_ raw: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for item in raw {
            let clean = item.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !clean.isEmpty, seen.insert(clean).inserted else { continue }
            out.append(clean)
        }
        return out
    }
}

public enum LocalAIModelError: Error, Sendable, CustomStringConvertible, Equatable {
    case unavailable(String)
    case loadFailed(String)
    case inferenceFailed(String)

    public var description: String {
        switch self {
        case .unavailable(let msg): msg
        case .loadFailed(let msg): msg
        case .inferenceFailed(let msg): msg
        }
    }
}

public protocol VLMStoryGenerating: Sendable {
    var modelID: String { get }
    func load() async throws
    func describe(collage: CGImage, kind: MediaKind, fileName: String) async throws -> VLMStoryResult
    func unload() async
}

public protocol SpeechTranscribing: Sendable {
    var modelID: String { get }
    func load() async throws
    func transcribe(audioURL: URL) async throws -> String?
    func unload() async
}

public enum VLMVariant: String, Codable, Sendable, CaseIterable, Identifiable {
    case qwen3VL4B = "mlx-community/Qwen3-VL-4B-Instruct-4bit"
    case qwen3VL2B = "mlx-community/Qwen3-VL-2B-Instruct-4bit"

    public var id: String { rawValue }

    public var folderName: String {
        switch self {
        case .qwen3VL4B: "Qwen3-VL-4B-Instruct-4bit"
        case .qwen3VL2B: "Qwen3-VL-2B-Instruct-4bit"
        }
    }

    public var displayName: String {
        switch self {
        case .qwen3VL4B: "Qwen3-VL-4B (4-bit)"
        case .qwen3VL2B: "Qwen3-VL-2B (4-bit fallback)"
        }
    }
}

public struct LocalModelStatus: Codable, Sendable, Hashable, Identifiable {
    public var name: String
    public var variant: String
    public var directory: URL
    public var isInstalled: Bool
    public var diskBytes: Int64

    public var id: String { "\(name):\(variant)" }

    public init(name: String, variant: String, directory: URL, isInstalled: Bool, diskBytes: Int64) {
        self.name = name
        self.variant = variant
        self.directory = directory
        self.isInstalled = isInstalled
        self.diskBytes = diskBytes
    }
}

/// Inspects local model directories, active variants, and disk footprints for Postcard V2 AI passes.
public struct PostcardModelManager: Sendable {
    public let appSupportModelsRoot: URL
    public let clipModelsDirectory: URL?

    public static func defaultAppSupportModelsRoot() -> URL {
        let support = (try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        )) ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return support
            .appendingPathComponent("Travel Location Extractor", isDirectory: true)
            .appendingPathComponent("Models", isDirectory: true)
    }

    public init(
        appSupportModelsRoot: URL = PostcardModelManager.defaultAppSupportModelsRoot(),
        clipModelsDirectory: URL? = nil
    ) {
        self.appSupportModelsRoot = appSupportModelsRoot
        self.clipModelsDirectory = clipModelsDirectory
    }

    public var vlmRoot: URL { appSupportModelsRoot.appendingPathComponent("VLM", isDirectory: true) }
    public var whisperRoot: URL { appSupportModelsRoot.appendingPathComponent("Whisper", isDirectory: true) }

    public func vlmDirectory(for variant: VLMVariant) -> URL {
        vlmRoot.appendingPathComponent(variant.folderName, isDirectory: true)
    }

    public func whisperDirectory(variant: String = "large-v3-turbo") -> URL {
        whisperRoot.appendingPathComponent(variant, isDirectory: true)
    }

    public func vlmStatus(variant: VLMVariant = .qwen3VL4B) -> LocalModelStatus {
        let dir = vlmDirectory(for: variant)
        let bytes = Self.directorySizeBytes(at: dir)
        let installed = Self.directoryHasFiles(at: dir)
        return LocalModelStatus(
            name: "VLM Story",
            variant: variant.rawValue,
            directory: dir,
            isInstalled: installed,
            diskBytes: bytes
        )
    }

    /// Returns `preferred` if installed, otherwise `.qwen3VL2B` if installed, else `preferred`.
    public func activeVLMVariant(preferred: VLMVariant = .qwen3VL4B) -> VLMVariant {
        if vlmStatus(variant: preferred).isInstalled {
            return preferred
        }
        if preferred != .qwen3VL2B, vlmStatus(variant: .qwen3VL2B).isInstalled {
            return .qwen3VL2B
        }
        return preferred
    }

    public func whisperStatus(variant: String = "large-v3-turbo") -> LocalModelStatus {
        let dir = whisperDirectory(variant: variant)
        let bytes = Self.directorySizeBytes(at: dir)
        let installed = Self.directoryHasFiles(at: dir)
        return LocalModelStatus(
            name: "WhisperKit",
            variant: variant,
            directory: dir,
            isInstalled: installed,
            diskBytes: bytes
        )
    }

    public func clipStatus() -> LocalModelStatus {
        if let files = try? ClipModelFiles.locate(explicit: clipModelsDirectory?.path) {
            let bytes = [files.imageModel, files.textModel, files.vocab, files.merges]
                .reduce(Int64(0)) { $0 + Self.directorySizeBytes(at: $1) }
            return LocalModelStatus(
                name: "MobileCLIP",
                variant: files.modelID,
                directory: files.directory,
                isInstalled: true,
                diskBytes: bytes
            )
        }
        let fallbackDir = clipModelsDirectory
            ?? appSupportModelsRoot
        return LocalModelStatus(
            name: "MobileCLIP",
            variant: ClipModelFiles.v2Variant,
            directory: fallbackDir,
            isInstalled: false,
            diskBytes: 0
        )
    }

    public func allStatuses(preferredVLM: VLMVariant = .qwen3VL4B) -> [LocalModelStatus] {
        [
            clipStatus(),
            vlmStatus(variant: activeVLMVariant(preferred: preferredVLM)),
            whisperStatus(),
        ]
    }

    public static func directoryHasFiles(at url: URL) -> Bool {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return false }
        if !isDir.boolValue { return true }
        guard let entries = try? fm.contentsOfDirectory(atPath: url.path) else { return false }
        return entries.contains { !$0.hasPrefix(".") }
    }

    public static func directorySizeBytes(at url: URL) -> Int64 {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            let attrs = try? fm.attributesOfItem(atPath: url.path)
            return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        }
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true,
                  let size = values.fileSize else { continue }
            total += Int64(size)
        }
        return total
    }
}

// MARK: - Conditional Concrete Adapters (MLXVLM / WhisperKit)

#if canImport(MLXVLM) && canImport(MLXLMCommon) && canImport(MLX)
import CoreImage
import MLX
import MLXLMCommon
import MLXVLM

public actor MLXVLMEngine: VLMStoryGenerating {
    public nonisolated let modelID: String
    private let modelDirectory: URL
    private var container: ModelContainer?

    public init(variant: VLMVariant = .qwen3VL4B, modelManager: PostcardModelManager = PostcardModelManager()) {
        self.modelID = variant.rawValue
        self.modelDirectory = modelManager.vlmDirectory(for: variant)
    }

    public func load() async throws {
        guard PostcardModelManager.directoryHasFiles(at: modelDirectory) else {
            throw LocalAIModelError.unavailable("VLM model files missing at \(modelDirectory.path)")
        }
        let configuration = ModelConfiguration(directory: modelDirectory)
        container = try await VLMModelFactory.shared.loadContainer(configuration: configuration)
    }

    public func describe(collage: CGImage, kind: MediaKind, fileName: String) async throws -> VLMStoryResult {
        if container == nil { try await load() }
        guard let container else {
            throw LocalAIModelError.loadFailed("Failed to load VLM container")
        }
        let prompt = """
        Describe what is happening in this \(kind == .video ? "video storyboard" : "photo") (\(fileName)).
        Reply ONLY as JSON with keys:
        {"story": "<1-2 concise sentences describing action and setting>", "actions": ["verb_or_activity"], "objects": ["visible_subject_or_object"]}
        """
        let ciImage = CIImage(cgImage: collage)
        let input = UserInput(prompt: prompt, images: [.ciImage(ciImage)])
        let outputText = try await container.perform { context in
            let prepared = try await context.processor.prepare(input: input)
            let result = try MLXLMCommon.generate(
                input: prepared,
                parameters: GenerateParameters(maxTokens: 180, temperature: 0.2),
                context: context
            ) { _ in .more }
            return result.output
        }
        return VLMStoryResult.parse(jsonOrText: outputText)
    }

    public func unload() async {
        container = nil
        MLX.GPU.clearCache()
    }
}
#else
public actor MLXVLMEngine: VLMStoryGenerating {
    public nonisolated let modelID: String

    public init(variant: VLMVariant = .qwen3VL4B, modelManager: PostcardModelManager = PostcardModelManager()) {
        self.modelID = variant.rawValue
    }

    public func load() async throws {
        throw LocalAIModelError.unavailable("MLXVLM SwiftPM package is not linked in this build.")
    }

    public func describe(collage: CGImage, kind: MediaKind, fileName: String) async throws -> VLMStoryResult {
        throw LocalAIModelError.unavailable("MLXVLM SwiftPM package is not linked in this build.")
    }

    public func unload() async {}
}
#endif

#if canImport(WhisperKit)
import WhisperKit

public actor WhisperKitTranscriber: SpeechTranscribing {
    public nonisolated let modelID: String
    private let modelFolder: URL
    private var pipe: WhisperKit?

    public init(variant: String = "large-v3-turbo", modelManager: PostcardModelManager = PostcardModelManager()) {
        self.modelID = "whisperkit-\(variant)"
        self.modelFolder = modelManager.whisperDirectory(variant: variant)
    }

    public func load() async throws {
        guard PostcardModelManager.directoryHasFiles(at: modelFolder) else {
            throw LocalAIModelError.unavailable("WhisperKit model files missing at \(modelFolder.path)")
        }
        let config = WhisperKitConfig(modelFolder: modelFolder.path, verbose: false, load: true, download: false)
        pipe = try await WhisperKit(config)
    }

    public func transcribe(audioURL: URL) async throws -> String? {
        if pipe == nil { try await load() }
        guard let pipe else {
            throw LocalAIModelError.loadFailed("Failed to initialize WhisperKit")
        }
        let results = try await pipe.transcribe(audioPath: audioURL.path)
        let text = results.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    public func unload() async {
        await pipe?.unloadModels()
        pipe = nil
    }
}
#else
public actor WhisperKitTranscriber: SpeechTranscribing {
    public nonisolated let modelID: String

    public init(variant: String = "large-v3-turbo", modelManager: PostcardModelManager = PostcardModelManager()) {
        self.modelID = "whisperkit-\(variant)"
    }

    public func load() async throws {
        throw LocalAIModelError.unavailable("WhisperKit SwiftPM package is not linked in this build.")
    }

    public func transcribe(audioURL: URL) async throws -> String? {
        throw LocalAIModelError.unavailable("WhisperKit SwiftPM package is not linked in this build.")
    }

    public func unload() async {}
}
#endif
