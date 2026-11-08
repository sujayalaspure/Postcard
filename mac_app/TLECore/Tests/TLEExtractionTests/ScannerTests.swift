import Testing
import Foundation
import TLEModels
@testable import TLEExtraction

@Suite struct ScannerTests {
    @Test func skipRules() throws {
        let t = try TempDir()
        try t.touch("a/IMG_1.JPG")
        try t.touch("a/._IMG_1.JPG")
        try t.touch("a/.DS_Store")
        try t.touch("a/~tmp.jpg")
        try t.touch("a/IMG_1.AAE")
        try t.touch("a/clip.MP4")
        try t.touch("a/clip.SRT")
        try t.touch("a/notes.txt")
        try t.touch("Photos.photoslibrary/originals/x.jpg")
        try t.touch("Some.app/Contents/y.png")
        try t.touch(".hidden/z.jpg")
        try t.touch("b/c/d.HEIC", bytes: 10)
        let r = try FolderScanner.scan(roots: [t.path])
        let rel = r.files.map { String($0.path.dropFirst(t.path.count + 1)) }
        #expect(rel == ["a/IMG_1.JPG", "a/clip.MP4", "b/c/d.HEIC"])
        #expect(r.files[1].kind == .video && r.files[0].kind == .photo)
        #expect(r.files[2].size == 10 && r.files[2].mtime > 1_000_000_000)
        #expect(r.skippedByExtension == ["aae": 1, "srt": 1, "txt": 1])
    }

    @Test func overlappingRootsDeduped() throws {
        let t = try TempDir()
        try t.touch("trip/a.jpg"); try t.touch("trip/sub/b.jpg")
        let r1 = try FolderScanner.scan(roots: [t.path, t.path + "/trip/sub"])
        #expect(r1.files.count == 2)
        let r2 = try FolderScanner.scan(roots: [t.path + "/trip/sub", t.path, t.path + "/"])
        #expect(r2.files.count == 2)
    }

    @Test func extensionSets() {
        #expect(FolderScanner.photoExtensions.contains("insp"))
        #expect(FolderScanner.videoExtensions.contains("insv"))
    }
}
