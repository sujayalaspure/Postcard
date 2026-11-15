import CoreGraphics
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
