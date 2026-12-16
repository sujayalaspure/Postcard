import AVFoundation
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import Testing
import TLEModels
@testable import TLEVision

// MARK: helpers

/// The real model files, when they have been downloaded into mac_app/Models.
let modelFiles: ClipModelFiles? = {
    let here = URL(fileURLWithPath: #filePath)               // …/TLECore/Tests/TLEVisionTests/VisionTests.swift
    let dir = here.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Models")
    return try? ClipModelFiles.locate(explicit: dir.path)
}()

func unit(_ v: [Float]) -> [Float] { EmbeddingCodec.normalized(v) }

func embeddings(_ rows: [(media: Int64, time: Double?, people: Int, v: [Float])]) -> FrameEmbeddings {
    FrameEmbeddings(dimension: rows[0].v.count, frameIDs: rows.indices.map { Int64($0 + 1) },
                    mediaIDs: rows.map(\.media), times: rows.map(\.time), people: rows.map(\.people),
                    packed: rows.reduce(into: Data()) { $0.append(EmbeddingCodec.encode($1.v)) })
}

/// A solid-colour test image.
func solid(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, size: Int = 300) -> CGImage {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(red: r, green: g, blue: b, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
    return ctx.makeImage()!
}

// MARK: codec + search (no model needed)

@Suite struct CodecTests {
    @Test func float16RoundTrip() {
        let v: [Float] = [0, 1, -1, 0.5, 0.1234, -0.0625, 3.75]
        let back = EmbeddingCodec.decode(EmbeddingCodec.encode(v))
        #expect(back.count == v.count)
        for (a, b) in zip(v, back) { #expect(abs(a - b) < 0.001) }
    }

    @Test func normalizes() {
        let n = EmbeddingCodec.normalized([3, 4])
        #expect(abs(n[0] - 0.6) < 1e-6 && abs(n[1] - 0.8) < 1e-6)
        #expect(EmbeddingCodec.normalized([0, 0]) == [0, 0])
    }
}

@Suite struct FrameSearchTests {
    @Test func scoresMatchDotProducts() {
        var rows: [(media: Int64, time: Double?, people: Int, v: [Float])] = []
        for i in 0..<5000 {   // more than one 4096-row block
            rows.append((Int64(i), nil, 0, unit((0..<8).map { Float(sin(Double(i * 8 + $0))) })))
        }
        let search = FrameSearch(embeddings: embeddings(rows))
        let q = unit([1, 2, 3, 4, 5, 6, 7, 8])
        let scores = search.scores(for: q)
        for i in [0, 4095, 4096, 4999] {
            #expect(abs(scores[i] - EmbeddingCodec.dot(rows[i].v, q)) < 0.005)
        }
    }

    @Test func groupsByMediaAndKeepsBestFrame() {
        let q = unit([1, 0, 0])
        let search = FrameSearch(embeddings: embeddings([
            (1, 10, 0, unit([0.2, 1, 0])),
            (1, 20, 1, unit([1, 0.05, 0])),    // best frame of video 1
            (1, 22, 0, unit([1, 0.1, 0])),     // close second → listed as a moment
            (2, nil, 0, unit([1, 0.5, 0])),    // photo 2
            (3, nil, 0, unit([0, 0, 1])),      // unrelated
        ]))
        let hits = search.search(q, limit: 10)
        #expect(hits.map(\.mediaID) == [1, 2, 3])
        #expect(hits[0].timeSec == 20 && hits[0].frameID == 2 && hits[0].people == 1)
        #expect(hits[0].moments == [20, 22])
        #expect(hits[1].timeSec == nil)

        #expect(search.search(q, limit: 1).map(\.mediaID) == [1])
        #expect(search.search(q, minScore: 0.5).map(\.mediaID) == [1, 2])
    }

    @Test func filters() {
        let q = unit([1, 0])
        let search = FrameSearch(embeddings: embeddings([
            (1, nil, 0, unit([1, 0])),
            (2, nil, 2, unit([1, 0.3])),
            (3, nil, 1, unit([1, 0.6])),
        ]))
        #expect(search.search(q, filter: FrameSearchFilter(requirePerson: true)).map(\.mediaID) == [2, 3])
        #expect(search.search(q, filter: FrameSearchFilter(mediaIDs: [1, 3])).map(\.mediaID) == [1, 3])
    }
}

@Suite struct SamplerTests {
    @Test func sampleTimes() {
        #expect(FrameSampler.sampleTimes(duration: 10, interval: 2, maxFrames: 300) == [1, 3, 5, 7, 9])
        #expect(FrameSampler.sampleTimes(duration: 0.4, interval: 2, maxFrames: 300) == [0.2])
        #expect(FrameSampler.sampleTimes(duration: .nan, interval: 2, maxFrames: 300) == [0])
        let long = FrameSampler.sampleTimes(duration: 3600, interval: 2, maxFrames: 300)
        #expect(long.count == 300)
        #expect(long.last! < 3600)
    }

    @Test func photoThumbnailHonoursMaxSize() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tle-\(UUID().uuidString).png")
        let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, solid(1, 0, 0, size: 1000), nil)
        #expect(CGImageDestinationFinalize(dest))
        let frame = try FrameSampler().photoFrame(url)
        #expect(max(frame.image.width, frame.image.height) == 384)
        #expect(frame.timeSec == nil)
    }
}

// MARK: real model (skipped when mac_app/Models is missing)

@Suite(.enabled(if: modelFiles != nil, "MobileCLIP files not downloaded into mac_app/Models"))
struct ModelTests {
    @Test func tokenizerMatchesCLIP() throws {
        let t = try CLIPTokenizer(vocabURL: modelFiles!.vocab, mergesURL: modelFiles!.merges)
        // Reference ids from OpenAI CLIP's tokenizer.
        #expect(t.encode("a photo of a cat") == [320, 1125, 539, 320, 2368])
        #expect(t.encode("  A   Photo of a CAT ") == [320, 1125, 539, 320, 2368])
        let ids = t.tokenize("a photo of a cat")
        #expect(ids.count == 77)
        #expect(Array(ids.prefix(7)) == [49406, 320, 1125, 539, 320, 2368, 49407])
        #expect(ids[7] == 0)
        #expect(t.tokenize(String(repeating: "road ", count: 200)).count == 77)
    }

    @Test func textAndImageShareASpace() throws {
        let model = try ClipModel(files: modelFiles!)
        let red = try model.embed(image: solid(0.9, 0.05, 0.05))
        let blue = try model.embed(image: solid(0.05, 0.1, 0.9))
        #expect(red.count == 512)
        #expect(abs(EmbeddingCodec.dot(red, red) - 1) < 1e-3)
        let redText = try model.embed(query: "a plain red square")
        let blueText = try model.embed(query: "a plain blue square")
        #expect(EmbeddingCodec.dot(redText, red) > EmbeddingCodec.dot(redText, blue))
        #expect(EmbeddingCodec.dot(blueText, blue) > EmbeddingCodec.dot(blueText, red))
    }
}

@Suite struct QueryHintTests {
    @Test func person() {
        #expect(QueryHints.mentionsPerson("video of me standing on road"))
        #expect(QueryHints.mentionsPerson("Kids on a beach"))
        #expect(!QueryHints.mentionsPerson("sunset over the sea"))
        #expect(!QueryHints.mentionsPerson("mermaid statue"))     // "me" only as a whole word
    }
}

@Suite struct OCRAndSoundAndModelLocatorTests {
    private static func imageWithText(_ text: String) -> CGImage {
        let width = 600, height = 200
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 48, nil)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 0, green: 0, blue: 0, alpha: 1),
        ]
        let attrStr = NSAttributedString(string: text, attributes: attrs)
        let line = CTLineCreateWithAttributedString(attrStr)
        ctx.textPosition = CGPoint(x: 32, y: 80)
        CTLineDraw(line, ctx)
        return ctx.makeImage()!
    }

    @Test func compactOCRLinesAndVisionOCR() throws {
        #expect(SceneTagger.compactOCRLines(["  ", "a", "!", "Cafe  Namaste", "cafe namaste", "Goa 2025"]) == "Cafe Namaste\nGoa 2025")
        #expect(SceneTagger.compactOCRLines(["One", "Two", "Three"], maxLines: 2) == "One\nTwo")

        let img = Self.imageWithText("CAFE NAMASTE")
        let recognized = try SceneTagger().recognizeText(img)
        #expect(recognized?.uppercased().contains("CAFE") == true)
        #expect(recognized?.uppercased().contains("NAMASTE") == true)

        let combined = try SceneTagger().analyseWithOCR(img)
        #expect(combined.ocrText?.uppercased().contains("NAMASTE") == true)
    }

    @Test func soundTagAggregationAndAudioPipeline() async throws {
        let tags = SoundTagAnalyzer.aggregateClassifications([
            [("silence", 0.99), ("wind", 0.42), ("water", 0.30)],
            [("wind", 0.78), ("music", 0.61), ("chatter", 0.10)],
        ], minConfidence: 0.25, maxTags: 2)
        #expect(tags == [
            SceneTag(label: "wind", confidence: 0.78),
            SceneTag(label: "music", confidence: 0.61),
        ])

        // Write a short synthetic .mov with a 440 Hz PCM audio track and verify SoundTagAnalyzer runs cleanly.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tle-sound-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let audioURL = dir.appendingPathComponent("tone.wav")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        do {
            let audioFile = try AVAudioFile(forWriting: audioURL, settings: settings)
            let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
            let frameCount: AVAudioFrameCount = 56_000   // 3.5 seconds
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount)!
            buffer.frameLength = frameCount
            let samples = buffer.floatChannelData![0]
            for i in 0..<Int(frameCount) {
                let t = Float(i) / 16_000.0
                samples[i] = 0.25 * sin(2.0 * .pi * 440.0 * t) + 0.15 * sin(2.0 * .pi * 660.0 * t)
            }
            try audioFile.write(from: buffer)
        }

        let analyzed = try await SoundTagAnalyzer(minConfidence: 0.001, maxTags: 5).analyze(url: audioURL)
        #expect(!analyzed.isEmpty)

        // Photo files immediately return empty sound tags.
        let photoTags = try await SoundTagAnalyzer().analyze(MediaFile(path: "/tmp/x.jpg", size: 1, mtime: 1, kind: .photo))
        #expect(photoTags.isEmpty)
    }

    @Test func clipModelFilesAutoPrefersMobileCLIP2S2AndFallsBackToS0() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tle-models-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fm = FileManager.default
        try Data().write(to: dir.appendingPathComponent("vocab.json"))
        try Data().write(to: dir.appendingPathComponent("merges.txt"))

        // Only s0 present -> falls back to s0.
        for name in ["mobileclip_s0_image.mlpackage", "mobileclip_s0_text.mlpackage"] {
            try fm.createDirectory(at: dir.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        let fallback = try ClipModelFiles.locate(explicit: dir.path)
        #expect(fallback.variant == "s0")
        #expect(fallback.modelID == "mobileclip-s0")

        // Adding mobileclip2-s2 -> auto-prefers mobileclip2-s2, while explicit variant "s0" still selects s0.
        for name in ["mobileclip2_s2_image.mlpackage", "mobileclip2_s2_text.mlpackage"] {
            try fm.createDirectory(at: dir.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        let preferred = try ClipModelFiles.locate(explicit: dir.path)
        #expect(preferred.variant == "mobileclip2-s2")
        #expect(preferred.modelID == "mobileclip2-s2")
        #expect(preferred.imageModel.lastPathComponent == "mobileclip2_s2_image.mlpackage")
        #expect(preferred.textModel.lastPathComponent == "mobileclip2_s2_text.mlpackage")

        let explicitS0 = try ClipModelFiles.locate(explicit: dir.path, variant: "s0")
        #expect(explicitS0.modelID == "mobileclip-s0")
    }
}

@Suite struct Slice4BCollageAndModelManagerTests {
    @Test func collageTimestampsFormattingAndGridGeometry() throws {
        #expect(MediaStoryCollage.formatTimestamp(4) == "0:04")
        #expect(MediaStoryCollage.formatTimestamp(83) == "1:23")
        #expect(MediaStoryCollage.formatTimestamp(3665) == "1:01:05")

        let selected = MediaStoryCollage.selectTimestamps(from: (0..<20).map(Double.init), maxCount: 9)
        #expect(selected.count == 9)
        #expect(selected.first == 0 && selected.last == 19)

        let frames4 = (0..<4).map { i in SampledFrame(timeSec: Double(i * 3), image: solid(0.2 * CGFloat(i), 0.5, 0.8, size: 200)) }
        let grid2x2 = try MediaStoryCollage.renderGrid(frames: frames4, tileMaxDimension: 200)
        #expect(grid2x2.width == 2 * 200 + 8)
        #expect(grid2x2.height == 2 * 200 + 8)

        let frames9 = (0..<9).map { i in SampledFrame(timeSec: Double(i * 2), image: solid(0.1 * CGFloat(i), 0.3, 0.7, size: 150)) }
        let grid3x3 = try MediaStoryCollage.renderGrid(frames: frames9, tileMaxDimension: 160)
        #expect(grid3x3.width == 3 * 160 + 16)
        #expect(grid3x3.height == 3 * 160 + 16)
    }

    @Test func photoBuildCollageAndLocalModelManager() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tle-4b-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let photoURL = dir.appendingPathComponent("large.png")
        let dest = CGImageDestinationCreateWithURL(photoURL as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, solid(0.8, 0.2, 0.2, size: 1200), nil)
        #expect(CGImageDestinationFinalize(dest))

        let photoFile = MediaFile(path: photoURL.path, size: 100, mtime: 1000, kind: .photo)
        let photoCollage = try await MediaStoryCollage(options: MediaStoryCollageOptions(photoMaxPixelSize: 320))
            .buildCollage(for: photoFile)
        #expect(max(photoCollage.width, photoCollage.height) == 320)

        // VLMStoryResult parsing (JSON, fenced JSON, plain text).
        let fenced = """
        ```json
        {"story": "Riding along the coastal road.", "actions": ["Riding", "riding"], "objects": ["Motorcycle", "Cliff"]}
        ```
        """
        let parsed = VLMStoryResult.parse(jsonOrText: fenced)
        #expect(parsed.story == "Riding along the coastal road.")
        #expect(parsed.actions == ["riding"])
        #expect(parsed.objects == ["motorcycle", "cliff"])
        #expect(VLMStoryResult.parse(jsonOrText: "Plain text summary").story == "Plain text summary")

        // PostcardModelManager status, disk bytes, and 4B -> 2B fallback.
        let appSupportRoot = dir.appendingPathComponent("AppModels")
        let clipDir = dir.appendingPathComponent("ClipModels")
        let manager = PostcardModelManager(appSupportModelsRoot: appSupportRoot, clipModelsDirectory: clipDir)

        #expect(manager.vlmStatus(variant: .qwen3VL4B).isInstalled == false)
        #expect(manager.activeVLMVariant(preferred: .qwen3VL4B) == .qwen3VL4B)

        let vlm2BDir = manager.vlmDirectory(for: .qwen3VL2B)
        try FileManager.default.createDirectory(at: vlm2BDir, withIntermediateDirectories: true)
        try Data(repeating: 0x42, count: 2048).write(to: vlm2BDir.appendingPathComponent("weights.safetensors"))

        let whisperDir = manager.whisperDirectory()
        try FileManager.default.createDirectory(at: whisperDir, withIntermediateDirectories: true)
        try Data(repeating: 0x11, count: 1024).write(to: whisperDir.appendingPathComponent("model.mlmodelc"))

        #expect(manager.activeVLMVariant(preferred: .qwen3VL4B) == .qwen3VL2B)
        #expect(manager.vlmStatus(variant: .qwen3VL2B).isInstalled == true)
        #expect(manager.vlmStatus(variant: .qwen3VL2B).diskBytes == 2048)
        #expect(manager.whisperStatus().isInstalled == true)
        #expect(manager.whisperStatus().diskBytes == 1024)
        #expect(manager.allStatuses().count == 3)

        // Unavailable adapters throw clean LocalAIModelError when packages are absent.
        let vlmEngine = MLXVLMEngine(modelManager: manager)
        do {
            try await vlmEngine.load()
            Issue.record("Expected LocalAIModelError.unavailable when MLXVLM is not linked")
        } catch is LocalAIModelError {}
        await vlmEngine.unload()

        let whisper = WhisperKitTranscriber(modelManager: manager)
        do {
            try await whisper.load()
            Issue.record("Expected LocalAIModelError.unavailable when WhisperKit is not linked")
        } catch is LocalAIModelError {}
        await whisper.unload()
    }
}
