import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Testing
import TLEModels
import TLEStore
import TLEVision
import UniformTypeIdentifiers
@testable import TLELibrary

private actor MockVLMGenerator: VLMStoryGenerating {
    nonisolated let modelID: String
    private(set) var loadCount = 0
    private(set) var unloadCount = 0
    private(set) var describedFiles: [String] = []
    private let delayNs: UInt64

    init(modelID: String = "mock-qwen3-vl-4b", delayNs: UInt64 = 0) {
        self.modelID = modelID
        self.delayNs = delayNs
    }

    func load() async throws { loadCount += 1 }

    func describe(collage: CGImage, kind: MediaKind, fileName: String) async throws -> VLMStoryResult {
        if delayNs > 0 {
            try await Task.sleep(nanoseconds: delayNs)
        }
        try Task.checkCancellation()
        describedFiles.append(fileName)
        return VLMStoryResult(
            story: "Riding along the coastal cliff for \(fileName)",
            actions: ["riding", "filming"],
            objects: ["motorcycle", "ocean"]
        )
    }

    func unload() async { unloadCount += 1 }
}

private actor MockSpeechTranscriber: SpeechTranscribing {
    nonisolated let modelID = "mock-whisper-large-v3-turbo"
    private(set) var loadCount = 0
    private(set) var unloadCount = 0
    private(set) var transcribedURLs: [URL] = []
    private let delayNs: UInt64

    init(delayNs: UInt64 = 0) {
        self.delayNs = delayNs
    }

    func load() async throws { loadCount += 1 }

    func transcribe(audioURL: URL) async throws -> String? {
        if delayNs > 0 {
            try await Task.sleep(nanoseconds: delayNs)
        }
        try Task.checkCancellation()
        transcribedURLs.append(audioURL)
        return "dekho samundar kitna neela hai"
    }

    func unload() async { unloadCount += 1 }
}

@Suite struct Slice4BTests {
    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tle-4b-lib-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writePhoto(at url: URL) throws {
        let ctx = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(red: 0.2, green: 0.6, blue: 0.9, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        let img = ctx.makeImage()!
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, img, nil)
        #expect(CGImageDestinationFinalize(dest))
    }

    private func writeVideoWithAudio(at url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 64,
            AVVideoHeightKey: 64,
        ]
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: 64,
                kCVPixelBufferHeightKey as String: 64,
            ]
        )
        let audioSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
        writer.add(videoInput)
        writer.add(audioInput)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        // Interleave 3.5s video (35 frames @ 10 fps) and audio (35 chunks of 1,600 samples @ 16 kHz)
        // so AVAssetWriter never stalls waiting on one track's timestamps.
        var asbd = AudioStreamBasicDescription(
            mSampleRate: 16_000,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: 2,
            mFramesPerPacket: 1,
            mBytesPerFrame: 2,
            mChannelsPerFrame: 1,
            mBitsPerChannel: 16,
            mReserved: 0
        )
        var formatDesc: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &asbd,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &formatDesc
        )

        let samplesPerChunk = 1_600
        for frame in 0..<35 {
            var pb: CVPixelBuffer?
            CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, nil, &pb)
            let buffer = pb!
            CVPixelBufferLockBaseAddress(buffer, [])
            memset(CVPixelBufferGetBaseAddress(buffer), 0x70, CVPixelBufferGetBytesPerRow(buffer) * 64)
            CVPixelBufferUnlockBaseAddress(buffer, [])
            while !videoInput.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 2_000_000) }
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10))

            var pcmData = Data(count: samplesPerChunk * MemoryLayout<Int16>.size)
            pcmData.withUnsafeMutableBytes { raw in
                let ptr = raw.bindMemory(to: Int16.self)
                let baseSample = frame * samplesPerChunk
                for i in 0..<samplesPerChunk {
                    let t = Double(baseSample + i) / 16_000.0
                    ptr[i] = Int16(8000.0 * sin(2.0 * .pi * 440.0 * t))
                }
            }
            var blockBuffer: CMBlockBuffer?
            let byteCount = pcmData.count
            pcmData.withUnsafeBytes { bytes in
                CMBlockBufferCreateWithMemoryBlock(
                    allocator: kCFAllocatorDefault,
                    memoryBlock: nil,
                    blockLength: byteCount,
                    blockAllocator: kCFAllocatorDefault,
                    customBlockSource: nil,
                    offsetToData: 0,
                    dataLength: byteCount,
                    flags: 0,
                    blockBufferOut: &blockBuffer
                )
                if let blockBuffer, let base = bytes.baseAddress {
                    CMBlockBufferReplaceDataBytes(with: base, blockBuffer: blockBuffer, offsetIntoDestination: 0, dataLength: byteCount)
                }
            }
            var sampleBuffer: CMSampleBuffer?
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                allocator: kCFAllocatorDefault,
                dataBuffer: blockBuffer!,
                formatDescription: formatDesc!,
                sampleCount: samplesPerChunk,
                presentationTimeStamp: CMTime(value: CMTimeValue(frame * samplesPerChunk), timescale: 16_000),
                packetDescriptions: nil,
                sampleBufferOut: &sampleBuffer
            )
            if let sampleBuffer {
                while !audioInput.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 2_000_000) }
                audioInput.append(sampleBuffer)
            }
        }
        videoInput.markAsFinished()
        audioInput.markAsFinished()
        await writer.finishWriting()
        if writer.status != .completed {
            throw writer.error ?? CocoaError(.fileWriteUnknown)
        }
    }

    @Test func pipelineProcessesAudioAndVLMWithUnloadAndStoryEditedPreservation() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try LibraryStore(url: dir.appendingPathComponent("library.sqlite"))
        let mediaDir = dir.appendingPathComponent("media")
        try FileManager.default.createDirectory(at: mediaDir, withIntermediateDirectories: true)
        try store.addFolder(path: mediaDir.path)

        let photoURL = mediaDir.appendingPathComponent("a_photo.jpg")
        let editedPhotoURL = mediaDir.appendingPathComponent("b_edited.jpg")
        let videoURL = mediaDir.appendingPathComponent("c_clip.mov")
        let offlineURL = mediaDir.appendingPathComponent("d_offline.jpg")
        try writePhoto(at: photoURL)
        try writePhoto(at: editedPhotoURL)
        try await writeVideoWithAudio(at: videoURL)

        let recs = [
            MediaRecord(file: MediaFile(path: photoURL.path, size: 100, mtime: 1000, kind: .photo), metadata: .empty),
            MediaRecord(file: MediaFile(path: editedPhotoURL.path, size: 100, mtime: 1001, kind: .photo), metadata: .empty),
            MediaRecord(file: MediaFile(path: videoURL.path, size: 500, mtime: 1002, kind: .video), metadata: .empty),
            MediaRecord(file: MediaFile(path: offlineURL.path, size: 100, mtime: 1003, kind: .photo), metadata: .empty),
        ]
        try store.upsertMedia(recs, folderPath: mediaDir.path)
        let rows = try store.fetchMediaPage(filter: MediaGridFilter(includeHidden: true), limit: 20)
        let idByPath = Dictionary(uniqueKeysWithValues: rows.map { ($0.path, $0.id) })
        let photoID = idByPath[photoURL.path]!
        let editedID = idByPath[editedPhotoURL.path]!
        let videoID = idByPath[videoURL.path]!

        // User already edited b_edited.jpg story -> VLM pass must never overwrite it.
        try store.setStoryText(mediaID: editedID, text: "User handwritten memory")

        let mockSpeech = MockSpeechTranscriber()
        let mockVLM = MockVLMGenerator()
        let pipeline = PostcardIndexingPipeline(
            store: store,
            soundAnalyzer: SoundTagAnalyzer(minConfidence: 0.001, maxTags: 4),
            speechTranscriber: mockSpeech,
            vlmGenerator: mockVLM
        )

        let summary = try await pipeline.run(stages: [.audio, .vlm])
        #expect(summary.audioIndexed == 1)
        #expect(summary.audioFailed == 0)
        #expect(summary.vlmIndexed == 2)   // a_photo + c_clip (b_edited skipped, d_offline offline)
        #expect(summary.vlmFailed == 0)
        #expect(summary.offline == 1)

        // Models loaded once and unloaded cleanly on completion.
        #expect(await mockSpeech.loadCount == 1)
        #expect(await mockSpeech.unloadCount == 1)
        #expect(await mockVLM.loadCount == 1)
        #expect(await mockVLM.unloadCount == 1)
        #expect(await mockVLM.describedFiles == ["a_photo.jpg", "c_clip.mov"])

        // Verify persisted transcript, story, and tags.
        let videoDetail = try #require(try store.fetchMediaDetail(mediaID: videoID))
        #expect(videoDetail.transcriptText == "dekho samundar kitna neela hai")
        #expect(videoDetail.storyText == "Riding along the coastal cliff for c_clip.mov")
        #expect(videoDetail.storyEdited == false)
        #expect(videoDetail.tags.contains { $0.groupKind == .action && $0.label == "riding" })
        #expect(videoDetail.tags.contains { $0.groupKind == .picture && $0.label == "ocean" })

        let editedDetail = try #require(try store.fetchMediaDetail(mediaID: editedID))
        #expect(editedDetail.storyText == "User handwritten memory")
        #expect(editedDetail.storyEdited == true)

        // Verify FTS5 search hits transcript, VLM story, and user story.
        let search = try HybridSearchEngine(store: store, model: nil)
        #expect(try search.search("samundar").map(\.mediaID) == [videoID])
        #expect(Set(try search.search("cliff").map(\.mediaID)) == [photoID, videoID])
        #expect(try search.search("handwritten").map(\.mediaID) == [editedID])

        // Re-running skips already-indexed files (only offline file remains pending).
        let second = try await pipeline.run(stages: [.audio, .vlm])
        #expect(second.audioIndexed == 0)
        #expect(second.vlmIndexed == 0)
        #expect(second.offline == 1)
    }

    @Test func pipelineUnloadsModelsOnCancellation() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = try LibraryStore(url: dir.appendingPathComponent("library.sqlite"))
        let mediaDir = dir.appendingPathComponent("media")
        try FileManager.default.createDirectory(at: mediaDir, withIntermediateDirectories: true)
        try store.addFolder(path: mediaDir.path)

        let p1 = mediaDir.appendingPathComponent("1.jpg")
        let p2 = mediaDir.appendingPathComponent("2.jpg")
        try writePhoto(at: p1)
        try writePhoto(at: p2)
        try store.upsertMedia([
            MediaRecord(file: MediaFile(path: p1.path, size: 10, mtime: 1, kind: .photo), metadata: .empty),
            MediaRecord(file: MediaFile(path: p2.path, size: 10, mtime: 2, kind: .photo), metadata: .empty),
        ], folderPath: mediaDir.path)

        let slowVLM = MockVLMGenerator(delayNs: 300_000_000)
        let pipeline = PostcardIndexingPipeline(store: store, vlmGenerator: slowVLM)

        let task = Task {
            try await pipeline.run(stages: [.vlm])
        }
        try await Task.sleep(nanoseconds: 50_000_000)
        task.cancel()

        do {
            _ = try await task.value
            Issue.record("Expected CancellationError")
        } catch is CancellationError {}

        #expect(await slowVLM.loadCount == 1)
        #expect(await slowVLM.unloadCount == 1)
    }
}
