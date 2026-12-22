import CoreGraphics
import Foundation
import ImageIO
import Testing
import TLELibrary
import TLEModels
import TLEStore
import TLEVision
import UniformTypeIdentifiers

@Suite struct SubjectTests {
    private func photo(_ path: String) -> MediaRecord {
        MediaRecord(file: MediaFile(path: path, size: 10, mtime: 1, kind: .photo), metadata: ExtractedMetadata())
    }

    private func makeLibrary(_ paths: [String]) throws -> (store: LibraryStore, ids: [Int64]) {
        let store = try LibraryStore.temporary()
        try store.addFolder(path: "/lib")
        try store.upsertMedia(paths.map(photo), folderPath: "/lib")
        let rows = try store.fetchMediaPage(filter: MediaGridFilter(), limit: 100)
        return (store, try paths.map { p in try #require(rows.first { $0.path == p }?.id) })
    }

    private func scanAs(_ v: [Float], _ id: Int64, _ path: String, _ store: LibraryStore, _ kind: RegionKind) throws {
        let c = VisualIndexCandidate(mediaID: id, file: MediaFile(path: path, size: 10, mtime: 1, kind: .photo))
        try store.saveRegions([(c, [EmbeddingCodec.encode(v)])], kind: kind)
    }

    @Test func meIsMatchedAutomaticallyAndRejectionsStick() throws {
        let paths = ["/lib/a.jpg", "/lib/b.jpg", "/lib/c.jpg"]
        let (store, ids) = try makeLibrary(paths)
        let me = try #require(try store.subjects().first)
        #expect(me.kind == .me)
        for (i, v) in [[1, 0], [0.8, 0.6], [0, 1]].enumerated() { try scanAs(v.map(Float.init), ids[i], paths[i], store, .face) }
        try store.addSubjectExample(subjectID: me.id, mediaID: ids[0], embedding: EmbeddingCodec.encode([1, 0]))
        try SubjectScanner.rematch(store: store, subjectID: me.id)

        let filter = MediaGridFilter(subjectIDs: [me.id])
        #expect(Set(try store.fetchMediaPage(filter: filter, limit: 10).map(\.id)) == [ids[0], ids[1]])
        #expect(try store.filteredMediaIDs(filter: filter) == [ids[0], ids[1]])

        try store.setSubjectMediaState(subjectID: me.id, mediaIDs: [ids[1]], state: .rejected)
        try SubjectScanner.rematch(store: store, subjectID: me.id)
        #expect(try store.fetchMediaPage(filter: filter, limit: 10).map(\.id) == [ids[0]])
        #expect(try store.subjectMedia(subjectID: me.id, states: [.rejected]).map(\.mediaID) == [ids[1]])
    }

    @Test func thingsAreOnlySuggestedUntilConfirmedAndIgnoreFaces() throws {
        let paths = ["/lib/a.jpg", "/lib/b.jpg", "/lib/c.jpg"]
        let (store, ids) = try makeLibrary(paths)
        try store.addThing(name: "My bike")
        let bike = try #require(try store.subjects().last)
        try scanAs([0.9, 0.436], ids[1], paths[1], store, .object)
        try scanAs([1, 0], ids[2], paths[2], store, .face)
        try store.addSubjectExample(subjectID: bike.id, mediaID: ids[0], embedding: EmbeddingCodec.encode([1, 0]))
        try SubjectScanner.rematch(store: store, subjectID: bike.id)

        #expect(try store.subjectMedia(subjectID: bike.id, states: [.suggested]).map(\.mediaID) == [ids[1]])
        #expect(try store.countMedia(filter: MediaGridFilter(subjectIDs: [bike.id])) == 1)
        try store.setSubjectMediaState(subjectID: bike.id, mediaIDs: [ids[1]], state: .confirmed)
        try SubjectScanner.rematch(store: store, subjectID: bike.id)
        #expect(try store.countMedia(filter: MediaGridFilter(subjectIDs: [bike.id])) == 2)
        #expect(try store.subjects().last?.foundCount == 2)
        #expect(try store.subjectStates(mediaID: ids[0]) == [bike.id: .example])
        #expect(try store.subjectStates(mediaID: ids[1]) == [bike.id: .confirmed])
        #expect(try store.subjectStates(mediaID: ids[2]).isEmpty)

        try store.deleteThing(id: bike.id)
        try store.deleteThing(id: try #require(try store.subjects().first).id)
        #expect(try store.subjects().map(\.kind) == [.me])
    }

    @Test func scanSkipsOfflineRemembersUnreadableAndResumes() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let good = dir.appendingPathComponent("good.png"), bad = dir.appendingPathComponent("bad.jpg")
        let context = try #require(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let dest = try #require(CGImageDestinationCreateWithURL(good as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(dest))
        try Data("not an image".utf8).write(to: bad)

        let (store, _) = try makeLibrary([good.path, bad.path, "/lib/offline.jpg"])
        let summary = try await SubjectScanner.scan(store: store, kind: .object, candidates: try store.regionScanCandidates(kind: .object),
                                                    analyze: { _ in [[1, 0]] }, progress: { _, _ in })
        #expect(summary.scanned == 1 && summary.failed == 1 && summary.offline == 1)
        #expect(try store.regionScanCandidates(kind: .object).map(\.file.path) == ["/lib/offline.jpg"])
    }
}
